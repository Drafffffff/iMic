/* GATT client. All procedures start on the application thread. Callback storage
 * lives for the connection lifetime, including on error/timeout. */
#include "key.h"
#include <zephyr/kernel.h>
#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/gatt.h>
#include <zephyr/sys/ring_buffer.h>
#include <ctype.h>
#include <strings.h>
#include <string.h>

#include "link_constants.h"
static struct bt_uuid_128 ids[] = {VK_SERVICE, VK_UPLINK, VK_DOWNLINK, VK_IDENTITY};
static struct bt_conn *conn;
static bt_addr_le_t candidate, fallback_cand, skip[16];
static size_t skipped;
static uint16_t handles[4], service_end, ccc_end;
static char identity[37];
static atomic_t dead, found, has_fallback;
static int status;
static bool bt_ready;
K_SEM_DEFINE(discovered, 0, 1);
K_SEM_DEFINE(connected, 0, 1);
K_SEM_DEFINE(complete, 0, 1);
K_SEM_DEFINE(closed, 0, 1);
#define TX_INFLIGHT_LIMIT 8
K_SEM_DEFINE(tx_credit, TX_INFLIGHT_LIMIT, TX_INFLIGHT_LIMIT);
RING_BUF_DECLARE(rx, 8192);

/* Directed multi-slot scan state (active scan splits ADV_IND UUID & SCAN_RSP LocalName). */
struct scan_entry {
    bt_addr_le_t addr;
    char tag[8];
    uint8_t flags; /* bit0=used, bit1=has_svc, bit2=has_tag */
};
static struct scan_entry scan_cache[8];
static size_t scan_cache_next;
static char slot_tags[VK_MAX_SLOTS][8];
static uint8_t scan_mask;
static int scan_preferred;
static int64_t scan_started_at;

static void extract_tag(const char *uuid, char out[8])
{
    int j = 0;
    for (int i = 0; uuid && uuid[i] && j < 8; i++) {
        if (isxdigit((unsigned char)uuid[i])) {
            out[j++] = (char)toupper((unsigned char)uuid[i]);
        }
    }
    while (j < 8) out[j++] = 0;
}

static int match_slot_tag(const char tag[8])
{
    if (scan_preferred >= 0 && scan_preferred < VK_MAX_SLOTS &&
        (scan_mask & BIT(scan_preferred)) && !memcmp(tag, slot_tags[scan_preferred], 8)) {
        return scan_preferred;
    }
    for (int i = 0; i < VK_MAX_SLOTS; i++) {
        if ((scan_mask & BIT(i)) && !memcmp(tag, slot_tags[i], 8)) return i;
    }
    return -1;
}

static void on_tx_complete(struct bt_conn *c, void *user_data)
{
    ARG_UNUSED(c);
    ARG_UNUSED(user_data);
    k_sem_give(&tx_credit);
}

struct ad_parse_ctx {
    bool has_svc;
    bool has_tag;
    char tag[8];
};

static bool parse_ad(struct bt_data *ad, void *arg)
{
    struct ad_parse_ctx *ctx = arg;
    if (ad->type == BT_DATA_UUID128_ALL || ad->type == BT_DATA_UUID128_SOME) {
        for (int i = 0; i + 16 <= ad->data_len; i += 16)
            if (!memcmp(ad->data + i, ids[0].val, 16)) ctx->has_svc = true;
    } else if (ad->type == BT_DATA_NAME_COMPLETE || ad->type == BT_DATA_NAME_SHORTENED) {
        size_t plen = sizeof(VK_BLE_NAME_PREFIX) - 1;
        if (ad->data_len >= plen + 8 && !memcmp(ad->data, VK_BLE_NAME_PREFIX, plen)) {
            bool ok = true;
            for (int i = 0; i < 8; i++) {
                unsigned char ch = ad->data[plen + i];
                if (!isxdigit(ch)) { ok = false; break; }
                ctx->tag[i] = (char)toupper(ch);
            }
            if (ok) ctx->has_tag = true;
        }
    }
    return true;
}

