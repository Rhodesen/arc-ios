#!/bin/bash
set -euo pipefail
out=${1:-"$PWD/Arca-TransportLab-P02.ipa"}
[[ "$out" == /* && ! -e "$out" ]] || { echo "Choose a new absolute output path"; exit 1; }
cd "$(dirname "$0")"
validator="$PWD/check-ipa.py"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bash RP/build.sh "$work"
xcodebuild -quiet -project TransportLab.xcodeproj -target TransportLab \
  -configuration Release -sdk iphoneos ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  OTHER_SWIFT_FLAGS="-file-prefix-map $HOME=/build" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=ARCA_RP SWIFT_OBJC_BRIDGING_HEADER="$PWD/RP/Bridge.h" \
  OTHER_LDFLAGS="$work/libarca_rp.a -framework Security -framework SystemConfiguration -liconv -lresolv" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
  COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf \
  GCC_GENERATE_DEBUGGING_SYMBOLS=NO OBJROOT="$work/obj" \
  SYMROOT="$work/products" CONFIGURATION_BUILD_DIR="$work/app" build
app="$work/app/TransportLab.app"
cp "$work/Notices.txt" "$app/Notices.txt"
plutil -lint "$app/Info.plist"
[[ "$(plutil -extract CFBundleSupportedPlatforms.0 raw "$app/Info.plist")" == iPhoneOS ]]
[[ -x "$app/TransportLab" && ! -d "$app/_CodeSignature" ]]
lipo "$app/TransportLab" -verify_arch arm64
if find "$app" \( -iname '*.mobileprovision' -o -iname '*.p12' -o -iname '*.key' -o -iname '*.conf' -o -iname '*.log' -o -iname '*.pem' \) -print -quit | grep -q .; then
  echo "Unexpected private file in app"; exit 1
fi
if LC_ALL=C grep -aEq '/Users/[^/]+/|/home/[^/]+/|BEGIN .*PRIVATE KEY|github_pat_' "$app/TransportLab"; then
  python3 - "$app/TransportLab" "$work/libarca_rp.a" <<'PY'
import os,sys,re
for path in sys.argv[1:]:
    raw=open(path,"rb").read()
    print(os.path.basename(path), "CI home",raw.count(os.fsencode(os.environ["HOME"])),
          "Users",raw.count(b"/Users/"),"home",raw.count(b"/home/"),
          "key marker",len(re.findall(rb"BEGIN .*PRIVATE KEY",raw)),
          "token marker",raw.count(b"github_pat_"))
PY
  echo "Sensitive marker in executable"; exit 1
fi
cd "$work"
mkdir Payload
mv "$app" Payload/
zip -q -r -X unsigned.ipa Payload
unzip -tq unsigned.ipa
python3 "$validator" unsigned.ipa
mv unsigned.ipa "$out"
