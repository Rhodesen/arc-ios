#include "P5.h"
#include "bundle.h"
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/sha.h>
#include <array>
#include <algorithm>
#include <filesystem>
#include <fstream>
#include <map>
#include <set>
#include <sstream>
#include <vector>
#include "zip.h"
#include "unzip.h"
namespace fs=std::filesystem;
static bool safe(const string &s){
    if(s.empty()||s.size()>700||s[0]=='/'||s.find("//")!=string::npos||count(s.begin(),s.end(),'/')>32)return false;
    for(unsigned char c:s)if(c<32||c==127||c=='\\'||c==':'||c=='%')return false;
    for(const auto &part:fs::path(s))if(part==".."||part=="."||part.string().size()>240)return false;
    return true;
}
int p5_unpack(const char* input,const char* root) try {
    unique_ptr<void,decltype(&unzClose)> file(unzOpen64(input),unzClose);
    auto z=file.get();
    if(!z||!fs::is_empty(root)||fs::file_size(input)>268435456)return 0;
    unz_global_info64 info{};
    if(unzGetGlobalInfo64(z,&info)||!info.number_entry||info.number_entry>12000||unzGoToFirstFile(z))return 0;
    uint64_t total=0;
    char buf[65536];
    for(uint64_t i=0;i<info.number_entry;i++){
        if(i&&unzGoToNextFile(z))return 0;
        unz_file_info64 e{}; char path[768]={};
        if(unzGetCurrentFileInfo64(z,&e,path,sizeof path,nullptr,0,nullptr,0)||e.size_filename>700||strlen(path)!=e.size_filename)return 0;
        string s(path);
        auto type=(e.external_fa>>16)&0170000;
        if(!safe(s)||(e.flag&1)||(type&&type!=0100000&&type!=0040000)||e.uncompressed_size>134217728||
            (e.uncompressed_size>1048576&&e.uncompressed_size/256>e.compressed_size))return 0;
        if(s.compare(0,8,"Payload/")!=0)continue;
        fs::path dest=fs::path(root)/s;
        if(s.back()=='/'){if(e.uncompressed_size)return 0;fs::create_directories(dest);continue;}
        fs::create_directories(dest.parent_path());
        if(fs::exists(dest)||unzOpenCurrentFile(z))return 0;
        ofstream f(dest,ios::binary);
        uint64_t received=0;
        for(;;){
            int n=unzReadCurrentFile(z,buf,sizeof buf);
            if(n<0)return 0;
            if(!n)break;
            if((received+=n)>e.uncompressed_size||(total+=n)>536870912||!f.write(buf,n))return 0;
        }
        f.close();
        if(!f||unzCloseCurrentFile(z)||received!=e.uncompressed_size)return 0;
    }
    return total>0;
}catch(...){return 0;}

static int verify_packed_stream(
    const char *output,
    const std::map<std::string, std::array<uint8_t, SHA256_DIGEST_LENGTH>> &manifest,
    const std::map<std::string, uint64_t> &sizes
) {
    unique_ptr<void,decltype(&unzClose)> file(unzOpen64(output),unzClose);
    auto z=file.get();
    if(!z)return 0;
    unz_global_info64 info{};
    if(unzGetGlobalInfo64(z,&info)||info.number_entry!=manifest.size()||!info.number_entry||unzGoToFirstFile(z))return 0;
    std::set<std::string> seen;
    char buf[65536];
    unique_ptr<EVP_MD_CTX,decltype(&EVP_MD_CTX_free)> md(EVP_MD_CTX_new(),EVP_MD_CTX_free);
    if(!md)return 0;
    for(uint64_t i=0;i<info.number_entry;i++){
        if(i&&unzGoToNextFile(z))return 0;
        unz_file_info64 e{}; char path[768]={};
        if(unzGetCurrentFileInfo64(z,&e,path,sizeof path,nullptr,0,nullptr,0)||e.size_filename>700||strlen(path)!=e.size_filename)return 0;
        std::string s(path);
        auto it=manifest.find(s);
        auto sit=sizes.find(s);
        if(!safe(s)||it==manifest.end()||sit==sizes.end()||!seen.insert(s).second)return 0;
        if(e.uncompressed_size!=sit->second||unzOpenCurrentFile(z))return 0;
        if(EVP_DigestInit_ex(md.get(),EVP_sha256(),nullptr)!=1){unzCloseCurrentFile(z);return 0;}
        uint64_t received=0;
        for(;;){
            int n=unzReadCurrentFile(z,buf,sizeof buf);
            if(n<0){unzCloseCurrentFile(z);return 0;}
            if(!n)break;
            if((received+=n)>sit->second||EVP_DigestUpdate(md.get(),buf,(size_t)n)!=1){unzCloseCurrentFile(z);return 0;}
        }
        // unzCloseCurrentFile validates CRC32 of the compressed stream.
        if(unzCloseCurrentFile(z)!=UNZ_OK||received!=sit->second)return 0;
        uint8_t digest[SHA256_DIGEST_LENGTH];
        unsigned int dlen=0;
        if(EVP_DigestFinal_ex(md.get(),digest,&dlen)!=1||dlen!=SHA256_DIGEST_LENGTH)return 0;
        if(CRYPTO_memcmp(digest,it->second.data(),SHA256_DIGEST_LENGTH)!=0)return 0;
    }
    return seen.size()==manifest.size();
}

