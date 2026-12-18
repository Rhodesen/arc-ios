#!/bin/bash
# Integrated unsigned arm64 iPhone IPA builder for Arca (D13 + P04 + P05 + Pure UIKit Graphite & Glacier Blue).
# Compiles with Xcode 26+ SDK (native Liquid Glass) while preserving iOS 16.0 minimum deployment target
# and formal CFBundleIdentifier (com.arca.app), reusing frozen D13/P04/P05 cores with zero edits.
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_DIR="$PWD"
ARCA_DIR="$REPO_DIR/ArcaApp"
LAB_DIR="$REPO_DIR/Research/SigningLab"
AUTH_DIR="$REPO_DIR/Research/AuthEngine"
RP_DIR="$REPO_DIR/Research/TransportPrototype/RP"
TK_DIR="$REPO_DIR/Modules/TransportKit"

OUT_DIR="$ARCA_DIR/artifacts"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/logs"

ARCA_BUNDLE_ID="${ARCA_BUNDLE_ID:-com.arca.app}"
XCODE_MODE="${XCODE_MODE:-ios26}"
WORK_DIR="${RUNNER_TEMP:-$(mktemp -d)}/arca-integrated-work"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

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

echo "=== Toolchain (Arca Integrated D13+P04+P05 Build) ===" | tee "$OUT_DIR/logs/toolchain.txt"
xcodebuild -version | tee -a "$OUT_DIR/logs/toolchain.txt"
IPHONEOS_SDK="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "iphoneos SDK: $IPHONEOS_SDK" | tee -a "$OUT_DIR/logs/toolchain.txt"
echo "Bundle ID: $ARCA_BUNDLE_ID" | tee -a "$OUT_DIR/logs/toolchain.txt"
rustc --version | tee -a "$OUT_DIR/logs/toolchain.txt"
cargo --version | tee -a "$OUT_DIR/logs/toolchain.txt"

ISIDELOAD_DIR="${ISIDELOAD_SOURCE_DIR:-$WORK_DIR/isideload-src}"
if [[ ! -d "$ISIDELOAD_DIR/.git" ]]; then
    git init --quiet "$ISIDELOAD_DIR"
    git -C "$ISIDELOAD_DIR" fetch -q --depth=1 https://github.com/nab138/isideload.git aa13fece9b77eee5f16c682a1e36d3306a9befc9
fi

ENGINE_DIR="$WORK_DIR/engine"
python3 "$LAB_DIR/generate.py" "$ISIDELOAD_DIR" "$ENGINE_DIR"
python3 "$ARCA_DIR/Engine/patch_engine.py" "$ENGINE_DIR"

# Collect ArcaApp Swift sources + shared frozen D13/P05 Swift sources (excluding Lab.swift / Panel.swift)
ARCA_SWIFT_FILES=()
while IFS= read -r f; do
    ARCA_SWIFT_FILES+=("$f")
done < <(find "$ARCA_DIR/Sources" -name '*.swift' | sort)

SHARED_SWIFT_FILES=(
    "$TK_DIR/RecordKind.swift"
    "$LAB_DIR/AuthState.swift"
    "$LAB_DIR/DeviceAndImport.swift"
    "$LAB_DIR/EntitlementsAndPlan.swift"
    "$LAB_DIR/Resources.swift"
    "$LAB_DIR/Package.swift"
)

SWIFT_PLATFORM=(-module-name Arca -swift-version 5 -target arm64-apple-ios16.0 -parse-as-library)

echo "=== Fast Fail: Strict arm64-apple-ios16.0 Typecheck (Integrated ARCA_REAL_ENGINE) ==="
xcrun --sdk iphoneos swiftc "${SWIFT_PLATFORM[@]}" -D ARCA_REAL_ENGINE \
    -import-objc-header "$ENGINE_DIR/Combined.h" \
    -typecheck "${ARCA_SWIFT_FILES[@]}" "${SHARED_SWIFT_FILES[@]}" \
    > "$OUT_DIR/logs/typecheck-integrated.log" 2>&1
echo "Typecheck (Integrated ARCA_REAL_ENGINE) PASS" | tee -a "$OUT_DIR/logs/toolchain.txt"

