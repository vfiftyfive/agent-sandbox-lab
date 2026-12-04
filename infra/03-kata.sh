#!/usr/bin/env bash
# Install Kata with kata-deploy, as the upstream Agent Sandbox kata-gke-sandbox example does,
# but scoped to the kata pool, and register a RuntimeClass that schedules there.
set -euo pipefail
: "${KATA_VERSION:?source env.sh first}"
RC=${KATA_RUNTIMECLASS:-kata-qemu}
BASE=https://raw.githubusercontent.com/kata-containers/kata-containers/${KATA_VERSION}/tools/packaging/kata-deploy

kubectl apply -f "${BASE}/kata-rbac/base/kata-rbac.yaml"
# kata-deploy is a DaemonSet; pin it to the kata pool and let it tolerate the pool taint.
curl -fsSL "${BASE}/kata-deploy/base/kata-deploy.yaml" \
  | python3 -c '
import sys, yaml
docs = list(yaml.safe_load_all(sys.stdin))
for d in docs:
    if d and d.get("kind") == "DaemonSet":
        spec = d["spec"]["template"]["spec"]
        spec["nodeSelector"] = {"lab-runtime": "kata"}
        spec.setdefault("tolerations", []).append(
            {"key": "lab-runtime", "operator": "Equal", "value": "kata", "effect": "NoSchedule"})
print(yaml.safe_dump_all(docs))' \
  | kubectl apply -f -
kubectl -n kube-system rollout status daemonset/kata-deploy --timeout=10m

cat <<RCYAML | kubectl apply -f -
apiVersion: node.k8s.io/v1
kind: RuntimeClass
metadata:
  name: ${RC}
handler: ${RC}
scheduling:
  nodeSelector:
    lab-runtime: kata
  tolerations:
  - {key: lab-runtime, operator: Equal, value: kata, effect: NoSchedule}
RCYAML

kubectl get runtimeclass
kubectl get runtimeclass "$RC" -o yaml   # record .overhead (T3 uses it)
