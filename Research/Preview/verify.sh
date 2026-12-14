#!/bin/bash
# Simulator review only. Never archive, sign, publish an IPA, or load the authentication lab.
set -euo pipefail
cd "$(dirname "$0")"
out="$PWD"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$out/screens"
cp App.swift Account.swift DesignSystem.swift Library.swift UITests/Review.swift project.rb "$work/"
cp ../../Modules/TransportKit/RecordKind.swift ../TransportPrototype/RP/Bridge.h "$work/"
# The D13 types are file-private. Compile the exact storage and RP definitions
# in the same compilation unit without linking the developer UI or its entry point.
cat Connection.swift > "$work/Connection.swift"
sed -n '/^private enum LocalRecord {/,$p' ../TransportPrototype/Lab.swift >> "$work/Connection.swift"
cd "$work"
xcodebuild -version
if ! ruby -rxcodeproj -e 'exit' 2>/dev/null; then
    gem install --user-install --no-document xcodeproj -v 1.27.0
fi
ruby project.rb
run() {
    if ! "$@" > build.txt 2>&1; then
        grep -Ei 'error:|failed|not found' build.txt | sed -E 's#(/Users/|/home/)[^/]+/#/build/#g' | head -16 || true
        exit 1
    fi
}
run xcrun --sdk iphoneos swiftc -swift-version 5 -target arm64-apple-ios16.0 -parse-as-library -typecheck -D ARCA_RP -import-objc-header Bridge.h *.swift
echo 'D13 device adapter typecheck passed'
run xcodebuild -quiet -project ArcaPreview.xcodeproj -scheme ArcaPreview -configuration Release \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$work/Derived" \
    CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO build
echo 'Simulator build passed'
device=$(xcrun simctl list devices available -j | python3 -c '
import sys,json
devices=json.load(sys.stdin)["devices"]
phones=[d for k in sorted(devices,reverse=True) if "iOS-" in k for d in devices[k] if d["name"].startswith("iPhone")]
print(next((d["udid"] for d in phones if d["name"] == "iPhone 16 Pro"),phones[0]["udid"]))')
xcrun simctl bootstatus "$device" -b >/dev/null
bundle=org.example.ArcaPreview
xcrun simctl install "$device" "$work/Derived/Build/Products/Release-iphonesimulator/ArcaPreview.app"
dir=$(xcrun simctl get_app_container "$device" "$bundle" data)/tmp
expect() {
    for i in {1..60}; do [[ -s "$dir/$1" ]] && break; sleep 1; done
    test "$(cat "$dir/$1")" = pass
    echo "$1 assertions passed"
}
xcrun simctl ui "$device" appearance light
xcrun simctl launch "$device" "$bundle" >/dev/null
expect home
for mode in light dark; do
    xcrun simctl ui "$device" appearance "$mode"
    sleep 4
    xcrun simctl io "$device" screenshot "$out/screens/Library-$mode.png" >/dev/null 2>&1
done
xcrun simctl terminate "$device" "$bundle"
xcrun simctl ui "$device" appearance light
xcrun simctl launch "$device" "$bundle" fixture >/dev/null
expect fixture
xcrun simctl io "$device" screenshot "$out/screens/Debug-layout.png" >/dev/null 2>&1
xcrun simctl terminate "$device" "$bundle"
xcrun simctl launch "$device" "$bundle" fixture detail >/dev/null
expect detail
