#!/usr/bin/env bash
# Deletes everything the lab created. A deleted custom role ID can't be reused for up to 37 days.
set -euo pipefail
: "${CLUSTER:?source env.sh first}"
kubectl delete namespace "$NS" --ignore-not-found || true
gcloud container clusters delete "$CLUSTER" --zone="$ZONE" --quiet
gcloud storage rm -r "gs://${SNAPSHOTS_BUCKET_NAME}" || true
gcloud iam roles delete podSnapshotGcsReadWriter --project="$PROJECT_ID" --quiet || true
gcloud artifacts repositories delete "$AR_REPO" --location="$REGION" --quiet || true
