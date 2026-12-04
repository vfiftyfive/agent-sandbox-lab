#!/usr/bin/env bash
# GKE Standard, Rapid channel, Pod snapshots on, Workload Identity, Dataplane V2 (enforces NetworkPolicy).
# Pod snapshots need GKE >= 1.35.3-gke.1234000; Agent Sandbox needs >= 1.35.2-gke.1269000.
set -euo pipefail
: "${PROJECT_ID:?source env.sh first}"
gcloud container clusters create "$CLUSTER" \
  --zone="$ZONE" \
  --release-channel=rapid \
  --enable-pod-snapshots \
  --enable-dataplane-v2 \
  --workload-pool="${PROJECT_ID}.svc.id.goog" \
  --workload-metadata=GKE_METADATA \
  --machine-type=n2-standard-2 \
  --num-nodes=1
gcloud container clusters get-credentials "$CLUSTER" --zone="$ZONE"
kubectl version
