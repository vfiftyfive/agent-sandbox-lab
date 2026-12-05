import json, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    def do_GET(self):
        u = urlparse(self.path); q = parse_qs(u.query); agent = q.get("agent", ["?"])[0]
        if u.path == "/stream":
            self.send_response(200); self.send_header("Content-Type", "text/plain"); self.end_headers()
            print(json.dumps({"event": "STREAM_OPEN", "agent": agent, "ts": time.time()}), flush=True)
            try:
                while True:
                    self.wfile.write(b"ping\n"); self.wfile.flush(); time.sleep(1)
            except Exception:
                print(json.dumps({"event": "STREAM_CLOSED", "agent": agent, "ts": time.time()}), flush=True)
        elif u.path == "/tool":
            print(json.dumps({"event": "TOOL", "agent": agent, "counter": q.get("counter", ["?"])[0],
                              "ts": time.time()}), flush=True)
            b = b'{"ok":true}'
            self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers()
            self.wfile.write(b)
        else:
            self.send_response(404); self.end_headers()
    def log_message(self, *a): pass

ThreadingHTTPServer(("0.0.0.0", 8080), H).serve_forever()
