#include "key.h"
#include "pins.h"
#include "link_constants.h"
#include <zephyr/kernel.h>
#include <zephyr/drivers/adc.h>
#include <zephyr/dt-bindings/adc/nrf-saadc.h>
#include <zephyr/drivers/clock_control/nrf_clock_control.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/drivers/uart.h>
#include <zephyr/irq.h>
#include <zephyr/sys/onoff.h>
#include <zephyr/sys/reboot.h>
#include <zephyr/settings/settings.h>
#include <zephyr/usb/usb_device.h>
#include <zephyr/sys/poweroff.h>
#include <zephyr/random/random.h>
#include <hal/nrf_gpio.h>
#include <hal/nrf_power.h>
#include <nrfx_pdm.h>
#include <ctype.h>
#include <stdio.h>
#include <string.h>

static const struct gpio_dt_spec key = GPIO_DT_SPEC_GET(DT_NODELABEL(ptt), gpios);
static const struct gpio_dt_spec red = GPIO_DT_SPEC_GET(DT_ALIAS(led0), gpios);
static const struct gpio_dt_spec green = GPIO_DT_SPEC_GET(DT_ALIAS(led1), gpios);
static const struct gpio_dt_spec blue = GPIO_DT_SPEC_GET(DT_ALIAS(led2), gpios);
static const struct device *const uart = DEVICE_DT_GET(DT_NODELABEL(board_cdc_acm_uart));

/* 3-slot persistent host store (auto-migrates legacy single-slot "voice/peer"). */
struct slot_store {
    uint8_t version;
    uint8_t active; /* 0..2 */
    uint8_t mask;   /* bit i = slot i occupied */
    uint8_t reserved;
    struct peer_record slots[VK_MAX_SLOTS];
};

static struct slot_store store;
static struct peer_record legacy_peer;
static bool has_slots, has_legacy;
static char code[7];
static int pairing_target_slot;
static bool in_pairing_handshake;

static int read_settings(const char *name, size_t len, settings_read_cb read_cb, void *arg)
{
    if (!strcmp(name, "slots")) {
        if (len != sizeof(store) || read_cb(arg, &store, len) != (ssize_t)len) return -EIO;
        if (store.version != 1 || store.active >= VK_MAX_SLOTS) return -EIO;
        store.mask &= (uint8_t)((1U << VK_MAX_SLOTS) - 1U);
        for (int i = 0; i < VK_MAX_SLOTS; i++) {
            if ((store.mask & BIT(i)) && store.slots[i].mac[36] != 0) store.mask &= ~BIT(i);
        }
        has_slots = true;
        return 0;
    }
    if (!strcmp(name, "peer")) {
        if (len != sizeof(legacy_peer) || read_cb(arg, &legacy_peer, len) != (ssize_t)len ||
            legacy_peer.mac[36] != 0) return -EIO;
        has_legacy = true;
        return 0;
    }
    return -ENOENT;
}
SETTINGS_STATIC_HANDLER_DEFINE(voice, "voice", NULL, read_settings, NULL, NULL);

static int save_slots(void)
{
    store.version = 1;
    return settings_save_one("voice/slots", &store, sizeof(store));
}

static int ascii_ncasecmp(const char *a, const char *b, size_t n);

static int on_link_save_peer(const struct peer_record *rec)
{
    int s = pairing_target_slot;
    if (s < 0 || s >= VK_MAX_SLOTS) s = store.active;
    /* Deduplicate: if this Mac was previously stored in another slot, clear the old slot. */
    for (int i = 0; i < VK_MAX_SLOTS; i++) {
        if (i != s && (store.mask & BIT(i)) && !ascii_ncasecmp(store.slots[i].mac, rec->mac, 36)) {
            memset(&store.slots[i], 0, sizeof(store.slots[i]));
            store.mask &= (uint8_t)~BIT(i);
        }
    }
    store.slots[s] = *rec;
    store.mask |= (uint8_t)BIT(s);
    store.active = (uint8_t)s;
    return save_slots();
}

static int first_occupied_slot(void)
{
    for (int i = 0; i < VK_MAX_SLOTS; i++) {
        if (store.mask & BIT(i)) return i;
    }
    return 0;
}

static int next_occupied_slot(int current)
{
    for (int step = 1; step <= VK_MAX_SLOTS; step++) {
        int idx = (current + step) % VK_MAX_SLOTS;
        if (store.mask & BIT(idx)) return idx;
    }
    return current;
}

static int ascii_ncasecmp(const char *a, const char *b, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        unsigned char ca = (unsigned char)toupper((unsigned char)a[i]);
        unsigned char cb = (unsigned char)toupper((unsigned char)b[i]);
        if (ca != cb) return (int)ca - (int)cb;
        if (!ca) return 0;
    }
    return 0;
}

static int choose_pair_slot(const char *mac, int requested_1based)
{
    if (requested_1based >= 1 && requested_1based <= VK_MAX_SLOTS) return requested_1based - 1;
    /* Update existing slot in-place if this Mac is already paired. */
    for (int i = 0; i < VK_MAX_SLOTS; i++) {
        if ((store.mask & BIT(i)) && !ascii_ncasecmp(store.slots[i].mac, mac, 36)) return i;
    }
    /* Otherwise pick first free slot. */
    for (int i = 0; i < VK_MAX_SLOTS; i++) {
        if (!(store.mask & BIT(i))) return i;
    }
    /* Full: overwrite current active slot. */
    return store.active < VK_MAX_SLOTS ? store.active : 0;
}

/* ---------------- Hot Keep-Alive Timeouts ---------------- */
#define HOT_KEEPALIVE_NORMAL_MS  1800000LL /* 30 min (>= 3550 mV) */
#define HOT_KEEPALIVE_LOW_BAT_MS  120000LL /*  2 min (3400..3550 mV) */