static bool is_skipped(const bt_addr_le_t *addr)
{
    for (size_t i = 0; i < skipped; i++) {
        if (!bt_addr_le_cmp(addr, &skip[i])) return true;
    }
    return false;
}

static void remember_skipped(const bt_addr_le_t *addr)
{
    if (is_skipped(addr)) return;
    if (skipped < ARRAY_SIZE(skip)) {
        bt_addr_le_copy(&skip[skipped++], addr);
    }
}

static void advertisement(const bt_addr_le_t *addr, int8_t rssi, uint8_t type,
                          struct net_buf_simple *ad)
{
    ARG_UNUSED(rssi);
    /* Crowded-office fast reject: ignore non-connectable beacons before parsing AD payloads. */
    if (type != BT_GAP_ADV_TYPE_ADV_IND && type != BT_GAP_ADV_TYPE_SCAN_RSP) return;
    if (atomic_get(&found) || is_skipped(addr)) return;

    struct ad_parse_ctx ctx = {0};
    bt_data_parse(ad, parse_ad, &ctx);
    if (!ctx.has_svc && !ctx.has_tag) return;

    struct scan_entry *e = NULL;
    for (size_t i = 0; i < ARRAY_SIZE(scan_cache); i++) {
        if ((scan_cache[i].flags & 1) && !bt_addr_le_cmp(&scan_cache[i].addr, addr)) {
            e = &scan_cache[i];
            break;
        }
    }
    if (!e) {
        for (size_t i = 0; i < ARRAY_SIZE(scan_cache); i++) {
            if (!(scan_cache[i].flags & 1)) { e = &scan_cache[i]; break; }
        }
        if (!e) {
            e = &scan_cache[scan_cache_next++ % ARRAY_SIZE(scan_cache)];
        }
        bt_addr_le_copy(&e->addr, addr);
        e->flags = 1;
    }
    if (ctx.has_svc) e->flags |= 2;
    if (ctx.has_tag) {
        memcpy(e->tag, ctx.tag, 8);
        e->flags |= 4;
    }

    if (e->flags & 4) {
        int slot = match_slot_tag(e->tag);
        if (slot < 0) {
            /* Tagged Mac does NOT match our target slot: skip immediately and clear any
             * untagged fallback cached from its earlier ADV_IND so it can never hijack! */
            remember_skipped(addr);
            if (atomic_get(&has_fallback) && !bt_addr_le_cmp(&fallback_cand, addr)) {
                atomic_clear(&has_fallback);
            }
            return;
        }
        if (slot == scan_preferred) {
            /* SCAN_RSP only comes from a connectable ADV_IND advertiser and carries our exact
             * 32-bit VK-<8hex> Mac fingerprint; connect immediately even if the earlier ADV_IND
             * HCI report was dropped in a dense office. Full 128-bit UUID + Identity GATT read
             * still verifies the host after connecting. */
            if (atomic_cas(&found, 0, 1)) {
                bt_addr_le_copy(&candidate, addr);
                k_sem_give(&discovered);
            }
            return;
        }
        if (!(e->flags & 2)) return; /* Wait for ADV_IND confirming VoxChord service UUID. */
        /* Matched another allowed slot (only when caller passed multi-bit mask). */
        if (k_uptime_get() - scan_started_at >= 650) {
            if (atomic_cas(&found, 0, 1)) {
                bt_addr_le_copy(&candidate, addr);
                k_sem_give(&discovered);
            }
        } else if (atomic_cas(&has_fallback, 0, 1)) {
            bt_addr_le_copy(&fallback_cand, addr);
        }
        return;
    }

    if (!(e->flags & 2)) return; /* Must advertise VoxChord service UUID. */

