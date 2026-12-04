"""Stub MCP server: /stream holds a long-lived connection per agent, /tool answers a tool call.

Logs one JSON object per line (STREAM_OPEN, STREAM_CLOSED, TOOL) so tests can time reconnects
and the first tool call after a resume.
"""
import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse


def log(event, **kw):
    print(json.dumps({"event": event, "ts": time.time(), **kw}), flush=True)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def do_GET(self):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        agent = q.get("agent", ["?"])[0]
        if u.path == "/stream":
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            log("STREAM_OPEN", agent=agent)
            try:
                while True:
                    self.wfile.write(b"ping\n")
                    self.wfile.flush()
                    time.sleep(1)
            except Exception:  # noqa: BLE001
                log("STREAM_CLOSED", agent=agent)
        elif u.path == "/tool":
            log("TOOL", agent=agent, counter=q.get("counter", ["?"])[0])
            b = b'{"ok":true}'
            self.send_response(200)
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)
        elif u.path == "/healthz":
            self.send_response(200)
            self.end_headers()
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
