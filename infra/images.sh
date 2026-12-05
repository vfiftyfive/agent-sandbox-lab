#!/usr/bin/env bash
# Build both images with Cloud Build; record digest and compressed size.
set -euo pipefail
source "$(dirname "$0")/../env.sh"

gcloud artifacts repositories describe "$AR_REPO" --location="$REGION" >/dev/null 2>&1 || \
  gcloud artifacts repositories create "$AR_REPO" --repository-format=docker --location="$REGION"
gcloud builds submit "${LAB_DIR}/lab/agent" --tag "${IMG}/toy-agent:v1" --region="$REGION"
gcloud builds submit "${LAB_DIR}/lab/mcp-stub" --tag "${IMG}/mcp-stub:v1" --region="$REGION"

digest=$(gcloud artifacts docker images describe "${IMG}/toy-agent:v1" --format='value(image_summary.digest)')
gcloud artifacts docker images list "${IMG}/toy-agent" --include-tags --format=json > "${STATE}/toy-agent-images.json"
size=$(jq -r --arg d "$digest" '.[] | select(.version==$d) | .metadata.imageSizeBytes' "${STATE}/toy-agent-images.json")
jq -n --arg image "${IMG}/toy-agent:v1" --arg digest "$digest" --arg size "$size" \
  '{agent_image:$image, agent_image_digest:$digest, agent_image_compressed_bytes:($size|tonumber),
    agent_image_compressed_mb:(($size|tonumber)/1000000)}' | tee "${RESULTS}/image.json"
