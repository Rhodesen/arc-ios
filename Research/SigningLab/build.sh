set -euo pipefail
lab="$PWD/Research/SigningLab"
auth="$PWD/Research/AuthEngine"
cd "$RUNNER_TEMP"
git init -q zsign
git -C zsign fetch -q --depth 1 https://github.com/zhlynn/zsign.git 9299685bab7ef99827e06e5dfda93af747386590
git -C zsign checkout -q --detach FETCH_HEAD
python3 "$lab/generate.py" source check
platform=(-swift-version 5 -target arm64-apple-ios16.0 -parse-as-library)
cd check
sources=(-import-objc-header Combined.h Lab.swift "$lab/Resources.swift" "$lab/Package.swift")
xcrun --sdk iphoneos swiftc "${platform[@]}" -typecheck "${sources[@]}"
xcrun --sdk iphoneos swiftc "${platform[@]}" -O "$lab/Probe.swift" -Xlinker -no_adhoc_codesign -o Probe
cd ..
curl --retry 1 -fsSL https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz -o openssl.tar.gz
echo '809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03  openssl.tar.gz' | shasum -a 256 -c -
tar xzf openssl.tar.gz
crypto="$RUNNER_TEMP/openssl-3.5.10"
cd "$crypto"
./Configure ios64-xcrun no-shared no-tests no-dso no-module no-asm no-apps no-filenames -miphoneos-version-min=16.0 >configure.txt
make -s -j4 build_generated libcrypto.a >make.txt
cd ../zsign
export CC=clang CXX=clang++
export FLAGS="-Os -DNDEBUG -target arm64-apple-ios16.0 -isysroot $(xcrun --sdk iphoneos --show-sdk-path) -I$crypto/include -ffile-prefix-map=$HOME=/build"
bash "$lab/native.sh"
unset CC CXX FLAGS
cd ../check
cargo fetch --locked --quiet
cargo metadata --locked --offline --format-version 1 --filter-platform aarch64-apple-ios >dependencies.json
export RUSTFLAGS="--remap-path-prefix=$HOME=/build --remap-path-prefix=$RUNNER_TEMP=/scratch"
cargo build --locked --offline --release --target aarch64-apple-ios --lib --quiet
app=Payload/ArcaAuth.app
mkdir -p "$app"
exe="$app/ArcaAuth"
xcrun --sdk iphoneos swiftc "${platform[@]}" -O "${sources[@]}" target/aarch64-apple-ios/release/libarca_auth_policy.a \
    ../zsign/libsign.a "$crypto/libcrypto.a" -lc++ -lz -framework UIKit -framework Security -framework SystemConfiguration \
    -framework CoreFoundation -framework CFNetwork -lresolv -Xlinker -dead_strip -Xlinker -no_adhoc_codesign -o "$exe"
for binary in "$exe" Probe; do
    xcrun strip -x "$binary"
    test "$(xcrun lipo -archs "$binary")" = arm64
    xcrun vtool -show-build "$binary" | grep -E 'platform IOS$'
    if codesign -d "$binary" 2>/dev/null; then exit 1; fi
done
python3 "$auth/package.py"
python3 "$lab/assemble.py"
plutil -lint "$app/Info.plist"
unzip -tq Arca-P05.ipa
shasum -a 256 Arca-P05.ipa
mv Arca-P05.ipa "$GITHUB_WORKSPACE/"
