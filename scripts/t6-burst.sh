#!/usr/bin/env bash
# T6 wake-up burst. Usage: t6-burst.sh <round> [<round> ...]   Env: NS_LIST (default "1 5 10 20")
source "$(dirname "$0")/lib.sh"
CSV=${CSV:-${RESULTS}/t6-burst.csv}
NS_LIST=${NS_LIST:-"1 5 10 20"}
IDLE_GAP=${IDLE_GAP:-120}
POOL=pool-gvisor-burst
csv_init "$CSV" "round,N,sandbox,t_patch,t_ready,t_tool,resume_ready_s,resume_tool_s,pending_events,pod_pre,pod_post,node_pre,node_post,wait_rc,boot_id_same,counter_pre,counter_post,snapshot_name"

kubectl get nodes -l lab-runtime=gvisor -o name | xargs -r kubectl uncordon >/dev/null

for round in "$@"; do
  for N in $NS_LIST; do
    dir=${RESULTS}/raw/t6-burst/r${round}-N${N}; mkdir -p "$dir"
    guard t6-burst "${round}-N${N}" begin || exit 3
    log "t6 burst r${round} N=${N}: warm pool to ${N}"
    $R pool "$POOL" agent-gvisor-active "$N" | k apply -f - >/dev/null
    wait_pool_ready "$POOL" "$N" 900s
    for j in $(seq 1 "$N"); do $R claim "t6b-r${round}-n${N}-c${j}" "$POOL" t6-burst | k apply -f - >/dev/null; done
    for j in $(seq 1 "$N"); do k wait --for=condition=Ready "sandboxclaim/t6b-r${round}-n${N}-c${j}" --timeout=600s >/dev/null; done
    # Stop the pool refilling so it doesn't compete with the burst for node capacity.
    k patch sandboxwarmpool "$POOL" --type=merge -p '{"spec":{"replicas":0}}' >/dev/null
    : > "${dir}/sandboxes.txt"
    for j in $(seq 1 "$N"); do
      sb=$(k get sandboxclaim "t6b-r${round}-n${N}-c${j}" -o jsonpath='{.status.sandbox.name}')
      pod=$(pod_of_sandbox "$sb")
      check_pool t6-burst "${round}-N${N}" "$pod" gvisor || exit 3
      echo "$sb $pod $(node_of "$pod")" >> "${dir}/sandboxes.txt"
    done
    sleep 60
    while read -r sb pod node; do get_state "$pod" "${dir}/${sb}.pre.json"; done < "${dir}/sandboxes.txt"

    while read -r sb pod node; do $R trigger "trig-${sb}" "$pod" t6-burst | k apply -f - >/dev/null; done < "${dir}/sandboxes.txt"
    while read -r sb pod node; do
      snap=$(wait_snapshot "trig-${sb}" "$dir") || { invalidate t6-burst "${round}-N${N}" "snapshot for ${sb} never Ready"; exit 4; }
      echo "$snap" > "${dir}/${sb}.snap"
    done < "${dir}/sandboxes.txt"
    log "t6 burst r${round} N=${N}: ${N} snapshots Ready; suspending"

    awk '{print $1, $2}' "${dir}/sandboxes.txt" | xargs -P "$N" -n 2 "${SCRIPTS}/t6-suspend-one.sh"
    sleep "$IDLE_GAP"
    log "t6 burst r${round} N=${N}: resuming ${N} in parallel"
    awk '{print $1}' "${dir}/sandboxes.txt" | xargs -P "$N" -I{} "${SCRIPTS}/t6-resume-one.sh" {} "$dir"
    sleep 30
    stub_logs "${dir}/stub.log" 20m

    while read -r sb pod node; do
      read -r _ t_patch t_ready pod2 rc < "${dir}/${sb}.resume"
      t_tool=$($U first_event "${dir}/stub.log" TOOL "$t_patch" "agent=${pod}|${pod2}")
      pend=$(k get events --field-selector "involvedObject.name=${pod2},reason=FailedScheduling" -o jsonpath='{range .items[*]}{.message}{" | "}{end}' 2>/dev/null | tr ',\n' ';  ' || true)
      node2=$( [[ -n $pod2 ]] && node_of "$pod2" || echo "")
      same=""; cpost=""
      if [[ -n $pod2 ]] && get_state "$pod2" "${dir}/${sb}.post.json" 2>/dev/null; then
        same=$([[ $($U jget "${dir}/${sb}.pre.json" boot_id) == $($U jget "${dir}/${sb}.post.json" boot_id) ]] && echo true || echo false)
        cpost=$($U jget "${dir}/${sb}.post.json" counter)
      fi
      cpre=$($U jget "${dir}/${sb}.pre.json" counter)
      rt_s=$([[ -n $t_tool ]] && sub "$t_patch" "$t_tool" || echo "")
      echo "${round},${N},${sb},${t_patch},${t_ready},${t_tool},$(sub "$t_patch" "$t_ready"),${rt_s},${pend},${pod},${pod2},${node},${node2},${rc},${same},${cpre},${cpost},$(cat "${dir}/${sb}.snap")" >> "$CSV"
    done < "${dir}/sandboxes.txt"
    k get events --sort-by=.lastTimestamp > "${dir}/events.txt" 2>&1 || true
    log "t6 burst r${round} N=${N} done"
    cleanup_lab
    guard t6-burst "${round}-N${N}" end || exit 3
    between_rounds
  done
done
