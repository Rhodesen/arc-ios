set -euo pipefail
lab=$PWD
tk=$(cd "$lab/../../Modules/TransportKit" && pwd)
d=$(mktemp -d /tmp/p5off.XXXXXXXX)
trap 'rm -rf "$d"' EXIT
umask 077
cd "$d"
echo 'int main(void){return 0;}' >main.c
if [[ "$(uname -s)" == "Darwin" ]]; then
    xcrun --sdk iphoneos clang -arch arm64 -mios-version-min=16.0 -c main.c -o main.o
    xcrun --sdk iphoneos clang -arch arm64 -mios-version-min=16.0 -Xlinker -no_adhoc_codesign main.o -o Probe
    xcrun --sdk iphoneos clang -arch arm64 -mios-version-min=16.0 -dynamiclib -Xlinker -no_adhoc_codesign main.o -o Embed
    openssl_prefix=$(brew --prefix openssl@3 2>/dev/null || echo /usr/local/opt/openssl@3)
    clang -c -x c - -o stubs.o <<'EOF'
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
void arca_free(char *p){}
char *arca_portal(const char *p){return 0;}
char *arca_probe_anisette(const char *p){return 0;}
void arca_portal_cancel(void){}
void arca_portal_invalidate(void){}
int32_t arca_rp_probe(uint8_t a,const uint8_t *b,size_t l,uint32_t ip,uint16_t port,void *ctx,bool(*n)(void*,int32_t),bool(*s)(void*,const uint8_t*,size_t)){return 1;}
int32_t arca_rp_udid(const uint8_t *b,size_t l,uint32_t ip,uint16_t port,void *ctx,bool(*n)(void*,int32_t),uint8_t *o,size_t c){return 1;}
EOF
    openssl_bin="$openssl_prefix/bin/openssl"
    "$openssl_bin" req -new -x509 -newkey rsa:2048 -nodes -subj /CN=FixtureRoot -keyout root.key -out root.pem -days 2 2>/dev/null
    "$openssl_bin" req -new -newkey rsa:2048 -nodes -subj /CN=FixtureLeaf -keyout leaf.key -out leaf.req 2>/dev/null
    "$openssl_bin" x509 -req -in leaf.req -CA root.pem -CAkey root.key -CAcreateserial -out leaf.pem -days 1 2>/dev/null
    "$openssl_bin" x509 -in leaf.pem -outform DER -out leaf
    "$openssl_bin" pkey -in leaf.key -outform DER -out private.der
    "$openssl_bin" pkcs12 -export -in leaf.pem -inkey leaf.key -certfile root.pem -out bundle -passout pass:
    python3 "$lab/fixtures.py"
    "$openssl_bin" cms -sign -binary -nodetach -in 0.plist -signer root.pem -inkey root.key -outform DER -out 0.profile
    "$openssl_bin" cms -sign -binary -nodetach -in 1.plist -signer root.pem -inkey root.key -outform DER -out 1.profile
    xcrun swiftc -swift-version 5 -import-objc-header "$lab/P5.h" \
        "$tk/RecordKind.swift" "$lab"/{AuthState,DeviceAndImport,EntitlementsAndPlan,Resources,Package,OfflineTests}.swift \
        "$1/libsign.a" stubs.o -L"$openssl_prefix/lib" -lcrypto -lc++ -lz -o run
else
    clang -target arm64-apple-ios16.0 -c main.c -o main.o
    ld64.lld-19 -arch arm64 -platform_version ios 16 16 -no_adhoc_codesign main.o -o Probe
    ld64.lld-19 -dylib -arch arm64 -platform_version ios 16 16 -no_adhoc_codesign main.o -o Embed
    clang -c -x c - -o stubs.o <<'EOF'
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
void arca_free(char *p){}
char *arca_portal(const char *p){return 0;}
char *arca_probe_anisette(const char *p){return 0;}
void arca_portal_cancel(void){}
void arca_portal_invalidate(void){}
int32_t arca_rp_probe(uint8_t a,const uint8_t *b,size_t l,uint32_t ip,uint16_t port,void *ctx,bool(*n)(void*,int32_t),bool(*s)(void*,const uint8_t*,size_t)){return 1;}
int32_t arca_rp_udid(const uint8_t *b,size_t l,uint32_t ip,uint16_t port,void *ctx,bool(*n)(void*,int32_t),uint8_t *o,size_t c){return 1;}
EOF
    openssl req -new -x509 -newkey rsa:2048 -nodes -subj /CN=FixtureRoot -keyout root.key -out root.pem -days 2 2>/dev/null
    openssl req -new -newkey rsa:2048 -nodes -subj /CN=FixtureLeaf -keyout leaf.key -out leaf.req 2>/dev/null
    openssl x509 -req -in leaf.req -CA root.pem -CAkey root.key -CAcreateserial -out leaf.pem -days 1 2>/dev/null
    openssl x509 -in leaf.pem -outform DER -out leaf
    openssl pkey -in leaf.key -outform DER -out private.der
    openssl pkcs12 -export -in leaf.pem -inkey leaf.key -certfile root.pem -out bundle -passout pass:
    python3 "$lab/fixtures.py"
    openssl cms -sign -binary -nodetach -in 0.plist -signer root.pem -inkey root.key -outform DER -out 0.profile
    openssl cms -sign -binary -nodetach -in 1.plist -signer root.pem -inkey root.key -outform DER -out 1.profile
    swiftc -swift-version 5 -import-objc-header "$lab/P5.h" \
        "$tk/RecordKind.swift" "$lab"/{AuthState,DeviceAndImport,EntitlementsAndPlan,Resources,Package,OfflineTests}.swift \
        "$1/libsign.a" stubs.o -lstdc++ -lcrypto -lz -o run
fi
./run
