#!/usr/bin/env bash
# Cluster plus runc and gvisor node pools. The Kata pool is created in kata.sh.
set -euo pipefail
source "$(dirname "$0")/../env.sh"
gcloud config set project "$PROJECT_ID" >/dev/null

if ! gcloud container clusters describe "$CLUSTER" --zone "$ZONE" >/dev/null 2>&1; then
  gcloud container clusters create "$CLUSTER" \
    --zone="$ZONE" \
    --release-channel=rapid \
    --enable-pod-snapshots \
    --workload-pool="${PROJECT_ID}.svc.id.goog" \
    --workload-metadata=GKE_METADATA \
    --machine-type=n2-standard-2 \
    --num-nodes=1
fi
gcloud container clusters get-credentials "$CLUSTER" --zone="$ZONE"

pool_exists() { gcloud container node-pools describe "$1" --cluster "$CLUSTER" --zone "$ZONE" >/dev/null 2>&1; }

pool_exists runc || gcloud container node-pools create runc --cluster="$CLUSTER" --zone="$ZONE" \
  --machine-type=n2-standard-4 --num-nodes=1 --no-enable-autoscaling \
  --min-cpu-platform="$MIN_CPU_PLATFORM" \
  --node-labels=lab-runtime=runc --node-taints=lab-runtime=runc:NoSchedule

pool_exists gvisor || gcloud container node-pools create gvisor --cluster="$CLUSTER" --zone="$ZONE" \
  --machine-type=n2-standard-4 --num-nodes=2 --no-enable-autoscaling \
  --min-cpu-platform="$MIN_CPU_PLATFORM" \
  --sandbox type=gvisor --node-labels=lab-runtime=gvisor

kubectl get nodes -L lab-runtime -L cloud.google.com/gke-nodepool
