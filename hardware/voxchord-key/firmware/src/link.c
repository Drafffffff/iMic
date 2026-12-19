/* iMic Link v1 client. No cryptographic primitive is implemented here. */
#include "key.h"
#include "link_constants.h"
#include <zephyr/kernel.h>
#include <zephyr/data/json.h>
#include <zephyr/random/random.h>
#include <zephyr/sys/base64.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/settings/settings.h>
#include <zephyr/drivers/hwinfo.h>
#include <mbedtls/ecdh.h>
#include <mbedtls/gcm.h>
#include <mbedtls/hkdf.h>
#include <mbedtls/sha256.h>
#include <mbedtls/platform_util.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>

enum phase { HELLO, PAIRED, READY, IDLE, RECORD, RESULT, DONE };
static enum phase phase;
static mbedtls_ecp_group group;
static mbedtls_mpi secret;
static mbedtls_gcm_context cipher;
static struct peer_record *peer;
static char passcode[7], device_id[37];
static uint8_t session_key[32];
static bool enroll;
static uint16_t session;
static uint32_t frames;
#define REPLAY 16
static int16_t history[REPLAY][320];
static uint8_t header[5], body[131072 + 1];
enum { CONTROL_LIMIT = 16384 };
static bool pcm_owned;
_Static_assert(CONTROL_LIMIT + 1 + PENDING_BLOCKS * 640 <= sizeof(body), "PCM budget");
char *link_acquire_pcm_queue(void)
{
    pcm_owned = true;
    return (char *)body + CONTROL_LIMIT + 1;
}
void link_release_pcm_queue(void)
{
    pcm_owned = false;
}
static size_t have_header, have_body, expected;
static uint8_t tx[5 + 12 + 648 + 16];

static int rng(void *unused, unsigned char *out, size_t n) { return sys_csrand_get(out, n); }
static void wipe(void *data, size_t n) { mbedtls_platform_zeroize(data, n); }
static int send_frame(uint8_t kind, const void *data, size_t n)
{
    if (!n || n > 648) return -EINVAL;
    size_t len = n;
    if (kind == 1) memcpy(tx + 5, data, n);
    else {
        if (rng(NULL, tx+5, 12)) return -EIO;
        if (mbedtls_gcm_crypt_and_tag(&cipher, MBEDTLS_GCM_ENCRYPT, n, tx+5, 12, NULL, 0,
                                      data, tx+17, 16, tx+17+n)) return -EIO;
        len += 28;
    }
    sys_put_be32(len, tx);
    tx[4] = kind;
    return radio_write(tx, 5+len, kind != 3);
}
static int control(const char *json) { return send_frame(2, json, strlen(json)); }

int link_start(struct peer_record *record, const char *code, bool pairing)
{
    peer = record;
    enroll = pairing;
    if (pairing) memcpy(passcode, code, sizeof(passcode));
    uint8_t chip[8], raw[32];
    if (hwinfo_get_device_id(chip, sizeof(chip)) != sizeof(chip)) return -EIO;
    /* Stable UUID-shaped public device label, independent of token and address. */
    snprintf(device_id, sizeof(device_id),
             "88902f54-466b-4800-%02x%02x-%02x%02x%02x%02x%02x%02x",
             chip[0],chip[1],chip[2],chip[3],chip[4],chip[5],chip[6],chip[7]);
    mbedtls_ecp_group_init(&group);
    mbedtls_mpi_init(&secret);
    mbedtls_gcm_init(&cipher);
    mbedtls_ecp_point point;
    mbedtls_ecp_point_init(&point);
    size_t n = 0;
    int err = mbedtls_ecp_group_load(&group, MBEDTLS_ECP_DP_CURVE25519);
    if (!err) err = mbedtls_ecp_gen_keypair(&group, &secret, &point, rng, NULL);
    if (!err) err = mbedtls_ecp_point_write_binary(&group, &point, MBEDTLS_ECP_PF_UNCOMPRESSED,
                                                    &n, raw, sizeof(raw));
    mbedtls_ecp_point_free(&point);
    if (err || n != 32) return -EIO;
    char pub[45], hello[220];
    if (base64_encode(pub, sizeof(pub), &n, raw, sizeof(raw))) return -EIO;
    snprintf(hello, sizeof(hello), "{\"t\":\"hello\",\"v\":1,\"device_id\":\"%s\","
             "\"device_name\":\"VoxChord Key\",\"public_key\":\"%s\",\"has_token\":%s}",
             device_id, pub, pairing ? "false" : "true");
    phase = HELLO;
    return send_frame(1, hello, strlen(hello));
}

