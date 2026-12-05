#!/usr/bin/env bash
# Worker for t6-burst.sh: suspend one sandbox and wait for its pod to be deleted.
source "$(dirname "$0")/lib.sh"
sb=$1 pod=$2
k patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Suspended"}}' >/dev/null
wait_pod_gone "$pod" 600s
