#!/usr/bin/env bash
# Saves cluster, node and image versions to results/env.json, plus how long a kubectl call takes.
source "$(dirname "$0")/lib.sh"
samples=()
for _ in $(seq 1 20); do t0=$(now); $K get sandbox >/dev/null 2>&1; samples+=("$(dt "$t0" "$(now)")"); done
overhead=$(printf '%s\n' "${samples[@]}" | sort -n | awk '{a[NR]=$1} END {print (NR%2 ? a[(NR+1)/2] : (a[NR/2]+a[NR/2+1])/2)}')
latest=$(git ls-remote --tags --refs https://github.com/kubernetes-sigs/agent-sandbox.git | awk -F/ '{print $3}' | sort -V | tail -1)
digest=$(gcloud artifacts docker images describe "${IMG}/toy-agent:v1" --format='value(image_summary.digest)' 2>/dev/null || true)
clock=$( (chronyc tracking 2>/dev/null || timedatectl 2>/dev/null) | tr '\n' ' ' | head -c 400)
python3 - "$overhead" "$latest" "$digest" "$clock" > "$RESULTS/env.json" <<'PY'
import json, os, subprocess, sys
def sh(c): return subprocess.run(c, shell=True, capture_output=True, text=True).stdout.strip()
nodes = json.loads(sh("kubectl get nodes -o json"))["items"]
by_rt = {}
for n in nodes:
    rt = n["metadata"]["labels"].get("lab-runtime", "default")
    by_rt.setdefault(rt, n)
rcs = json.loads(sh("kubectl get runtimeclass -o json"))["items"]
cluster = json.loads(sh(f'gcloud container clusters describe {os.environ["CLUSTER"]} --zone {os.environ["ZONE"]} --format=json'))
print(json.dumps({
    "date": sh("date -u +%FT%TZ"), "region": os.environ.get("REGION"), "zone": os.environ.get("ZONE"),
    "gke_version": cluster.get("currentMasterVersion"), "release_channel": cluster.get("releaseChannel", {}).get("channel"),
    "node_types": {rt: n["metadata"]["labels"].get("node.kubernetes.io/instance-type") for rt, n in by_rt.items()},
    "node_images": {rt: n["status"]["nodeInfo"].get("osImage") for rt, n in by_rt.items()},
    "node_kernels": {rt: n["status"]["nodeInfo"].get("kernelVersion") for rt, n in by_rt.items()},
    "agent_sandbox_version": os.environ.get("AGENT_SANDBOX_VERSION"), "agent_sandbox_latest_release": sys.argv[2],
    "kata_version": os.environ.get("KATA_VERSION"), "kata_runtimeclass": os.environ.get("KATA_RUNTIMECLASS", "kata-qemu"),
    "kata_install_method": "kata-deploy (infra/03-kata.sh)",
    "runtimeclass_overhead": {r["metadata"]["name"]: r.get("overhead") for r in rcs},
    "agent_image": os.environ["IMG"] + "/toy-agent:v1", "agent_image_digest": sys.argv[3],
    "agent_image_compressed_mb": None,
    "pod_requests": {"cpu": "250m", "memory": "512Mi"},
    "clock_sync": sys.argv[4], "harness_overhead_s": float(sys.argv[1]),
}, indent=2))
PY
log "wrote $RESULTS/env.json (fill agent_image_compressed_mb from Artifact Registry)"
