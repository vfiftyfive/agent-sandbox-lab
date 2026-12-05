#!/usr/bin/env bash
# Sanity gates. Usage: sanity.sh proof|kata-version|smoke|baseline|all
source "$(dirname "$0")/lib.sh"
PROOF=${RESULTS}/runtime-proof.txt

proof() {
  : > "$PROOF"
  local fail=0
  for rt in runc gvisor kata; do
    sb="sanity-${rt}"
    $R sandbox "$sb" "$rt" active sanity | k apply -f - >/dev/null
  done
  for rt in runc gvisor kata; do
    sb="sanity-${rt}"
    k wait --for=condition=Ready "sandbox/$sb" --timeout=600s >/dev/null
    pod=$(pod_of_sandbox "$sb"); node=$(node_of "$pod")
    nk=$(kubectl get node "$node" -o jsonpath='{.status.nodeInfo.kernelVersion}')
    pk=$(k exec "$pod" -c agent -- uname -r)
    {
      echo "=== ${rt}: sandbox ${sb}, pod ${pod} (pod name == sandbox name: $([[ $pod == "$sb" ]] && echo yes || echo no)), node ${node} (lab-runtime=$(node_rt "$node"))"
      echo "runtimeClassName: $(k get pod "$pod" -o jsonpath='{.spec.runtimeClassName}')"
      echo "node kernel: ${nk}"
      echo "pod  uname -r: ${pk}"
    } >> "$PROOF"
    case $rt in
      runc)
        if [[ $pk == "$nk" ]]; then echo "PASS runc: pod kernel equals node kernel" >> "$PROOF"; else echo "FAIL runc" >> "$PROOF"; fail=1; fi ;;
      gvisor)
        dm=$(k exec "$pod" -c agent -- dmesg 2>&1 | head -20 || true)
        printf 'dmesg | head:\n%s\n' "$dm" >> "$PROOF"
        if [[ $pk != "$nk" ]] && grep -qi "gvisor\|Starting gVisor" <<<"$dm"; then echo "PASS gvisor: kernel differs and dmesg shows gVisor boot messages" >> "$PROOF"; else echo "FAIL gvisor" >> "$PROOF"; fail=1; fi ;;
      kata)
        pn=$(k exec "$pod" -c agent -- cat /sys/class/dmi/id/product_name 2>&1 || true)
        echo "pod /sys/class/dmi/id/product_name: ${pn}" >> "$PROOF"
        if [[ $pk != "$nk" ]]; then echo "PASS kata (${KATA_RC}): pod kernel differs from node kernel" >> "$PROOF"; else echo "FAIL kata" >> "$PROOF"; fail=1; fi ;;
    esac
    # Agent works: mcp_connected true; TOOL lines from this pod in active mode.
    ok=false
    for w in $(seq 1 30); do
      get_state "$pod" "${STATE}/sanity-${rt}.json" && [[ $($U jget "${STATE}/sanity-${rt}.json" mcp_connected) == true ]] && { ok=true; break; }
      sleep 1
    done
    stub_logs "${STATE}/sanity-stub.log" 10m
    tools=$(grep -c "\"agent\": \"${pod}\"" "${STATE}/sanity-stub.log" | tr -d ' ' || true)
    tool_lines=$(grep "\"TOOL\"" "${STATE}/sanity-stub.log" | grep -c "\"agent\": \"${pod}\"" || true)
    {
      echo "agent state: $(cat "${STATE}/sanity-${rt}.json")"
      echo "mcp_connected true: ${ok}; stub lines from pod: ${tools}; TOOL lines from pod: ${tool_lines}"
      echo
    } >> "$PROOF"
    [[ $ok == true && ${tool_lines:-0} -gt 0 ]] || fail=1
  done
  k delete sandboxes -l lab-test=sanity --wait=false >/dev/null
  cleanup_lab
  cat "$PROOF"
  [[ $fail -eq 0 ]] || { echo "SANITY PROOF FAILED"; exit 2; }
}

kata_version() {
  local node out=${RESULTS}/kata-version.txt
  node=$(kubectl get nodes -l lab-runtime=kata -o jsonpath='{.items[0].metadata.name}')
  k delete pod kata-probe --ignore-not-found >/dev/null
  k apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata: {name: kata-probe, namespace: ${NS}}
spec:
  nodeName: ${node}
  hostPID: true
  restartPolicy: Never
  tolerations: [{operator: Exists}]
  containers:
  - name: probe
    image: ubuntu:24.04
    securityContext: {privileged: true}
    command: ["chroot", "/host", "sh", "-c"]
    args:
    - |
      echo "## node ${node}"; uname -r; cat /etc/os-release | head -3
      echo "## kata/cloud-hypervisor binaries"
      for f in \$(find / -xdev \( -name 'containerd-shim-kata*' -o -name 'cloud-hypervisor' -o -name 'kata-runtime' -o -name 'qemu-system-x86_64' \) -type f 2>/dev/null | head -20); do
        echo "\$f"; "\$f" --version 2>&1 | head -3
      done
      echo "## containerd runtimes"
      (containerd config dump 2>/dev/null || cat /etc/containerd/config.toml) | grep -iE -A4 'runtimes\.(kata|microvm|gvisor|runsc)' | head -60
    volumeMounts: [{name: host, mountPath: /host}]
  volumes: [{name: host, hostPath: {path: /}}]
EOF
  k wait --for=jsonpath='{.status.phase}'=Succeeded pod/kata-probe --timeout=180s >/dev/null || true
  k logs kata-probe > "$out" 2>&1 || true
  k delete pod kata-probe --wait=false >/dev/null
  cat "$out"
}

smoke() {
  # Snapshot smoke test: one T4 cycle.
  CSV=${RESULTS}/t4-smoke.csv ITERS=1 PASS=smoke bash "${SCRIPTS}/t4.sh" 0
  local row
  row=$(tail -1 "${RESULTS}/t4-smoke.csv")
  python3 - "$row" <<'PY'
import sys
c = sys.argv[1].split(",")
same, cpre, cpost, fpre, fpost = c[10], int(c[11]), int(c[12]), int(c[13]), int(c[14])
print(f"smoke: boot_id_same={same} counter {cpre}->{cpost} files {fpre}->{fpost}")
ok = same == "true" and cpost >= cpre
print("SMOKE PASS (state restored)" if ok else "SMOKE FAIL (no restore)")
print("FILES OK" if fpost >= fpre else "FILES LOST")
sys.exit(0 if ok else 2)
PY
}

baseline() {
  nodes_fp > "${STATE}/nodes-baseline.txt"
  kubectl get nodes -o wide -L lab-runtime -L cloud.google.com/gke-nodepool > "${RESULTS}/nodes-baseline.txt"
  cat "${RESULTS}/nodes-baseline.txt"
}

case ${1:-all} in
  proof) proof ;;
  kata-version) kata_version ;;
  smoke) smoke ;;
  baseline) baseline ;;
  all) baseline; proof; kata_version; smoke; bash "${SCRIPTS}/harness_overhead.sh" ;;
esac
