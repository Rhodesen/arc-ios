#!/usr/bin/env bash
set -euo pipefail

# Runs real Rust offline tests against BOTH:
#   1. Frozen Core Engine (generate.py only): full P04/P05/D13 unit tests incl. untrusted TLS rejection.
#   2. Patched Production P06 Engine (generate.py + ArcaApp/Engine/patch_engine.py):
#      - Compiles & runs `arca_rp` unit tests (includes `p06_install.rs` + idevice P06 features).
#      - Compiles & runs FULL root patched `cargo test --offline --lib` (including untrusted localhost TLS rejection).

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ISIDELOAD_DIR="${1:-${ISIDELOAD_SOURCE_DIR:-}}"
if [[ -z "$ISIDELOAD_DIR" || ! -d "$ISIDELOAD_DIR/.git" ]]; then
    echo "ERROR: Pass path to pinned nab138/isideload (aa13fece) checkout as arg 1 or ISIDELOAD_SOURCE_DIR." >&2
    exit 1
fi

WORK_BASE="${RUNNER_TEMP:-$(mktemp -d "${TMPDIR:-/tmp}/arca-rust-gate.XXXXXX")}"
FROZEN_DIR="$WORK_BASE/engine-frozen"
PATCHED_DIR="$WORK_BASE/engine-patched"
rm -rf "$FROZEN_DIR" "$PATCHED_DIR"

run_root_lib_tests_with_tls() {
    local engine_dir="$1"
    local label="$2"
    local lock_flag="${3:-}"
    (
        cd "$engine_dir"
        python3 - "$label" "$lock_flag" <<'PY'
import os, shutil, socket, ssl, subprocess, sys, tempfile, threading
from pathlib import Path

label = sys.argv[1]
lock_flag = sys.argv[2]
cmd = ["cargo", "test"]
if lock_flag:
    cmd.append(lock_flag)
cmd += ["--offline", "--lib"]

subprocess.run(cmd + ["--no-run"], check=True)
with tempfile.TemporaryDirectory() as scratch:
    root = Path(scratch)
    openssl_bin = "openssl"
    brew_bin = shutil.which("brew") or ("/opt/homebrew/bin/brew" if Path("/opt/homebrew/bin/brew").is_file() else None)
    if brew_bin:
        brew = subprocess.run([brew_bin, "--prefix", "openssl@3"], capture_output=True, text=True)
        if brew.returncode == 0:
            cand = Path(brew.stdout.strip()) / "bin" / "openssl"
            if cand.is_file():
                openssl_bin = str(cand)
    cfg = root / "san.cnf"
    cfg.write_text(
        "[req]\ndistinguished_name=dn\nx509_extensions=v3\nprompt=no\n"
        "[dn]\nCN=localhost\n"
        "[v3]\nsubjectAltName=IP:127.0.0.1\n"
    )
    subprocess.run(
        [openssl_bin, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
         "-config", str(cfg), "-extensions", "v3",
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
        t = threading.Thread(target=accept, daemon=True)
        t.start()
        env = dict(os.environ, ARCA_TEST_PORT=str(listener.getsockname()[1]), DEBUG_SENSITIVE="1")
        subprocess.run(cmd, env=env, check=True)
        t.join(timeout=5)
        if not rejected.is_set():
            raise RuntimeError(f"{label}: No TLS rejection alert observed")
        print(f"{label} untrusted localhost TLS rejection: PASS")
PY
    )
}

echo "=== [Rust Gate 1/2] Frozen Core Engine (generate.py): D13 RP + P05 UDID + P04/P05 Auth/Portal ==="
python3 "$REPO_ROOT/Research/SigningLab/generate.py" "$ISIDELOAD_DIR" "$FROZEN_DIR"
(
    cd "$FROZEN_DIR"
    cargo fetch --quiet
    cargo test --locked --offline -p arca_rp --lib
)
run_root_lib_tests_with_tls "$FROZEN_DIR" "Frozen Core" "--locked"

echo "=== [Rust Gate 2/2] Patched Production P06 Engine (generate.py + patch_engine.py) ==="
python3 "$REPO_ROOT/Research/SigningLab/generate.py" "$ISIDELOAD_DIR" "$PATCHED_DIR"
python3 "$REPO_ROOT/ArcaApp/Engine/patch_engine.py" "$PATCHED_DIR"
(
    cd "$PATCHED_DIR"
    cargo fetch --quiet
    cargo test --offline -p arca_rp --lib
)
run_root_lib_tests_with_tls "$PATCHED_DIR" "Patched P06 Engine" ""

echo "=== Rust Gate (Frozen + Patched P06 Engine) Complete ==="
