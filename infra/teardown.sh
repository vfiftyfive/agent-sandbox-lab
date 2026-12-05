#!/usr/bin/env bash
# Tears down the cluster, the snapshot bucket and the runner VM.
set -uo pipefail
source "$(dirname "$0")/../env.sh"
kubectl delete namespace "$NS" --wait=true --timeout=5m
gcloud container clusters delete "$CLUSTER" --zone="$ZONE" --quiet
gcloud storage rm -r "gs://${SNAPSHOTS_BUCKET_NAME}"
gcloud iam roles delete "$ROLE_ID" --project="$PROJECT_ID"
gcloud artifacts repositories delete "$AR_REPO" --location="$REGION" --quiet
bash "$(dirname "$0")/runner.sh" delete
