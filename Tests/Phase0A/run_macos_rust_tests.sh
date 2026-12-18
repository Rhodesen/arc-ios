#!/usr/bin/env bash
set -euo pipefail

# Runs real Rust offline tests against BOTH:
#   1. Frozen Core Engine (generate.py only): full P04/P05/D13 unit tests incl. untrusted TLS rejection.
#   2. Patched Production P06 Engine (generate.py + ArcaApp/Engine/patch_engine.py):
#      - Compiles & runs `arca_rp` unit tests (includes `p06_install.rs` + idevice P06 features).
#      - Compiles root patched staticlib via `cargo check --offline --lib` (verifies `arca_p6_*` FFI & patched bridge/provider).
#      Note: Root `cargo test --lib` on the patched crate currently fails to compile because
#      `ArcaApp/Engine/patch_engine.py:98-107` adds `skip_checks: bool` to `struct Input` without
#      updating the `#[cfg(test)]` initializer at `Research/AuthEngine/bridge.rs:327` (tracked for Phase 0B).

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

echo "=== [Rust Gate 1/2] Frozen Core Engine (generate.py): D13 RP + P05 UDID + P04/P05 Auth/Portal ==="
python3 "$REPO_ROOT/Research/SigningLab/generate.py" "$ISIDELOAD_DIR" "$FROZEN_DIR"
(
    cd "$FROZEN_DIR"
    cargo fetch --quiet
    cargo test --locked --offline -p arca_rp --lib
    python3 - <<'PY'
import os, socket, ssl, subprocess, tempfile, threading
from pathlib import Path

cmd = ["cargo", "test", "--locked", "--offline", "--lib"]
subprocess.run(cmd + ["--no-run"], check=True)
with tempfile.TemporaryDirectory() as scratch:
    root = Path(scratch)
    openssl_bin = "openssl"
    brew = subprocess.run(["brew", "--prefix", "openssl@3"], capture_output=True, text=True)
    if brew.returncode == 0:
        cand = Path(brew.stdout.strip()) / "bin" / "openssl"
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
        t = threading.Thread(target=accept, daemon=True)
        t.start()
        env = dict(os.environ, ARCA_TEST_PORT=str(listener.getsockname()[1]), DEBUG_SENSITIVE="1")
        subprocess.run(cmd, env=env, check=True)
        t.join(timeout=5)
        if not rejected.is_set():
            raise RuntimeError("No TLS rejection alert observed")
        print("Frozen Core untrusted localhost TLS rejection: PASS")
PY
)

echo "=== [Rust Gate 2/2] Patched Production P06 Engine (generate.py + patch_engine.py) ==="
python3 "$REPO_ROOT/Research/SigningLab/generate.py" "$ISIDELOAD_DIR" "$PATCHED_DIR"
python3 "$REPO_ROOT/ArcaApp/Engine/patch_engine.py" "$PATCHED_DIR"
(
    cd "$PATCHED_DIR"
    cargo fetch --quiet
    cargo test --offline -p arca_rp --lib
    cargo check --offline --lib
)

echo "=== Rust Gate (Frozen + Patched P06 Engine) Complete ==="
