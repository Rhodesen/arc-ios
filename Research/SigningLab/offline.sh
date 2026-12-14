set -euo pipefail
lab=$PWD
d=$(mktemp -d /tmp/p5off.XXXXXXXX)
trap 'rm -rf "$d"' EXIT
umask 077
cd "$d"
echo 'int main(void){return 0;}' >main.c
clang -target arm64-apple-ios16.0 -c main.c -o main.o
ld64.lld-19 -arch arm64 -platform_version ios 16 16 -no_adhoc_codesign main.o -o Probe
ld64.lld-19 -dylib -arch arm64 -platform_version ios 16 16 -no_adhoc_codesign main.o -o Embed
echo 'void arca_free(char *p){} char *arca_portal(const char *p){return 0;}' >stubs.c
clang -c stubs.c
openssl req -new -x509 -newkey rsa:2048 -nodes -subj /CN=FixtureRoot -keyout root.key -out root.pem -days 2 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -subj /CN=FixtureLeaf -keyout leaf.key -out leaf.req 2>/dev/null
openssl x509 -req -in leaf.req -CA root.pem -CAkey root.key -CAcreateserial -out leaf.pem -days 1 2>/dev/null
openssl x509 -in leaf.pem -outform DER -out leaf
openssl pkey -in leaf.key -outform DER -out private.der
openssl pkcs12 -export -in leaf.pem -inkey leaf.key -certfile root.pem -out bundle -passout pass:
python3 "$lab/fixtures.py"
openssl cms -sign -binary -nodetach -in 0.plist -signer root.pem -inkey root.key -outform DER -out 0.profile
openssl cms -sign -binary -nodetach -in 1.plist -signer root.pem -inkey root.key -outform DER -out 1.profile
swiftc -swift-version 5 -import-objc-header "$lab/P5.h" "$lab"/{Resources,Package,OfflineTests}.swift "$1/libsign.a" stubs.o -lstdc++ -lcrypto -lz -o run
./run