echo "=== Fast Fail: Strict arm64-apple-ios16.0 Typecheck (Standalone UI Live Mode) ==="
xcrun --sdk iphoneos swiftc "${SWIFT_PLATFORM[@]}" \
    -typecheck "${ARCA_SWIFT_FILES[@]}" \
    > "$OUT_DIR/logs/typecheck-standalone.log" 2>&1
echo "Typecheck (Standalone UI) PASS" | tee -a "$OUT_DIR/logs/toolchain.txt"

echo "=== Fetch & Build Pinned zsign (9299685) & OpenSSL 3.5.10 for arm64-apple-ios16.0 ==="
cd "$WORK_DIR"
git init -q zsign
git -C zsign fetch -q --depth 1 https://github.com/zhlynn/zsign.git 9299685bab7ef99827e06e5dfda93af747386590
git -C zsign checkout -q --detach FETCH_HEAD

curl --retry 2 -fsSL https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz -o openssl.tar.gz
echo '809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03  openssl.tar.gz' | shasum -a 256 -c -
tar xzf openssl.tar.gz
CRYPTO_DIR="$WORK_DIR/openssl-3.5.10"
cd "$CRYPTO_DIR"
./Configure ios64-xcrun no-shared no-tests no-dso no-module no-asm no-apps no-filenames -miphoneos-version-min=16.0 \
    > "$OUT_DIR/logs/openssl-configure.log" 2>&1
make -s -j"$(sysctl -n hw.ncpu)" build_generated libcrypto.a \
    > "$OUT_DIR/logs/openssl-make.log" 2>&1
echo "OpenSSL 3.5.10 arm64-ios build PASS" | tee -a "$OUT_DIR/logs/toolchain.txt"

cd "$WORK_DIR/zsign"
export CC=clang CXX=clang++
export FLAGS="-Os -DNDEBUG -target arm64-apple-ios16.0 -isysroot $(xcrun --sdk iphoneos --show-sdk-path) -I$CRYPTO_DIR/include -ffile-prefix-map=$HOME=/build -ffile-prefix-map=$WORK_DIR=/scratch"
bash "$LAB_DIR/native.sh" > "$OUT_DIR/logs/zsign-build.log" 2>&1
unset CC CXX FLAGS
echo "zsign arm64-ios build PASS" | tee -a "$OUT_DIR/logs/toolchain.txt"

echo "=== Build Rust Static Library (P04 Auth + P05 Portal + D13 RP + P06 Install/Refresh) for aarch64-apple-ios ==="
cd "$ENGINE_DIR"
cargo fetch --quiet
cargo metadata --offline --format-version 1 --filter-platform aarch64-apple-ios > dependencies.json
python3 - "$RP_DIR/idevice.LICENSE" <<'PY'
import json, shutil, sys
from pathlib import Path
idevice_lic = Path(sys.argv[1])
meta = json.loads(Path("dependencies.json").read_text())
kept = []
for pkg in meta["packages"]:
    if pkg["name"] == "arca_rp":
        continue
    if pkg["name"] == "idevice":
        if not pkg.get("license"):
            pkg["license"] = "MIT"
        folder = Path(pkg["manifest_path"]).parent
        has_lic = any(p.is_file() and p.name.lower().startswith(("license", "copying", "notice", "licence")) for p in folder.iterdir())
        if not has_lic:
            shutil.copyfile(idevice_lic, folder / "LICENSE")
    kept.append(pkg)
meta["packages"] = kept
Path("dependencies.json").write_text(json.dumps(meta))
PY

export RUSTFLAGS="--remap-path-prefix=$HOME=/build --remap-path-prefix=$WORK_DIR=/scratch"
export CFLAGS_aarch64_apple_ios="-ffile-prefix-map=$HOME=/build -ffile-prefix-map=$WORK_DIR=/scratch"
cargo build --offline --release --target aarch64-apple-ios --lib --quiet \
    > "$OUT_DIR/logs/rust-build.log" 2>&1
echo "Rust libarca_auth_policy.a build PASS" | tee -a "$OUT_DIR/logs/toolchain.txt"

