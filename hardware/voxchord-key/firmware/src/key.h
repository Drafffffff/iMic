#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define VK_MAX_SLOTS 3

struct peer_record {
    char mac[37];
    uint8_t token[32];
};

struct key_telemetry {
    int battery_mv;
    int battery_pct;
    bool usb_powered;
    const char *charging_state;
    int host_slot;      /* 1..3, or 0 if unset */
    int paired_slots;   /* bitmask bit0=slot1, bit1=slot2, bit2=slot3 */
};

typedef void (*link_telemetry_fn)(struct key_telemetry *out);
typedef int (*link_save_fn)(const struct peer_record *record);

int radio_connect(const char *mac);
int radio_connect_slots(const char *const macs[], uint8_t mask, int preferred, int *matched_slot);
int radio_write(const uint8_t *data, size_t count, bool acknowledged);
int radio_read(uint8_t *data, size_t capacity);
void radio_close(void);

/* Shared RAM is reclaimed for full-size downlink results after the PDM producer stops. */
#define PENDING_BLOCKS 176
char *link_acquire_pcm_queue(void);
void link_release_pcm_queue(void);
void link_set_telemetry_cb(link_telemetry_fn cb);
void link_set_save_cb(link_save_fn cb);
int link_prepare(void);
int link_start(struct peer_record *peer, const char *code, bool pairing);
int link_poll(void);
bool link_ready(void);
bool link_has_settings(void);
int link_begin(uint16_t id);
int link_audio(const int16_t *pcm);
int link_end(bool cancel);
bool link_finished(void);
int link_send_return(uint16_t seq);
bool link_input_done(bool *applied);
void link_reset_session(void);
void link_clear(void);