struct message {
    char *t, *mac_id, *public_key, *status;
    int v, session, seq;
    struct json_obj_token ts;
};
#define FIELD(name, type) JSON_OBJ_DESCR_PRIM(struct message, name, JSON_TOK_##type)
static const struct json_obj_descr fields[] = {
    FIELD(t, STRING), FIELD(mac_id, STRING), FIELD(public_key, STRING), FIELD(status, STRING),
    FIELD(v, NUMBER), FIELD(session, NUMBER), FIELD(seq, NUMBER), FIELD(ts, FLOAT)
};
static int derive(const uint8_t shared[32], const uint8_t salt[32], const char *info, uint8_t out[32])
{
    return mbedtls_hkdf(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256), salt, 32, shared, 32,
                        (const uint8_t *)info, strlen(info), out, 32);
}

static int handshake(struct message *m)
{
    if (strcmp(m->t,"hello") || m->v != 1 || !m->mac_id || strcasecmp(peer->mac,m->mac_id)
        || !m->public_key || !m->status || strcmp(m->status,enroll ? "pair_required" : "auth"))
        return -EPROTO;
    char *p = m->public_key, *out = p;
    while (*p) {
        if (p[0] == '\\' && p[1] == '/') p++;
        *out++ = *p++;
    }
    *out = 0;
    uint8_t pub[32], shared[32], salt[32], pair_key[32];
    size_t n;
    if (base64_decode(pub,sizeof(pub),&n,m->public_key,strlen(m->public_key)) || n != 32)
        return -EINVAL;
    mbedtls_ecp_point point;
    mbedtls_mpi z;
    mbedtls_ecp_point_init(&point);
    mbedtls_mpi_init(&z);
    int err = mbedtls_ecp_point_read_binary(&group, &point, pub, 32);
    if (!err) err = mbedtls_ecdh_compute_shared(&group, &z, &point, &secret, rng, NULL);
    if (!err) err = mbedtls_mpi_write_binary_le(&z, shared, sizeof(shared));
    mbedtls_mpi_free(&z);
    mbedtls_ecp_point_free(&point);
    mbedtls_mpi_free(&secret);
    if (!err && enroll) err = rng(NULL, peer->token, 32);
    if (!err) err = derive(shared, peer->token, VK_SESSION_INFO, session_key);
    if (!err && enroll) {
        char input[20], token[45], json[190];
        snprintf(input,sizeof(input),VK_PAIR_INFO ":%s",passcode);
        err = mbedtls_sha256((uint8_t *)input, strlen(input), salt, 0);
        wipe(input,sizeof(input));
        wipe(passcode,sizeof(passcode));
        if (!err) err = derive(shared,salt,VK_PAIR_INFO,pair_key);
        if (!err) err = mbedtls_gcm_setkey(&cipher, MBEDTLS_CIPHER_ID_AES, pair_key, 256);
        if (!err) err = base64_encode(token,sizeof(token),&n,peer->token,32);
        if (!err) {
            snprintf(json,sizeof(json),"{\"t\":\"pair\",\"device_id\":\"%s\","
                     "\"device_name\":\"VoxChord Key\",\"token\":\"%s\"}",device_id,token);
            err = control(json);
        }
        wipe(json,sizeof(json)); wipe(token,sizeof(token));
        phase = PAIRED;
    } else if (!err) {
        err = mbedtls_gcm_setkey(&cipher, MBEDTLS_CIPHER_ID_AES, session_key, 256);
        if (!err) err = control("{\"t\":\"auth\"}");
        phase = READY;
    }
    wipe(shared,sizeof(shared)); wipe(salt,sizeof(salt)); wipe(pair_key,sizeof(pair_key));
    return err;
}

static int send_audio_seq(uint32_t seq)
{
    uint8_t packet[648];
    sys_put_le16(session,packet); sys_put_be32(seq,packet+2); sys_put_le16(320,packet+6);
    memcpy(packet+8,history[seq % REPLAY],640); /* nRF52840 is little-endian. */
    return send_frame(3,packet,sizeof(packet));
}

