#!/usr/bin/env bash
# Shared helpers. Every timestamp comes from the runner clock (date +%s.%N).
set -euo pipefail
: "${NS:=agents}"
: "${IMG:?source env.sh first}"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
RESULTS=${RESULTS:-$ROOT/results}
mkdir -p "$RESULTS"
K="kubectl -n $NS"

now() { date +%s.%N; }
dt() { python3 -c 'import sys; print(f"{float(sys.argv[2]) - float(sys.argv[1]):.3f}")' "$1" "$2"; }
render() { python3 "$ROOT/tools/render.py" "$@"; }
log() { echo "[$(date +%H:%M:%S)] $*" >&2; }

csv_header() {  # csv_header <file> <header>
  [[ -s "$1" ]] || echo "$2" > "$1"
}

# The Sandbox controller names the pod after the sandbox; read it through the selector to be safe.
pod_of_sandbox() {
  local sel
  sel=$($K get sandbox "$1" -o jsonpath='{.status.selector}')
  $K get pod -l "$sel" -o jsonpath='{.items[0].metadata.name}'
}

node_of_pod() { $K get pod "$1" -o jsonpath='{.spec.nodeName}'; }

wait_sandbox_ready() { $K wait "sandbox/$1" --for=condition=Ready --timeout="${2:-300s}" >/dev/null; }
wait_claim_ready() { $K wait "sandboxclaim/$1" --for=condition=Ready --timeout="${2:-300s}" >/dev/null; }
claim_sandbox() { $K get sandboxclaim "$1" -o jsonpath='{.status.sandbox.name}'; }

agent_state() {  # agent_state <pod>: the agent's / endpoint, read from inside the pod
  $K exec "$1" -c agent -- python3 -c \
    "import urllib.request;print(urllib.request.urlopen('http://127.0.0.1:8000/',timeout=2).read().decode())"
}

# First successful / call, polled every 100 ms. Includes kubectl exec overhead (same for every runtime).
first_state() {
  local pod=$1 end=$(( $(date +%s) + ${2:-120} ))
  while (( $(date +%s) < end )); do
    if agent_state "$pod" >/dev/null 2>&1; then now; return 0; fi
    sleep 0.1
  done
  echo NA
}

wait_pool_ready() {  # wait_pool_ready <pool> <n>
  local end=$(( $(date +%s) + ${3:-600} ))
  while (( $(date +%s) < end )); do
    [[ "$($K get sandboxwarmpool "$1" -o jsonpath='{.status.readyReplicas}')" == "$2" ]] && return 0
    sleep 1
  done
  log "pool $1 never reached $2 ready"; return 1
}

ensure_pool() {  # ensure_pool <pool> <template> <replicas>
  render warmpool "$1" "$2" "$3" | kubectl apply -f - >/dev/null
  wait_pool_ready "$1" "$3"
}

# Sum of CPU (m) and memory (MiB) requests of every non-terminated pod on a node.
node_requests() {
  kubectl get pods -A --field-selector "spec.nodeName=$1,status.phase!=Succeeded,status.phase!=Failed" -o json \
  | python3 -c '
import json, sys
def cpu(v): return float(v[:-1]) if v.endswith("m") else float(v) * 1000
def mem(v):
    u = {"Ki": 1/1024, "Mi": 1, "Gi": 1024, "K": 1/1048.576, "M": 1/1.048576, "G": 953.674}
    for s, f in u.items():
        if v.endswith(s): return float(v[:-len(s)]) * f
    return float(v) / 1048576
c = m = 0.0
for p in json.load(sys.stdin)["items"]:
    for ctr in p["spec"]["containers"]:
        r = ctr.get("resources", {}).get("requests", {})
        c += cpu(r.get("cpu", "0m")); m += mem(r.get("memory", "0"))
    o = p["spec"].get("overhead") or {}
    c += cpu(o.get("cpu", "0m")); m += mem(o.get("memory", "0"))
print(f"{c:.0f} {m:.0f}")'
}

top_node() {  # prints "<cpu_m> <mem_mib>"
  kubectl top node "$1" --no-headers | awk '{c=$2; m=$4; sub("m","",c); sub("Mi","",m); print c, m}'
}

nodes_fingerprint() { kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' | sort | md5sum | cut -c1-12; }

assert_nodes_unchanged() {  # assert_nodes_unchanged <fingerprint-before>
  local after; after=$(nodes_fingerprint)
  if [[ "$after" != "$1" ]]; then
    echo "$(date -u +%FT%TZ) node set changed during $(basename "$0") ($1 -> $after); discard this round" >> "$RESULTS/notes.md"
    log "NODE SET CHANGED: round invalid, see results/notes.md"; return 1
  fi
}

delete_sandbox() {
  local pod; pod=$(pod_of_sandbox "$1" 2>/dev/null || true)
  $K delete sandbox "$1" --ignore-not-found --wait=true >/dev/null
  [[ -n "$pod" ]] && $K wait "pod/$pod" --for=delete --timeout=180s >/dev/null 2>&1 || true
}

stub_events() { $K logs deploy/mcp-stub --since="${1:-20m}"; }

# First stub TOOL line for <agent> after <ts>.
first_tool_after() {
  python3 -c '
import json, sys
agent, t = sys.argv[1], float(sys.argv[2])
best = None
for line in sys.stdin:
    try: e = json.loads(line)
    except ValueError: continue
    if e.get("event") == "TOOL" and e.get("agent") == agent and e["ts"] > t:
        best = e["ts"] if best is None else min(best, e["ts"])
print(f"{best:.3f}" if best else "NA")' "$1" "$2"
}

# First agent log event <name> after <ts>, read from the agent pod's own logs.
first_agent_event_after() {  # <pod> <event> <ts>
  $K logs "$1" -c agent 2>/dev/null | python3 -c '
import json, sys
ev, t = sys.argv[1], float(sys.argv[2])
for line in sys.stdin:
    try: e = json.loads(line)
    except ValueError: continue
    if e.get("event") == ev and e["ts"] > t:
        print("%.3f" % e["ts"]); break
else:
    print("NA")' "$2" "$3"
}