/* ---------------- Software PWM LED Engine (16 levels @ 62.5 Hz) ---------------- */
/* Rev B uses equal 1k resistors on R/G/B; duties are intentionally kept soft (~33-47% peak)
 * with subtle pastel blending for a calm frosted diffuser look and minimal top-cap bleed. */
enum led_mode {
    LED_OFF = 0,
    LED_SOLID,
    LED_BLINK_CONNECT,
    LED_BREATH_UPLOAD,
    LED_BREATH_PAIR,
    LED_BREATH_CHARGE,
};

static volatile uint8_t led_r, led_g, led_b;
static volatile uint8_t led_mode_cur = LED_OFF;
static uint8_t pwm_phase;
static uint16_t breath_tick;

static void led_timer_cb(struct k_timer *t)
{
    ARG_UNUSED(t);
    uint8_t r = led_r, g = led_g, b = led_b;
    uint8_t mode = led_mode_cur;
    if (mode != LED_SOLID) {
        breath_tick++;
        if (mode == LED_BLINK_CONNECT) {
            /* 150 ms ON / 150 ms OFF in active slot soft RGB color (clear connecting cue) */
            if ((breath_tick % 300) >= 150) {
                r = 0; g = 0; b = 0;
            }
        } else if (mode == LED_BREATH_UPLOAD) {
            /* 1.4 s soft neutral-white breathing (max 8/15 duty, calm frosted glow) */
            uint16_t p = breath_tick % 1400;
            uint8_t level = (uint8_t)((p < 700) ? (1 + (p * 7) / 700) : (1 + ((1400 - p) * 7) / 700));
            r = level;
            g = (uint8_t)((level * 5) / 10);
            b = level;
        } else if (mode == LED_BREATH_PAIR) {
            /* 2.0 s soft cool-purple breathing (max 8/15 B, distinct from S3 solid sakura pink) */
            uint16_t p = breath_tick % 2000;
            uint8_t level = (uint8_t)((p < 1000) ? (1 + (p * 7) / 1000) : (1 + ((2000 - p) * 7) / 1000));
            r = (uint8_t)(level / 2);
            g = 0;
            b = level;
        } else if (mode == LED_BREATH_CHARGE) {
            /* 3.2 s ultra-dim soft white breathing (max 3/15 duty, zero night glare) */
            uint16_t p = breath_tick % 3200;
            uint8_t level = (uint8_t)((p < 1600) ? ((p * 4) / 1600) : (((3200 - p) * 4) / 1600));
            r = level;
            g = (uint8_t)(level / 2);
            b = level;
        }
    }
    uint8_t step = pwm_phase++ & 0x0F;
    gpio_pin_set_dt(&red, step < r);
    gpio_pin_set_dt(&green, step < g);
    gpio_pin_set_dt(&blue, step < b);
}
K_TIMER_DEFINE(led_timer, led_timer_cb, NULL);

static void led_off(void)
{
    led_mode_cur = LED_OFF;
    led_r = led_g = led_b = 0;
    k_timer_stop(&led_timer);
    gpio_pin_set_dt(&red, 0);
    gpio_pin_set_dt(&green, 0);
    gpio_pin_set_dt(&blue, 0);
}

static void led_rgb(uint8_t r, uint8_t g, uint8_t b)
{
    if (!r && !g && !b) { led_off(); return; }
    led_r = r; led_g = g; led_b = b;
    led_mode_cur = LED_SOLID;
    k_timer_start(&led_timer, K_MSEC(1), K_MSEC(1));
}

static void led_set_mode(enum led_mode m)
{
    if (m == LED_OFF) { led_off(); return; }
    breath_tick = 0;
    led_mode_cur = (uint8_t)m;
    k_timer_start(&led_timer, K_MSEC(1), K_MSEC(1));
}

static void led_white(uint8_t level)
{
    led_rgb(level, (uint8_t)((level * 5) / 10), level);
}

static void led_flash_success(void)
{
    led_white(8);
    k_msleep(250);
    led_off();
}

static void slot_rgb_values(int slot_idx, uint8_t *r, uint8_t *g, uint8_t *b)
{
    if (slot_idx == 0) { *r = 1; *g = 1; *b = 7; }       /* S1: Soft Mist Blue (zero cyan, calm & crisp) */
    else if (slot_idx == 1) { *r = 1; *g = 5; *b = 1; }  /* S2: Soft Sage Green (attenuated G, warm organic) */
    else { *r = 7; *g = 1; *b = 5; }                     /* S3: Soft Sakura Pink-Magenta (warm pastel R+B) */
}

static void led_slot_color(int slot_idx)
{
    uint8_t r, g, b;
    slot_rgb_values(slot_idx, &r, &g, &b);
    led_rgb(r, g, b);
}

static void led_blink_slot(int slot_idx)
{
    uint8_t r, g, b;
    slot_rgb_values(slot_idx, &r, &g, &b);
    if (led_mode_cur == LED_BLINK_CONNECT && led_r == r && led_g == g && led_b == b) return;
    led_r = r; led_g = g; led_b = b;
    breath_tick = 0;
    led_mode_cur = LED_BLINK_CONNECT;
    k_timer_start(&led_timer, K_MSEC(1), K_MSEC(1));
}

static void led_recording(void) { led_slot_color(store.active); } /* Active slot color on PTT hold */

static void led_show_slot(int slot_idx)
{
    led_slot_color(slot_idx);
    k_msleep(800);
    led_off();
}

static bool pressed(void);

static void led_confirm_connected(int slot_idx)
{
    /* Brief ~300 ms solid slot-color confirmation after cold wake connect; interruptible
     * immediately if the user presses PTT right away. */
    led_slot_color(slot_idx);
    for (int i = 0; i < 30 && !pressed(); i++) {
        k_msleep(10);
    }
    if (!pressed()) led_off();
}

static void led_blink_red(int times)
{
    for (int i = 0; i < times; i++) {
        led_rgb(10, 0, 0);
        k_msleep(90);
        led_off();
        if (i + 1 < times) k_msleep(70);
    }
}

