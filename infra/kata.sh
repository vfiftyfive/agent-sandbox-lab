#!/usr/bin/env bash
# Kata pool. Tries the GKE-managed microVM sandbox first (Kata + Cloud Hypervisor, RuntimeClass "microvm").
# Falls back to kata-deploy from the agent-sandbox kata-gke-sandbox example, scoped to lab-runtime=kata.
set -euo pipefail
source "$(dirname "$0")/../env.sh"
LOG=${RESULTS}/kata-install.log
: > "$LOG"

{
  echo "## gcloud version"; gcloud version
  echo "## node-pools create --help | grep -A5 sandbox"
  gcloud container node-pools create --help | grep -A5 -- '--sandbox=' || true
} >> "$LOG" 2>&1

if gcloud container node-pools describe kata --cluster "$CLUSTER" --zone "$ZONE" >/dev/null 2>&1; then
  echo "kata pool exists"; kubectl get runtimeclass; exit 0
fi

# gcloud 594 help still says "only gvisor" but the client accepts type=microvm (documented by GKE).
if [[ ${SKIP_MICROVM:-0} != 1 ]]; then
  echo "## microvm attempt" >> "$LOG"
  if gcloud container node-pools create kata --cluster="$CLUSTER" --zone="$ZONE" \
      --machine-type=n2-standard-4 --num-nodes=1 --no-enable-autoscaling \
      --min-cpu-platform="$MIN_CPU_PLATFORM" \
      --image-type=UBUNTU_CONTAINERD \
      --sandbox type=microvm \
      --enable-nested-virtualization \
      --node-labels=nested-virtualization=enabled,lab-runtime=kata \
      --node-taints=lab-runtime=kata:NoSchedule >> "$LOG" 2>&1; then
    echo microvm > "${STATE}/kata_rc"
    echo "kata_install_method=gke-managed-microvm" | tee -a "$LOG"
    kubectl get runtimeclass -o wide | tee -a "$LOG"
    exit 0
  fi
  echo "microvm pool creation failed; falling back to kata-deploy (see $LOG)" | tee -a "$LOG"
fi

echo "## microvm not offered by gcloud; kata-deploy fallback" >> "$LOG"
gcloud container node-pools create kata --cluster="$CLUSTER" --zone="$ZONE" \
  --machine-type=n2-standard-4 --num-nodes=1 --no-enable-autoscaling \
  --min-cpu-platform="$MIN_CPU_PLATFORM" \
  --image-type=UBUNTU_CONTAINERD \
  --enable-nested-virtualization \
  --node-labels=nested-virtualization=enabled,lab-runtime=kata \
  --node-taints=lab-runtime=kata:NoSchedule >> "$LOG" 2>&1
KATA_VERSION=3.2.0
kubectl apply -f "https://raw.githubusercontent.com/kata-containers/kata-containers/${KATA_VERSION}/tools/packaging/kata-deploy/kata-rbac/base/kata-rbac.yaml"
curl -sSL "https://raw.githubusercontent.com/kata-containers/kata-containers/${KATA_VERSION}/tools/packaging/kata-deploy/kata-deploy/base/kata-deploy.yaml" > "${STATE}/kata-deploy.yaml"
kubectl apply -f "${STATE}/kata-deploy.yaml"
kubectl -n kube-system patch ds kata-deploy --type=merge -p \
  '{"spec":{"template":{"spec":{"nodeSelector":{"lab-runtime":"kata"},"tolerations":[{"key":"lab-runtime","operator":"Equal","value":"kata","effect":"NoSchedule"}]}}}}'
kubectl -n kube-system rollout status daemonset/kata-deploy --timeout=10m
kubectl apply -f - <<EOF
apiVersion: node.k8s.io/v1
kind: RuntimeClass
metadata:
  name: kata-qemu
handler: kata-qemu
scheduling:
  nodeSelector:
    lab-runtime: kata
  tolerations:
  - {key: lab-runtime, operator: Equal, value: kata, effect: NoSchedule}
EOF
echo kata-qemu > "${STATE}/kata_rc"
echo "kata_install_method=kata-deploy-${KATA_VERSION}-scoped" | tee -a "$LOG"
kubectl get runtimeclass -o wide | tee -a "$LOG"