    /* Untagged ADV_IND (either SCAN_RSP hasn't arrived yet, or legacy Mac < 1.7.0):
     * hold as fallback during the 650 ms active-scan grace window so SCAN_RSP can filter
     * wrong Macs before we ever spend a GATT connection on them. */
    if (k_uptime_get() - scan_started_at >= 650) {
        if (atomic_cas(&found, 0, 1)) {
            bt_addr_le_copy(&candidate, addr);
            k_sem_give(&discovered);
        }
    } else if (atomic_cas(&has_fallback, 0, 1)) {
        bt_addr_le_copy(&fallback_cand, addr);
    }
}

static void on_connect(struct bt_conn *c, uint8_t error)
{
    ARG_UNUSED(c);
    if (error) atomic_set(&dead, 1);
    k_sem_give(&connected);
}

static void on_disconnect(struct bt_conn *c, uint8_t reason)
{
    ARG_UNUSED(c);
    ARG_UNUSED(reason);
    atomic_set(&dead, 1);
    k_sem_give(&closed);
    k_sem_give(&complete);
    k_sem_give(&tx_credit);
}

static bool on_param_req(struct bt_conn *c, struct bt_le_conn_param *param)
{
    ARG_UNUSED(c);
    /* Reject slow connection intervals (>15 ms) so 16 kHz audio stays real-time. */
    return param->interval_min <= 12 && param->interval_max <= 12;
}

BT_CONN_CB_DEFINE(events) = {
    .connected = on_connect,
    .disconnected = on_disconnect,
    .le_param_req = on_param_req,
};

static int wait_done(int err)
{
    if (err) return err;
    if (k_sem_take(&complete, K_SECONDS(5))) return -ETIMEDOUT;
    return atomic_get(&dead) ? -ENOTCONN : status;
}

static struct bt_gatt_exchange_params exchange;
static void mtu_done(struct bt_conn *c, uint8_t err, struct bt_gatt_exchange_params *p)
{
    ARG_UNUSED(c);
    ARG_UNUSED(p);
    status = err ? -EIO : 0;
    k_sem_give(&complete);
}

static struct bt_gatt_discover_params discover;
static uint8_t attribute(struct bt_conn *c, const struct bt_gatt_attr *a,
                         struct bt_gatt_discover_params *p)
{
    ARG_UNUSED(c);
    if (!a) {
        k_sem_give(&complete);
        return BT_GATT_ITER_STOP;
    }
    if (p->type == BT_GATT_DISCOVER_PRIMARY) {
        service_end = ((struct bt_gatt_service_val *)a->user_data)->end_handle;
        handles[0] = a->handle;
    } else if (p->type == BT_GATT_DISCOVER_CHARACTERISTIC) {
        struct bt_gatt_chrc *ch = a->user_data;
        if (handles[2] && !ccc_end) ccc_end = a->handle - 1;
        for (int i = 1; i < 4; i++)
            if (!bt_uuid_cmp(ch->uuid, &ids[i].uuid)) handles[i] = ch->value_handle;
        return BT_GATT_ITER_CONTINUE;
    } else {
        /* First matching CCC inside the downlink characteristic's range. */
        status = a->handle;
    }
    k_sem_give(&complete);
    return BT_GATT_ITER_STOP;
}

static int find_attrs(uint8_t type, const struct bt_uuid *id, uint16_t first, uint16_t last)
{
    discover = (struct bt_gatt_discover_params){
        .uuid = id, .func = attribute, .start_handle = first, .end_handle = last, .type = type};
    status = 0;
    return wait_done(bt_gatt_discover(conn, &discover));
}

static struct bt_gatt_read_params read_id;
static size_t id_len;
static uint8_t identity_read(struct bt_conn *c, uint8_t err,
                             struct bt_gatt_read_params *p, const void *data, uint16_t len)
{
    ARG_UNUSED(c);
    ARG_UNUSED(p);
    if (err || id_len + len > 36) status = -EPROTO;
    else if (data) {
        memcpy(identity + id_len, data, len);
        id_len += len;
        return BT_GATT_ITER_CONTINUE;
    }
    k_sem_give(&complete);
    return BT_GATT_ITER_STOP;
}

