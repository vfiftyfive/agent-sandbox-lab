#!/usr/bin/env bash
# T4 snapshot, suspend, resume on gVisor. Usage: t4.sh <round> [<round> ...]
# Env: CSV (default results/t4.csv), ITERS (default 5), PASS (default p1), IDLE_GAP (default 120)
source "$(dirname "$0")/lib.sh"
CSV=${CSV:-${RESULTS}/t4.csv}
ITERS=${ITERS:-5}
IDLE_GAP=${IDLE_GAP:-120}
POOL=pool-gvisor-active
BUCKET_PATH="gs://${SNAPSHOTS_BUCKET_NAME}/${SNAPSHOT_FOLDER}/"
csv_init "$CSV" "round,iter,snap_s,snapshot_bytes,suspend_s,freed_cpu_m,freed_mem_mib,resume_ready_s,resume_tool_s,reconnect_s,boot_id_same,counter_pre,counter_post,files_pre,files_post,mcp_dropped,warmup,pod_pre,pod_post,node_pre,node_post,size_method,t_trig,t_snap,t_susp,t_gone,t_res,t_ready,t_tool,t_reconnect,transcript_pre,transcript_post,stub_stream_closed,stub_stream_open,resume_gap_s,snapshot_name"

for round in "$@"; do
  guard t4 "$round" begin || exit 3
  $R pool "$POOL" agent-gvisor-active 1 | k apply -f - >/dev/null
  wait_pool_ready "$POOL" 1
  for i in $(seq 1 "$ITERS"); do
    c="t4-${PASS:-p1}-r${round}-i${i}"
    dir=${RESULTS}/raw/t4/${c}; mkdir -p "$dir"
    $R claim "$c" "$POOL" t4 | k apply -f - >/dev/null
    k wait --for=condition=Ready "sandboxclaim/$c" --timeout=300s >/dev/null
    sb=$(k get sandboxclaim "$c" -o jsonpath='{.status.sandbox.name}')
    pod_pre=$(pod_of_sandbox "$sb"); node_pre=$(node_of "$pod_pre")
    check_pool t4 "$round" "$pod_pre" gvisor || exit 3
    log "t4 ${c} sandbox=${sb} pod=${pod_pre} node=${node_pre}; running 60 s"
    sleep 60
    get_state "$pod_pre" "${dir}/pre.json"

    du_before=$(du_bytes "$BUCKET_PATH")
    trig="trig-${c}"
    t_trig=$(now)
    $R trigger "$trig" "$pod_pre" t4 | k apply -f - >/dev/null
    snap=$(wait_snapshot "$trig" "$dir") || { log "snapshot never Ready for ${c}"; invalidate t4 "$round" "snapshot for ${c} never reached Ready (raw/t4/${c})"; exit 4; }
    t_snap=$(now)
    k get podsnapshotmanualtriggers.podsnapshot.gke.io "$trig" -o yaml > "${dir}/trigger.yaml"
    k get "podsnapshots.podsnapshot.gke.io/${snap}" -o yaml > "${dir}/podsnapshot.yaml"
    du_after=$(du_bytes "$BUCKET_PATH")
    gcloud storage ls -r "$BUCKET_PATH" > "${dir}/bucket-ls.txt" 2>/dev/null || true
    snap_prefix=$(grep -F "$snap" "${dir}/bucket-ls.txt" | head -1 | sed -E "s#^(.*${snap}[^/]*/).*#\1#" || true)
    if [[ -n $snap_prefix && $snap_prefix == gs://* ]]; then
      snapshot_bytes=$(du_bytes "$snap_prefix"); size_method="path:${snap_prefix}"
    else
      snapshot_bytes=$(( du_after - du_before )); size_method="delta"
    fi

    read -r cpu_before mem_before < <(alloc_requests "$node_pre")
    kubectl describe node "$node_pre" > "${dir}/node-before-suspend.txt"
    t_susp=$(now)
    k patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Suspended"}}' >/dev/null
    wait_pod_gone "$pod_pre" 300s
    t_gone=$(now)
    read -r cpu_after mem_after < <(alloc_requests "$node_pre")
    kubectl describe node "$node_pre" > "${dir}/node-after-suspend.txt"
    freed_cpu=$($U sub "$cpu_after" "$cpu_before"); freed_mem=$($U sub "$mem_after" "$mem_before")
    log "t4 ${c} snap=$(sub "$t_trig" "$t_snap")s bytes=${snapshot_bytes} gone=$(sub "$t_susp" "$t_gone")s freed=${freed_cpu}m/${freed_mem}Mi; idle ${IDLE_GAP}s"
    sleep "$IDLE_GAP"

    t_res=$(now)
    k patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Running"}}' >/dev/null
    k wait --for=condition=Ready "sandbox/$sb" --timeout=600s >/dev/null
    t_ready=$(now)
    pod_post=$(pod_of_sandbox "$sb"); node_post=$(node_of "$pod_post")

    t_tool=""; t_reconnect=""
    for w in $(seq 1 90); do
      stub_logs "${dir}/stub.log" 15m
      k logs "$pod_post" -c agent > "${dir}/agent.log" 2>/dev/null || true
      t_tool=$($U first_event "${dir}/stub.log" TOOL "$t_res" "agent=${pod_pre}|${pod_post}")
      t_reconnect=$($U first_event "${dir}/agent.log" MCP_RECONNECTED "$t_res")
      [[ -n $t_tool && -n $t_reconnect ]] && break
      sleep 2
    done
    get_state "$pod_post" "${dir}/post.json"
    k get events --field-selector "involvedObject.name=${pod_post}" -o json > "${dir}/pod-post-events.json" 2>/dev/null || true

    bpre=$($U jget "${dir}/pre.json" boot_id); bpost=$($U jget "${dir}/post.json" boot_id)
    cpre=$($U jget "${dir}/pre.json" counter); cpost=$($U jget "${dir}/post.json" counter)
    fpre=$($U jget "${dir}/pre.json" files); fpost=$($U jget "${dir}/post.json" files)
    tpre=$($U jget "${dir}/pre.json" transcript_bytes); tpost=$($U jget "${dir}/post.json" transcript_bytes)
    dropped=$($U has_event "${dir}/agent.log" MCP_DISCONNECTED "$t_res")
    sclosed=$($U has_event "${dir}/stub.log" STREAM_CLOSED "$t_susp" "agent=${pod_pre}|${pod_post}")
    sopen=$($U has_event "${dir}/stub.log" STREAM_OPEN "$t_res" "agent=${pod_pre}|${pod_post}")
    gap=$(python3 -c "import json;e=json.load(open('${dir}/post.json')).get('resume_events') or [];print(e[-1]['gap_s'] if e else '')")
    resume_tool_s=$([[ -n $t_tool ]] && sub "$t_res" "$t_tool" || echo "")
    reconnect_s=$([[ -n $t_reconnect ]] && sub "$t_res" "$t_reconnect" || echo "")
    same=$([[ $bpre == "$bpost" ]] && echo true || echo false)

    echo "${round},${i},$(sub "$t_trig" "$t_snap"),${snapshot_bytes},$(sub "$t_susp" "$t_gone"),${freed_cpu},${freed_mem},$(sub "$t_res" "$t_ready"),${resume_tool_s},${reconnect_s},${same},${cpre},${cpost},${fpre},${fpost},${dropped},$(warmup_flag "$i"),${pod_pre},${pod_post},${node_pre},${node_post},${size_method},${t_trig},${t_snap},${t_susp},${t_gone},${t_res},${t_ready},${t_tool},${t_reconnect},${tpre},${tpost},${sclosed},${sopen},${gap},${snap}" >> "$CSV"
    log "t4 ${c} resume_ready=$(sub "$t_res" "$t_ready") tool=${resume_tool_s} reconnect=${reconnect_s} boot_same=${same} counter ${cpre}->${cpost} files ${fpre}->${fpost}"

    k delete sandboxclaim "$c" --wait=false >/dev/null
    k delete podsnapshotmanualtriggers.podsnapshot.gke.io "$trig" --wait=false >/dev/null
    wait_pod_gone "$pod_post"
    wait_pool_ready "$POOL" 1
  done
  guard t4 "$round" end || exit 3
  between_rounds
done
