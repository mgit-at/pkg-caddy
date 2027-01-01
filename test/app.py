"""A small web program on a Unix socket: app.py SOCKET. It answers with what it was asked."""

import http.server
import os
import socketserver
import sys


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = f"{self.path} {self.headers['Host']} {self.headers['X-Forwarded-For']}".encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    # There is no address on a Unix socket.
    def address_string(self):
        return "socket"


with socketserver.UnixStreamServer(sys.argv[1], Handler) as server:
    os.chmod(sys.argv[1], 0o666)
    server.serve_forever()
