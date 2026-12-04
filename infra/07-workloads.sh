#!/usr/bin/env bash
# MCP stub, image pre-pull, and the six SandboxTemplates. Warm pools are created by the tests that need them.
set -euo pipefail
: "${IMG:?source env.sh first}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)

envsubst < "$ROOT/manifests/mcp-stub.yaml" | kubectl apply -f -
kubectl -n "$NS" rollout status deploy/mcp-stub --timeout=5m

# Pre-pull the agent image on every lab node, then remove the DaemonSets.
envsubst < "$ROOT/manifests/prepull.yaml" | kubectl apply -f -
for ds in prepull-runc-kata prepull-gvisor; do
  kubectl -n "$NS" rollout status "ds/$ds" --timeout=10m
done
kubectl -n "$NS" get pods -l app=prepull -o wide
kubectl -n "$NS" delete -f <(envsubst < "$ROOT/manifests/prepull.yaml")

for rt in runc gvisor kata; do
  for mode in idle active; do
    python3 "$ROOT/tools/render.py" template "$rt" "$mode" | kubectl apply -f -
  done
done
kubectl -n "$NS" get sandboxtemplates
