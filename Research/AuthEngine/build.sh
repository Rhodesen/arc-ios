set -euo pipefail
lab="$PWD/Research/AuthEngine"
work="$RUNNER_TEMP/check"
cd "$work"
cargo fetch --locked --quiet
cargo metadata --locked --offline --format-version 1 --filter-platform aarch64-apple-ios >dependencies.json
export RUSTFLAGS="--remap-path-prefix=$HOME=/build --remap-path-prefix=$RUNNER_TEMP=/scratch"
if ! cargo build --locked --offline --release --target aarch64-apple-ios --lib >build.txt 2>&1; then
    grep -E '^error|^ *-->' build.txt | sed -E 's#(/Users/|/home/)[^/]+/#/build/#g' | head -15 || true
    exit 1
fi
app=Payload/ArcaAuth.app
mkdir -p "$app"
exe="$app/ArcaAuth"
xcrun --sdk iphoneos swiftc -swift-version 5 -O -parse-as-library -target arm64-apple-ios16.0 \
    -import-objc-header "$lab/Bridge.h" "$lab/Lab.swift" target/aarch64-apple-ios/release/libarca_auth_policy.a \
    -framework UIKit -framework Security -framework SystemConfiguration -framework CoreFoundation \
    -framework CFNetwork -lresolv -Xlinker -dead_strip -Xlinker -no_adhoc_codesign -o "$exe"
xcrun strip -x "$exe"
test "$(xcrun lipo -archs "$exe")" = arm64
xcrun vtool -show-build "$exe" | grep -E 'platform IOS$'
if codesign -d "$exe" 2>/dev/null; then exit 1; fi
python3 "$lab/package.py"
plutil -lint "$app/Info.plist"
unzip -tq Arca-P04.ipa
shasum -a 256 Arca-P04.ipa
mv Arca-P04.ipa "$GITHUB_WORKSPACE/"