static bool pressed(void) { return gpio_pin_get_dt(&key) > 0; }
static bool usb_present(void) { return (NRF_POWER->USBREGSTATUS & POWER_USBREGSTATUS_VBUSDETECT_Msk) != 0; }

static bool valid_uuid(const char *s)
{
    for (int i = 0; i < 36; i++) {
        if (i == 8 || i == 13 || i == 18 || i == 23) { if (s[i] != '-') return false; }
        else if (!isxdigit((unsigned char)s[i])) return false;
    }
    return true;
}

/* ---------------- Battery Voltage, Curve & Charging State ---------------- */
static int cached_mv = 3900;
static int64_t full_since_ms;
static bool full_led_shown;

static int read_battery_mv(void)
{
    static const struct adc_dt_spec sense = ADC_DT_SPEC_GET(DT_NODELABEL(battery));
    int16_t raw;
    struct adc_sequence seq = { .buffer = &raw, .buffer_size = sizeof(raw) };
    if (!adc_is_ready_dt(&sense) || adc_channel_setup_dt(&sense) ||
        adc_sequence_init_dt(&sense, &seq) || adc_read_dt(&sense, &seq)) return cached_mv;
    int32_t mv = raw;
    if (adc_raw_to_millivolts_dt(&sense, &mv)) return cached_mv;
    int res = (int)((int64_t)mv * DT_PROP(DT_NODELABEL(battery), full_ohms) /
                    DT_PROP(DT_NODELABEL(battery), output_ohms));
    if (res > 0 && res < 5500) cached_mv = res;
    return cached_mv;
}

static int battery_pct_from_mv(int mv)
{
    static const int16_t v_pts[] = { 3350, 3450, 3550, 3650, 3720, 3800, 3900, 4000, 4100, 4200 };
    static const uint8_t p_pts[] = {    0,    5,   12,   25,   40,   56,   70,   82,   92,  100 };
    if (mv <= v_pts[0]) return 0;
    if (mv >= v_pts[9]) return 100;
    for (int i = 0; i < 9; i++) {
        if (mv <= v_pts[i + 1]) {
            return p_pts[i] + ((mv - v_pts[i]) * (p_pts[i + 1] - p_pts[i])) / (v_pts[i + 1] - v_pts[i]);
        }
    }
    return 100;
}

static const char *evaluate_charging_state(int mv, bool cable)
{
    if (!cable) {
        full_since_ms = 0;
        full_led_shown = false;
        return "discharging";
    }
    if (mv >= 4150) {
        int64_t now = k_uptime_get();
        if (full_since_ms == 0) full_since_ms = now;
        if (mv >= 4180 || (now - full_since_ms) >= 5000) return "full_est";
    } else {
        full_since_ms = 0;
        full_led_shown = false;
    }
    return "charging_est";
}

static void fill_telemetry(struct key_telemetry *out)
{
    bool cable = usb_present();
    int mv = read_battery_mv();
    out->battery_mv = mv;
    out->battery_pct = battery_pct_from_mv(mv);
    out->usb_powered = cable;
    out->charging_state = evaluate_charging_state(mv, cable);
    if (in_pairing_handshake && pairing_target_slot >= 0 && pairing_target_slot < VK_MAX_SLOTS) {
        out->host_slot = pairing_target_slot + 1;
        out->paired_slots = (int)(store.mask | (uint8_t)BIT(pairing_target_slot));
    } else {
        out->host_slot = (store.mask & BIT(store.active)) ? (store.active + 1) : 0;
        out->paired_slots = store.mask;
    }
}

/* ---------------- USB CDC Provisioning, Query & UF2 ---------------- */
static void uart_puts(const char *s)
{
    while (*s) uart_poll_out(uart, (unsigned char)*s++);
}

static void send_usb_status_json(void)
{
    struct key_telemetry t = {0};
    fill_telemetry(&t);
    char buf[384];
    snprintf(buf, sizeof(buf),
             "{\"device_type\":\"voxchord_key\",\"hw_rev\":\"" VK_HW_REV "\",\"fw_version\":\"" VK_FW_VERSION "\","
             "\"battery_mv\":%d,\"battery_pct\":%d,\"usb_powered\":%s,\"charging_state\":\"%s\","
             "\"host_slot\":%d,\"paired_slots\":%d,\"slots\":[\"%s\",\"%s\",\"%s\"]}\n",
             t.battery_mv, t.battery_pct, t.usb_powered ? "true" : "false", t.charging_state,
             t.host_slot, t.paired_slots,
             (store.mask & BIT(0)) ? store.slots[0].mac : "",
             (store.mask & BIT(1)) ? store.slots[1].mac : "",
             (store.mask & BIT(2)) ? store.slots[2].mac : "");
    uart_puts(buf);
}

/* Physical USB-only provisioning, volatile code.
 * Supports:
 *   INFO / STATUS                -> prints JSON telemetry/slots and keeps window open
 *   UF2 (while holding PTT)      -> reboots to VOXKEYBOOT
 *   CLEAR (while holding PTT)    -> wipes all slots and replies OK
 *   <UUID> <6DIGITS>             -> pairs into matching/free/active slot
 *   SLOT <1|2|3> <UUID> <6DIGITS>-> pairs into explicit slot 1..3 */
