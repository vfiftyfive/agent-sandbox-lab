#!/usr/bin/env bash
# T1: cold start per runtime. A bare Sandbox per iteration (SandboxClaim needs a warm pool, so the
# cold path uses the Sandbox API directly). Rounds are interleaved across runtimes.
source "$(dirname "$0")/lib.sh"
ROUNDS=${ROUNDS:-3}; ITERS=${ITERS:-10}; RUNTIMES=${RUNTIMES:-"runc gvisor kata"}; FIRST_ROUND=${FIRST_ROUND:-1}
CSV=$RESULTS/t1.csv
csv_header "$CSV" "pass,round,iter,warmup,runtime,method,cached,t0,t_ready,t_state,ready_s,state_s,node"
PASS=${PASS:-1}
for (( r=FIRST_ROUND; r<FIRST_ROUND+ROUNDS; r++ )); do
  for rt in $RUNTIMES; do
    fp=$(nodes_fingerprint)
    for (( i=1; i<=ITERS; i++ )); do
      sb=t1-$rt-p$PASS-r$r-i$i
      t0=$(now)
      render sandbox "$rt" idle "$sb" | kubectl apply -f - >/dev/null
      wait_sandbox_ready "$sb"
      t_ready=$(now)
      pod=$(pod_of_sandbox "$sb")
      t_state=$(first_state "$pod")
      node=$(node_of_pod "$pod")
      state_s=NA; [[ $t_state != NA ]] && state_s=$(dt "$t0" "$t_state")
      echo "$PASS,$r,$i,$([[ $i == 1 ]] && echo true || echo false),$rt,sandbox,true,$t0,$t_ready,$t_state,$(dt "$t0" "$t_ready"),$state_s,$node" >> "$CSV"
      log "T1 $rt r$r i$i ready=$(dt "$t0" "$t_ready")s state=${state_s}s"
      delete_sandbox "$sb"; sleep 5
    done
    assert_nodes_unchanged "$fp" || true
  done
  log "round $r done; cooling down 120 s"; sleep 120
done
