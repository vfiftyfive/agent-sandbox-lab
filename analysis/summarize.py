#!/usr/bin/env python3
"""Summarize every results CSV: n, median, p95, min, max, per-round medians and round drift.

Warm-up rows (warmup=true) are excluded from the statistics and listed separately.
p95 uses the nearest-rank method; with fewer than 20 samples it is reported but flagged.
Writes results/summary-stats.md and results/t6-burst-figure.csv. Standard library only.

Usage: analysis/summarize.py [results-dir]
"""
import csv
import math
import os
import statistics
import sys
from collections import defaultdict

RES = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "..", "results")
out = []


def rows(name):
    path = os.path.join(RES, name)
    if not os.path.exists(path):
        return []
    with open(path) as f:
        return list(csv.DictReader(f))


def num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def p95(xs):
    s = sorted(xs)
    return s[max(0, math.ceil(0.95 * len(s)) - 1)]


def stats(label, data, key, by_round="round"):
    """data: list of row dicts already filtered; key: column to summarize."""
    vals = [num(r[key]) for r in data if num(r[key]) is not None]
    warm = [num(r[key]) for r in data if r.get("warmup") == "true" and num(r[key]) is not None]
    main = [num(r[key]) for r in data if r.get("warmup") != "true" and num(r[key]) is not None]
    missing = len(data) - len(vals)
    if not main:
        out.append(f"| {label} | {key} | 0 | – | – | – | – | – | – | missing={missing} |")
        return None
    med = statistics.median(main)
    rounds = defaultdict(list)
    for r in data:
        if r.get("warmup") != "true" and num(r[key]) is not None:
            rounds[r.get(by_round, "1")].append(num(r[key]))
    rmeds = {k: statistics.median(v) for k, v in sorted(rounds.items())}
    drift = max(abs(m - med) / med * 100 for m in rmeds.values()) if med else 0
    flags = []
    if len(main) < 20:
        flags.append("p95 n<20")
    if drift > 20:
        flags.append("UNSTABLE >20% round drift")
    if missing:
        flags.append(f"missing={missing}")
    outliers = [x for x in main if med and x > 3 * med]
    if outliers:
        flags.append(f"{len(outliers)} >3x median")
    rm = " ".join(f"r{k}:{v:.3f}" for k, v in rmeds.items())
    wm = f"{statistics.median(warm):.3f}" if warm else "–"
    out.append(f"| {label} | {key} | {len(main)} | {med:.3f} | {p95(main):.3f} | {min(main):.3f} | "
               f"{max(main):.3f} | {rm} | {drift:.0f}% (warm-up {wm}) | {', '.join(flags)} |")
    return med


HEADER = ("| test | metric | n | median | p95 | min | max | round medians | max round drift | flags |\n"
          "|---|---|---|---|---|---|---|---|---|---|")

# T1 and T2
t1 = rows("t1.csv")
t2 = rows("t2.csv")
if t1 or t2:
    out.append("## T1 cold start and T2 warm pool (seconds)\n")
    out.append(HEADER)
    for pass_ in sorted({r.get("pass", "1") for r in t1}):
        for rt in ("runc", "gvisor", "kata"):
            d = [r for r in t1 if r["runtime"] == rt and r.get("pass", "1") == pass_]
            if d:
                for k in ("ready_s", "state_s"):
                    stats(f"T1 {rt} pass {pass_}", d, k)
    for k in ("ready_s", "state_s"):
        stats("T2 gVisor warm pool", t2, k)
    out.append("")

