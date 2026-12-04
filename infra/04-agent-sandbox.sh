#!/usr/bin/env bash
# Agent Sandbox controller with the extensions (SandboxTemplate, SandboxWarmPool, SandboxClaim).
set -euo pipefail
: "${AGENT_SANDBOX_VERSION:?source env.sh first}"
kubectl apply -f "https://github.com/kubernetes-sigs/agent-sandbox/releases/download/${AGENT_SANDBOX_VERSION}/sandbox-with-extensions.yaml"
kubectl -n agent-sandbox-system rollout status deploy --timeout=5m || kubectl -n agent-sandbox-system get pods
kubectl api-resources | grep -i 'agents.x-k8s.io'
