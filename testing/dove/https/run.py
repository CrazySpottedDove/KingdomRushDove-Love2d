"""Run the embedded HTTP backend against a temporary loopback server."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import subprocess
import sys
from threading import Thread
import time


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        data = self.rfile.read(int(self.headers["Content-Length"]))
        self.send_response(200 if data == b"a\0b" * 50000 else 400)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"ok")

    def do_GET(self):
        part = self.headers.get("Range") == "bytes=2-5"
        self.send_response(206 if part else 200)
        if part:
            self.send_header("Content-Range", "bytes 2-5/10")
        data = b"cdef" if part else b"abcdefghij"
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.path == "/slow":
            try:
                for byte in data:
                    self.wfile.write(bytes([byte]))
                    time.sleep(0.04)
            except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
                pass  # Expected when the client cancels the transfer.
        else:
            self.wfile.write(data)


with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_port}/"
    env = dict(os.environ, DOVE_LOCAL_TEST_URL=url, NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
    try:
        subprocess.run([sys.argv[1], Path(__file__).resolve().parent], env=env, timeout=15, check=True)
    finally:
        server.shutdown()
