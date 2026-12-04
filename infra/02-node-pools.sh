#!/usr/bin/env bash
# One n2-standard-4 pool per runtime, autoscaling off. No E2 anywhere: Pod snapshots don't support it.
set -euo pipefail
: "${CLUSTER:?source env.sh first}"

# runc baseline
gcloud container node-pools create runc --cluster="$CLUSTER" --zone="$ZONE" \
  --machine-type=n2-standard-4 --num-nodes=1 \
  --node-labels=lab-runtime=runc --node-taints=lab-runtime=runc:NoSchedule

# gVisor (GKE Sandbox). Two nodes so the wake-up burst (T6) has room.
gcloud container node-pools create gvisor --cluster="$CLUSTER" --zone="$ZONE" \
  --machine-type=n2-standard-4 --num-nodes=2 \
  --sandbox type=gvisor --node-labels=lab-runtime=gvisor

# Kata: Ubuntu image with nested virtualization.
# Before running this, check whether GKE Sandbox offers a managed microVM type on your version:
#   gcloud container node-pools create --help | grep -A8 -- '--sandbox'
# If it does, you can create this pool with it and skip infra/03-kata.sh.
gcloud container node-pools create kata --cluster="$CLUSTER" --zone="$ZONE" \
  --machine-type=n2-standard-4 --num-nodes=1 \
  --image-type=UBUNTU_CONTAINERD \
  --enable-nested-virtualization \
  --node-labels=nested-virtualization=enabled,lab-runtime=kata \
  --node-taints=lab-runtime=kata:NoSchedule

kubectl get nodes -L lab-runtime,cloud.google.com/gke-nodepool
