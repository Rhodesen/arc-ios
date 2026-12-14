#!/bin/bash
# Build in a throwaway checkout. Do not export the linked executable or derived data.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp Lab.swift Resources.swift project.rb "$work/"
cd "$work"
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
if ! ruby -rxcodeproj -e 'exit' 2>/dev/null; then
    gem install --user-install --no-document xcodeproj -v 1.27.0
fi
ruby project.rb
build() {
    local platform="$1"
    if ! xcodebuild -quiet -project LocalCheck.xcodeproj -scheme LocalCheck -configuration Release \
        -destination "generic/platform=$platform" -derivedDataPath "$work/Derived" \
        CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO build > build.txt 2>&1; then
        grep -E 'error:|could not resolve|failed downloading|checksum|undefined symbols|Undefined symbols|requires.*Swift' build.txt | sed -E 's#(/Users/|/home/)[^/]+/#/build/#g;s#https?://[^ ]+#[URL]#g' | head -15 || true
        exit 1
    fi
}
build "iOS"
app="$work/Derived/Build/Products/Release-iphoneos/LocalCheck.app"
lipo "$app/LocalCheck" -verify_arch arm64
test ! -e "$app/embedded.mobileprovision"
test ! -e "$app/_CodeSignature"
if find "$app" -name '*.so' -o -name '*.pb' | grep -q .; then exit 1; fi
echo 'P04 device arm64 build passed; no embedded mobile profile or ADI resources'
build "iOS Simulator"
echo 'P04 simulator build passed'
device=$(xcrun simctl list devices available -j | python3 -c '
import sys,json
devices=json.load(sys.stdin)["devices"]
print(next(d["udid"] for k in sorted(devices,reverse=True) if "iOS-" in k for d in devices[k] if d["name"].startswith("iPhone")))')
xcrun simctl bootstatus "$device" -b >/dev/null
bundle=org.example.ArcaLocalCheck
xcrun simctl install "$device" "$work/Derived/Build/Products/Release-iphonesimulator/LocalCheck.app"
for phase in initial restart; do
    xcrun simctl launch "$device" "$bundle" "$phase" >/dev/null
    result="$(xcrun simctl get_app_container "$device" "$bundle" data)/tmp/$phase"
    for i in {1..270}; do [[ -s "$result" ]] && break; sleep 1; done
    if [[ ! -s "$result" || "$(cat "$result")" != "verified" ]]; then
        if [[ -s "$result" ]] && grep -Eq '^(io|cache|provider|contents|package|download)$' "$result"; then
            echo "P04 failed: $phase $(cat "$result")"
        else
            echo "P04 missing simulator result: $phase"
        fi
        exit 1
    fi
    echo "P04 $phase: arm64 library digests and provider construction passed"
    if [[ $phase == restart ]]; then echo "P04 offline cache passed and corrupted copy rejected"; fi
    xcrun simctl terminate "$device" "$bundle"
done
