#!/usr/bin/env bash
# MCP stub, image prepull, six SandboxTemplates.
set -euo pipefail
source "$(dirname "$0")/../env.sh"
R="python3 ${LAB_DIR}/scripts/render.py"

envsubst < "${LAB_DIR}/manifests/mcp-stub.yaml" | kubectl apply -f -
kubectl -n "$NS" rollout status deploy/mcp-stub --timeout=5m

envsubst < "${LAB_DIR}/manifests/prepull-ds.yaml" | kubectl apply -f -
kubectl -n "$NS" rollout status ds/prepull-toy-agent --timeout=10m
want=$(kubectl get nodes -l lab-runtime -o name | wc -l | tr -d ' ')
have=$(kubectl -n "$NS" get pods -l app=prepull-toy-agent --field-selector=status.phase=Running -o name | wc -l | tr -d ' ')
kubectl -n "$NS" get pods -l app=prepull-toy-agent -o wide | tee "${RESULTS}/prepull.txt"
[[ $want == "$have" ]] || { echo "prepull running on ${have}/${want} lab nodes"; exit 1; }
kubectl -n "$NS" delete ds prepull-toy-agent

for rt in runc gvisor kata; do
  for mode in idle active; do
    $R template "$rt" "$mode" | kubectl apply -f -
  done
done
kubectl -n "$NS" get sandboxtemplates
