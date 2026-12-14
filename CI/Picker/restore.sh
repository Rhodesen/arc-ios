#!/bin/bash
# Test the actual view in three simulator processes, without depending on XCTest gesture timing.
set -euo pipefail
src=$PWD
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Research" "$work/Modules"
cp -R Research/TransportPrototype "$work/Research/"
cp -R Modules/TransportKit "$work/Modules/"
cd "$work/Research/TransportPrototype"
sed -i '' '/window.makeKeyAndVisible()/a\
        DispatchQueue.main.async { self.lab.verifyRestoration() }
' Lab.swift
printf '\n' >>Lab.swift
cat "$src/CI/Picker/Samples.swift" "$src/CI/Picker/Restore.swift" >>Lab.swift
device=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
devices=json.load(sys.stdin)["devices"]
print(next(d["udid"] for k in sorted(devices,reverse=True) if "iOS-" in k for d in devices[k] if d["name"].startswith("iPhone")))')
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
xcrun simctl bootstatus "$device" -b >/dev/null
xcodebuild -quiet -project TransportLab.xcodeproj -target TransportLab -configuration Debug \
  -sdk iphonesimulator ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS=PARSE \
  CODE_SIGN_IDENTITY="-" CONFIGURATION_BUILD_DIR="$work/art" build
bundle=org.example.ArcaTransportLab
for phase in seed restart update; do
  if [[ $phase != restart ]]; then
    xcrun simctl install "$device" "$work/art/TransportLab.app"
  fi
  xcrun simctl launch "$device" "$bundle" "$phase"
  result="$(xcrun simctl get_app_container "$device" "$bundle" data)/tmp/$phase"
  for i in {1..120}; do [[ -s "$result" ]] && break; sleep 1; done
  [[ -s "$result" && "$(cat "$result")" == ok ]]
  echo "PickerLab restore $phase passed"
  xcrun simctl terminate "$device" "$bundle"
done
