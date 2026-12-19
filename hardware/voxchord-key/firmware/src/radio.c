/* GATT client. All procedures start on the application thread. Callback storage
 * lives for the connection lifetime, including on error/timeout. */
#include "key.h"
#include <zephyr/kernel.h>
#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/gatt.h>
#include <zephyr/sys/ring_buffer.h>
#include <strings.h>
#include <string.h>

#include "link_constants.h"
static struct bt_uuid_128 ids[] = {VK_SERVICE, VK_UPLINK, VK_DOWNLINK, VK_IDENTITY};
static struct bt_conn *conn;
static bt_addr_le_t candidate, skip[8];
static size_t skipped;
static uint16_t handles[4], service_end, ccc_end;
static char identity[37];
static atomic_t dead, found;
static int status;
K_SEM_DEFINE(discovered, 0, 1);
K_SEM_DEFINE(connected, 0, 1);
K_SEM_DEFINE(complete, 0, 1);
K_SEM_DEFINE(closed, 0, 1);
RING_BUF_DECLARE(rx, 8192);

static bool has_service(struct bt_data *ad, void *arg)
{
    bool *match = arg;
    if (ad->type == BT_DATA_UUID128_ALL || ad->type == BT_DATA_UUID128_SOME) {
        for (int i = 0; i + 16 <= ad->data_len; i += 16)
            if (!memcmp(ad->data + i, ids[0].val, 16)) *match = true;
    }
    return !*match;
}

static void advertisement(const bt_addr_le_t *addr, int8_t rssi, uint8_t type,
                          struct net_buf_simple *ad)
{
    bool match = false;
    bt_data_parse(ad, has_service, &match);
    if (!match) return;
    for (size_t i = 0; i < skipped; i++) if (!bt_addr_le_cmp(addr, &skip[i])) return;
    if (atomic_cas(&found, 0, 1)) {
        bt_addr_le_copy(&candidate, addr);
        k_sem_give(&discovered);
    }
}

static void on_connect(struct bt_conn *c, uint8_t error)
{
    if (error) atomic_set(&dead, 1);
    k_sem_give(&connected);
}

static void on_disconnect(struct bt_conn *c, uint8_t reason)
{
    atomic_set(&dead, 1);
    k_sem_give(&closed);
    k_sem_give(&complete);
}

BT_CONN_CB_DEFINE(events) = {.connected = on_connect, .disconnected = on_disconnect};

static int wait_done(int err)
{
    if (err) return err;
    if (k_sem_take(&complete, K_SECONDS(3))) return -ETIMEDOUT;
    return atomic_get(&dead) ? -ENOTCONN : status;
}

static struct bt_gatt_exchange_params exchange;
static void mtu_done(struct bt_conn *c, uint8_t err, struct bt_gatt_exchange_params *p)
{
    status = err ? -EIO : 0;
    k_sem_give(&complete);
}

static struct bt_gatt_discover_params discover;
static uint8_t attribute(struct bt_conn *c, const struct bt_gatt_attr *a,
                         struct bt_gatt_discover_params *p)
{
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
    if (!data || ring_buf_put(&rx, data, len) != len) {
        atomic_set(&dead, 1);
        return BT_GATT_ITER_STOP;
    }
    return BT_GATT_ITER_CONTINUE;
}

static void subscribed(struct bt_conn *c, uint8_t err, struct bt_gatt_subscribe_params *p)
{
    status = err ? -EIO : 0;
    k_sem_give(&complete);
}
static struct bt_gatt_subscribe_params sub;

int radio_connect(const char *mac)
{
    int err = bt_enable(NULL);
    if (err) return err;
    for (;;) {
        atomic_clear(&found);
        atomic_clear(&dead);
        k_sem_reset(&complete);
        k_sem_reset(&closed);
        err = bt_le_scan_start(BT_LE_SCAN_ACTIVE, advertisement);
        if (err) return err;
        err = k_sem_take(&discovered, K_SECONDS(12));
        bt_le_scan_stop();
        if (err) return err;
        const struct bt_le_conn_param param = {.interval_min=12, .interval_max=16,
                                                .latency=0, .timeout=400};
        err = bt_conn_le_create(&candidate, BT_CONN_LE_CREATE_CONN, &param, &conn);
        if (err || k_sem_take(&connected, K_SECONDS(8)) || atomic_get(&dead)) return -ENOTCONN;
        /* These requests are optional. Fragment according to the actual MTU. */
        bt_conn_le_phy_update(conn, BT_CONN_LE_PHY_PARAM_2M);
        bt_conn_le_data_len_update(conn, BT_LE_DATA_LEN_PARAM_MAX);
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
        if (id_len == 36 && !strncasecmp(mac, identity, 36)) break;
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

static void written(struct bt_conn *c, uint8_t err, struct bt_gatt_write_params *p)
{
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
            err = bt_gatt_write_without_response(conn, handles[1], data, n, false);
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
