#!/usr/bin/env bash
# T3: what an idle sandbox costs on the node, per runtime. Node-level delta over ten idle sandboxes.
source "$(dirname "$0")/lib.sh"
ROUNDS=${ROUNDS:-3}; RUNTIMES=${RUNTIMES:-"runc gvisor kata"}; COUNT=${COUNT:-10}
CSV=$RESULTS/t3.csv; PODCSV=$RESULTS/t3-pods.csv
csv_header "$CSV" "round,runtime,node,phase,sample_ts,node_cpu_m,node_mem_mib,alloc_cpu_m,alloc_mem_mib,requested_cpu_m,requested_mem_mib"
csv_header "$PODCSV" "round,runtime,sample_ts,pod,cpu_m,mem_mib"
kubectl get runtimeclass -o json | python3 -c '
import json,sys; print(json.dumps({i["metadata"]["name"]: i.get("overhead") for i in json.load(sys.stdin)["items"]}, indent=2))' \
  > "$RESULTS/t3-overhead.json"

sample_node() {  # <round> <rt> <node> <phase>
  local alloc req
  alloc=$(kubectl get node "$3" -o jsonpath='{.status.allocatable.cpu} {.status.allocatable.memory}')
  req=$(node_requests "$3")
  read -r ac am <<< "$(python3 -c 'import sys
c,m=sys.argv[1],sys.argv[2]
cm=float(c[:-1]) if c.endswith("m") else float(c)*1000
mm=float(m[:-2])/1024 if m.endswith("Ki") else float(m[:-2]) if m.endswith("Mi") else float(m)/1048576
print(f"{cm:.0f} {mm:.0f}")' $alloc)"
  echo "$1,$2,$3,$4,$(now),$(top_node "$3" | tr ' ' ','),$ac,$am,$(tr ' ' ',' <<< "$req")" >> "$CSV"
}

for (( r=1; r<=ROUNDS; r++ )); do
  for rt in $RUNTIMES; do
    mapfile -t nodes < <(kubectl get nodes -l lab-runtime=$rt -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')
    node=${nodes[0]}
    for extra in "${nodes[@]:1}"; do kubectl cordon "$extra" >/dev/null; done
    fp=$(nodes_fingerprint)
    log "T3 $rt r$r baseline on $node"
    for s in $(seq 1 7); do sample_node "$r" "$rt" "$node" baseline; sleep 30; done
    for n in $(seq 1 "$COUNT"); do render sandbox "$rt" idle "t3-$rt-r$r-$n" | kubectl apply -f - >/dev/null; done
    for n in $(seq 1 "$COUNT"); do wait_sandbox_ready "t3-$rt-r$r-$n" 300s || true; done
    ready=$($K get sandbox -o json | python3 -c '
import json,sys,re
items=[i for i in json.load(sys.stdin)["items"] if re.match(sys.argv[1], i["metadata"]["name"])]
print(sum(1 for i in items for c in i.get("status",{}).get("conditions",[]) if c["type"]=="Ready" and c["status"]=="True"))' "t3-$rt-r$r-")
    csv_header "$RESULTS/t3-count.csv" "round,runtime,requested,ready"
    echo "$r,$rt,$COUNT,$ready" >> "$RESULTS/t3-count.csv"
    (( ready < COUNT )) && log "T3 $rt r$r: only $ready of $COUNT Ready (requests plus overhead may not fit); kept as data"
    log "T3 $rt r$r loaded; settling 5 min"; sleep 300
    for s in $(seq 1 11); do
      sample_node "$r" "$rt" "$node" loaded
      ts=$(now)
      kubectl top pod -n "$NS" --containers --no-headers 2>/dev/null | awk -v r="$r" -v rt="$rt" -v ts="$ts" \
        '$1 ~ /^t3-/ {c=$3; m=$4; sub("m","",c); sub("Mi","",m); print r","rt","ts","$1","c","m}' >> "$PODCSV"
      sleep 30
    done
    kubectl describe node "$node" > "$RESULTS/t3-describe-$rt-r$r.txt"
    for n in $(seq 1 "$COUNT"); do delete_sandbox "t3-$rt-r$r-$n"; done
    for extra in "${nodes[@]:1}"; do kubectl uncordon "$extra" >/dev/null; done
    assert_nodes_unchanged "$fp" || true
    sleep 120
  done
done
