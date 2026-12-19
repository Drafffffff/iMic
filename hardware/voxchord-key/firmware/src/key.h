#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct peer_record {
    char mac[37];
    uint8_t token[32];
};

int radio_connect(const char *mac);
int radio_write(const uint8_t *data, size_t count, bool acknowledged);
int radio_read(uint8_t *data, size_t capacity);
void radio_close(void);

/* Shared RAM is reclaimed for full-size downlink results after the PDM producer stops. */
#define PENDING_BLOCKS 176
char *link_acquire_pcm_queue(void);
void link_release_pcm_queue(void);
int link_start(struct peer_record *peer, const char *code, bool pairing);
int link_poll(void);
bool link_ready(void);
int link_begin(uint16_t id);
int link_audio(const int16_t *pcm);
int link_end(bool cancel);
bool link_finished(void);
void link_clear(void);
