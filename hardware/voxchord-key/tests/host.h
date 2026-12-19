/* Host adapters only for Zephyr OS/device calls. Production link.c, the Zephyr
 * JSON/base64 sources, Mbed TLS and Swift LinkServer all run in this test. */
#pragma once
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <errno.h>
#include <string.h>
#include <inttypes.h>
#include <sys/types.h>
#define ARRAY_SIZE(a) (sizeof(a)/sizeof((a)[0]))
#define BIT(a) (1UL << (a))
#define BIT64(a) (1ULL << (a))
#define ROUND_UP(x,n) (((x)+(n)-1)&~((n)-1))
#define ARG_UNUSED(a) (void)(a)
#define __ASSERT_NO_MSG(a) assert(a)
#define __fallthrough __attribute__((fallthrough))
#define snprintk snprintf
static inline int sys_csrand_get(void *p,size_t n) { arc4random_buf(p,n);return 0; }
static inline ssize_t hwinfo_get_device_id(void *p,size_t n) { memset(p,0x46,n);return n; }
static inline uint32_t sys_get_be32(const uint8_t *p) {
    return ((uint32_t)p[0]<<24)|((uint32_t)p[1]<<16)|((uint32_t)p[2]<<8)|p[3];
}
static inline void sys_put_be32(uint32_t n,uint8_t *p) {p[0]=n>>24;p[1]=n>>16;p[2]=n>>8;p[3]=n;}
static inline void sys_put_le16(uint16_t n,uint8_t *p) {p[0]=n;p[1]=n>>8;}
int settings_save_one(const char *key,const void *p,size_t n);
