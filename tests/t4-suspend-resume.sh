#!/usr/bin/env bash
# T4: snapshot, suspend to zero, resume (gVisor, active agent), through a warm pool and a claim.
# Smoke test: ROUNDS=1 ITERS=1 RESULTS=results/smoke tests/t4-suspend-resume.sh
source "$(dirname "$0")/lib.sh"
ROUNDS=${ROUNDS:-3}; ITERS=${ITERS:-5}; IDLE_GAP=${IDLE_GAP:-120}; WARM=${WARM:-60}
POOL=pool-gvisor-active; PASS=${PASS:-1}
CSV=$RESULTS/t4.csv; mkdir -p "$RESULTS/t4-state"
csv_header "$CSV" "pass,round,iter,warmup,pod_before,pod_after,node,snap_s,snapshot_bytes,suspend_s,freed_cpu_m,freed_mem_mib,resume_ready_s,resume_tool_s,reconnect_s,boot_id_same,counter_pre,counter_post,files_pre,files_post,mcp_dropped"
GCS="gs://${SNAPSHOTS_BUCKET_NAME}/${SNAPSHOT_FOLDER}/"
gcs_bytes() { gcloud storage du -s "$GCS" 2>/dev/null | awk '{print $1}'; }
jget() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1" "$2"; }

ensure_pool "$POOL" agent-gvisor-active 1
for (( r=1; r<=ROUNDS; r++ )); do
  fp=$(nodes_fingerprint)
  for (( i=1; i<=ITERS; i++ )); do
    tag=p$PASS-r$r-i$i; c=t4-$tag
    render claim "$c" "$POOL" | kubectl apply -f - >/dev/null
    wait_claim_ready "$c"
    sb=$(claim_sandbox "$c"); pod=$(pod_of_sandbox "$sb"); node=$(node_of_pod "$pod")
    sleep "$WARM"
    agent_state "$pod" > "$RESULTS/t4-state/$tag-pre.json"

    # Snapshot
    bytes_before=$(gcs_bytes)
    t_trig=$(now)
    render trigger "$c" "$pod" | kubectl apply -f - >/dev/null
    snap=""
    for _ in $(seq 1 300); do
      snap=$($K get podsnapshotmanualtrigger "$c" -o jsonpath='{.status.snapshotCreated.name}' 2>/dev/null || true)
      [[ -n "$snap" ]] && break; sleep 1
    done
    [[ -z "$snap" ]] && { log "no snapshot created for $c"; $K describe podsnapshotmanualtrigger "$c" > "$RESULTS/t4-state/$tag-trigger.txt"; exit 1; }
    $K wait "podsnapshots.podsnapshot.gke.io/$snap" --for=condition=Ready --timeout=600s >/dev/null
    t_snap=$(now)
    bytes_after=$(gcs_bytes)

    # Suspend to zero
    read -r cpu_before mem_before <<< "$(node_requests "$node")"
    t_susp=$(now)
    $K patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Suspended"}}' >/dev/null
    $K wait "pod/$pod" --for=delete --timeout=300s >/dev/null
    t_gone=$(now)
    read -r cpu_after mem_after <<< "$(node_requests "$node")"

    sleep "$IDLE_GAP"

    # Resume
    t_res=$(now)
    $K patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Running"}}' >/dev/null
    wait_sandbox_ready "$sb" 600s
    t_ready=$(now)
    pod2=$(pod_of_sandbox "$sb")
    sleep 10   # let the first tool calls land before reading logs
    agent_state "$pod2" > "$RESULTS/t4-state/$tag-post.json"
    agent_name=$(jget "$RESULTS/t4-state/$tag-post.json" pod)
    t_tool=$(stub_events 30m | first_tool_after "$agent_name" "$t_res")
    t_rec=$(first_agent_event_after "$pod2" MCP_RECONNECTED "$t_res")
    t_disc=$(first_agent_event_after "$pod2" MCP_DISCONNECTED "$t_res")
    $K logs "$pod2" -c agent > "$RESULTS/t4-state/$tag-agent.log" 2>&1 || true

    pre=$RESULTS/t4-state/$tag-pre.json; post=$RESULTS/t4-state/$tag-post.json
    same=$([[ "$(jget "$pre" boot_id)" == "$(jget "$post" boot_id)" ]] && echo true || echo false)
    rt_s=NA; [[ $t_tool != NA ]] && rt_s=$(dt "$t_res" "$t_tool")
    rc_s=NA; [[ $t_rec != NA ]] && rc_s=$(dt "$t_res" "$t_rec")
    dropped=$([[ $t_disc != NA ]] && echo true || echo false)
    echo "$PASS,$r,$i,$([[ $i == 1 ]] && echo true || echo false),$pod,$pod2,$node,$(dt "$t_trig" "$t_snap"),$(( ${bytes_after:-0} - ${bytes_before:-0} )),$(dt "$t_susp" "$t_gone"),$(( cpu_before - cpu_after )),$(( mem_before - mem_after )),$(dt "$t_res" "$t_ready"),$rt_s,$rc_s,$same,$(jget "$pre" counter),$(jget "$post" counter),$(jget "$pre" files),$(jget "$post" files),$dropped" >> "$CSV"
    log "T4 $tag snap=$(dt "$t_trig" "$t_snap")s resume=$(dt "$t_res" "$t_ready")s tool=${rt_s}s boot_id_same=$same"

    $K delete sandboxclaim "$c" --wait=true >/dev/null; delete_sandbox "$sb"
    $K delete podsnapshotmanualtrigger "$c" --ignore-not-found >/dev/null
    wait_pool_ready "$POOL" 1
  done
  assert_nodes_unchanged "$fp" || true
  sleep 120
done
