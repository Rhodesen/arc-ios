#include <initializer_list>
#include "P5.h"
#include <openssl/pem.h>
#include <cassert>
#include <cstdio>
int main(){
    uint8_t key[4096],other[4096],out[4096];
    int n=p5_key(key,sizeof key), m=p5_key(other,sizeof other);
    assert(n>0&&m>0&&p5_csr(key,n,out,sizeof out)>0);
    assert(!p5_csr(key,1,out,sizeof out)&&!p5_profile(key,n,out,sizeof out));
    const uint8_t *p=key;
    EVP_PKEY *k=d2i_AutoPrivateKey(nullptr,&p,n);
    X509 *x=X509_new();
    X509_set_pubkey(x,k);
    X509_gmtime_adj(X509_getm_notBefore(x),-60);
    for(int offset:{3600,-5}){
        X509_gmtime_adj(X509_getm_notAfter(x),offset);
        assert(X509_sign(x,k,EVP_sha256())>0);
        uint8_t *q=out;
        int size=i2d_X509(x,&q);
        assert(size>0&&p5_match(key,n,out,size)==(offset>0?1:-1));
        assert(!p5_match(other,m,out,size));
    }
    X509_free(x);EVP_PKEY_free(k);
    puts("CSR, valid, expired, missing key, mismatch and malformed profile passed");
}
