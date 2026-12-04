"""Toy agent for the lab: a loop with in-memory state, scratch files and a live MCP connection.

GET / on :8000 returns the agent's state as JSON. Logs are one JSON object per line.
"""
import http.client
import json
import os
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NAME = os.environ.get("POD_NAME", "unknown")
MODE = os.environ.get("AGENT_MODE", "idle")  # idle | active
MCP_HOST = os.environ.get("MCP_HOST", "mcp-stub.agents.svc.cluster.local")
MCP_PORT = int(os.environ.get("MCP_PORT", "8080"))
WORK = os.environ.get("WORKSPACE", "/workspace")
os.makedirs(f"{WORK}/scratch", exist_ok=True)

state = {
    "boot_id": str(uuid.uuid4()), "started": time.time(), "counter": 0,
    "transcript_bytes": 0, "mcp_connected": False, "mcp_disconnects": 0,
    "mcp_reconnects": 0, "last_tool_ok": None, "resume_events": [],
}
transcript = []
with open(f"{WORK}/boot_id", "w") as f:
    f.write(state["boot_id"])


def log(event, **kw):
    print(json.dumps({"event": event, "pod": NAME, "ts": time.time(), **kw}), flush=True)


def turns():
    last = time.time()
    while True:
        time.sleep(1)
        now = time.time()
        if now - last > 5:  # wall clock jumped: the process was frozen (suspended) and restored
            state["resume_events"].append({"gap_s": round(now - last, 3), "ts": now})
            log("RESUME_DETECTED", gap_s=round(now - last, 3), counter=state["counter"])
        last = now
        state["counter"] += 1
        if MODE == "active":
            if state["transcript_bytes"] < 16 * 1024 * 1024:
                transcript.append("x" * 4096)
                state["transcript_bytes"] += 4096
            if state["counter"] % 10 == 0:
                with open(f"{WORK}/scratch/turn-{state['counter']}.txt", "w") as f:
                    f.write(str(now))


def mcp_stream():
    while True:
        try:
            c = http.client.HTTPConnection(MCP_HOST, MCP_PORT, timeout=10)
            c.request("GET", f"/stream?agent={NAME}")
            r = c.getresponse()
            if state["mcp_disconnects"] > 0:
                state["mcp_reconnects"] += 1
                log("MCP_RECONNECTED")
            state["mcp_connected"] = True
            while True:
                if not r.readline():
                    raise ConnectionError("stream closed")
        except Exception as e:  # noqa: BLE001
            if state["mcp_connected"]:
                state["mcp_disconnects"] += 1
                log("MCP_DISCONNECTED", err=str(e)[:120])
            state["mcp_connected"] = False
            time.sleep(0.1)


def tool_calls():
    while MODE == "active":
        try:
            c = http.client.HTTPConnection(MCP_HOST, MCP_PORT, timeout=2)
            c.request("GET", f"/tool?agent={NAME}&counter={state['counter']}")
            if c.getresponse().status == 200:
                state["last_tool_ok"] = time.time()
        except Exception as e:  # noqa: BLE001
            log("TOOL_FAIL", err=str(e)[:120])
        time.sleep(0.5)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        with open(f"{WORK}/boot_id") as f:
            on_disk = f.read()
        body = dict(state, pod=NAME, mode=MODE, files=len(os.listdir(f"{WORK}/scratch")),
                    boot_id_on_disk=on_disk)
        b = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def log_message(self, *args):
        pass


for fn in (turns, mcp_stream, tool_calls):
    threading.Thread(target=fn, daemon=True).start()
log("AGENT_START", mode=MODE, boot_id=state["boot_id"])
ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