static int provision(struct peer_record *out_rec)
{
    int uerr = usb_enable(NULL);
    if (uerr && uerr != -EALREADY) return -EIO;
    char line[64] = {0};
    size_t used = 0;
    int64_t end = k_uptime_get() + 90000;
    while (k_uptime_get() < end) {
        if (!usb_present()) { usb_disable(); return -ENODEV; }
        unsigned char c;
        if (uart_poll_in(uart, &c)) { k_msleep(5); continue; }
        if (c == '\r') continue;
        if (c == '\n') {
            line[used] = 0;
            if ((used == 4 && !strcmp(line, "INFO")) || (used == 6 && !strcmp(line, "STATUS"))) {
                send_usb_status_json();
                used = 0;
                continue;
            }
            if (used == 3 && !memcmp(line, "UF2", 3)) {
                if (!pressed()) { uart_puts("ERR ptt\n"); used = 0; continue; }
                k_msleep(50);
                if (!pressed()) { uart_puts("ERR ptt\n"); used = 0; continue; }
                uart_puts("OK uf2\n");
                k_msleep(20);
                NRF_POWER->GPREGRET = 0x57;
                sys_reboot(SYS_REBOOT_COLD);
            }
            if (used == 5 && !strcmp(line, "CLEAR")) {
                if (!pressed()) { uart_puts("ERR ptt\n"); used = 0; continue; }
                k_msleep(50);
                if (!pressed()) { uart_puts("ERR ptt\n"); used = 0; continue; }
                memset(&store, 0, sizeof(store));
                store.version = 1;
                (void)save_slots();
                (void)settings_delete("voice/peer");
                uart_puts("OK cleared\n");
                used = 0;
                continue;
            }
            int req_slot = 0;
            const char *p = line;
            size_t rem = used;
            if (rem == 50 && !memcmp(p, "SLOT ", 5) && p[5] >= '1' && p[5] <= '3' && p[6] == ' ') {
                req_slot = p[5] - '0';
                p += 7;
                rem -= 7;
            }
            if (rem != 43 || p[36] != ' ' || !valid_uuid(p)) {
                uart_puts("ERR format\n");
                used = 0;
                continue;
            }
            bool digits_ok = true;
            for (int i = 37; i < 43; i++) {
                if (!isdigit((unsigned char)p[i])) { digits_ok = false; break; }
            }
            if (!digits_ok) {
                uart_puts("ERR code\n");
                used = 0;
                continue;
            }
            memset(out_rec, 0, sizeof(*out_rec));
            memcpy(out_rec->mac, p, 36);
            out_rec->mac[36] = 0;
            memcpy(code, p + 37, 6);
            code[6] = 0;
            pairing_target_slot = choose_pair_slot(out_rec->mac, req_slot);
            memset(line, 0, sizeof(line));
            {
                char ack[48];
                int next_mask = (int)(store.mask | (uint8_t)BIT(pairing_target_slot));
                snprintf(ack, sizeof(ack), "OK pairing slot=%d mask=%d\n",
                         pairing_target_slot + 1, next_mask);
                uart_puts(ack);
            }
            k_msleep(50);
            usb_disable();
            return 0;
        }
        if (used >= sizeof(line) - 1) { used = 0; continue; }
        line[used++] = (char)c;
    }
    usb_disable();
    return -ETIMEDOUT;
}

/* ---------------- Direct nrfx_pdm Capture ---------------- */
static const nrfx_pdm_t pdm = NRFX_PDM_INSTANCE(0);
static int16_t pdm_buf[2][320];
static uint32_t pdm_next, pdm_warmup, pdm_frames;
static atomic_t pdm_stopping;
K_SEM_DEFINE(pdm_tick, 0, 16);
K_SEM_DEFINE(hf_ready, 0, 1);
static struct onoff_client hf_cli;
static struct k_msgq pending;
static struct k_thread mic_thread;
K_THREAD_STACK_DEFINE(mic_stack, 1536);
static struct k_thread keygen_thread;
K_THREAD_STACK_DEFINE(keygen_stack, 4096);
static int keygen_err;
K_SEM_DEFINE(ptt_edge_sem, 0, 1);
static struct gpio_callback ptt_cb_data;
static atomic_t stop_requested, producer_done, producer_error, link_connected_flag;
static bool producer_started;
static int64_t capture_started;

static void ptt_isr(const struct device *dev, struct gpio_callback *cb, uint32_t pins)
{
    ARG_UNUSED(dev); ARG_UNUSED(cb); ARG_UNUSED(pins);
    k_sem_give(&ptt_edge_sem);
}

static void mic_sleep_pins(void)
{
    /* Hold PDM_CLK low (mic sleep < 5 uA) and disconnect PDM_DIN (zero leakage). */
    nrf_gpio_pin_clear(VK_PDM_CLK);
    nrf_gpio_cfg_output(VK_PDM_CLK);
    nrf_gpio_cfg_default(VK_PDM_DATA);
}

static void keygen_entry(void *a, void *b, void *c)
{
    ARG_UNUSED(a); ARG_UNUSED(b); ARG_UNUSED(c);
    keygen_err = link_prepare();
}

static void hf_started(struct onoff_manager *mgr, struct onoff_client *cli,
                       uint32_t state, int res)
{
    ARG_UNUSED(mgr); ARG_UNUSED(cli); ARG_UNUSED(state); ARG_UNUSED(res);
    k_sem_give(&hf_ready);
}

static void pdm_handler(const nrfx_pdm_evt_t *evt)
{
    if (evt->error) {
        atomic_set(&producer_error, -EIO);
        atomic_set(&pdm_stopping, 1);
        nrfx_pdm_stop(&pdm);
        k_sem_give(&pdm_tick);
        return;
    }
    if (evt->buffer_released && !atomic_get(&pdm_stopping)) {
        if (pdm_warmup < 6) {
            pdm_warmup++;
        } else {
            if (k_msgq_put(&pending, evt->buffer_released, K_NO_WAIT) != 0) {
                atomic_set(&producer_error, -ENOMEM);
                atomic_set(&pdm_stopping, 1);
                nrfx_pdm_stop(&pdm);
            } else {
                pdm_frames++;
            }
        }
        k_sem_give(&pdm_tick);
    }
    if (evt->buffer_requested && !atomic_get(&pdm_stopping)) {
        if (nrfx_pdm_buffer_set(&pdm, pdm_buf[pdm_next++ & 1], 320) != NRFX_SUCCESS) {
            atomic_set(&producer_error, -EIO);
            atomic_set(&pdm_stopping, 1);
            nrfx_pdm_stop(&pdm);
            k_sem_give(&pdm_tick);
        }
    }
}

