#!/usr/bin/env bash
# Snapshot bucket, IAM, PodSnapshotStorageConfig and PodSnapshotPolicy.
set -euo pipefail
source "$(dirname "$0")/../env.sh"
WI="${PROJECT_ID}.svc.id.goog"

gcloud storage buckets describe "gs://${SNAPSHOTS_BUCKET_NAME}" >/dev/null 2>&1 || \
  gcloud storage buckets create "gs://${SNAPSHOTS_BUCKET_NAME}" \
    --uniform-bucket-level-access --enable-hierarchical-namespace \
    --soft-delete-duration=0d --location="${REGION}"
gcloud storage managed-folders describe "gs://${SNAPSHOTS_BUCKET_NAME}/${SNAPSHOT_FOLDER}/" >/dev/null 2>&1 || \
  gcloud storage managed-folders create "gs://${SNAPSHOTS_BUCKET_NAME}/${SNAPSHOT_FOLDER}/"

gcloud iam roles describe "$ROLE_ID" --project "$PROJECT_ID" >/dev/null 2>&1 || \
  gcloud iam roles create "$ROLE_ID" --project="${PROJECT_ID}" \
    --permissions="storage.objects.get,storage.objects.create,storage.objects.delete,storage.folders.create"

kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create namespace "$NS"
kubectl -n "$NS" get sa "$KSA" >/dev/null 2>&1 || kubectl -n "$NS" create serviceaccount "$KSA"

bind() { # retry: a new custom role can take a minute to become usable
  for i in 1 2 3 4 5 6; do
    gcloud storage buckets add-iam-policy-binding "gs://${SNAPSHOTS_BUCKET_NAME}" --member="$1" --role="$2" >/dev/null && return 0
    sleep 20
  done
  return 1
}
bind "principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WI}/namespace/${NS}" roles/storage.bucketViewer
bind "principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WI}/subject/ns/${NS}/sa/${KSA}" "projects/${PROJECT_ID}/roles/${ROLE_ID}"
bind "principal://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WI}/subject/ns/${NS}/sa/${KSA}" roles/storage.objectUser
bind "serviceAccount:service-${PROJECT_NUMBER}@container-engine-robot.iam.gserviceaccount.com" roles/storage.objectUser
# Runner VM reads the bucket for snapshot sizes (gcloud storage du).
bind "serviceAccount:${RUNNER_SA}" roles/storage.objectViewer

envsubst < "${LAB_DIR}/manifests/snapshot-config.yaml" > "${STATE}/snapshot-config.rendered.yaml"
kubectl apply -f "${STATE}/snapshot-config.rendered.yaml"
for i in $(seq 1 30); do
  s1=$(kubectl get podsnapshotstorageconfigs lab-pssc-gcs -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
  s2=$(kubectl -n "$NS" get podsnapshotpolicies lab-psp -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
  [[ $s1 == True && $s2 == True ]] && break
  sleep 5
done
kubectl get podsnapshotstorageconfigs,podsnapshotpolicies -A -o wide | tee "${RESULTS}/snapshot-config-status.txt"
[[ $s1 == True && $s2 == True ]] || { echo "snapshot config not Ready"; exit 1; }
