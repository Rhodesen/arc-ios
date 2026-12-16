#!/bin/bash
# Standalone macOS / iOS Simulator verification harness for Research/UIKitBenchmark.
# Bash 3.2 compatible (macOS /bin/bash). Never archives/signs an IPA and never modifies existing Arca targets.
set -euo pipefail

cd "$(dirname "$0")"
ROOT_DIR="$PWD"
OUT_DIR="$ROOT_DIR/artifacts"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/screens" "$OUT_DIR/logs"

XCODE_MODE="${XCODE_MODE:-auto}" # auto | ios26 | legacy16

select_xcode_dir() {
    local pattern="$1"
    local found
    found="$(ls -d $pattern 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "$found" ]]; then
        printf '%s/Contents/Developer\n' "$found"
    fi
}

echo "=== Available Xcode Installations ===" | tee "$OUT_DIR/logs/toolchain.txt"
ls -d /Applications/Xcode*.app 2>/dev/null | tee -a "$OUT_DIR/logs/toolchain.txt" || true

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
    case "$XCODE_MODE" in
        legacy16)
            CANDIDATE="$(select_xcode_dir '/Applications/Xcode_16*.app')"
            if [[ -n "$CANDIDATE" ]]; then
                export DEVELOPER_DIR="$CANDIDATE"
            else
                echo "ERROR: XCODE_MODE=legacy16 requested, but no /Applications/Xcode_16*.app found on this runner." | tee -a "$OUT_DIR/logs/toolchain.txt"
                exit 1
            fi
            ;;
        ios26)
            CANDIDATE="$(select_xcode_dir '/Applications/Xcode_26*.app')"
            if [[ -n "$CANDIDATE" ]]; then
                export DEVELOPER_DIR="$CANDIDATE"
            fi
            ;;
        auto)
            CANDIDATE="$(select_xcode_dir '/Applications/Xcode_26*.app')"
            if [[ -n "$CANDIDATE" ]]; then
                export DEVELOPER_DIR="$CANDIDATE"
            fi
            ;;
        *)
            echo "ERROR: Unsupported XCODE_MODE='$XCODE_MODE' (expected auto, ios26, or legacy16)." | tee -a "$OUT_DIR/logs/toolchain.txt"
            exit 1
            ;;
    esac
fi

echo "=== Selected Toolchain (XCODE_MODE=$XCODE_MODE) ===" | tee -a "$OUT_DIR/logs/toolchain.txt"
xcodebuild -version | tee -a "$OUT_DIR/logs/toolchain.txt"
IPHONEOS_SDK="$(xcrun --sdk iphoneos --show-sdk-version)"
SIM_SDK="$(xcrun --sdk iphonesimulator --show-sdk-version)"
echo "iphoneos SDK: $IPHONEOS_SDK" | tee -a "$OUT_DIR/logs/toolchain.txt"
echo "iphonesimulator SDK: $SIM_SDK" | tee -a "$OUT_DIR/logs/toolchain.txt"
echo "=== Available iOS Simulator Runtimes ===" | tee -a "$OUT_DIR/logs/toolchain.txt"
xcrun simctl list runtimes iOS | tee -a "$OUT_DIR/logs/toolchain.txt" || true

SIM_MAJOR="${SIM_SDK%%.*}"
if [[ "$XCODE_MODE" == "ios26" && "$SIM_MAJOR" -lt 26 ]]; then
    echo "ERROR: XCODE_MODE=ios26 requires iOS 26+ SDK, but active SDK is $SIM_SDK." | tee -a "$OUT_DIR/logs/toolchain.txt"
    exit 1
fi
if [[ "$XCODE_MODE" == "legacy16" && "$SIM_MAJOR" -ge 26 ]]; then
    echo "ERROR: XCODE_MODE=legacy16 requires Pre-iOS 26 SDK, but active SDK is $SIM_SDK." | tee -a "$OUT_DIR/logs/toolchain.txt"
    exit 1
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
cp -R Sources UITests Info.plist project.rb "$WORK_DIR/"
cd "$WORK_DIR"

if ! ruby -rxcodeproj -e 'exit' 2>/dev/null; then
    gem install --user-install --no-document xcodeproj -v 1.27.0
fi
ruby project.rb