static void produce(void *unused1, void *unused2, void *unused3)
{
    ARG_UNUSED(unused1); ARG_UNUSED(unused2); ARG_UNUSED(unused3);
    struct onoff_manager *hf_mgr = z_nrf_clock_control_get_onoff(CLOCK_CONTROL_NRF_SUBSYS_HF);
    bool hf_held = false;
    int err = 0;

    pdm_next = 0;
    pdm_warmup = 0;
    pdm_frames = 0;
    atomic_clear(&pdm_stopping);
    k_sem_reset(&pdm_tick);
    k_sem_reset(&hf_ready);

    if (hf_mgr) {
        sys_notify_init_callback(&hf_cli.notify, hf_started);
        if (onoff_request(hf_mgr, &hf_cli) >= 0) {
            hf_held = true;
            k_sem_take(&hf_ready, K_MSEC(50));
        }
    }

    IRQ_CONNECT(DT_IRQN(DT_NODELABEL(pdm0)), DT_IRQ(DT_NODELABEL(pdm0), priority),
                nrfx_isr, nrfx_pdm_0_irq_handler, 0);
    irq_enable(DT_IRQN(DT_NODELABEL(pdm0)));

    /* SEL high -> latch falling; 1.28 MHz / 80 = 16 kHz; +10 dB gain (0x3C). */
    nrfx_pdm_config_t cfg = NRFX_PDM_DEFAULT_CONFIG(VK_PDM_CLK, VK_PDM_DATA);
    cfg.mode = NRF_PDM_MODE_MONO;
    cfg.edge = NRF_PDM_EDGE_LEFTFALLING;
    cfg.clock_freq = NRF_PDM_FREQ_1280K;
    cfg.ratio = NRF_PDM_RATIO_80X;
    cfg.gain_l = 0x3C;
    cfg.gain_r = 0x3C;

    if (nrfx_pdm_init(&pdm, &cfg, pdm_handler) != NRFX_SUCCESS) err = -EIO;
    if (!err && nrfx_pdm_start(&pdm) != NRFX_SUCCESS) err = -EIO;

    unsigned released = 0;
    if (!err) {
        if (atomic_get(&link_connected_flag)) led_recording();
        else led_blink_slot(store.active);
    }
    while (!err && pdm_frames < 30000 && released < 2 && !atomic_get(&stop_requested)) {
        if (k_sem_take(&pdm_tick, K_MSEC(150)) != 0) {
            err = -ETIMEDOUT;
            break;
        }
        err = atomic_get(&producer_error);
        if (err) break;
        released = pressed() ? 0 : released + 1;
    }

    atomic_set(&pdm_stopping, 1);
    nrfx_pdm_stop(&pdm);
    k_msleep(atomic_get(&stop_requested) ? 10 : 25);
    nrfx_pdm_uninit(&pdm);
    mic_sleep_pins();
    if (hf_held) onoff_release(hf_mgr);

    if (!err) err = atomic_get(&producer_error);
    if (!atomic_get(&stop_requested)) {
        if (err) led_rgb(10, 0, 0);
        else if (atomic_get(&link_connected_flag)) led_set_mode(LED_BREATH_UPLOAD);
        else led_blink_slot(store.active);
    }
    atomic_set(&producer_error, err);
    atomic_set(&producer_done, 1);
}

static void start_capture(void)
{
    atomic_clear(&stop_requested);
    atomic_clear(&producer_done);
    atomic_clear(&producer_error);
    k_msgq_init(&pending, link_acquire_pcm_queue(), 640, PENDING_BLOCKS);
    capture_started = k_uptime_get();
    producer_started = true;
    k_thread_create(&mic_thread, mic_stack, K_THREAD_STACK_SIZEOF(mic_stack), produce,
                    NULL, NULL, NULL, K_PRIO_PREEMPT(3), 0, K_NO_WAIT);
}

static void stop_capture(void)
{
    if (!producer_started) return;
    atomic_set(&stop_requested, 1);
    k_thread_join(&mic_thread, K_FOREVER);
    producer_started = false;
    link_release_pcm_queue();
}

static int upload(bool *was_short)
{
    uint16_t id;
    int err = atomic_get(&producer_error);
    if (!err) err = sys_csrand_get(&id, sizeof(id));
    if (!err && k_uptime_get() - capture_started >= 4000) err = -ETIMEDOUT;
    if (!err) err = link_begin(id);
    unsigned sent = 0;
    int16_t pcm[320];
    while (!err) {
        if ((err = atomic_get(&producer_error)) || (err = link_poll())) break;
        if (!k_msgq_get(&pending, pcm, K_MSEC(5))) {
            err = link_audio(pcm);
            sent++;
        } else if (atomic_get(&producer_done) && !k_msgq_num_used_get(&pending)) break;
    }
    stop_capture();
    if (!err) err = atomic_get(&producer_error);
    if (!err) led_set_mode(LED_BREATH_UPLOAD);
    if (was_short) *was_short = (sent < 25);
    return err ? err : link_end(sent < 25);
}

/* ---------------- 0ms Single-Button Gesture Classifier ---------------- */
/* Finalized single-button gesture map:
 *   Hold >= 250 ms                  -> Speech (0 ms extra latency)
 *   Single tap (< 250 ms)           -> Show current slot color / low-bat red
 *   Double tap (Tap-Tap)            -> Send Return/Enter (wakes & connects if asleep)
 *   Tap-Tap-Hold >= 0.8 s (< 6 s)   -> Switch to next paired host slot (flashes new slot color at 0.8 s)
 *   Tap-Tap-Hold >= 6.0 s           -> Factory reset (wipe all slots, red x3, sleep)
 *   Quad tap (4 quick taps)         -> 90 s USB-C purple pairing / UF2 window
 *   Plain triple tap (no hold)      -> Ignored (prevents accidental host switch) */
enum gesture {
    GESTURE_NONE = 0,
    GESTURE_HOLD_SPEECH,
    GESTURE_SINGLE_TAP,
    GESTURE_DOUBLE_TAP,
    GESTURE_SWITCH_SLOT,
    GESTURE_QUAD_TAP,
    GESTURE_FACTORY_RESET,
};

