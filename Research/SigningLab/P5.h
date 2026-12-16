#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
char *arca_portal(const char *);
char *arca_probe_anisette(const char *);
void arca_portal_cancel(void);
void arca_portal_invalidate(void);
void arca_free(char *);
int32_t arca_rp_probe(uint8_t, const uint8_t *, size_t, uint32_t, uint16_t, void *,
                      bool (*)(void *, int32_t), bool (*)(void *, const uint8_t *, size_t));
int32_t arca_rp_udid(const uint8_t *, size_t, uint32_t, uint16_t, void *,
                     bool (*)(void *, int32_t), uint8_t *, size_t);
int p5_key(uint8_t *,int);
int p5_csr(const uint8_t *,int,uint8_t *,int);
int p5_match(const uint8_t *,int,const uint8_t *,int);
int p5_profile(const uint8_t *,int,uint8_t *,int);
void p5_sha(const uint8_t *,int,uint8_t *);
int p5_cms(const uint8_t *,int,const uint8_t *,int,const uint8_t *,int);
int p5_verify_pages(const uint8_t *,int,int,const uint8_t *,int);
int p5_unpack(const char *,const char *);
int p5_pack(const char *,const char *,const char *);
int p5_pack_verified(const char *,const char *,int);
int p5_sign(const char *,const char *,int,const uint8_t *,int);
#ifdef __cplusplus
}
#endif