static int handle(size_t size)
{
    if (phase == HELLO) {
        if (header[4] != 1) return -EPROTO;
    } else {
        if (header[4] != 2 || size <= 28) return -EPROTO;
        uint8_t nonce[12];
        memcpy(nonce,body,12);
        size -= 28;
        if (mbedtls_gcm_auth_decrypt(&cipher,size,nonce,12,NULL,0,
                                     body+12+size,16,body+12,body)) return -EBADMSG;
    }
    body[size] = 0;
    struct message m = {0};
    int64_t mask = json_obj_parse((char *)body,size,fields,ARRAY_SIZE(fields),&m);
    if (mask < 0 || !m.t) return -EINVAL;
    if (phase == HELLO) return handshake(&m);
    if (phase == PAIRED) {
        if (strcmp(m.t,"paired") || !m.mac_id || strcasecmp(m.mac_id,peer->mac)) return -EPROTO;
        phase = READY;
        return mbedtls_gcm_setkey(&cipher,MBEDTLS_CIPHER_ID_AES,session_key,256);
    }
    if (phase == READY) {
        if (strcmp(m.t,"ready")) return -EPROTO;
        phase = IDLE;
        return enroll ? settings_save_one("voice/peer",peer,sizeof(*peer)) : 0;
    }
    if (!strcmp(m.t,"ping")) {
        if (!m.ts.start || m.ts.length > 32) return -EINVAL;
        char pong[64];
        snprintf(pong,sizeof(pong),"{\"t\":\"pong\",\"ts\":%.*s}",(int)m.ts.length,m.ts.start);
        return control(pong);
    }
    if (!strcmp(m.t,"error")) return -EPROTO;
    if ((mask & BIT(5)) && m.session == session) {
        if (!strcmp(m.t,"audio.need") && (phase == RECORD || phase == RESULT)) {
            if (!(mask & BIT(6)) || m.seq < 0 || (uint32_t)m.seq > frames ||
                frames-(uint32_t)m.seq > REPLAY) return -ENOBUFS;
            for (uint32_t i=m.seq;i<frames;i++) {
                int err=send_audio_seq(i);
                if (err) return err;
            }
        } else if (!strcmp(m.t,"failure")) return -ECANCELED;
        else if (!strcmp(m.t,"result") && phase == RESULT) phase = DONE;
    }
    return 0;
}

int link_poll(void)
{
    /* Limit each call so queued status notifications cannot starve capture. */
    for (int i=0;i<8;i++) {
        int n;
        if (have_header < 5) {
            n = radio_read(header+have_header,5-have_header);
            if (n <= 0) return n;
            have_header += n;
            if (have_header < 5) continue;
            expected = sys_get_be32(header);
            if (!expected || expected >= sizeof(body) || (pcm_owned && expected > CONTROL_LIMIT)) return -EMSGSIZE;
        }
        n = radio_read(body+have_body,expected-have_body);
        if (n <= 0) return n;
        have_body += n;
        if (have_body == expected) {
            int err = handle(expected);
            have_header = have_body = 0;
            if (err) return err;
        }
    }
    return 0;
}

bool link_ready(void) { return phase == IDLE; }
bool link_finished(void) { return phase == DONE; }
int link_begin(uint16_t id)
{
    if (phase != IDLE) return -EPROTO;
    char json[48];
    session = id; frames = 0; phase = RECORD;
    snprintf(json,sizeof(json),"{\"t\":\"audio.start\",\"session\":%u}",id);
    return control(json);
}
int link_audio(const int16_t *pcm)
{
    if (phase != RECORD || frames >= 30000) return -EOVERFLOW;
    memcpy(history[frames % REPLAY],pcm,640);
    return send_audio_seq(frames++);
}
int link_end(bool cancel)
{
    char json[112];
    if (cancel) snprintf(json,sizeof(json),"{\"t\":\"audio.cancel\",\"session\":%u}",session);
    else snprintf(json,sizeof(json),"{\"t\":\"audio.end\",\"session\":%u,\"samples\":%u,\"frames\":%u}",
                  session,(unsigned)frames*320,(unsigned)frames);
    phase = cancel ? DONE : RESULT;
    return control(json);
}
void link_clear(void)
{
    mbedtls_ecp_group_free(&group); mbedtls_mpi_free(&secret); mbedtls_gcm_free(&cipher);
    wipe(session_key,sizeof(session_key)); wipe(history,sizeof(history)); wipe(body,sizeof(body));
}
