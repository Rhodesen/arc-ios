"""Run the pinned authentication policy tests with an ephemeral untrusted localhost TLS server."""
import os
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile
import threading

base = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory() as scratch:
    root = Path(scratch)
    package = root / "check"
    subprocess.run([sys.executable, base / "prepare.py", Path(sys.argv[1]).resolve(), package], check=True)
    cmd = ["cargo", "test", "--locked", "--offline", "--lib"]
    subprocess.run(cmd + ["--no-run"], cwd=package, check=True)
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                    "-subj", "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1",
                    "-keyout", "temp.key", "-out", "temp.crt"], cwd=root, check=True,
                   stderr=subprocess.DEVNULL)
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
                    print("TLS observation", err.reason)
                    if err.reason in {"TLSV1_ALERT_UNKNOWN_CA", "SSLV3_ALERT_BAD_CERTIFICATE", "SSLV3_ALERT_CERTIFICATE_UNKNOWN"}:
                        rejected.set()
        thread = threading.Thread(target=accept, daemon=True)
        thread.start()
        env = dict(os.environ, ARCA_TEST_PORT=str(listener.getsockname()[1]), DEBUG_SENSITIVE="1")
        subprocess.run(cmd, cwd=package, env=env, check=True)
        thread.join(timeout=5)
        if not rejected.is_set():
            raise RuntimeError("No TLS rejection alert observed")
        print("Untrusted localhost TLS handshake rejected before HTTP")
