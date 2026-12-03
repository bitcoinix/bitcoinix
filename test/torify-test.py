"""Exercise the generated torify wrapper against a local SOCKS5 stub."""

import concurrent.futures
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile


def receive(conn, count):
    data = b""
    while len(data) < count:
        chunk = conn.recv(count - len(data))
        if not chunk:
            raise AssertionError("SOCKS client closed early")
        data += chunk
    return data


def serve(listener):
    with listener.accept()[0] as conn:
        conn.settimeout(10)
        version, count = receive(conn, 2)
        assert version == 5
        assert 0 in receive(conn, count)
        conn.sendall(b"\x05\x00")
        # CONNECT to the IPv4 documentation address, port 8080. No external
        # connection is made: this stub serves the HTTP response itself.
        version, command, reserved, address_type = receive(conn, 4)
        assert (version, command, reserved) == (5, 1, 0)
        if address_type == 3:
            # torsocks sends numeric IPs as names for Tor's SafeSocks mode.
            destination = receive(conn, receive(conn, 1)[0]).decode("ascii")
        else:
            assert address_type == 1
            destination = socket.inet_ntoa(receive(conn, 4))
        assert destination == "192.0.2.1"
        assert receive(conn, 2) == b"\x1f\x90"
        conn.sendall(b"\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x00")
        request = b""
        while b"\r\n\r\n" not in request:
            request += receive(conn, 1)
        assert request.startswith(b"GET / HTTP/1.1\r\n")
        conn.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")


with tempfile.TemporaryDirectory() as tmp, socket.socket() as listener:
    listener.settimeout(10)
    # Match customTorClient in configuration.nix. Both differ from Tor defaults.
    listener.bind(("127.0.0.2", 19150))
    listener.listen(1)
    env = {k: v for k, v in os.environ.items() if not k.startswith("TORSOCKS_")}
    conf = Path(tmp) / "torsocks.conf"
    conf.write_text("TorAddress 127.0.0.1\nTorPort 9050\n")
    env["TORSOCKS_CONF_FILE"] = str(conf)
    with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
        server = pool.submit(serve, listener)
        result = subprocess.run(
            [sys.argv[1], sys.argv[2], "--silent", "--show-error", "--noproxy", "*",
             "--max-time", "5", "http://192.0.2.1:8080/"],
            env=env, capture_output=True, text=True, timeout=10,
        )
        server.result(timeout=10)
        assert result.returncode == 0, (result.returncode, result.stdout, result.stderr)
        assert result.stdout == "ok", result.stdout
print("torify reached the configured IPv4 SOCKS address and port")
