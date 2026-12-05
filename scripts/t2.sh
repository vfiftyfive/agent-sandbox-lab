#!/usr/bin/env bash
# T2 warm pool claim. Usage: t2.sh <round> [<round> ...]
source "$(dirname "$0")/lib.sh"
CSV=${CSV:-${RESULTS}/t2.csv}
ITERS=${ITERS:-10}
POOL=pool-gvisor-idle
RAW=${RESULTS}/raw/t2; mkdir -p "$RAW"
csv_init "$CSV" "round,iter,t0,t_ready,t_state,ready_s,state_s,sandbox,warmup,pod,node,launch_type,claim_created,sandbox_created"

for round in "$@"; do
  guard t2 "$round" begin || exit 3
  $R pool "$POOL" agent-gvisor-idle 3 | k apply -f - >/dev/null
  wait_pool_ready "$POOL" 3
  for i in $(seq 1 "$ITERS"); do
    c="t2-r${round}-i${i}"
    $R claim "$c" "$POOL" t2 > "${STATE}/t2-claim.json"
    t0=$(now)
    k apply -f "${STATE}/t2-claim.json" >/dev/null
    k wait --for=condition=Ready "sandboxclaim/$c" --timeout=300s >/dev/null
    t_ready=$(now)
    sb=$(k get sandboxclaim "$c" -o jsonpath='{.status.sandbox.name}')
    poll_state "$sb" "${RAW}/${c}.state.json"
    t_state=$(now)
    pod=$(pod_of_sandbox "$sb")
    node=$(node_of "$pod")
    check_pool t2 "$round" "$pod" gvisor || exit 3
    lt=$(k get sandbox "$sb" -o jsonpath='{.metadata.labels.agents\.x-k8s\.io/launch-type}')
    cc=$(k get sandboxclaim "$c" -o jsonpath='{.metadata.creationTimestamp}')
    sc=$(k get sandbox "$sb" -o jsonpath='{.metadata.creationTimestamp}')
    echo "${round},${i},${t0},${t_ready},${t_state},$(sub "$t0" "$t_ready"),$(sub "$t0" "$t_state"),${sb},$(warmup_flag "$i"),${pod},${node},${lt},${cc},${sc}" >> "$CSV"
    log "t2 r${round} i${i} ready=$(sub "$t0" "$t_ready") state=$(sub "$t0" "$t_state") sb=${sb} launch=${lt}"
    k delete sandboxclaim "$c" --wait=false >/dev/null
    wait_pod_gone "$pod"
    wait_pool_ready "$POOL" 3
    sleep 5
  done
  guard t2 "$round" end || exit 3
  between_rounds
done
