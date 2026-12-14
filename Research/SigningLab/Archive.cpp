#include "P5.h"
#include "bundle.h"
#include <openssl/crypto.h>
#include <filesystem>
#include <fstream>
#include <sstream>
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
int p5_pack(const char* root,const char* output,const char*) try {
    if(fs::exists(output))return 0;
    auto close=[](void* z){zipClose(z,nullptr);};
    unique_ptr<void,decltype(close)> file(zipOpen64(output,APPEND_STATUS_CREATE),close);
    if(!file)return 0;
    for(const auto &entry:fs::recursive_directory_iterator(fs::path(root)/"Payload")){
        if(entry.is_symlink())return 0;
        if(entry.is_directory())continue;
        if(!entry.is_regular_file())return 0;
        string s=entry.path().lexically_relative(root).string();
        if(!safe(s))return 0;
        ifstream in(entry.path(),ios::binary);
        char buf[65536]={};in.read(buf,sizeof buf);
        bool mach=in.gcount()>=4 && !memcmp(buf,"\xcf\xfa\xed\xfe",4);
        zip_fileinfo attr{};attr.external_fa=(mach?0100755u:0100644u)<<16;
        if(zipOpenNewFileInZip4_64(file.get(),s.c_str(),&attr,nullptr,0,nullptr,0,nullptr,Z_DEFLATED,5,0,-MAX_WBITS,DEF_MEM_LEVEL,Z_DEFAULT_STRATEGY,nullptr,0,(3<<8)|20,1<<11,0))return 0;
        while(in.gcount()){
            if(zipWriteInFileInZip(file.get(),buf,(unsigned)in.gcount()))return 0;
            in.read(buf,sizeof buf);
        }
        if(!in.eof()||zipCloseFileInZip(file.get()))return 0;
    }
    return zipClose(file.release(),nullptr)==ZIP_OK;
}catch(...){return 0;}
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
