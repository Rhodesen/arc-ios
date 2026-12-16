#!/bin/bash
# Fast unsigned arm64 iPhone IPA builder for Research/UIKitBenchmark (L4 real-device verification).
# Built strictly from standalone Research/UIKitBenchmark sources — zero Arca business/signing/keychain code.
set -euo pipefail

cd "$(dirname "$0")"
ROOT_DIR="$PWD"
OUT_DIR="$ROOT_DIR/artifacts"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/logs"

XCODE_MODE="${XCODE_MODE:-ios26}"

select_xcode_dir() {
    local pattern="$1"
    local found
    found="$(ls -d $pattern 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "$found" ]]; then
        printf '%s/Contents/Developer\n' "$found"
    fi
}

if [[ -z "${DEVELOPER_DIR:-}" && "$XCODE_MODE" == "ios26" ]]; then
    CANDIDATE="$(select_xcode_dir '/Applications/Xcode_26*.app')"
    if [[ -n "$CANDIDATE" ]]; then
        export DEVELOPER_DIR="$CANDIDATE"
    fi
fi

echo "=== Toolchain (Device IPA Build) ===" | tee "$OUT_DIR/logs/toolchain.txt"
xcodebuild -version | tee -a "$OUT_DIR/logs/toolchain.txt"
IPHONEOS_SDK="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "iphoneos SDK: $IPHONEOS_SDK" | tee -a "$OUT_DIR/logs/toolchain.txt"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
cp -R Sources UITests Info.plist project.rb "$WORK_DIR/"
cd "$WORK_DIR"

if ! ruby -rxcodeproj -e 'exit' 2>/dev/null; then
    gem install --user-install --no-document xcodeproj -v 1.27.0
fi
ruby project.rb

echo "=== Strict arm64-apple-ios16.0 Typecheck ==="
xcrun --sdk iphoneos swiftc -swift-version 5 -target arm64-apple-ios16.0 -parse-as-library -typecheck Sources/*.swift \
    > "$OUT_DIR/logs/typecheck.log" 2>&1
echo "Typecheck PASS"

echo "=== Build Release arm64 iPhoneOS App (Unsigned) ==="
xcodebuild -project UIKitBenchmark.xcodeproj -target UIKitBenchmark \
    -configuration Release -sdk iphoneos ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    OTHER_SWIFT_FLAGS="-file-prefix-map $HOME=/build -file-prefix-map $WORK_DIR=/src" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
    COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf \
    GCC_GENERATE_DEBUGGING_SYMBOLS=NO OBJROOT="$WORK_DIR/obj" \
    SYMROOT="$WORK_DIR/products" CONFIGURATION_BUILD_DIR="$WORK_DIR/app" build \
    > "$OUT_DIR/logs/build-device.log" 2>&1
echo "Device arm64 build PASS"

APP="$WORK_DIR/app/UIKitBenchmark.app"
plutil -lint "$APP/Info.plist"
[[ "$(plutil -extract CFBundleSupportedPlatforms.0 raw "$APP/Info.plist")" == "iPhoneOS" ]]
[[ "$(plutil -extract MinimumOSVersion raw "$APP/Info.plist")" == "16.0" ]]
[[ -x "$APP/UIKitBenchmark" && ! -d "$APP/_CodeSignature" ]]
lipo "$APP/UIKitBenchmark" -verify_arch arm64

if find "$APP" \( -iname '*.mobileprovision' -o -iname '*.p12' -o -iname '*.key' -o -iname '*.conf' -o -iname '*.log' -o -iname '*.pem' \) -print -quit | grep -q .; then
    echo "ERROR: Unexpected private file in app bundle"
    exit 1
fi

if LC_ALL=C grep -aEq '/Users/[^/]+/|/home/[^/]+/|BEGIN .*PRIVATE KEY|github_pat_|ghp_' "$APP/UIKitBenchmark"; then
    echo "ERROR: Sensitive path or secret marker detected in executable"
    exit 1
fi

mkdir -p "$WORK_DIR/Payload"
mv "$APP" "$WORK_DIR/Payload/"
(cd "$WORK_DIR" && zip -q -r -X "$OUT_DIR/UIKitBenchmark-unsigned.ipa" Payload)
unzip -tq "$OUT_DIR/UIKitBenchmark-unsigned.ipa"

IPA_SIZE="$(wc -c < "$OUT_DIR/UIKitBenchmark-unsigned.ipa" | tr -d ' ')"
IPA_SHA="$(shasum -a 256 "$OUT_DIR/UIKitBenchmark-unsigned.ipa" | awk '{print $1}')"
echo "IPA ready: UIKitBenchmark-unsigned.ipa ($IPA_SIZE bytes, SHA-256: $IPA_SHA)" | tee -a "$OUT_DIR/logs/toolchain.txt"
