#!/usr/bin/env bash
# Agent Sandbox controller and extensions.
set -euo pipefail
source "$(dirname "$0")/../env.sh"
OUT=${RESULTS}/controller.txt

kubectl apply --server-side -f "https://github.com/kubernetes-sigs/agent-sandbox/releases/download/${AGENT_SANDBOX_VERSION}/sandbox-with-extensions.yaml"
kubectl -n agent-sandbox-system rollout status deploy/agent-sandbox-controller --timeout=5m
{
  echo "## pods"; kubectl -n agent-sandbox-system get pods -o wide
  echo "## image"; kubectl -n agent-sandbox-system get deploy agent-sandbox-controller -o jsonpath='{.spec.template.spec.containers[*].image}'; echo
  echo "## api-resources"; kubectl api-resources | grep -i agents.x-k8s.io
  echo "## explain sandbox.spec"; kubectl explain sandbox.spec --api-version=agents.x-k8s.io/v1beta1
  echo "## explain sandboxclaim.spec"; kubectl explain sandboxclaim.spec --api-version=extensions.agents.x-k8s.io/v1beta1
} > "$OUT" 2>&1
cat "$OUT"