static bool wait_for_press_ms(int window_ms)
{
    int64_t until = k_uptime_get() + window_ms;
    while (k_uptime_get() < until) {
        if (pressed()) {
            k_msleep(15);
            if (pressed()) return true;
        }
        k_msleep(5);
    }
    return false;
}

static bool wait_for_release_ms(int window_ms)
{
    int64_t until = k_uptime_get() + window_ms;
    while (k_uptime_get() < until) {
        if (!pressed()) {
            k_msleep(20);
            if (!pressed()) return true;
        }
        k_msleep(5);
    }
    return false;
}

/* Called right after t=0 start_capture() (or with already_released=true if a crisp
 * tap woke the chip from System OFF and released during the ~35 ms boot). */
static enum gesture classify_gesture(bool already_released, bool woke_from_off)
{
    if (!already_released) {
        int hold_ms = woke_from_off ? 215 : 250;
        if (!wait_for_release_ms(hold_ms)) return GESTURE_HOLD_SPEECH;
        /* Short tap (< 250 ms): silently discard buffer and classify multi-tap. */
        stop_capture();
        led_off();
    }

    /* Tap 1 completed -> check for Tap 2 within 400 ms. */
    if (!wait_for_press_ms(400)) return GESTURE_SINGLE_TAP;
    if (!wait_for_release_ms(350)) return GESTURE_DOUBLE_TAP;

    /* Tap 2 completed -> check for Tap 3 within 400 ms. */
    if (!wait_for_press_ms(400)) return GESTURE_DOUBLE_TAP;

    /* Press 3 down:
     *   - Hold >= 0.8 s -> immediately show next slot color solid 0.8 s; release < 6 s -> SWITCH_SLOT
     *   - Hold >= 3.0 s -> warning red glow; hold >= 6.0 s -> FACTORY_RESET
     *   - Quick release (< 0.8 s) -> check for Tap 4 within 400 ms -> QUAD_TAP (else NONE). */
    int64_t third_down = k_uptime_get();
    bool previewed_switch = false;
    bool warned_reset = false;
    while (pressed()) {
        int64_t held = k_uptime_get() - third_down;
        if (!previewed_switch && held >= 800) {
            previewed_switch = true;
            led_show_slot(next_occupied_slot(store.active));
        }
        if (previewed_switch && !warned_reset && held >= 3000) {
            warned_reset = true;
            led_rgb(7, 0, 0);
        }
        if (held >= 6000) {
            led_off();
            return GESTURE_FACTORY_RESET;
        }
        k_msleep(10);
    }
    led_off();
    if (previewed_switch) return GESTURE_SWITCH_SLOT;

    /* Quick 3rd tap (< 0.8 s): debounce and check for 4th tap within 400 ms. */
    k_msleep(20);
    if (!wait_for_press_ms(400)) return GESTURE_NONE;
    (void)wait_for_release_ms(500);
    return GESTURE_QUAD_TAP;
}

static void perform_factory_reset(void)
{
    stop_capture();
    radio_close();
    link_clear();
    atomic_clear(&link_connected_flag);
    memset(&store, 0, sizeof(store));
    store.version = 1;
    (void)save_slots();
    (void)settings_delete("voice/peer");
    led_blink_red(3);
    while (pressed()) k_msleep(20);
}

static void disconnect_hot_link(bool *connected_hot)
{
    radio_close();
    link_clear();
    *connected_hot = false;
    atomic_clear(&link_connected_flag);
}

static void wait_for_initial_settings(void)
{
    int64_t set_end = k_uptime_get() + 120;
    while (!link_has_settings() && k_uptime_get() < set_end) {
        if (link_poll() < 0) break;
        k_msleep(2);
    }
}

static void update_charging_led(bool cable)
{
    if (!cable) {
        if (led_mode_cur == LED_BREATH_CHARGE) led_off();
        return;
    }
    int mv = read_battery_mv();
    const char *st = evaluate_charging_state(mv, true);
    if (!strcmp(st, "full_est")) {
        if (!full_led_shown) {
            full_led_shown = true;
            led_white(6);
            int64_t until = k_uptime_get() + 3000;
            while (k_uptime_get() < until && !pressed() && usb_present()) k_msleep(20);
            led_off();
        } else if (led_mode_cur != LED_OFF) {
            led_off();
        }
    } else if (led_mode_cur != LED_BREATH_CHARGE) {
        led_set_mode(LED_BREATH_CHARGE);
    }
}

static int connect_and_auth_slot(struct peer_record *active_rec, bool pairing)
{
    keygen_err = 0;
    k_thread_create(&keygen_thread, keygen_stack, K_THREAD_STACK_SIZEOF(keygen_stack),
                    keygen_entry, NULL, NULL, NULL, K_PRIO_PREEMPT(6), 0, K_NO_WAIT);

    /* Always connect strictly to the selected target Mac (either pairing target or
     * currently active slot). Never silently fall back to another slot or overwrite
     * store.active behind the user's back when two paired Macs are on the same desk. */
    int err = radio_connect(active_rec->mac);
    k_thread_join(&keygen_thread, K_FOREVER);
    if (!err) err = keygen_err;
    in_pairing_handshake = pairing;
    if (!err) err = link_start(active_rec, code, pairing);
    memset(code, 0, sizeof(code));
    int64_t end = k_uptime_get() + 12000;
    while (!err && !link_ready() && k_uptime_get() < end) { err = link_poll(); k_msleep(2); }
    in_pairing_handshake = false;
    if (err || !link_ready()) return err ? err : -ETIMEDOUT;
    return 0;
}

