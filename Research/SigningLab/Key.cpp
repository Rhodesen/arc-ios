#include "P5.h"
#include <openssl/pem.h>
#include <openssl/cms.h>
#include <openssl/rsa.h>
#include <openssl/x509v3.h>
#include <openssl/sha.h>
#include <openssl/crypto.h>
#include <memory>
#include <cstring>
#include <string>
#include "openssl.h"
#define OWN(name, expr, release) std::unique_ptr<std::remove_pointer_t<decltype(expr)>,decltype(&release)> name(expr,release)
static EVP_PKEY* parse(const unsigned char* data,int len){
    return d2i_AutoPrivateKey(nullptr,&data,len);
}
int p5_key(uint8_t *out,int cap){
    OWN(key,EVP_RSA_gen(2048),EVP_PKEY_free);
    if(!key)return 0;
    int n=i2d_PrivateKey(key.get(),nullptr);
    return n>0 && n<=cap ? i2d_PrivateKey(key.get(),&out):0;
}
static int copy(BIO *b,uint8_t *out,int cap){
    char *start=nullptr;
    auto n=BIO_get_mem_data(b,&start);
    if(n<=0 || n>cap)return 0;
    memcpy(out,start,n);return (int)n;
}
int p5_csr(const uint8_t *k,int n,uint8_t *out,int cap){
    OWN(key,parse(k,n),EVP_PKEY_free);
    OWN(req,X509_REQ_new(),X509_REQ_free);
    OWN(b,BIO_new(BIO_s_mem()),BIO_free);
    if(!key||!req||!b||!X509_REQ_set_version(req.get(),0)||
        !X509_NAME_add_entry_by_txt(X509_REQ_get_subject_name(req.get()),"CN",MBSTRING_ASC,
             (const unsigned char*)"Arca Development",-1,-1,0)||
        !X509_REQ_set_pubkey(req.get(),key.get())||X509_REQ_sign(req.get(),key.get(),EVP_sha256())<=0||
        X509_REQ_verify(req.get(),key.get())!=1||!PEM_write_bio_X509_REQ(b.get(),req.get()))return 0;
    return copy(b.get(),out,cap);
}
int p5_match(const uint8_t *k,int n,const uint8_t *c,int len){
    OWN(key,parse(k,n),EVP_PKEY_free);
    OWN(cert,d2i_X509(nullptr,&c,len),X509_free);
    if(!key||!cert||X509_check_private_key(cert.get(),key.get())!=1)return 0;
    return X509_cmp_current_time(X509_get0_notBefore(cert.get()))<0 &&
        X509_cmp_current_time(X509_get0_notAfter(cert.get()))>0 ? 1:-1;
}
void p5_sha(const uint8_t *p,int len,uint8_t *out){SHA256(p,len,out);}
int p5_profile(const uint8_t *data,int len,uint8_t *out,int cap){
    OWN(cms,d2i_CMS_ContentInfo(nullptr,&data,len),CMS_ContentInfo_free);
    OWN(store,X509_STORE_new(),X509_STORE_free);
    OWN(b,BIO_new(BIO_s_mem()),BIO_free);
    if(!cms||!store||!b)return 0;
    for(auto root:{ZSignAsset::s_szAppleRootCACert,ZSignAsset::s_szAppleRootCACertG3}){
        OWN(pem,BIO_new_mem_buf(root,-1),BIO_free);
        OWN(x,PEM_read_bio_X509(pem.get(),nullptr,nullptr,nullptr),X509_free);
        if(!x||!X509_STORE_add_cert(store.get(),x.get()))return 0;
    }
    if(!X509_STORE_set_purpose(store.get(),X509_PURPOSE_ANY)||
        CMS_verify(cms.get(),nullptr,store.get(),nullptr,b.get(),CMS_BINARY)!=1)return 0;
    auto signers=CMS_get0_signers(cms.get());
    char cn[256]={};
    if(signers&&sk_X509_num(signers)==1)X509_NAME_get_text_by_NID(
        X509_get_subject_name(sk_X509_value(signers,0)),NID_commonName,cn,sizeof(cn));
    sk_X509_free(signers);
    if(!strstr(cn,"Provisioning Profile Signing"))return 0;
    return copy(b.get(),out,cap);
}
// Verify detached signature and pin its signer to the leaf already in the trusted profile.
int p5_cms(const uint8_t *cmsData,int len,const uint8_t *dir,int size,const uint8_t *leaf,int count){
    OWN(cms,d2i_CMS_ContentInfo(nullptr,&cmsData,len),CMS_ContentInfo_free);
    OWN(cert,d2i_X509(nullptr,&leaf,count),X509_free);
    OWN(content,BIO_new_mem_buf(dir,size),BIO_free);
    if(!cms||!cert||!content||!CMS_is_detached(cms.get())||
       CMS_verify(cms.get(),nullptr,nullptr,content.get(),nullptr,CMS_NO_SIGNER_CERT_VERIFY|CMS_BINARY)!=1)return 0;
    auto s=CMS_get0_signers(cms.get());
    bool ok=s&&sk_X509_num(s)==1&&X509_cmp(sk_X509_value(s,0),cert.get())==0;
    sk_X509_free(s);return ok;
}
// Zero-copy 4 KiB code page SHA-256 verification against CodeDirectory hashes.
int p5_verify_pages(const uint8_t *macho,int macho_len,int code_limit,const uint8_t *hashes,int page_count){
    if(!macho||!hashes||macho_len<=0||code_limit<=0||code_limit>macho_len||page_count<=0)return 0;
    int expected=(code_limit+4095)/4096;
    if(page_count!=expected)return 0;
    uint8_t digest[SHA256_DIGEST_LENGTH];
    for(int i=0;i<page_count;++i){
        int start=i*4096;
        int len=code_limit-start;
        if(len>4096)len=4096;
        SHA256(macho+start,(size_t)len,digest);
        if(CRYPTO_memcmp(digest,hashes+(size_t)i*SHA256_DIGEST_LENGTH,SHA256_DIGEST_LENGTH)!=0)return 0;
    }
    return 1;
}