echo "=== Compile & Link Release arm64 Arca.app (Unsigned) ==="
BUNDLE_ROOT="$WORK_DIR/bundle"
APP="$BUNDLE_ROOT/Payload/Arca.app"
mkdir -p "$APP"
EXE="$APP/Arca"

xcrun --sdk iphoneos swiftc "${SWIFT_PLATFORM[@]}" -D ARCA_REAL_ENGINE -O \
    -file-prefix-map "$HOME=/build" -file-prefix-map "$WORK_DIR=/scratch" -file-prefix-map "$REPO_DIR=/src" \
    -import-objc-header "$ENGINE_DIR/Combined.h" \
    "${ARCA_SWIFT_FILES[@]}" "${SHARED_SWIFT_FILES[@]}" \
    "$ENGINE_DIR/target/aarch64-apple-ios/release/libarca_auth_policy.a" \
    "$WORK_DIR/zsign/libsign.a" \
    "$CRYPTO_DIR/libcrypto.a" \
    -lc++ -lz -liconv -lresolv \
    -framework UIKit -framework Foundation -framework CoreGraphics -framework QuartzCore \
    -framework Security -framework Network -framework UniformTypeIdentifiers -framework AppIntents \
    -framework SystemConfiguration -framework CoreFoundation -framework CFNetwork \
    -Xlinker -dead_strip -Xlinker -no_adhoc_codesign \
    -o "$EXE" \
    > "$OUT_DIR/logs/swiftc-link.log" 2>&1
echo "Arca arm64 compile & link PASS" | tee -a "$OUT_DIR/logs/toolchain.txt"

xcrun strip -x "$EXE"
test "$(xcrun lipo -archs "$EXE")" = "arm64"
xcrun vtool -show-build "$EXE" | tee -a "$OUT_DIR/logs/toolchain.txt"
xcrun vtool -show-build "$EXE" | grep -E 'platform IOS$'
if codesign -d "$EXE" 2>/dev/null; then
    echo "ERROR: Executable unexpectedly code-signed"
    exit 1
fi

echo "=== Extract AppIntents Metadata (Shortcuts: 刷新全部应用) ==="
APPINTENTS_TOOL="$(xcrun --find appintentsmetadataprocessor 2>/dev/null || true)"
if [[ -n "$APPINTENTS_TOOL" ]]; then
    CONST_DIR="$WORK_DIR/constvals"
    mkdir -p "$CONST_DIR"
    SRC_LIST="$WORK_DIR/swift-sources.txt"
    CONST_LIST="$WORK_DIR/swift-constvals.txt"
    printf '%s\n' "${ARCA_SWIFT_FILES[@]}" "${SHARED_SWIFT_FILES[@]}" > "$SRC_LIST"
    python3 - "$SRC_LIST" "$CONST_DIR" "$WORK_DIR/const-map.json" "$CONST_LIST" <<'PY'
import json, sys
from pathlib import Path
src_list = [l.strip() for l in Path(sys.argv[1]).read_text().splitlines() if l.strip()]
const_dir = Path(sys.argv[2])
out_map = {}
const_files = []
for idx, src in enumerate(src_list):
    cv = str(const_dir / f"f{idx}.swiftconstvalues")
    out_map[src] = {"const-values": cv}
    const_files.append(cv)