static uint8_t notification(struct bt_conn *c, struct bt_gatt_subscribe_params *p,
                            const void *data, uint16_t len)
{
    ARG_UNUSED(c);
    ARG_UNUSED(p);
    if (!data || ring_buf_put(&rx, data, len) != len) {
        atomic_set(&dead, 1);
        return BT_GATT_ITER_STOP;
    }
    return BT_GATT_ITER_CONTINUE;
}

static void subscribed(struct bt_conn *c, uint8_t err, struct bt_gatt_subscribe_params *p)
{
    ARG_UNUSED(c);
    ARG_UNUSED(p);
    status = err ? -EIO : 0;
    k_sem_give(&complete);
}
static struct bt_gatt_subscribe_params sub;

int radio_connect_slots(const char *const macs[], uint8_t mask, int preferred, int *matched_slot)
{
    if (!bt_ready) {
        int err = bt_enable(NULL);
        if (err) return err;
        bt_ready = true;
    }
    skipped = 0;
    scan_mask = mask;
    scan_preferred = preferred;
    for (int i = 0; i < VK_MAX_SLOTS; i++) {
        if (mask & BIT(i)) extract_tag(macs[i], slot_tags[i]);
        else memset(slot_tags[i], 0, 8);
    }

    int err;
    for (;;) {
        atomic_clear(&found);
        atomic_clear(&has_fallback);
        atomic_clear(&dead);
        memset(scan_cache, 0, sizeof(scan_cache));
        scan_cache_next = 0;
        ring_buf_reset(&rx);
        k_sem_reset(&discovered);
        k_sem_reset(&connected);
        k_sem_reset(&complete);
        k_sem_reset(&closed);
        k_sem_reset(&tx_credit);
        for (int i = 0; i < TX_INFLIGHT_LIMIT; i++) k_sem_give(&tx_credit);

        /* 100% duty-cycle continuous active scan (30 ms window == interval reduces channel-hop
         * gaps in dense office environments while hitting all 3 adv channels every 90 ms). */
        struct bt_le_scan_param scan = {
            .type = BT_LE_SCAN_TYPE_ACTIVE,
            .options = BT_LE_SCAN_OPT_NONE,
            .interval = 0x0030,
            .window = 0x0030,
        };
        scan_started_at = k_uptime_get();
        err = bt_le_scan_start(&scan, advertisement);
        if (err) return err;

        /* Give the preferred target 650 ms for active-scan SCAN_RSP tag filtering
         * before falling back to untagged GATT Identity probing (legacy Macs < 1.7.0). */
        err = k_sem_take(&discovered, K_MSEC(650));
        if (err) {
            if (atomic_get(&has_fallback) && !is_skipped(&fallback_cand) && atomic_cas(&found, 0, 1)) {
                bt_addr_le_copy(&candidate, &fallback_cand);
                err = 0;
            } else {
                err = k_sem_take(&discovered, K_SECONDS(12));
            }
        }
        bt_le_scan_stop();
        if (err) return err;

        /* 15 ms (12 * 1.25 ms) is Apple's minimum supported BLE connection interval. */
        const struct bt_le_conn_param param = {.interval_min=12, .interval_max=12,
                                                .latency=0, .timeout=400};
        err = bt_conn_le_create(&candidate, BT_CONN_LE_CREATE_CONN, &param, &conn);
        if (err || k_sem_take(&connected, K_SECONDS(8)) || atomic_get(&dead)) {
            radio_close();
            return -ENOTCONN;
        }
        exchange.func = mtu_done;
        if ((err = wait_done(bt_gatt_exchange_mtu(conn, &exchange)))) return err;
        memset(handles, 0, sizeof(handles));
        ccc_end = 0;
        if ((err = find_attrs(BT_GATT_DISCOVER_PRIMARY, &ids[0].uuid, 1, 0xffff))) return err;
        if (!handles[0]) return -ENOENT;
        if ((err = find_attrs(BT_GATT_DISCOVER_CHARACTERISTIC, NULL, handles[0]+1, service_end))) return err;
        if (!handles[1] || !handles[2] || !handles[3]) return -ENOENT;
        id_len = 0;
        read_id = (struct bt_gatt_read_params){.func=identity_read, .handle_count=1,
                                               .single.handle=handles[3]};
        if ((err = wait_done(bt_gatt_read(conn, &read_id)))) return err;
        int matched = -1;
        if (id_len == 36) {
            if (preferred >= 0 && preferred < VK_MAX_SLOTS && (mask & BIT(preferred)) &&
                !strncasecmp(macs[preferred], identity, 36)) {
                matched = preferred;
            } else {
                for (int i = 0; i < VK_MAX_SLOTS; i++) {
                    if ((mask & BIT(i)) && !strncasecmp(macs[i], identity, 36)) {
                        matched = i;
                        break;
                    }
                }
            }
        }
        if (matched >= 0) {
            if (matched_slot) *matched_slot = matched;
            break;
        }
        if (skipped == ARRAY_SIZE(skip)) return -ENODEV;
        bt_addr_le_copy(&skip[skipped++], &candidate);
        radio_close();
    }
    int ccc = find_attrs(BT_GATT_DISCOVER_DESCRIPTOR, BT_UUID_GATT_CCC,
                         handles[2]+1, ccc_end ? ccc_end : service_end);
    if (ccc <= 0) return -ENOENT;
    sub = (struct bt_gatt_subscribe_params){.value_handle=handles[2], .ccc_handle=ccc,
        .value=BT_GATT_CCC_NOTIFY, .notify=notification, .subscribe=subscribed};
    atomic_set_bit(sub.flags, BT_GATT_SUBSCRIBE_FLAG_VOLATILE);
    status = 0;
    return wait_done(bt_gatt_subscribe(conn, &sub));
}

