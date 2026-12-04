#!/usr/bin/env bash
# Worker for the T6 drain: claim once and print "<claim>,<t0>,<t_ready>,<sandbox>,<prewarmed>".
# A sandbox created before its claim was pre-warmed by the pool; one created after was built on demand.
source "$(dirname "$0")/lib.sh"
c=$1; pool=$2
t0=$(now)
render claim "$c" "$pool" | kubectl apply -f - >/dev/null
if wait_claim_ready "$c" 900s; then t_ready=$(now); else t_ready=NA; fi
sb=$(claim_sandbox "$c")
prewarmed=$(python3 - "$($K get sandboxclaim "$c" -o jsonpath='{.metadata.creationTimestamp}')" \
  "$($K get sandbox "$sb" -o jsonpath='{.metadata.creationTimestamp}')" <<'PY'
import sys
from datetime import datetime
f = lambda s: datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ")
print("true" if f(sys.argv[2]) < f(sys.argv[1]) else "false")
PY
)
echo "$c,$t0,$t_ready,$sb,$prewarmed"
