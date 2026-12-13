"""Run a bounded synthetic service on localhost, never on a LAN interface."""
import os
import plistlib
import select
import socket
import struct
import subprocess
import threading
import time

def frame(data):
    return struct.pack(">I", len(data)) + data

def serve(listener):
    valid = frame(plistlib.dumps({"Type": "com.apple.mobile.lockdown"}))
    binary = frame(plistlib.dumps({"Request": "QueryType", "Type": "com.apple.mobile.lockdown"}, fmt=plistlib.FMT_BINARY))
    replies = ["greeting", "early", "eof", frame(plistlib.dumps({"Error": "InvalidHostID"})), "reset", valid[:2], valid, binary, frame(b"HTTP/1.1 200"), struct.pack(">I", 65537), valid[:9], None, None]
    for index, reply in enumerate(replies):
        with listener.accept()[0] as client:
            if index == len(replies) - 1:
                listener.close()  # Stop accepting before the last client cancels.
            client.settimeout(2)
            if reply == "greeting":
                client.sendall(valid)
                continue
            if reply == "early":
                continue
            with client.makefile("rb") as reader:
                size, = struct.unpack(">I", reader.read(4))
                assert 0 < size <= 4096
                body = reader.read(size)
                assert len(body) == size and body.startswith(b"<?xml")
                assert plistlib.loads(body) == {"Request": "QueryType", "Label": "TransportLab"}
                if reply == valid:
                    # An early FIN or extra request bytes make this socket readable.
                    assert not select.select([client], [], [], 0.03)[0]
                if reply == "eof":
                    continue
                if reply == "reset":
                    client.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                    continue
                if reply is None:
                    assert reader.read(1) == b""
                else:
                    client.sendall(reply[:2])
                    time.sleep(0.01)
                    client.sendall(reply[2:9])
                    if len(reply) > 9:
                        time.sleep(0.01)
                        client.sendall(reply[9:])
    listener.close()

subprocess.run(["swift", "build", "--build-tests", "-j", "3"], check=True)
with socket.socket() as listener:
    listener.bind(("127.0.0.1", 0))
    listener.listen(1)
    listener.settimeout(10)
    errors = []
    threading.excepthook = lambda event: errors.append(event.exc_type)
    thread = threading.Thread(target=serve, args=(listener,), daemon=True)
    thread.start()
    subprocess.run(["swift", "test", "--skip-build"], check=True, timeout=20,
                   env=dict(os.environ, LAB_FIXTURE=str(listener.getsockname()[1])))
    thread.join(2)
    assert not errors and not thread.is_alive()