Path(sys.argv[3]).write_text(json.dumps(out_map))
Path(sys.argv[4]).write_text("\n".join(const_files) + "\n")
PY
    if xcrun --sdk iphoneos swiftc -typecheck -module-name Arca "${SWIFT_PLATFORM[@]}" -D ARCA_REAL_ENGINE \
        -emit-const-values -output-file-map "$WORK_DIR/const-map.json" \
        -import-objc-header "$ENGINE_DIR/Combined.h" \
        "${ARCA_SWIFT_FILES[@]}" "${SHARED_SWIFT_FILES[@]}" \
        > "$OUT_DIR/logs/appintents.log" 2>&1; then
        SDK_ROOT="$(xcrun --sdk iphoneos --show-sdk-path)"
        TOOLCHAIN_DIR="$(dirname "$(dirname "$(xcrun --find swiftc)")")"
        XCODE_VER="$(xcodebuild -version | awk 'NR==1{print $2}')"
        if "$APPINTENTS_TOOL" \
            --output "$APP" \
            --toolchain-dir "$TOOLCHAIN_DIR" \
            --module-name Arca \
            --sdk-root "$SDK_ROOT" \
            --xcode-version "${XCODE_VER:-26.0}" \
            --platform-family iOS \
            --deployment-target 16.0 \
            --target-triple arm64-apple-ios16.0 \
            --binary-file "$EXE" \
            --source-file-list "$SRC_LIST" \
            --swift-const-vals-list "$CONST_LIST" \
            --compile-time-extraction \
            >> "$OUT_DIR/logs/appintents.log" 2>&1; then
            echo "AppIntents Metadata.appintents extracted PASS" | tee -a "$OUT_DIR/logs/toolchain.txt"
        else
            echo "AppIntents metadata extraction WARNING (see logs/appintents.log)" | tee -a "$OUT_DIR/logs/toolchain.txt"
        fi
    else
        echo "AppIntents const-values emission WARNING (see logs/appintents.log)" | tee -a "$OUT_DIR/logs/toolchain.txt"
    fi
fi

echo "=== Compile AppIcon Asset Catalog (sips + xcrun actool) & Assemble Info.plist + Notices.txt ==="
ICON_PLIST="$WORK_DIR/icon-info.plist"
ICON_SRC=""
if [[ -f "$ARCA_DIR/Resources/AppIconSource.png" ]]; then
    ICON_SRC="$ARCA_DIR/Resources/AppIconSource.png"
elif [[ -f "$ARCA_DIR/Resources/AppIconSource.jpg" ]]; then
    ICON_SRC="$ARCA_DIR/Resources/AppIconSource.jpg"
fi
if [[ -n "$ICON_SRC" ]]; then
    XC_DIR="$WORK_DIR/Assets.xcassets"
    ICON_SET="$XC_DIR/AppIcon.appiconset"
    mkdir -p "$ICON_SET"
    sips -s format png -z 1024 1024 "$ICON_SRC" --out "$ICON_SET/AppIcon-1024.png" >/dev/null
    cat > "$XC_DIR/Contents.json" <<'JSON'
{ "info": { "author": "xcode", "version": 1 } }
JSON
    cat > "$ICON_SET/Contents.json" <<'JSON'
{
  "images": [
    {
      "filename": "AppIcon-1024.png",
      "idiom": "universal",
      "platform": "ios",
      "size": "1024x1024"
    }
  ],
  "info": {
    "author": "xcode",
    "version": 1
  }
}
JSON
    xcrun actool "$XC_DIR" \
        --compile "$APP" \
        --platform iphoneos \
        --minimum-deployment-target 16.0 \
        --app-icon AppIcon \
        --output-partial-info-plist "$ICON_PLIST" \
        > "$OUT_DIR/logs/actool.log" 2>&1
    echo "AppIcon Assets.car + PNGs compiled PASS" | tee -a "$OUT_DIR/logs/toolchain.txt"
fi

python3 - "$ARCA_DIR/Info.plist" "$APP/Info.plist" "$ARCA_BUNDLE_ID" "$ENGINE_DIR" "$WORK_DIR/zsign" "$CRYPTO_DIR" "$APP/Notices.txt" "$ICON_PLIST" <<'PY'
import json, plistlib, sys
from pathlib import Path

src_plist, dst_plist, bundle_id, engine_dir, zsign_dir, crypto_dir, notices_out, icon_plist = sys.argv[1:9]
info = plistlib.loads(Path(src_plist).read_bytes())

def substitute(obj):
    if isinstance(obj, str):
        return (
            obj.replace("$(EXECUTABLE_NAME)", "Arca")
               .replace("$(PRODUCT_BUNDLE_IDENTIFIER)", bundle_id)
               .replace("$(PRODUCT_NAME)", "Arca")
               .replace("$(PRODUCT_MODULE_NAME)", "Arca")
        )
    if isinstance(obj, list):
        return [substitute(x) for x in obj]
    if isinstance(obj, dict):
        return {k: substitute(v) for k, v in obj.items()}
    return obj