int p5_pack_verified(const char* root,const char* output,int level) try {
    if(fs::exists(output))return 0;
    if(level<1||level>9)level=1;
    bool committed=false;
    struct Cleanup {
        const char *path;
        bool *ok;
        ~Cleanup(){ if(!*ok){ std::error_code ec; fs::remove(path,ec); } }
    } guard{output,&committed};
    std::vector<fs::path> entries;
    for(const auto &entry:fs::recursive_directory_iterator(fs::path(root)/"Payload")){
        if(entry.is_symlink())return 0;
        if(entry.is_directory())continue;
        if(!entry.is_regular_file())return 0;
        entries.push_back(entry.path());
    }
    if(entries.empty())return 0;
    std::sort(entries.begin(),entries.end());

    std::map<std::string,std::array<uint8_t,SHA256_DIGEST_LENGTH>> manifest;
    std::map<std::string,uint64_t> sizes;
    unique_ptr<EVP_MD_CTX,decltype(&EVP_MD_CTX_free)> md(EVP_MD_CTX_new(),EVP_MD_CTX_free);
    if(!md)return 0;

    auto close=[](void* z){zipClose(z,nullptr);};
    unique_ptr<void,decltype(close)> file(zipOpen64(output,APPEND_STATUS_CREATE),close);
    if(!file)return 0;
    char buf[65536];
    for(const auto &p:entries){
        string s=p.lexically_relative(root).string();
        if(!safe(s)||manifest.count(s))return 0;
        ifstream in(p,ios::binary);
        if(!in)return 0;
        in.read(buf,sizeof buf);
        auto first_n=in.gcount();
        bool mach=first_n>=4 && (!memcmp(buf,"\xcf\xfa\xed\xfe",4)||!memcmp(buf,"\xca\xfe\xba\xbe",4)||!memcmp(buf,"\xbe\xba\xfe\xca",4));
        zip_fileinfo attr{};attr.external_fa=(mach?0100755u:0100644u)<<16;
        if(zipOpenNewFileInZip4_64(file.get(),s.c_str(),&attr,nullptr,0,nullptr,0,nullptr,Z_DEFLATED,level,0,-MAX_WBITS,DEF_MEM_LEVEL,Z_DEFAULT_STRATEGY,nullptr,0,(3<<8)|20,1<<11,0))return 0;
        if(EVP_DigestInit_ex(md.get(),EVP_sha256(),nullptr)!=1)return 0;
        uint64_t total=0;
        while(in.gcount()>0){
            auto n=(size_t)in.gcount();
            if(zipWriteInFileInZip(file.get(),buf,(unsigned)n)||EVP_DigestUpdate(md.get(),buf,n)!=1)return 0;
            total+=n;
            in.read(buf,sizeof buf);
        }
        if(!in.eof()||zipCloseFileInZip(file.get()))return 0;
        std::array<uint8_t,SHA256_DIGEST_LENGTH> digest{};
        unsigned int dlen=0;
        if(EVP_DigestFinal_ex(md.get(),digest.data(),&dlen)!=1||dlen!=SHA256_DIGEST_LENGTH)return 0;
        manifest[s]=digest;
        sizes[s]=total;
    }
    if(zipClose(file.release(),nullptr)!=ZIP_OK){
        std::error_code ec; fs::remove(output,ec);
        return 0;
    }
    if(!verify_packed_stream(output,manifest,sizes)){
        return 0;
    }
    committed=true;
    return 1;
}catch(...){
    return 0;
}

int p5_pack(const char* root,const char* output,const char*){
    return p5_pack_verified(root,output,1);
}

int p5_sign(const char* app,const char* materials,int count,const uint8_t* data,int size) try {
    if(count<1||count>32||size<1)return 0;
    list<ZSignAsset> assets;
    string key((const char*)data,size);
    for(int i=0;i<count;++i){
        string base=string(materials)+"/"+to_string(i);
        assets.emplace_back();
        bool ok=assets.back().Init(string(materials)+"/leaf",key,base+".profile",base+".plist","",false,true,false);
        if(!ok){OPENSSL_cleanse(key.data(),key.size());return 0;}
    }
    OPENSSL_cleanse(key.data(),key.size());
    ZBundle bundle;
    return bundle.SignFolder(&assets,app,"","","",{},{},true,false,false,false);
}catch(...){return 0;}