# T3
t3 = rows("t3.csv")
if t3:
    counts = {(r["round"], r["runtime"]): int(r["ready"]) for r in rows("t3-count.csv")}
    out.append("## T3 idle footprint per sandbox (node-level delta)\n")
    out.append("| runtime | round | sandboxes Ready | CPU m per sandbox | MiB per sandbox | fit by requests | fit by usage |")
    out.append("|---|---|---|---|---|---|---|")
    per_rt = defaultdict(lambda: {"cpu": [], "mem": []})
    for (rnd, rt) in sorted({(r["round"], r["runtime"]) for r in t3}):
        base = [r for r in t3 if r["round"] == rnd and r["runtime"] == rt and r["phase"] == "baseline"]
        load = [r for r in t3 if r["round"] == rnd and r["runtime"] == rt and r["phase"] == "loaded"]
        if not base or not load:
            continue
        n = counts.get((rnd, rt), 10) or 1
        bc = statistics.median(num(r["node_cpu_m"]) for r in base)
        bm = statistics.median(num(r["node_mem_mib"]) for r in base)
        lc = statistics.median(num(r["node_cpu_m"]) for r in load)
        lm = statistics.median(num(r["node_mem_mib"]) for r in load)
        cpu, mem = (lc - bc) / n, (lm - bm) / n
        per_rt[rt]["cpu"].append(cpu)
        per_rt[rt]["mem"].append(mem)
        a_cpu, a_mem = num(base[0]["alloc_cpu_m"]), num(base[0]["alloc_mem_mib"])
        r_cpu, r_mem = num(base[0]["requested_cpu_m"]), num(base[0]["requested_mem_mib"])
        l_cpu, l_mem = num(load[0]["requested_cpu_m"]), num(load[0]["requested_mem_mib"])
        req_cpu, req_mem = (l_cpu - r_cpu) / n, (l_mem - r_mem) / n  # request + RuntimeClass overhead
        fit_req = min(math.floor((a_cpu - r_cpu) / req_cpu), math.floor((a_mem - r_mem) / req_mem)) if req_cpu and req_mem else "–"
        fit_use = min(math.floor((a_cpu - bc) / cpu) if cpu > 0 else 10**6,
                      math.floor((a_mem - bm) / mem) if mem > 0 else 10**6)
        out.append(f"| {rt} | {rnd} | {n} | {cpu:.1f} | {mem:.1f} | {fit_req} | {fit_use} |")
    out.append("")
    for rt, v in per_rt.items():
        out.append(f"- {rt}: median of rounds {statistics.median(v['cpu']):.1f} m CPU, "
                   f"{statistics.median(v['mem']):.1f} MiB per idle sandbox")
    out.append("")

# T4
t4 = rows("t4.csv")
if t4:
    out.append("## T4 gVisor snapshot, suspend, resume\n")
    out.append(HEADER)
    for k in ("snap_s", "suspend_s", "resume_ready_s", "resume_tool_s", "reconnect_s", "snapshot_bytes",
              "freed_cpu_m", "freed_mem_mib"):
        for pass_ in sorted({r.get("pass", "1") for r in t4}):
            stats(f"T4 pass {pass_}", [r for r in t4 if r.get("pass", "1") == pass_], k)
    n = len(t4)
    kept = lambda f: sum(1 for r in t4 if f(r))
    out.append("")
    out.append(f"- boot_id kept: {kept(lambda r: r['boot_id_same'] == 'true')}/{n}")
    out.append(f"- counter kept (post >= pre): {kept(lambda r: num(r['counter_post']) >= num(r['counter_pre']))}/{n}")
    out.append(f"- files kept (post >= pre): {kept(lambda r: num(r['files_post']) >= num(r['files_pre']))}/{n}")
    out.append(f"- MCP connection dropped on resume: {kept(lambda r: r['mcp_dropped'] == 'true')}/{n}")
    out.append("")

# T6
t6 = rows("t6-burst.csv")
if t6:
    out.append("## T6 wake-up burst (seconds from each sandbox's own resume patch)\n")
    out.append(HEADER)
    fig = ["N,p50_resume_tool_s,p95_resume_tool_s,p50_resume_ready_s,p95_resume_ready_s,pending_events"]
    for N in sorted({int(r["N"]) for r in t6}):
        d = [r for r in t6 if int(r["N"]) == N]
        tool = stats(f"T6 N={N}", d, "resume_tool_s")
        ready = stats(f"T6 N={N}", d, "resume_ready_s")
        tv = [num(r["resume_tool_s"]) for r in d if num(r["resume_tool_s"]) is not None]
        rv = [num(r["resume_ready_s"]) for r in d if num(r["resume_ready_s"]) is not None]
        pend = sum(int(r["pending_events"] or 0) for r in d)
        fig.append(f"{N},{tool or ''},{p95(tv) if tv else ''},{ready or ''},{p95(rv) if rv else ''},{pend}")
    with open(os.path.join(RES, "t6-burst-figure.csv"), "w") as f:
        f.write("\n".join(fig) + "\n")
    out.append("")

drain = rows("t6-drain.csv")
if drain:
    out.append("## T6 drain (8 concurrent claims, pool of 3)\n")
    for label, flag in (("pre-warmed", "true"), ("built on demand", "false")):
        v = [num(r["ready_s"]) for r in drain if r["prewarmed"] == flag and num(r["ready_s"]) is not None]
        if v:
            out.append(f"- {label}: n={len(v)}, median {statistics.median(v):.3f} s, max {max(v):.3f} s")
    out.append("")

text = "# Summary statistics\n\nGenerated by analysis/summarize.py from the raw CSVs. Numbers only; " \
       "interpretation goes in summary.md.\n\n" + "\n".join(out)
with open(os.path.join(RES, "summary-stats.md"), "w") as f:
    f.write(text)
print(text)
