set -euo pipefail
repo="$PWD"
lab="$repo/Research/SigningLab"
auth="$repo/Research/AuthEngine"
rp="$repo/Research/TransportPrototype/RP"
tk="$repo/Modules/TransportKit"
cd "$RUNNER_TEMP"
git init -q zsign
git -C zsign fetch -q --depth 1 https://github.com/zhlynn/zsign.git 9299685bab7ef99827e06e5dfda93af747386590
git -C zsign checkout -q --detach FETCH_HEAD
cp -R zsign zsign-host
python3 "$lab/generate.py" source check
platform=(-swift-version 5 -target arm64-apple-ios16.0 -parse-as-library)
cd check
sources=(-import-objc-header Combined.h Lab.swift "$tk/RecordKind.swift" "$lab/AuthState.swift" "$lab/DeviceAndImport.swift" "$lab/EntitlementsAndPlan.swift" "$lab/Resources.swift" "$lab/Package.swift")
xcrun --sdk iphoneos swiftc "${platform[@]}" -typecheck "${sources[@]}"
xcrun --sdk iphoneos swiftc "${platform[@]}" -O "$lab/Probe.swift" -Xlinker -no_adhoc_codesign -o Probe
cd ..
curl --retry 1 -fsSL https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz -o openssl.tar.gz
echo '809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03  openssl.tar.gz' | shasum -a 256 -c -
tar xzf openssl.tar.gz
crypto="$RUNNER_TEMP/openssl-3.5.10"
cd "$crypto"
./Configure ios64-xcrun no-shared no-tests no-dso no-module no-asm no-apps no-filenames -miphoneos-version-min=16.0 >configure.txt
make -s -j4 build_generated libcrypto.a >make.txt
cd ../zsign
export CC=clang CXX=clang++
export FLAGS="-Os -DNDEBUG -target arm64-apple-ios16.0 -isysroot $(xcrun --sdk iphoneos --show-sdk-path) -I$crypto/include -ffile-prefix-map=$HOME=/build -ffile-prefix-map=$RUNNER_TEMP=/scratch"
bash "$lab/native.sh"
unset CC CXX FLAGS

# Run host-side zsign + P05 UDID/IPA/quota/ZIP/signing regression tests on macOS
if openssl_host=$(brew --prefix openssl@3 2>/dev/null) && [[ -d "$openssl_host/include" ]]; then
    (
        # The workflow exports an iOS deployment target for Rust. Host tests must target macOS.
        unset IPHONEOS_DEPLOYMENT_TARGET
        cd "$RUNNER_TEMP/zsign-host"
        export CC=clang CXX=clang++
        export FLAGS="-O0 -I$openssl_host/include"
        bash "$lab/native.sh"
        unset CC CXX FLAGS
        cd "$lab" && bash offline.sh "$RUNNER_TEMP/zsign-host"
    )
fi

# Run frozen D13 TransportKit XCTest regression (18/18)
(cd "$repo" && python3 Tests/local.py)

cd "$RUNNER_TEMP/check"
cargo fetch --quiet
# Run P04 auth (18/18 incl. untrusted TLS rejection) + P05 portal (1/1) + D13 RP (4/4) + P05 UDID (3/3)
python3 - <<'PY'
import os, socket, ssl, subprocess, tempfile, threading
from pathlib import Path

cmd = ["cargo", "test", "--locked", "--offline", "--lib"]
subprocess.run(cmd + ["--no-run"], check=True)
with tempfile.TemporaryDirectory() as scratch:
    root = Path(scratch)
    openssl_bin = "openssl"
    brew_openssl = subprocess.run(["brew", "--prefix", "openssl@3"], capture_output=True, text=True)
    if brew_openssl.returncode == 0:
        cand = Path(brew_openssl.stdout.strip()) / "bin" / "openssl"
        if cand.is_file():
            openssl_bin = str(cand)
    subprocess.run(
        [openssl_bin, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
         "-subj", "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1",
         "-keyout", "temp.key", "-out", "temp.crt"],
        cwd=root, check=True, stderr=subprocess.DEVNULL,
    )
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(root / "temp.crt", root / "temp.key")
    rejected = threading.Event()
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen(1)
        listener.settimeout(30)
        def accept():
            conn, _ = listener.accept()
            with conn:
                conn.settimeout(5)
                try:
                    with tls.wrap_socket(conn, server_side=True):
                        pass
                except ssl.SSLError as err:
                    if err.reason in {"TLSV1_ALERT_UNKNOWN_CA", "SSLV3_ALERT_BAD_CERTIFICATE", "SSLV3_ALERT_CERTIFICATE_UNKNOWN"}:
                        rejected.set()
        thread = threading.Thread(target=accept, daemon=True)
        thread.start()
        env = dict(os.environ, ARCA_TEST_PORT=str(listener.getsockname()[1]), DEBUG_SENSITIVE="1")
        subprocess.run(cmd, env=env, check=True)
        thread.join(timeout=5)
        if not rejected.is_set():
            raise RuntimeError("No TLS rejection alert observed")
        print("Untrusted localhost TLS handshake rejected before HTTP")
PY
cargo test --locked --offline -p arca_rp --lib
cargo metadata --locked --offline --format-version 1 --filter-platform aarch64-apple-ios >dependencies.json
python3 - "$rp/idevice.LICENSE" <<'PY'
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
export RUSTFLAGS="--remap-path-prefix=$HOME=/build --remap-path-prefix=$RUNNER_TEMP=/scratch"
export CFLAGS_aarch64_apple_ios="-ffile-prefix-map=$HOME=/build -ffile-prefix-map=$RUNNER_TEMP=/scratch"
cargo build --locked --offline --release --target aarch64-apple-ios --lib --quiet
app=Payload/ArcaAuth.app
mkdir -p "$app"
exe="$app/ArcaAuth"
xcrun --sdk iphoneos swiftc "${platform[@]}" -O -file-prefix-map "$HOME=/build" -file-prefix-map "$RUNNER_TEMP=/scratch" \
    "${sources[@]}" target/aarch64-apple-ios/release/libarca_auth_policy.a \
    ../zsign/libsign.a "$crypto/libcrypto.a" -lc++ -lz -liconv -framework UIKit -framework Security \
    -framework Network -framework UniformTypeIdentifiers -framework SystemConfiguration \
    -framework CoreFoundation -framework CFNetwork -lresolv \
    -Xlinker -dead_strip -Xlinker -no_adhoc_codesign -o "$exe"
for binary in "$exe" Probe; do
    xcrun strip -x "$binary"
    test "$(xcrun lipo -archs "$binary")" = arm64
    xcrun vtool -show-build "$binary" | grep -E 'platform IOS$'
    if codesign -d "$binary" 2>/dev/null; then exit 1; fi
done
python3 "$auth/package.py"
python3 "$lab/assemble.py"
plutil -lint "$app/Info.plist"
unzip -tq Arca-P05.ipa
shasum -a 256 Arca-P05.ipa
mv Arca-P05.ipa "$GITHUB_WORKSPACE/"
