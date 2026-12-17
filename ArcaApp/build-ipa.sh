#!/bin/bash
# Unsigned arm64 iPhone IPA builder for Arca D01 Product UI Prototype (ArcaApp).
# Builds cleanly with Xcode 26+ SDK (native Liquid Glass) while preserving iOS 16.0 minimum deployment target.
set -euo pipefail

cd "$(dirname "$0")"
ROOT_DIR="$PWD"
OUT_DIR="$ROOT_DIR/artifacts"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/logs"

XCODE_MODE="${XCODE_MODE:-ios26}"
ARCA_PREVIEW_MODE="${ARCA_PREVIEW_MODE:-1}"
ARCA_BUNDLE_ID="${ARCA_BUNDLE_ID:-org.example.arca.app}"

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

echo "=== Toolchain (Arca D01 IPA Build) ===" | tee "$OUT_DIR/logs/toolchain.txt"
xcodebuild -version | tee -a "$OUT_DIR/logs/toolchain.txt"
IPHONEOS_SDK="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "iphoneos SDK: $IPHONEOS_SDK" | tee -a "$OUT_DIR/logs/toolchain.txt"
echo "ARCA_PREVIEW_MODE: $ARCA_PREVIEW_MODE" | tee -a "$OUT_DIR/logs/toolchain.txt"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
cp -R Sources Info.plist project.rb "$WORK_DIR/"
cd "$WORK_DIR"

if ! ruby -rxcodeproj -e 'exit' 2>/dev/null; then
    gem install --user-install --no-document xcodeproj -v 1.27.0
fi
ARCA_PREVIEW_MODE="$ARCA_PREVIEW_MODE" ARCA_BUNDLE_ID="$ARCA_BUNDLE_ID" ruby project.rb

SWIFT_FILES=()
while IFS= read -r f; do
    SWIFT_FILES+=("$f")
done < <(find Sources -name '*.swift' | sort)

echo "=== Strict arm64-apple-ios16.0 Typecheck (Preview Mode) ==="
xcrun --sdk iphoneos swiftc -swift-version 5 -target arm64-apple-ios16.0 -parse-as-library -D ARCA_PREVIEW_MODE -typecheck "${SWIFT_FILES[@]}" \
    > "$OUT_DIR/logs/typecheck-preview.log" 2>&1
echo "Typecheck (Preview Mode) PASS"

echo "=== Strict arm64-apple-ios16.0 Typecheck (Live Mode) ==="
xcrun --sdk iphoneos swiftc -swift-version 5 -target arm64-apple-ios16.0 -parse-as-library -typecheck "${SWIFT_FILES[@]}" \
    > "$OUT_DIR/logs/typecheck-live.log" 2>&1
echo "Typecheck (Live Mode) PASS"

echo "=== Build Release arm64 iPhoneOS App (Unsigned) ==="
xcodebuild -project ArcaApp.xcodeproj -target Arca \
    -configuration Release -sdk iphoneos ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    OTHER_SWIFT_FLAGS="-file-prefix-map $HOME=/build -file-prefix-map $WORK_DIR=/src" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
    COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf \
    GCC_GENERATE_DEBUGGING_SYMBOLS=NO OBJROOT="$WORK_DIR/obj" \
    SYMROOT="$WORK_DIR/products" CONFIGURATION_BUILD_DIR="$WORK_DIR/app" build \
    > "$OUT_DIR/logs/build-device.log" 2>&1
echo "Device arm64 build PASS"

APP="$WORK_DIR/app/Arca.app"
plutil -lint "$APP/Info.plist"
[[ "$(plutil -extract CFBundleSupportedPlatforms.0 raw "$APP/Info.plist")" == "iPhoneOS" ]]
[[ "$(plutil -extract MinimumOSVersion raw "$APP/Info.plist")" == "16.0" ]]
[[ -x "$APP/Arca" && ! -d "$APP/_CodeSignature" ]]
lipo "$APP/Arca" -verify_arch arm64

if find "$APP" \( -iname '*.mobileprovision' -o -iname '*.p12' -o -iname '*.key' -o -iname '*.conf' -o -iname '*.log' -o -iname '*.pem' \) -print -quit | grep -q .; then
    echo "ERROR: Unexpected private file in app bundle"
    exit 1
fi

if LC_ALL=C grep -aEq '/Users/[^/]+/|/home/[^/]+/|BEGIN .*PRIVATE KEY|github_pat_|ghp_' "$APP/Arca"; then
    echo "ERROR: Sensitive path or secret marker detected in executable"
    exit 1
fi

IPA_NAME="Arca-D01-R6b-Graphite-Preview-unsigned.ipa"
if [[ "$ARCA_PREVIEW_MODE" != "1" ]]; then
    IPA_NAME="Arca-D01-R6b-Graphite-Live-unsigned.ipa"
fi

mkdir -p "$WORK_DIR/Payload"
mv "$APP" "$WORK_DIR/Payload/"
(cd "$WORK_DIR" && zip -q -r -X "$OUT_DIR/$IPA_NAME" Payload)
unzip -tq "$OUT_DIR/$IPA_NAME"

IPA_SIZE="$(wc -c < "$OUT_DIR/$IPA_NAME" | tr -d ' ')"
IPA_SHA="$(shasum -a 256 "$OUT_DIR/$IPA_NAME" | awk '{print $1}')"
echo "IPA ready: $IPA_NAME ($IPA_SIZE bytes, SHA-256: $IPA_SHA)" | tee -a "$OUT_DIR/logs/toolchain.txt"