static int do_pairing_flow(void)
{
    if (!usb_present()) {
        led_blink_red(2);
        return -EACCES;
    }
    struct peer_record rec = {0};
    led_set_mode(LED_BREATH_PAIR);
    int err = provision(&rec);
    if (err) {
        led_blink_red(2);
        return err;
    }
    led_set_mode(LED_BREATH_UPLOAD);
    err = connect_and_auth_slot(&rec, true);
    if (err) {
        led_blink_red(2);
        return err;
    }
    led_show_slot(store.active);
    return 0;
}

static int run(bool woke_from_off)
{
    if (settings_subsys_init() || settings_load_subtree("voice")) return -EIO;
    if (!has_slots && has_legacy) {
        memset(&store, 0, sizeof(store));
        store.version = 1;
        store.active = 0;
        store.mask = 1;
        store.slots[0] = legacy_peer;
        (void)save_slots();
        has_slots = true;
    }
    if (store.mask && !(store.mask & BIT(store.active))) {
        store.active = (uint8_t)first_occupied_slot();
    }

    link_set_telemetry_cb(fill_telemetry);
    link_set_save_cb(on_link_save_peer);

    gpio_init_callback(&ptt_cb_data, ptt_isr, BIT(key.pin));
    gpio_add_callback(key.port, &ptt_cb_data);

    bool connected_hot = false;
    atomic_clear(&link_connected_flag);
    struct peer_record active_rec = {0};

    /* Unpaired boot: enter USB pairing immediately if cabled, else silent sleep. */
    if (!store.mask) {
        if (!usb_present()) {
            if (pressed() || woke_from_off) led_blink_red(2);
            goto done;
        }
        (void)do_pairing_flow();
        goto done;
    }

    /* Non-PTT boot (power-on / USB plug-in): silent sleep on battery, charging LED on USB-C. */
    bool first_tap_released = false;
    if (!pressed()) {
        if (woke_from_off) {
            /* Crisp tap woke the MCU from System OFF and released during the ~35 ms boot. */
            first_tap_released = true;
        } else {
            if (!usb_present()) goto done;
            k_sem_reset(&ptt_edge_sem);
            gpio_pin_interrupt_configure_dt(&key, GPIO_INT_EDGE_TO_ACTIVE);
            while (usb_present()) {
                update_charging_led(true);
                if (pressed()) break;
                if (k_sem_take(&ptt_edge_sem, K_MSEC(500)) == 0 && pressed()) break;
            }
            gpio_pin_interrupt_configure_dt(&key, GPIO_INT_DISABLE);
            led_off();
            if (!pressed()) goto done;
        }
    }

    bool first_iter = true;
    for (;;) {
        bool cable = usb_present();
        int mv = read_battery_mv();
        if (mv < 3400 && !cable) {
            led_blink_red(2);
            while (pressed()) k_msleep(20);
            goto done;
        }

        /* t=0ms: immediately start PDM capture (zero extra latency for speech!). */
        bool already_rel = first_iter && first_tap_released;
        if (!already_rel) start_capture();
        enum gesture g = classify_gesture(already_rel, first_iter && woke_from_off);
        first_iter = false;
        first_tap_released = false;

        if (g == GESTURE_NONE) {
            if (!connected_hot && !usb_present()) goto done;
        } else if (g == GESTURE_FACTORY_RESET) {
            perform_factory_reset();
            goto done;
        } else if (g == GESTURE_QUAD_TAP) {
            if (connected_hot) disconnect_hot_link(&connected_hot);
            (void)do_pairing_flow();
            goto done;
        } else if (g == GESTURE_SINGLE_TAP) {
            if (connected_hot) {
                /* Already in hot keep-alive: brief slot-color status check, never send Return. */
                if (mv < 3550 && !cable) {
                    led_blink_red(2);
                } else {
                    led_show_slot(store.active);
                }
            } else {
                /* Cold wake single-tap: actively scan, connect & authenticate while blinking
                 * the current slot color, then stop blinking (brief 300 ms solid confirm)
                 * and enter 30-min hot keep-alive standby. */
                led_blink_slot(store.active);
                active_rec = store.slots[store.active];
                int err = connect_and_auth_slot(&active_rec, false);
                if (!err) wait_for_initial_settings();
                if (err) {
                    disconnect_hot_link(&connected_hot);
                    led_blink_red(2);
                    if (!usb_present()) goto done;
                } else {
                    connected_hot = true;
                    atomic_set(&link_connected_flag, 1);
                    led_confirm_connected(store.active);
                }
            }
        } else if (g == GESTURE_DOUBLE_TAP) {
            /* Double-tap: Send Return/Enter to current active host (wakes & connects if asleep). */
            int err = 0;
            if (!connected_hot) {
                led_blink_slot(store.active);
                active_rec = store.slots[store.active];
                err = connect_and_auth_slot(&active_rec, false);
                if (!err) wait_for_initial_settings();
                if (err) {
                    disconnect_hot_link(&connected_hot);
                    led_blink_red(2);
                    if (!usb_present()) goto done;
                } else {
                    connected_hot = true;
                    atomic_set(&link_connected_flag, 1);
                }
            }
            if (connected_hot) {
                uint16_t req_id = 0;
                err = sys_csrand_get(&req_id, sizeof(req_id));
                if (!err) err = link_send_return(req_id);
                bool applied = false;
                int64_t ack_end = k_uptime_get() + 5000;
                while (!err && !link_input_done(&applied) && k_uptime_get() < ack_end) {
                    err = link_poll();
                    k_msleep(5);
                }
                if (!err && !link_input_done(&applied)) err = -ETIMEDOUT;
                if (err) {
                    led_blink_red(2);
                    disconnect_hot_link(&connected_hot);
                    if (!usb_present()) goto done;
                } else if (!applied) {
                    led_blink_red(2);
                    link_reset_session();
                } else {
                    led_flash_success();
                    link_reset_session();
                }
            }
            while (pressed()) k_msleep(20);
        } else if (g == GESTURE_SWITCH_SLOT) {
            /* Tap-Tap-Hold (>= 0.8 s): new slot color already shown solid 0.8 s; commit switch on release. */
            int prev = store.active;
            store.active = (uint8_t)next_occupied_slot(prev);
            if (store.active != prev) {
                (void)save_slots();
                if (connected_hot) disconnect_hot_link(&connected_hot);
            }
            if (!connected_hot && !usb_present()) goto done;
        } else {
            /* GESTURE_HOLD_SPEECH: PDM capture is already running with 0 ms lost! */
            int err = 0;
            if (!connected_hot) {
                led_blink_slot(store.active);
                active_rec = store.slots[store.active];
                err = connect_and_auth_slot(&active_rec, false);
                if (!err) wait_for_initial_settings();
                if (err) {
                    stop_capture();
                    disconnect_hot_link(&connected_hot);
                    led_blink_red(2);
                    while (pressed()) k_msleep(20);
                    goto done;
                }
                connected_hot = true;
                atomic_set(&link_connected_flag, 1);
                if (producer_started && !atomic_get(&producer_done)) {
                    led_recording();
                } else {
                    led_set_mode(LED_BREATH_UPLOAD);
                }
            }

            bool was_short = false;
            err = upload(&was_short);
            int64_t res_end = k_uptime_get() + 180000;
            while (!err && !link_finished() && k_uptime_get() < res_end) {
                err = link_poll();
                k_msleep(5);
            }
            if (!err && !link_finished()) err = -ETIMEDOUT;

            if (err == -ECANCELED) {
                /* Mac returned source_busy or failure: rapid red x2, keep hot link alive. */
                led_blink_red(2);
                link_reset_session();
            } else if (err) {
                led_blink_red(2);
                disconnect_hot_link(&connected_hot);
                while (pressed()) k_msleep(20);
                goto done;
            } else {
                if (!was_short) {
                    led_flash_success();
                    if (!usb_present() && read_battery_mv() < 3550) {
                        k_msleep(80);
                        led_blink_red(1);
                    }
                } else {
                    led_off();
                }
                link_reset_session();
            }
            while (pressed()) k_msleep(20);
        }

        /* ---------------- 3-Tier Hot Keep-Alive / USB Charging Idle ---------------- */
        int64_t battery_deadline = 0;
        bool had_cable = usb_present();
        if (!had_cable) {
            int cur_mv = read_battery_mv();
            int64_t dur = (cur_mv < 3550) ? HOT_KEEPALIVE_LOW_BAT_MS : HOT_KEEPALIVE_NORMAL_MS;
            battery_deadline = k_uptime_get() + dur;
        }

        k_sem_reset(&ptt_edge_sem);
        gpio_pin_interrupt_configure_dt(&key, GPIO_INT_EDGE_TO_ACTIVE);
        bool woke_by_ptt = false;
        int64_t last_bat_poll = k_uptime_get();

        for (;;) {
            if (pressed()) { woke_by_ptt = true; break; }
            bool cur_cable = usb_present();
            int64_t now = k_uptime_get();
            if (cur_cable) {
                had_cable = true;
                battery_deadline = 0;
                if (now - last_bat_poll >= 1000) {
                    last_bat_poll = now;
                    update_charging_led(true);
                }
            } else {
                if (had_cable) {
                    had_cable = false;
                    led_off();
                    int cur_mv = read_battery_mv();
                    battery_deadline = now + ((cur_mv < 3550) ? HOT_KEEPALIVE_LOW_BAT_MS : HOT_KEEPALIVE_NORMAL_MS);
                    last_bat_poll = now;
                } else if (now - last_bat_poll >= 30000) {
                    last_bat_poll = now;
                    int cur_mv = read_battery_mv();
                    if (cur_mv < 3400) break;
                    if (cur_mv < 3550 && battery_deadline - now > HOT_KEEPALIVE_LOW_BAT_MS) {
                        battery_deadline = now + HOT_KEEPALIVE_LOW_BAT_MS;
                    }
                }
                if (!connected_hot || now >= battery_deadline) break;
            }
            if (connected_hot && link_poll() < 0) {
                disconnect_hot_link(&connected_hot);
                if (!cur_cable) break;
            }
            if (k_sem_take(&ptt_edge_sem, K_MSEC(50)) == 0 && pressed()) {
                woke_by_ptt = true;
                break;
            }
        }
        gpio_pin_interrupt_configure_dt(&key, GPIO_INT_DISABLE);
        led_off();
        if (!woke_by_ptt) break;
    }

done:
    gpio_pin_interrupt_configure_dt(&key, GPIO_INT_DISABLE);
    gpio_remove_callback(key.port, &ptt_cb_data);
    stop_capture();
    disconnect_hot_link(&connected_hot);
    led_off();
    memset(&active_rec, 0, sizeof(active_rec));
    memset(&legacy_peer, 0, sizeof(legacy_peer));
    memset(&store, 0, sizeof(store));
    return 0;
}

int main(void)
{
    gpio_pin_configure_dt(&key, GPIO_INPUT);
    gpio_pin_configure_dt(&red, GPIO_OUTPUT_INACTIVE);
    gpio_pin_configure_dt(&green, GPIO_OUTPUT_INACTIVE);
    gpio_pin_configure_dt(&blue, GPIO_OUTPUT_INACTIVE);
    bool wake = (NRF_POWER->RESETREAS & POWER_RESETREAS_OFF_Msk) != 0;
    NRF_POWER->RESETREAS = NRF_POWER->RESETREAS;
    k_msleep(wake ? 25 : 300);
    (void)run(wake);
    while (pressed()) k_msleep(20);
    mic_sleep_pins();
    BUILD_ASSERT(DT_SAME_NODE(DT_GPIO_CTLR(DT_NODELABEL(ptt), gpios), DT_NODELABEL(gpio1)));
    nrf_gpio_cfg_sense_input(NRF_GPIO_PIN_MAP(1, DT_GPIO_PIN(DT_NODELABEL(ptt), gpios)),
                             NRF_GPIO_PIN_PULLUP, NRF_GPIO_PIN_SENSE_LOW);
    sys_poweroff();
    return 0;
}
