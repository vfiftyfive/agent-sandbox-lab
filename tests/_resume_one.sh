#!/usr/bin/env bash
# Worker for T6: resume one sandbox and print "<sandbox>,<t_patch>,<t_ready>".
source "$(dirname "$0")/lib.sh"
sb=$1
t_patch=$(now)
$K patch sandbox "$sb" --type=merge -p '{"spec":{"operatingMode":"Running"}}' >/dev/null
if wait_sandbox_ready "$sb" 900s; then t_ready=$(now); else t_ready=NA; fi
echo "$sb,$t_patch,$t_ready"