int radio_connect(const char *mac)
{
    const char *macs[VK_MAX_SLOTS] = {mac, NULL, NULL};
    return radio_connect_slots(macs, 1, 0, NULL);
}

static void written(struct bt_conn *c, uint8_t err, struct bt_gatt_write_params *p)
{
    ARG_UNUSED(c);
    ARG_UNUSED(p);
    status = err ? -EIO : 0;
    k_sem_give(&complete);
}
static struct bt_gatt_write_params write_req;
static uint8_t control_fragment[244];

int radio_write(const uint8_t *data, size_t count, bool acknowledged)
{
    while (count) {
        if (atomic_get(&dead)) return -ENOTCONN;
        uint16_t n = MIN(count, MIN(sizeof(control_fragment), bt_gatt_get_mtu(conn)-3));
        int err;
        if (acknowledged) {
            memcpy(control_fragment, data, n);
            write_req = (struct bt_gatt_write_params){.func=written, .handle=handles[1],
                                                     .data=control_fragment, .length=n};
            status = 0;
            err = wait_done(bt_gatt_write(conn, &write_req));
        } else {
            if (k_sem_take(&tx_credit, K_MSEC(4000))) return -ETIMEDOUT;
            if (atomic_get(&dead)) return -ENOTCONN;
            err = bt_gatt_write_without_response_cb(conn, handles[1], data, n, false,
                                                    on_tx_complete, NULL);
            if (err) k_sem_give(&tx_credit);
        }
        if (err) return err;
        data += n;
        count -= n;
    }
    return 0;
}

int radio_read(uint8_t *data, size_t capacity)
{
    return atomic_get(&dead) ? -ENOTCONN : (int)ring_buf_get(&rx, data, capacity);
}

void radio_close(void)
{
    if (!conn) return;
    if (!bt_conn_disconnect(conn, BT_HCI_ERR_REMOTE_USER_TERM_CONN))
        k_sem_take(&closed, K_SECONDS(2));
    bt_conn_unref(conn);
    conn = NULL;
}
