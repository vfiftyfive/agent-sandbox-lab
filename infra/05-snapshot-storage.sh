#!/usr/bin/env bash
# Bucket, IAM and the Pod snapshot storage config and policy, following Google's Pod snapshot guide.
set -euo pipefail
: "${SNAPSHOTS_BUCKET_NAME:?source env.sh first}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WI_POOL="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${PROJECT_ID}.svc.id.goog"

gcloud storage buckets create "gs://${SNAPSHOTS_BUCKET_NAME}" \
  --uniform-bucket-level-access --enable-hierarchical-namespace \
  --soft-delete-duration=0d --location="${REGION}"
gcloud storage managed-folders create "gs://${SNAPSHOTS_BUCKET_NAME}/${SNAPSHOT_FOLDER}/"

gcloud iam roles create podSnapshotGcsReadWriter --project="${PROJECT_ID}" \
  --permissions="storage.objects.get,storage.objects.create,storage.objects.delete,storage.folders.create"

kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" create serviceaccount "$KSA" --dry-run=client -o yaml | kubectl apply -f -

gcloud storage buckets add-iam-policy-binding "gs://${SNAPSHOTS_BUCKET_NAME}" \
  --member="principalSet://iam.googleapis.com/${WI_POOL}/namespace/${NS}" \
  --role="roles/storage.bucketViewer"
gcloud storage buckets add-iam-policy-binding "gs://${SNAPSHOTS_BUCKET_NAME}" \
  --member="principal://iam.googleapis.com/${WI_POOL}/subject/ns/${NS}/sa/${KSA}" \
  --role="projects/${PROJECT_ID}/roles/podSnapshotGcsReadWriter"
gcloud storage buckets add-iam-policy-binding "gs://${SNAPSHOTS_BUCKET_NAME}" \
  --member="principal://iam.googleapis.com/${WI_POOL}/subject/ns/${NS}/sa/${KSA}" \
  --role="roles/storage.objectUser"
gcloud storage buckets add-iam-policy-binding "gs://${SNAPSHOTS_BUCKET_NAME}" \
  --member="serviceAccount:service-${PROJECT_NUMBER}@container-engine-robot.iam.gserviceaccount.com" \
  --role="roles/storage.objectUser"

envsubst < "$ROOT/manifests/snapshot-config.yaml" | kubectl apply -f -
kubectl get podsnapshotstorageconfigs,podsnapshotpolicies -A
