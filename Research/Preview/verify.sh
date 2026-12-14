#!/bin/bash
# Build in a throwaway checkout. Do not export the linked executable or derived data.
set -euo pipefail
cd "$(dirname "$0")"
out="$PWD"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc Checks.swift Stages.swift -o "$work/checks"
"$work/checks"
cp App.swift Library.swift Device.swift Stages.swift ../LocalAnisette/Resources.swift project.rb ZIPFoundation-License.txt "$work/"
cd "$work"
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
if ! ruby -rxcodeproj -e 'exit' 2>/dev/null; then
    gem install --user-install --no-document xcodeproj -v 1.27.0
fi
ruby project.rb
build() {
    local platform="$1"
    if ! xcodebuild -quiet -project ArcaPreview.xcodeproj -scheme ArcaPreview -configuration Release \
        -destination "generic/platform=$platform" -derivedDataPath "$work/Derived" \
        CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO build > build.txt 2>&1; then
        grep -E 'error:|could not resolve|failed downloading|checksum|undefined symbols|Undefined symbols|requires.*Swift' build.txt | sed -E 's#(/Users/|/home/)[^/]+/#/build/#g;s#https?://[^ ]+#[URL]#g' | head -15 || true
        exit 1
    fi
}
build "iOS"
app="$work/Derived/Build/Products/Release-iphoneos/ArcaPreview.app"
lipo "$app/ArcaPreview" -verify_arch arm64
test ! -e "$app/embedded.mobileprovision"
test ! -e "$app/_CodeSignature"
if find "$app" -name '*.so' -o -name '*.pb' | grep -q .; then exit 1; fi
echo 'P04 device arm64 build passed; no embedded mobile profile or ADI resources'
test -s "$app/ZIPFoundation-License.txt"
plutil -lint "$app/Info.plist"
test -f ArcaPreview.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
if grep -Eiq 'AnisetteKit|unicorn|isideload' ArcaPreview.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved; then exit 1; fi
mkdir Payload
cp -R "$app" Payload/
zip -qr "$out/Arca-Preview.ipa" Payload
unzip -tq "$out/Arca-Preview.ipa"
build "iOS Simulator"
echo 'P04 simulator build passed'
device=$(xcrun simctl list devices available -j | python3 -c '
import sys,json
devices=json.load(sys.stdin)["devices"]
print(next(d["udid"] for k in sorted(devices,reverse=True) if "iOS-" in k for d in devices[k] if d["name"].startswith("iPhone")))')
xcrun simctl bootstatus "$device" -b >/dev/null
bundle=org.example.ArcaPreview
xcrun simctl install "$device" "$work/Derived/Build/Products/Release-iphonesimulator/ArcaPreview.app"
xcrun simctl launch "$device" "$bundle" >/dev/null
sleep 5
xcrun simctl io "$device" screenshot "$out/Library.png" >/dev/null 2>&1
xcrun simctl terminate "$device" "$bundle"
xcrun simctl launch "$device" "$bundle" smoke >/dev/null
result="$(xcrun simctl get_app_container "$device" "$bundle" data)/tmp/verified"
for i in {1..60}; do [[ -s "$result" ]] && break; sleep 1; done
test "$(cat "$result")" = pass
echo 'Preview simulator actions passed'
