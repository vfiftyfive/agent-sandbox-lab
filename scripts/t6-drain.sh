#!/usr/bin/env bash
# T6 warm pool drain: 8 concurrent claims on a pool of 3. Usage: t6-drain.sh <round> [<round> ...]
source "$(dirname "$0")/lib.sh"
CSV=${CSV:-${RESULTS}/t6-drain.csv}
CLAIMS=${CLAIMS:-8}
POOL=pool-gvisor-idle
csv_init "$CSV" "round,claim,t0,t_ready,ready_s,prewarmed,sandbox,launch_type,claim_created,sandbox_created,wait_rc,node"

kubectl get nodes -l lab-runtime=gvisor -o name | xargs -r kubectl uncordon >/dev/null

for round in "$@"; do
  dir=${RESULTS}/raw/t6-drain/r${round}; mkdir -p "$dir"
  guard t6-drain "$round" begin || exit 3
  $R pool "$POOL" agent-gvisor-idle 3 | k apply -f - >/dev/null
  wait_pool_ready "$POOL" 3
  sleep 10
  log "t6 drain r${round}: firing ${CLAIMS} claims"
  seq 1 "$CLAIMS" | xargs -P "$CLAIMS" -I{} "${SCRIPTS}/t6-claim-one.sh" "$round" {} "$dir"
  for j in $(seq 1 "$CLAIMS"); do
    c="t6d-r${round}-c${j}"
    read -r _ t0 t_ready rc < "${dir}/${c}.claim"
    sb=$(k get sandboxclaim "$c" -o jsonpath='{.status.sandbox.name}')
    cc=$(k get sandboxclaim "$c" -o jsonpath='{.metadata.creationTimestamp}')
    sc=$(k get sandbox "$sb" -o jsonpath='{.metadata.creationTimestamp}' 2>/dev/null || echo "")
    lt=$(k get sandbox "$sb" -o jsonpath='{.metadata.labels.agents\.x-k8s\.io/launch-type}' 2>/dev/null || echo "")
    pre=$([[ -n $sc ]] && $U older "$sc" "$cc" || echo "")
    pod=$(pod_of_sandbox "$sb" || echo ""); node=$([[ -n $pod ]] && node_of "$pod" || echo "")
    echo "${round},${c},${t0},${t_ready},$(sub "$t0" "$t_ready"),${pre},${sb},${lt},${cc},${sc},${rc},${node}" >> "$CSV"
  done
  k get events --sort-by=.lastTimestamp > "${dir}/events.txt" 2>&1 || true
  log "t6 drain r${round} done"
  cleanup_lab
  guard t6-drain "$round" end || exit 3
  between_rounds
done
