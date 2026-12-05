#!/usr/bin/env bash
# Worker for t6-burst.sh: resume one sandbox and record its own patch and Ready timestamps.
source "$(dirname "$0")/lib.sh"
sb=$1 dir=$2
t_patch=$(now)
k patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Running"}}' >/dev/null
rc=0
k wait --for=condition=Ready "sandbox/$sb" --timeout=900s >/dev/null || rc=$?
t_ready=$(now)
pod=$(pod_of_sandbox "$sb" || echo "")
echo "${sb} ${t_patch} ${t_ready} ${pod} ${rc}" > "${dir}/${sb}.resume"
