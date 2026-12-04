#!/usr/bin/env bash
# T6 burst: suspend N agents, then wake them all at once. Measures resume-to-Ready and
# resume-to-first-tool-call per sandbox, and records any pod stuck Pending.
source "$(dirname "$0")/lib.sh"
ROUNDS=${ROUNDS:-3}; SIZES=${SIZES:-"1 5 10 20"}; IDLE_GAP=${IDLE_GAP:-120}; POOL=pool-gvisor-active
CSV=$RESULTS/t6-burst.csv; RAW=$RESULTS/t6-raw; mkdir -p "$RAW"
csv_header "$CSV" "round,N,sandbox,t_patch,t_ready,t_tool,resume_ready_s,resume_tool_s,pending_events"
HERE=$(cd "$(dirname "$0")" && pwd)

for N in $SIZES; do
  for (( r=1; r<=ROUNDS; r++ )); do
    fp=$(nodes_fingerprint); tag=N$N-r$r
    log "T6 $tag: creating $N agents"
    # Fill the pool to N, claim N, then drop the pool to 0 so it doesn't refill while we test.
    ensure_pool "$POOL" agent-gvisor-active "$N"
    for n in $(seq 1 "$N"); do render claim "t6-$tag-$n" "$POOL" | kubectl apply -f - >/dev/null; done
    for n in $(seq 1 "$N"); do wait_claim_ready "t6-$tag-$n" 900s; done
    render warmpool "$POOL" agent-gvisor-active 0 | kubectl apply -f - >/dev/null
    mapfile -t sbs < <(for n in $(seq 1 "$N"); do claim_sandbox "t6-$tag-$n"; done)
    declare -A podof=()
    for sb in "${sbs[@]}"; do podof[$sb]=$(pod_of_sandbox "$sb"); done
    sleep 60

    # Snapshot all, then suspend all
    for sb in "${sbs[@]}"; do render trigger "t6-$tag-$sb" "${podof[$sb]}" | kubectl apply -f - >/dev/null; done
    for sb in "${sbs[@]}"; do
      snap=""
      for _ in $(seq 1 600); do
        snap=$($K get podsnapshotmanualtrigger "t6-$tag-$sb" -o jsonpath='{.status.snapshotCreated.name}' 2>/dev/null || true)
        [[ -n "$snap" ]] && break; sleep 1
      done
      $K wait "podsnapshots.podsnapshot.gke.io/$snap" --for=condition=Ready --timeout=900s >/dev/null
    done
    for sb in "${sbs[@]}"; do $K patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Suspended"}}' >/dev/null; done
    for sb in "${sbs[@]}"; do $K wait "pod/${podof[$sb]}" --for=delete --timeout=600s >/dev/null || true; done
    sleep "$IDLE_GAP"

    # Wake them all at once
    t_burst=$(now)
    printf '%s\n' "${sbs[@]}" | xargs -P "$N" -I{} "$HERE/_resume_one.sh" {} > "$RAW/$tag-resume.csv"
    sleep 15
    stub_events 60m > "$RAW/$tag-stub.log"
    kubectl get events -n "$NS" --field-selector reason=FailedScheduling -o json > "$RAW/$tag-events.json" || true
    while IFS=, read -r sb t_patch t_ready; do
      pod2=$(pod_of_sandbox "$sb" 2>/dev/null || true)
      agent=$([[ -n "$pod2" ]] && agent_state "$pod2" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["pod"])' || echo "$sb")
      t_tool=$(first_tool_after "$agent" "$t_patch" < "$RAW/$tag-stub.log")
      pend=$(python3 -c 'import json,sys
ev=json.load(open(sys.argv[1]))["items"]
print(sum(1 for e in ev if e["involvedObject"]["name"].startswith(sys.argv[2])))' "$RAW/$tag-events.json" "$sb")
      rr=NA; [[ $t_ready != NA ]] && rr=$(dt "$t_patch" "$t_ready")
      rt=NA; [[ $t_tool != NA ]] && rt=$(dt "$t_patch" "$t_tool")
      echo "$r,$N,$sb,$t_patch,$t_ready,$t_tool,$rr,$rt,$pend" >> "$CSV"
    done < "$RAW/$tag-resume.csv"
    log "T6 $tag done (burst started $t_burst)"

    for n in $(seq 1 "$N"); do $K delete sandboxclaim "t6-$tag-$n" --wait=false >/dev/null || true; done
    for sb in "${sbs[@]}"; do delete_sandbox "$sb"; $K delete podsnapshotmanualtrigger "t6-$tag-$sb" --ignore-not-found >/dev/null; done
    unset podof
    assert_nodes_unchanged "$fp" || true
    sleep 120
  done
done
render warmpool "$POOL" agent-gvisor-active 1 | kubectl apply -f - >/dev/null
