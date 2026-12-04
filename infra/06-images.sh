#!/usr/bin/env bash
# Build both images with Cloud Build and record the agent image digest.
set -euo pipefail
: "${IMG:?source env.sh first}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
gcloud artifacts repositories create "$AR_REPO" --repository-format=docker --location="$REGION" || true
gcloud builds submit "$ROOT/agent" --tag "${IMG}/toy-agent:v1"
gcloud builds submit "$ROOT/mcp-stub" --tag "${IMG}/mcp-stub:v1"
gcloud artifacts docker images describe "${IMG}/toy-agent:v1" --format='value(image_summary.digest)'