info = substitute(info)
info["CFBundleSupportedPlatforms"] = ["iPhoneOS"]
info["UIDeviceFamily"] = [1]
info["LSRequiresIPhoneOS"] = True
info["MinimumOSVersion"] = "16.0"
if Path(icon_plist).is_file():
    icon_data = plistlib.loads(Path(icon_plist).read_bytes())
    info.update(icon_data)
assert info["CFBundleIdentifier"] == bundle_id, f"Unexpected bundle ID: {info['CFBundleIdentifier']}"
assert not info.get("UIFileSharingEnabled"), "UIFileSharingEnabled must not be set"
assert "_remotepairing._tcp" in info["NSBonjourServices"]
assert info["LSSupportsOpeningDocumentsInPlace"] is True
Path(dst_plist).write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))

# Assemble Notices.txt with full upstream attributions
eng = Path(engine_dir)
mit = (eng / "isideload-LICENSE").read_text()
texts = ["isideload (aa13fece) · adapted for Arca", mit]
for pkg in json.loads((eng / "dependencies.json").read_text())["packages"]:
    name = pkg["name"]
    if name == "arca-auth-policy":
        continue
    if not pkg.get("license"):
        sys.exit(f"Missing license identifier: {name}")
    texts.append(f"{name} {pkg['version']} · {pkg['license']}")
    folder = Path(pkg["manifest_path"]).parent
    files = [p for p in folder.iterdir() if p.is_file() and p.name.lower().startswith(("license", "copying", "notice", "licence"))]
    if name == "plist-macro" and not files:
        texts.extend(["Jackson Coxson", mit[mit.index("Permission is hereby granted"):]])
    elif not files:
        sys.exit(f"Missing license text: {name}")
    texts.extend(x.read_text(errors="replace") for x in sorted(files))

zsign = Path(zsign_dir)
crypto = Path(crypto_dir)
texts.append("zsign 9299685 (adapted in build)\n" + (zsign / "LICENSE").read_text())
texts.append("MiniZip\n" + (zsign / "src/third-party/minizip/unzip.h").read_text().split("#ifndef")[0])
texts.append("OpenSSL 3.5.10\n" + (crypto / "LICENSE.txt").read_text())
Path(notices_out).write_text("\n\n".join(texts))
PY

plutil -lint "$APP/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist")" == "$ARCA_BUNDLE_ID" ]]
[[ "$(plutil -extract MinimumOSVersion raw "$APP/Info.plist")" == "16.0" ]]
[[ "$(plutil -extract CFBundleSupportedPlatforms.0 raw "$APP/Info.plist")" == "iPhoneOS" ]]
[[ -x "$APP/Arca" && -f "$APP/Notices.txt" && ! -d "$APP/_CodeSignature" ]]

if find "$APP" \( -iname '*.mobileprovision' -o -iname '*.p12' -o -iname '*.key' -o -iname '*.conf' -o -iname '*.log' -o -iname '*.pem' \) -print -quit | grep -q .; then
    echo "ERROR: Unexpected private file in app bundle"
    exit 1
fi

if LC_ALL=C grep -aEq '/Users/[^/]+/|/home/[^/]+/|BEGIN .*PRIVATE KEY|ani\.iloader\.app|DEBUG_SENSITIVE|github_pat_|ghp_' "$APP/Arca"; then
    echo "ERROR: Sensitive path or secret marker detected in executable"
    exit 1
fi

IPA_NAME="Arca-Integrated-unsigned.ipa"
(cd "$BUNDLE_ROOT" && zip -q -r -X "$OUT_DIR/$IPA_NAME" Payload)
unzip -tq "$OUT_DIR/$IPA_NAME"

IPA_SIZE="$(wc -c < "$OUT_DIR/$IPA_NAME" | tr -d ' ')"
IPA_SHA="$(shasum -a 256 "$OUT_DIR/$IPA_NAME" | awk '{print $1}')"
echo "IPA ready: $IPA_NAME ($IPA_SIZE bytes, SHA-256: $IPA_SHA)" | tee -a "$OUT_DIR/logs/toolchain.txt"