echo "=== L2.1 Strict arm64-apple-ios16.0 Typecheck ==="
xcrun --sdk iphoneos swiftc -swift-version 5 -target arm64-apple-ios16.0 -parse-as-library -typecheck Sources/*.swift \
    > "$OUT_DIR/logs/typecheck.log" 2>&1
echo "L2.1 typecheck PASS"

echo "=== L2.2 Simulator Build ==="
xcodebuild -project UIKitBenchmark.xcodeproj -scheme UIKitBenchmark -configuration Debug \
    -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$WORK_DIR/Derived" COMPILER_INDEX_STORE_ENABLE=NO build \
    > "$OUT_DIR/logs/build.log" 2>&1
echo "L2.2 build PASS"

# Select up to 2 distinct iPhone screen-size classes from the available Simulator Runtime matching SIM_SDK.
# Uses Bash 3.2 compatible while-read loop (no mapfile) and reads simctl JSON from file (heredoc owns stdin).
DEVICES_FILE="$WORK_DIR/devices.txt"
SIMCTL_JSON="$WORK_DIR/simctl-devices.json"
xcrun simctl list devices available -j > "$SIMCTL_JSON"
python3 - "$SIM_SDK" "$SIMCTL_JSON" > "$DEVICES_FILE" <<'PY'
import json
import re
import sys

sdk_parts = [int(x) for x in sys.argv[1].split(".")[:2]]
sim_major, sim_minor = sdk_parts[0], (sdk_parts[1] if len(sdk_parts) > 1 else 0)
with open(sys.argv[2], "r", encoding="utf-8") as fh:
    data = json.load(fh)
devices_by_runtime = data.get("devices", {})

def parse_ios_version(key: str):
    m = re.search(r"iOS-(\d+)-(\d+)", key)
    if not m:
        return None
    return (int(m.group(1)), int(m.group(2)))

matching_keys = []
for k, devs in devices_by_runtime.items():
    ver = parse_ios_version(k)
    if ver and ver[0] == sim_major and any(d.get("isAvailable") and d.get("name", "").startswith("iPhone") for d in devs):
        exact = 1 if ver == (sim_major, sim_minor) else 0
        not_newer = 1 if ver[1] <= sim_minor else 0
        matching_keys.append((exact, not_newer, ver, k))

if not matching_keys:
    sys.stderr.write(f"ERROR: No available iOS {sim_major}.x Simulator runtime matches active SDK {sys.argv[1]}.\n")
    sys.exit(2)

matching_keys.sort(reverse=True)
chosen_runtime_key = matching_keys[0][3]
phones = [d for d in devices_by_runtime[chosen_runtime_key] if d.get("isAvailable") and d.get("name", "").startswith("iPhone")]

primary_prefs = ["iPhone 17 Pro", "iPhone 16 Pro", "iPhone 16", "iPhone 15 Pro"]
secondary_prefs = ["iPhone SE (3rd generation)", "iPhone 16e", "iPhone 17 Pro Max", "iPhone 16 Pro Max", "iPhone 15 Plus"]

chosen = []
for prefs in (primary_prefs, secondary_prefs):
    for name in prefs:
        match = next((d for d in phones if d["name"] == name and d["udid"] not in [c["udid"] for c in chosen]), None)
        if match:
            chosen.append(match)
            break

if not chosen and phones:
    chosen.append(phones[0])
if len(chosen) == 1 and len(phones) > 1:
    fallback = next((d for d in phones if d["udid"] != chosen[0]["udid"]), None)
    if fallback:
        chosen.append(fallback)

for d in chosen:
    print(f"{d['udid']}|{d['name']}|{chosen_runtime_key}")
PY

DEVICES=()
while IFS= read -r line; do
    [[ -n "$line" ]] && DEVICES+=("$line")
done < "$DEVICES_FILE"

if [[ "${#DEVICES[@]}" -eq 0 ]]; then
    echo "ERROR: No simulator devices selected."
    exit 1
fi

PRIMARY_ENTRY="${DEVICES[0]}"
PRIMARY_UDID="${PRIMARY_ENTRY%%|*}"
REST="${PRIMARY_ENTRY#*|}"
PRIMARY_NAME="${REST%%|*}"
PRIMARY_RUNTIME="${REST#*|}"

echo "=== L3.1 XCUITest (Standard Dynamic Type) on $PRIMARY_NAME ($PRIMARY_RUNTIME) ==="
xcrun simctl bootstatus "$PRIMARY_UDID" -b > /dev/null
xcrun simctl ui "$PRIMARY_UDID" appearance light
xcrun simctl ui "$PRIMARY_UDID" content_size large
# Ad-hoc simulator signing is used automatically; do NOT force CODE_SIGNING_ALLOWED=NO on UI test bundles.
xcodebuild test -project UIKitBenchmark.xcodeproj -scheme UIKitBenchmark -sdk iphonesimulator \
    -destination "platform=iOS Simulator,id=$PRIMARY_UDID" -derivedDataPath "$WORK_DIR/Derived" \
    -parallel-testing-enabled NO \
    -skip-testing:UIKitBenchmarkUITests/BenchmarkUITests/testSuiteD_DynamicTypeAccessibilityReflow \
    > "$OUT_DIR/logs/xcuitest.log" 2>&1
echo "L3.1 Standard XCUITest PASS"

echo "=== L3.2 XCUITest (Dynamic Type AX) on $PRIMARY_NAME ==="
xcrun simctl ui "$PRIMARY_UDID" content_size accessibility-extra-large
xcodebuild test-without-building -project UIKitBenchmark.xcodeproj -scheme UIKitBenchmark -sdk iphonesimulator \
    -destination "platform=iOS Simulator,id=$PRIMARY_UDID" -derivedDataPath "$WORK_DIR/Derived" \
    -parallel-testing-enabled NO \
    -only-testing:UIKitBenchmarkUITests/BenchmarkUITests/testSuiteD_DynamicTypeAccessibilityReflow \
    > "$OUT_DIR/logs/xcuitest-ax.log" 2>&1
xcrun simctl ui "$PRIMARY_UDID" content_size large
echo "L3.2 Dynamic Type AX XCUITest PASS"

APP_BUNDLE="$WORK_DIR/Derived/Build/Products/Debug-iphonesimulator/UIKitBenchmark.app"
BUNDLE_ID="org.example.arca.uikitbenchmark"
TAB_NAMES=("suiteA-glass" "suiteB-components" "suiteC-motion" "suiteD-visual")

echo "=== L3.3 Multi-Device, Light/Dark & Dynamic Type AX Screenshot Capture ==="
EXPECTED_LIST="$OUT_DIR/expected-screens.txt"
: > "$EXPECTED_LIST"

for entry in "${DEVICES[@]}"; do
    UDID="${entry%%|*}"
    REST="${entry#*|}"
    NAME="${REST%%|*}"
    SAFE_NAME="$(echo "$NAME" | tr ' ()' '---' | tr -s '-' | sed 's/-$//')"

    xcrun simctl bootstatus "$UDID" -b > /dev/null
    xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 || true
    xcrun simctl install "$UDID" "$APP_BUNDLE"
    xcrun simctl ui "$UDID" content_size large

    for mode in light dark; do
        xcrun simctl ui "$UDID" appearance "$mode"
        for tab_idx in 0 1 2 3; do
            fname="${SAFE_NAME}-${TAB_NAMES[$tab_idx]}-${mode}.png"
            echo "$fname" >> "$EXPECTED_LIST"
            xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
            xcrun simctl launch "$UDID" "$BUNDLE_ID" -benchmark-tab "$tab_idx" > /dev/null
            sleep 2
            xcrun simctl io "$UDID" screenshot "$OUT_DIR/screens/$fname" > /dev/null 2>&1
        done
    done

    # Dynamic Type AX capture on Suite B (lists) and Suite D (typography & adaptive reflow)
    xcrun simctl ui "$UDID" appearance light
    xcrun simctl ui "$UDID" content_size accessibility-extra-large
    for tab_idx in 1 3; do
        fname="${SAFE_NAME}-${TAB_NAMES[$tab_idx]}-light-ax.png"
        echo "$fname" >> "$EXPECTED_LIST"
        xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
        xcrun simctl launch "$UDID" "$BUNDLE_ID" -benchmark-tab "$tab_idx" > /dev/null
        sleep 2
        xcrun simctl io "$UDID" screenshot "$OUT_DIR/screens/$fname" > /dev/null 2>&1
    done
    xcrun simctl ui "$UDID" content_size large
    xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
done

echo "=== L3.4 Visual Integrity & Regression Signal Check ==="
python3 "$ROOT_DIR/visual_check.py" "$OUT_DIR" \
    --expected-list "$EXPECTED_LIST" \
    --sdk-version "$SIM_SDK" \
    --xcode-mode "$XCODE_MODE"

echo "Completed macOS/Simulator benchmark verification. Artifacts in $OUT_DIR"
