#!/usr/bin/env bash
# T2: claim from a gVisor warm pool of 3 (idle template). Compare with T1's gVisor rows.
source "$(dirname "$0")/lib.sh"
ROUNDS=${ROUNDS:-3}; ITERS=${ITERS:-10}; POOL=pool-gvisor-idle
CSV=$RESULTS/t2.csv
csv_header "$CSV" "round,iter,warmup,t0,t_ready,t_state,ready_s,state_s,sandbox"
ensure_pool "$POOL" agent-gvisor-idle 3
for (( r=1; r<=ROUNDS; r++ )); do
  fp=$(nodes_fingerprint)
  for (( i=1; i<=ITERS; i++ )); do
    c=t2-r$r-i$i
    t0=$(now)
    render claim "$c" "$POOL" | kubectl apply -f - >/dev/null
    wait_claim_ready "$c"
    t_ready=$(now)
    sb=$(claim_sandbox "$c"); pod=$(pod_of_sandbox "$sb")
    t_state=$(first_state "$pod")
    state_s=NA; [[ $t_state != NA ]] && state_s=$(dt "$t0" "$t_state")
    echo "$r,$i,$([[ $i == 1 ]] && echo true || echo false),$t0,$t_ready,$t_state,$(dt "$t0" "$t_ready"),$state_s,$sb" >> "$CSV"
    log "T2 r$r i$i ready=$(dt "$t0" "$t_ready")s"
    $K delete sandboxclaim "$c" --wait=true >/dev/null; delete_sandbox "$sb"
    wait_pool_ready "$POOL" 3; sleep 5
  done
  assert_nodes_unchanged "$fp" || true
  sleep 120
done
$K delete sandboxwarmpool "$POOL" --ignore-not-found >/dev/null
