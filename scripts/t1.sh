#!/usr/bin/env bash
# T1 cold start per runtime. Usage: t1.sh <round> [<round> ...]
# Env: CSV (default results/t1.csv), RUNTIMES (default "runc gvisor kata"), ITERS (default 10)
source "$(dirname "$0")/lib.sh"
CSV=${CSV:-${RESULTS}/t1.csv}
RUNTIMES=${RUNTIMES:-"runc gvisor kata"}
ITERS=${ITERS:-10}
RAW=${RESULTS}/raw/t1; mkdir -p "$RAW"
csv_init "$CSV" "round,iter,runtime,method,cached,t0,t_ready,t_state,ready_s,state_s,node,warmup,pod,pod_lookup"

for round in "$@"; do
  for rt in $RUNTIMES; do
    guard t1 "$round" begin || exit 3
    for i in $(seq 1 "$ITERS"); do
      sb="t1-${rt}-${PASS:-p1}-r${round}-i${i}"
      $R sandbox "$sb" "$rt" idle t1 > "${STATE}/t1-sb.json"
      t0=$(now)
      k apply -f "${STATE}/t1-sb.json" >/dev/null
      k wait --for=condition=Ready "sandbox/$sb" --timeout=300s >/dev/null
      t_ready=$(now)
      # Google documents the sandbox Pod as having the sandbox's name; verified against .status.selector below.
      poll_state "$sb" "${RAW}/${sb}.state.json"
      t_state=$(now)
      pod=$(pod_of_sandbox "$sb")
      lookup=$([[ $pod == "$sb" ]] && echo same-name || echo "selector:$pod")
      node=$(node_of "$pod")
      check_pool t1 "$round" "$pod" "$rt" || exit 3
      cached=$(cached_of "$pod")
      k get events --field-selector "involvedObject.name=$pod" -o json > "${RAW}/${sb}.events.json" 2>/dev/null || true
      echo "${round},${i},${rt},sandbox,${cached},${t0},${t_ready},${t_state},$(sub "$t0" "$t_ready"),$(sub "$t0" "$t_state"),${node},$(warmup_flag "$i"),${pod},${lookup}" >> "$CSV"
      log "t1 r${round} ${rt} i${i} ready=$(sub "$t0" "$t_ready") state=$(sub "$t0" "$t_state") cached=${cached}"
      k delete sandbox "$sb" --wait=false >/dev/null
      wait_pod_gone "$pod"
      sleep 5
    done
    guard t1 "$round" end || exit 3
  done
  between_rounds
done
