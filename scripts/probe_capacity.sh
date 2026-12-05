#!/usr/bin/env bash
# Scheduler-visible free CPU on the kata node with N idle microVM sandboxes running.
# Binary search with a runc pause pod (10m resolution). Usage: probe_capacity.sh <N> [<N> ...]
source "$(dirname "$0")/lib.sh"
CSV=${RESULTS}/t3-kata-capacity.csv
csv_init "$CSV" "ts,n_microvm,max_schedulable_probe_cpu_m,describe_requests_cpu_m,allocatable_cpu_m,probes"
node=$(kubectl get nodes -l lab-runtime=kata -o jsonpath='{.items[0].metadata.name}')

fits() {  # fits <cpu_m> -> 0 if a probe pod with that request gets bound
  local c=$1 name="probe-${1}m" ok=1
  k apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata: {name: ${name}, namespace: ${NS}, labels: {lab: probe}}
spec:
  nodeSelector: {lab-runtime: kata}
  tolerations:
  - {key: lab-runtime, operator: Equal, value: kata, effect: NoSchedule}
  - {key: sandbox.gke.io/runtime, operator: Equal, value: microvm, effect: NoSchedule}
  terminationGracePeriodSeconds: 0
  containers:
  - {name: p, image: registry.k8s.io/pause:3.10, resources: {requests: {cpu: ${c}m, memory: 16Mi}}}
EOF
  for i in $(seq 1 20); do
    [[ -n $(k get pod "$name" -o jsonpath='{.spec.nodeName}') ]] && { ok=0; break; }
    [[ $(k get pod "$name" -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].reason}') == Unschedulable ]] && break
    sleep 0.5
  done
  k delete pod "$name" --wait=true --grace-period=0 >/dev/null 2>&1
  return $ok
}

for N in "$@"; do
  k delete sandboxes -l lab-test=probe --wait=false >/dev/null 2>&1 || true
  cleanup_lab
  for j in $(seq 1 "$N"); do $R sandbox "cap-${N}-${j}" kata idle probe | k apply -f - >/dev/null; done
  for j in $(seq 1 "$N"); do k wait --for=condition=Ready "sandbox/cap-${N}-${j}" --timeout=300s >/dev/null || { log "cap-${N}-${j} not Ready"; }; done
  lo=0; hi=4000; probes=""
  while (( hi - lo > 10 )); do
    mid=$(( (lo + hi) / 2 / 10 * 10 ))
    if fits "$mid"; then lo=$mid; probes+="${mid}:ok;"; else hi=$mid; probes+="${mid}:no;"; fi
  done
  req=$(alloc_requests "$node" | awk '{print $1}')
  alloc=$($U cpu "$(kubectl get node "$node" -o jsonpath='{.status.allocatable.cpu}')")
  ready=$(k get sandboxes -l lab-test=probe -o json | jq '[.items[] | select(.status.conditions[]? | select(.type=="Ready" and .status=="True"))] | length')
  echo "$(now),${ready},${lo},${req},${alloc},${probes}" >> "$CSV"
  log "N=${N} (ready ${ready}): max schedulable probe ${lo}m; describe requests ${req}m of ${alloc}m"
done
k delete sandboxes -l lab-test=probe --wait=false >/dev/null 2>&1 || true
cleanup_lab
