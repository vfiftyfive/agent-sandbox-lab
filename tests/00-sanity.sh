#!/usr/bin/env bash
# Run this first. Checks each runtime is really what it says (kernel check) and that the agent
# can reach the MCP stub. For a quick snapshot check: ROUNDS=1 ITERS=1 tests/t4-suspend-resume.sh
source "$(dirname "$0")/lib.sh"
OUT=$RESULTS/runtime-proof.txt; : > "$OUT"
fail=0
for rt in runc gvisor kata; do
  sb=sanity-$rt
  render sandbox "$rt" active "$sb" | kubectl apply -f - >/dev/null
  wait_sandbox_ready "$sb"
  pod=$(pod_of_sandbox "$sb"); node=$(node_of_pod "$pod")
  node_kernel=$(kubectl get node "$node" -o jsonpath='{.status.nodeInfo.kernelVersion}')
  pod_kernel=$($K exec "$pod" -c agent -- uname -r)
  {
    echo "== $rt pod=$pod node=$node"
    echo "node kernel: $node_kernel"
    echo "pod kernel:  $pod_kernel"
    [[ $rt == gvisor ]] && { echo "dmesg:"; $K exec "$pod" -c agent -- dmesg 2>&1 | head -5; }
  } >> "$OUT"
  if [[ $rt == runc && "$pod_kernel" != "$node_kernel" ]]; then echo "FAIL runc kernel differs" >> "$OUT"; fail=1; fi
  if [[ $rt != runc && "$pod_kernel" == "$node_kernel" ]]; then echo "FAIL $rt shares the node kernel" >> "$OUT"; fail=1; fi
  sleep 5
  st=$(agent_state "$pod")
  echo "state: $st" >> "$OUT"
  python3 -c 'import json,sys; sys.exit(0 if json.loads(sys.argv[1])["mcp_connected"] else 1)' "$st" \
    || { echo "FAIL $rt agent not connected to the MCP stub" >> "$OUT"; fail=1; }
  delete_sandbox "$sb"
done
echo "nodes: $(kubectl get nodes -L lab-runtime --no-headers | awk '{print $1, $NF}' | tr '\n' ';')" >> "$OUT"
cat "$OUT"
(( fail == 0 )) && log "sanity passed" || { log "sanity FAILED, stop here"; exit 1; }
