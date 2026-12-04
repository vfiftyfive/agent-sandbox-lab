#!/usr/bin/env bash
# T5: what a Pod snapshot and a suspend/resume do to a Kata sandbox. Records raw outputs verbatim.
source "$(dirname "$0")/lib.sh"
ITERS=${ITERS:-3}; OUT=$RESULTS/t5.md
echo "# T5 raw results ($(date -u +%FT%TZ))" > "$OUT"
for (( i=1; i<=ITERS; i++ )); do
  sb=t5-kata-i$i
  render sandbox kata active "$sb" | kubectl apply -f - >/dev/null
  wait_sandbox_ready "$sb" 600s
  pod=$(pod_of_sandbox "$sb"); sleep 60
  pre=$(agent_state "$pod")
  render trigger "$sb" "$pod" | kubectl apply -f - >/dev/null
  sleep 120
  {
    echo; echo "## Iteration $i"; echo; echo "### Snapshot trigger"; echo '```'
    $K describe podsnapshotmanualtrigger "$sb" 2>&1
    $K get podsnapshots.podsnapshot.gke.io -o wide 2>&1
    echo '```'
  } >> "$OUT"
  t_susp=$(now)
  $K patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Suspended"}}' >/dev/null
  $K wait "pod/$pod" --for=delete --timeout=300s >/dev/null || true
  t_gone=$(now); sleep 30
  t_res=$(now)
  $K patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Running"}}' >/dev/null
  if wait_sandbox_ready "$sb" 600s; then
    t_ready=$(now); pod2=$(pod_of_sandbox "$sb"); post=$(agent_state "$pod2")
  else
    t_ready=NA; post="(sandbox never became Ready)"
  fi
  {
    echo; echo "### Suspend and resume"; echo
    echo "- suspend to pod gone: $(dt "$t_susp" "$t_gone") s"
    echo "- resume to Ready: $([[ $t_ready != NA ]] && dt "$t_res" "$t_ready" || echo NA) s"
    echo "- state before: \`$pre\`"
    echo "- state after: \`$post\`"
    echo; echo '```'; $K describe sandbox "$sb" 2>&1 | tail -30; echo '```'
  } >> "$OUT"
  $K delete podsnapshotmanualtrigger "$sb" --ignore-not-found >/dev/null
  delete_sandbox "$sb"
done
log "wrote $OUT"
