#!/usr/bin/env bash
# T6 drain: 8 concurrent claims against a warm pool of 3. Who got a pre-warmed sandbox, and how fast?
source "$(dirname "$0")/lib.sh"
ROUNDS=${ROUNDS:-3}; CLAIMS=${CLAIMS:-8}; POOL=pool-gvisor-idle
CSV=$RESULTS/t6-drain.csv
csv_header "$CSV" "round,claim,t0,t_ready,ready_s,sandbox,prewarmed"
HERE=$(cd "$(dirname "$0")" && pwd)
for (( r=1; r<=ROUNDS; r++ )); do
  ensure_pool "$POOL" agent-gvisor-idle 3
  fp=$(nodes_fingerprint)
  seq 1 "$CLAIMS" | sed "s/^/t6d-r$r-/" | xargs -P "$CLAIMS" -I{} "$HERE/_claim_one.sh" {} "$POOL" \
  | while IFS=, read -r c t0 t_ready sb pre; do
      rs=NA; [[ $t_ready != NA ]] && rs=$(dt "$t0" "$t_ready")
      echo "$r,$c,$t0,$t_ready,$rs,$sb,$pre" >> "$CSV"
    done
  log "T6 drain r$r done"
  for c in $(seq 1 "$CLAIMS"); do
    sb=$(claim_sandbox "t6d-r$r-$c" 2>/dev/null || true)
    $K delete sandboxclaim "t6d-r$r-$c" --wait=true >/dev/null || true
    [[ -n "$sb" ]] && delete_sandbox "$sb"
  done
  assert_nodes_unchanged "$fp" || true
  sleep 120
done
$K delete sandboxwarmpool "$POOL" --ignore-not-found >/dev/null
