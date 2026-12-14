#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
char *arca_portal(const char *);
void arca_free(char *);
int p5_key(uint8_t *,int);
int p5_csr(const uint8_t *,int,uint8_t *,int);
int p5_match(const uint8_t *,int,const uint8_t *,int);
int p5_profile(const uint8_t *,int,uint8_t *,int);
void p5_sha(const uint8_t *,int,uint8_t *);
int p5_cms(const uint8_t *,int,const uint8_t *,int,const uint8_t *,int);
int p5_unpack(const char *,const char *);
int p5_pack(const char *,const char *,const char *);
int p5_sign(const char *,const char *,int,const uint8_t *,int);
#ifdef __cplusplus
}
#endif
