#!/usr/bin/env bash
# Harness overhead: median of 20 timed `kubectl get sandbox -n agents`.
source "$(dirname "$0")/lib.sh"
CSV=${RESULTS}/harness-overhead.csv
echo "run,t_start,t_end,elapsed_s" > "$CSV"
vals=()
for i in $(seq 1 20); do
  a=$(now); kubectl get sandbox -n "$NS" >/dev/null 2>&1; b=$(now)
  e=$(sub "$a" "$b"); vals+=("$e")
  echo "${i},${a},${b},${e}" >> "$CSV"
done
med=$($U median "${vals[@]}")
echo "$med" > "${STATE}/harness_overhead_s"
echo "harness_overhead_s=${med}"
