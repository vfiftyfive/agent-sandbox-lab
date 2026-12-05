# Shared harness functions. Source from test scripts: `source "$(dirname "$0")/lib.sh"`.
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/env.sh"
SCRIPTS=${LAB_DIR}/scripts
U="python3 ${SCRIPTS}/util.py"
R="python3 ${SCRIPTS}/render.py"
STATE_PY="import urllib.request;print(urllib.request.urlopen('http://127.0.0.1:8000/').read().decode())"

now() { date +%s.%N; }
sub() { $U sub "$1" "$2"; }           # $2 - $1
k() { kubectl -n "$NS" "$@"; }
log() { echo "[$(date -u +%H:%M:%S)] $*" >&2; }

csv_init() { [[ -s $1 ]] || echo "$2" > "$1"; }

# Pod of a sandbox via .status.selector.
pod_of_sandbox() {
  local sb=$1 sel pod i
  for i in $(seq 1 100); do
    sel=$(k get sandbox "$sb" -o jsonpath='{.status.selector}' 2>/dev/null || true)
    if [[ -n $sel ]]; then
      pod=$(k get pod -l "$sel" -o json 2>/dev/null | jq -r '.items[] | select(.metadata.deletionTimestamp == null) | .metadata.name' | head -1)
      [[ -n $pod ]] && { echo "$pod"; return 0; }
    fi
    sleep 0.2
  done
  return 1
}

# first_state: first successful GET / through kubectl exec, 100 ms polling loop.
poll_state() {
  local pod=$1 out=$2 deadline=$(( $(date +%s) + ${3:-300} ))
  while :; do
    if k exec "$pod" -c agent -- python3 -c "$STATE_PY" > "$out" 2>/dev/null && [[ -s $out ]]; then return 0; fi
    (( $(date +%s) > deadline )) && return 1
    sleep 0.1
  done
}
get_state() { k exec "$1" -c agent -- python3 -c "$STATE_PY" > "$2"; }

node_of() { k get pod "$1" -o jsonpath='{.spec.nodeName}'; }
node_rt() { kubectl get node "$1" -o jsonpath='{.metadata.labels.lab-runtime}'; }

# true if the kubelet reported the image as already present, false if it pulled, unknown otherwise.
cached_of() {
  local msgs
  msgs=$(k get events --field-selector "involvedObject.name=$1,reason=Pulled" -o jsonpath='{range .items[*]}{.message}{"\n"}{end}' 2>/dev/null || true)
  if grep -q "already present" <<<"$msgs"; then echo true
  elif grep -qi "pulled" <<<"$msgs"; then echo false
  else echo unknown; fi
}

wait_pod_gone() { k wait --for=delete "pod/$1" --timeout="${2:-300s}" >/dev/null 2>&1 || ! k get pod "$1" >/dev/null 2>&1; }

# Allocated requests on a node from `kubectl describe node`: prints "<cpu_m> <mem_mib>".
alloc_requests() {
  local d cpu mem
  d=$(kubectl describe node "$1")
  cpu=$(awk '/^Allocated resources:/{f=1} f && $1=="cpu"{print $2; exit}' <<<"$d")
  mem=$(awk '/^Allocated resources:/{f=1} f && $1=="memory"{print $2; exit}' <<<"$d")
  echo "$($U cpu "$cpu") $($U mem "$mem")"
}

# ---- invariants ----
nodes_fp() { kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name} {.metadata.creationTimestamp}{"\n"}{end}' | sort; }

invalidate() {
  local test=$1 round=$2 reason=$3
  echo "- $(date -u +%FT%TZ) **${test} round ${round} invalid**: ${reason}" >> "${RESULTS}/deviations.md"
  touch "${STATE}/invalid-${test}-${round}"
  log "INVALID ${test} round ${round}: ${reason}"
}

guard() {  # guard <test> <round> <begin|end>
  local fp
  fp=$(nodes_fp)
  if [[ ! -s ${STATE}/nodes-baseline.txt ]]; then echo "$fp" > "${STATE}/nodes-baseline.txt"; fi
  echo "$fp" > "${STATE}/nodes-${1}-${2}-${3}.txt"
  if [[ $fp != "$(cat "${STATE}/nodes-baseline.txt")" ]]; then
    invalidate "$1" "$2" "node set changed at ${3} of round (see state/nodes-${1}-${2}-${3}.txt)"
    return 3
  fi
  kubectl get events -A -o json | jq -r '.items[] | select(.reason|test("RegisteredNode|RemovingNode|TriggeredScaleUp|ScaleDown|NodeNotReady")) | "\(.lastTimestamp) \(.reason) \(.involvedObject.name)"' \
    > "${STATE}/scale-events-${1}-${2}-${3}.txt" || true
}

check_pool() {  # check_pool <test> <round> <pod> <runtime>
  local node rt
  node=$(node_of "$3"); rt=$(node_rt "$node")
  if [[ $rt != "$4" ]]; then invalidate "$1" "$2" "pod $3 landed on node $node (lab-runtime=$rt), expected $4"; return 3; fi
}

# ---- cleanup ----
cleanup_lab() {
  k delete sandboxclaims -l lab=agent-sandbox --wait=false >/dev/null 2>&1 || true
  k delete sandboxwarmpools -l lab=agent-sandbox --wait=false >/dev/null 2>&1 || true
  k delete sandboxes -l lab=agent-sandbox --wait=false >/dev/null 2>&1 || true
  k delete podsnapshotmanualtriggers -l lab=agent-sandbox --wait=false >/dev/null 2>&1 || true
  local i
  for i in $(seq 1 120); do
    [[ -z $(k get sandboxes -o name 2>/dev/null) && -z $(k get pods -l app=agent-sandbox-workload -o name 2>/dev/null) ]] && return 0
    sleep 5
  done
  log "cleanup: leftovers after 10 min"; k get sandboxes,pods -l app=agent-sandbox-workload >&2 || true
  return 1
}
between_rounds() { cleanup_lab; log "inter-round pause 120 s"; sleep 120; }

warmup_flag() { [[ $1 -eq 1 ]] && echo true || echo false; }

wait_pool_ready() {  # wait_pool_ready <pool> <n> [timeout]
  k wait "sandboxwarmpool/$1" --for=jsonpath='{.status.readyReplicas}'="$2" --timeout="${3:-600s}" >/dev/null
}

stub_logs() { k logs deploy/mcp-stub --since="${2:-15m}" > "$1"; }

# ---- snapshots ----
du_bytes() { gcloud storage du -s "$1" 2>/dev/null | awk '{print $1}' | head -1; }

wait_snapshot() {  # wait_snapshot <trigger> <dir> -> prints snapshot name; returns 4 on timeout
  local trig=$1 dir=$2 snap="" deadline=$(( $(date +%s) + 600 ))
  while [[ -z $snap ]]; do
    snap=$(k get podsnapshotmanualtriggers.podsnapshot.gke.io "$trig" -o jsonpath='{.status.snapshotCreated.name}' 2>/dev/null || true)
    if [[ -z $snap ]] && (( $(date +%s) > deadline )); then
      k describe podsnapshotmanualtriggers.podsnapshot.gke.io "$trig" > "${dir}/trigger-timeout.txt" 2>&1 || true
      return 4
    fi
    [[ -z $snap ]] && sleep 0.2
  done
  if ! k wait "podsnapshots.podsnapshot.gke.io/${snap}" --for=condition=Ready --timeout=600s >/dev/null; then
    k describe "podsnapshots.podsnapshot.gke.io/${snap}" > "${dir}/podsnapshot-timeout.txt" 2>&1 || true
    return 4
  fi
  echo "$snap"
}
