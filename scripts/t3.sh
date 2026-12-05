#!/usr/bin/env bash
# T3 idle footprint. Usage: t3.sh <round> [<round> ...]
source "$(dirname "$0")/lib.sh"
CSV=${CSV:-${RESULTS}/t3.csv}
PODS_CSV=${RESULTS}/t3-pods.csv
NODES_CSV=${RESULTS}/t3-nodes.csv
RUNTIMES=${RUNTIMES:-"runc gvisor kata"}
COUNT=${COUNT:-10}
RAW=${RESULTS}/raw/t3; mkdir -p "$RAW"
csv_init "$CSV" "round,runtime,sample_ts,node_cpu_m,node_mem_mib,phase,node"
csv_init "$PODS_CSV" "round,runtime,sample_ts,pod,container,cpu_m,mem_mib"
csv_init "$NODES_CSV" "round,runtime,node,phase,allocatable_cpu_m,allocatable_mem_mib,requests_cpu_m,requests_mem_mib"
COUNTS_CSV=${RESULTS}/t3-counts.csv
csv_init "$COUNTS_CSV" "round,runtime,count"

kubectl get runtimeclass -o json | jq '[.items[] | {name: .metadata.name, handler, overhead, scheduling}]' > "${RESULTS}/t3-overhead.json"

sample_node() {  # round rt node phase
  local ts line
  ts=$(now)
  line=$(kubectl top node "$3" --no-headers)
  echo "$1,$2,${ts},$($U cpu "$(awk '{print $2}' <<<"$line")"),$($U mem "$(awk '{print $4}' <<<"$line")"),$4,$3" >> "$CSV"
}
sample_pods() {  # round rt
  local ts
  ts=$(now)
  k top pod --containers --no-headers 2>/dev/null | awk '$1 ~ /^t3-/' | while read -r p c cpu mem; do
    echo "$1,$2,${ts},${p},${c},$($U cpu "$cpu"),$($U mem "$mem")" >> "$PODS_CSV"
  done
}
node_row() {  # round rt node phase
  local alloc_cpu alloc_mem req
  alloc_cpu=$($U cpu "$(kubectl get node "$3" -o jsonpath='{.status.allocatable.cpu}')")
  alloc_mem=$($U mem "$(kubectl get node "$3" -o jsonpath='{.status.allocatable.memory}')")
  req=$(alloc_requests "$3")
  echo "$1,$2,$3,$4,${alloc_cpu},${alloc_mem},${req// /,}" >> "$NODES_CSV"
  kubectl describe node "$3" > "${RAW}/r$1-$2-$4-describe.txt"
}

for round in "$@"; do
  for rt in $RUNTIMES; do
    guard t3 "$round" begin || exit 3
    nodes=($(kubectl get nodes -l "lab-runtime=${rt}" -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | sort))
    node=${nodes[0]}
    for other in "${nodes[@]:1}"; do kubectl cordon "$other" >/dev/null; done
    log "t3 r${round} ${rt} node=${node} baseline 3 min"
    node_row "$round" "$rt" "$node" baseline
    for s in $(seq 0 6); do sample_node "$round" "$rt" "$node" baseline; [[ $s -lt 6 ]] && sleep 30; done

    count=$COUNT
    [[ $rt == kata ]] && count=${COUNT_KATA:-$COUNT}
    echo "${round},${rt},${count}" >> "$COUNTS_CSV"
    for j in $(seq 1 "$count"); do $R sandbox "t3-${rt}-r${round}-${j}" "$rt" idle t3 | k apply -f - >/dev/null; done
    for j in $(seq 1 "$count"); do k wait --for=condition=Ready "sandbox/t3-${rt}-r${round}-${j}" --timeout=600s >/dev/null; done
    for j in $(seq 1 "$count"); do
      p=$(pod_of_sandbox "t3-${rt}-r${round}-${j}")
      [[ $(node_of "$p") == "$node" ]] || { invalidate t3 "$round" "pod $p not on measured node $node"; exit 3; }
    done
    log "t3 r${round} ${rt} all ${count} Ready; settle 5 min"
    sleep 300
    node_row "$round" "$rt" "$node" loaded
    for s in $(seq 0 10); do
      sample_node "$round" "$rt" "$node" loaded; sample_pods "$round" "$rt"
      [[ $s -lt 10 ]] && sleep 30
    done
    k delete sandboxes -l lab-test=t3 --wait=false >/dev/null
    cleanup_lab
    for other in "${nodes[@]:1}"; do kubectl uncordon "$other" >/dev/null; done
    guard t3 "$round" end || exit 3
    log "t3 r${round} ${rt} done"
    between_rounds
  done
done
