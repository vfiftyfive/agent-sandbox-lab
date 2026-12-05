#!/usr/bin/env bash
# Writes results/env.json, built from live cluster state. Run on the runner VM.
source "$(dirname "$0")/lib.sh"
OUT=${RESULTS}/env.json

T=${STATE}/envjson; mkdir -p "$T"
gcloud container clusters describe "$CLUSTER" --zone "$ZONE" --project "$PROJECT_ID" --format=json | jq '{currentMasterVersion, releaseChannel}' > "$T/cl.json"
gcloud container node-pools list --cluster "$CLUSTER" --zone "$ZONE" --project "$PROJECT_ID" --format=json | jq '[.[] | {name, version, config: {machineType: .config.machineType, imageType: .config.imageType, sandboxConfig: .config.sandboxConfig}}]' > "$T/pools.json"
kubectl get nodes -o json | jq '{items: [.items[] | {metadata: {name: .metadata.name, labels: .metadata.labels}, status: {nodeInfo: .status.nodeInfo}}]}' > "$T/nodes.json"
kubectl get runtimeclass -o json | jq '[.items[] | {key: .metadata.name, value: {handler, overhead, scheduling}}] | from_entries' > "$T/rc.json"
cp "${RESULTS}/image.json" "$T/img.json" 2>/dev/null || echo '{}' > "$T/img.json"
clock="$(chronyc tracking 2>&1; echo '---'; timedatectl 2>&1)"
ctrl_img=$(kubectl -n agent-sandbox-system get deploy agent-sandbox-controller -o jsonpath='{.spec.template.spec.containers[*].image}')
kata_method=$(grep -o 'kata_install_method=.*' "${RESULTS}/kata-install.log" 2>/dev/null | tail -1 | cut -d= -f2)
kv=${RESULTS}/kata-version.txt
kata_ver="$(grep -m1 -oE 'kata-runtime +: [0-9.]+' "$kv" 2>/dev/null | awk '{print $NF}') (cloud-hypervisor $(grep -m1 -oE 'cloud-hypervisor v[0-9.]+' "$kv" 2>/dev/null | awk '{print $2}'))"
ho=$(cat "${STATE}/harness_overhead_s" 2>/dev/null || echo null)

jq -n \
  --arg date "$(date -u +%FT%TZ)" --arg region "${PROJECT_ID}/${REGION}" --arg zone "$ZONE" \
  --slurpfile cl_ "$T/cl.json" --slurpfile pools_ "$T/pools.json" --slurpfile nodes_ "$T/nodes.json" \
  --slurpfile rc_ "$T/rc.json" --slurpfile img_ "$T/img.json" \
  --arg asv "$AGENT_SANDBOX_VERSION" --arg asl "$AGENT_SANDBOX_LATEST" --arg ctrl "$ctrl_img" \
  --arg kata_rc "$KATA_RC" --arg kata_method "$kata_method" --arg kata_ver "$kata_ver" \
  --arg clock "$clock" --arg ho "$ho" --arg mcp "$MIN_CPU_PLATFORM" --arg ws "$WORKSPACE_MODE" '
$cl_[0] as $cl | $pools_[0] as $pools | $nodes_[0] as $nodes | $rc_[0] as $rc | $img_[0] as $img |
{
  date: $date, project_region: $region, zone: $zone,
  gke_version: $cl.currentMasterVersion, release_channel: ($cl.releaseChannel.channel // "" | ascii_downcase),
  node_versions: ([$pools[] | {key: .name, value: .version}] | from_entries),
  node_types: ([$pools[] | {key: (if .name=="default-pool" then "default" else .name end), value: .config.machineType}] | from_entries),
  node_images: ([$pools[] | {key: (if .name=="default-pool" then "default" else .name end), value: .config.imageType}] | from_entries),
  node_sandbox: ([$pools[] | {key: .name, value: (.config.sandboxConfig.type // null)}] | from_entries),
  min_cpu_platform: $mcp,
  node_kernels: ([$nodes.items[] | {key: .metadata.name, value: {pool: .metadata.labels["cloud.google.com/gke-nodepool"], kernel: .status.nodeInfo.kernelVersion, os: .status.nodeInfo.osImage, containerd: .status.nodeInfo.containerRuntimeVersion, cpu_platform: (.metadata.labels["cloud.google.com/gke-cpu-platform"] // null)}}] | from_entries),
  agent_sandbox_version: $asv, agent_sandbox_controller_image: $ctrl, agent_sandbox_latest_release: $asl,
  kata_version: $kata_ver, kata_runtimeclass: $kata_rc, kata_install_method: $kata_method,
  runtimeclass_overhead: $rc,
  agent_image: ($img.agent_image // ""), agent_image_digest: ($img.agent_image_digest // ""),
  agent_image_compressed_mb: ($img.agent_image_compressed_mb // null), agent_image_compressed_bytes: ($img.agent_image_compressed_bytes // null),
  pod_requests: {cpu: "250m", memory: "512Mi"}, pod_limits: {cpu: "1", memory: "1Gi"},
  workspace_mode: $ws,
  clock_sync: $clock, harness_overhead_s: (if $ho == "null" then null else ($ho|tonumber) end)
}' > "$OUT"
cat "$OUT"
