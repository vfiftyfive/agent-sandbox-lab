#!/usr/bin/env bash
# Worker for t6-drain.sh: one claim with its own t0 and t_ready.
source "$(dirname "$0")/lib.sh"
round=$1 j=$2 dir=$3
c="t6d-r${round}-c${j}"
$R claim "$c" pool-gvisor-idle t6-drain > "${dir}/${c}.json"
t0=$(now)
k apply -f "${dir}/${c}.json" >/dev/null
rc=0
k wait --for=condition=Ready "sandboxclaim/$c" --timeout=900s >/dev/null || rc=$?
t_ready=$(now)
echo "${c} ${t0} ${t_ready} ${rc}" > "${dir}/${c}.claim"
