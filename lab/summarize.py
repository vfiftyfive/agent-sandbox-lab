#!/usr/bin/env python3
"""Read every results CSV and write summary statistics.

Outputs (in results/):
  summary-stats.md      per test / runtime / metric: n, median, p95, min, max, round medians, max round deviation
  summary.md            the article template filled from the same numbers, plus flags
  t6-burst-figure.csv   N,p50_resume_tool_s,p95_resume_tool_s,p50_resume_ready_s,p95_resume_ready_s
  outliers.md           every sample above 3x its metric median, with pointers to raw files

Warm-up rows (warmup=true) are excluded from statistics and listed separately.
p95 is nearest-rank; with fewer than 20 samples it is reported as max and marked "p95 not meaningful".
No value is rounded in the CSV; display uses 3 decimals for seconds.
"""
import csv, json, math, os, statistics, sys
from collections import defaultdict

RES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "results")
RES = os.path.abspath(RES)


def load(name):
    p = os.path.join(RES, name)
    if not os.path.exists(p):
        return []
    with open(p) as f:
        return list(csv.DictReader(f))


def fnum(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def nearest_rank(vals, p):
    s = sorted(vals)
    return s[max(0, math.ceil(p / 100 * len(s)) - 1)]


def stats(rows, metric, round_key="round"):
    vals = [(r.get(round_key, ""), fnum(r[metric])) for r in rows if fnum(r.get(metric)) is not None]
    if not vals:
        return None
    xs = [v for _, v in vals]
    med = statistics.median(xs)
    by_round = defaultdict(list)
    for rd, v in vals:
        by_round[rd].append(v)
    rmeds = {rd: statistics.median(v) for rd, v in sorted(by_round.items(), key=lambda kv: str(kv[0]))}
    # Rounded so an exact 20.0% (e.g. 0.7/3.5) isn't pushed over the threshold by float error.
    devs = {rd: round(abs(m - med) / med, 9) if med else 0.0 for rd, m in rmeds.items()}
    maxdev = max(devs.values())
    over = [rd for rd, d in devs.items() if d > 0.20]
    extra = list(rmeds)[3:]
    resolved = bool(over) and bool(extra) and all(devs[rd] <= 0.20 for rd in extra)
    n = len(xs)
    return {
        "n": n, "median": med, "min": min(xs), "max": max(xs),
        "p95": nearest_rank(xs, 95) if n >= 20 else max(xs), "p95_meaningful": n >= 20,
        "round_medians": rmeds, "max_round_dev": maxdev, "unstable_candidate": bool(over),
        "over_rounds": over, "extra_rounds": extra, "resolved": resolved,
        "round_devs": devs,
    }


def split_warmup(rows):
    warm = [r for r in rows if r.get("warmup") == "true"]
    main = [r for r in rows if r.get("warmup") != "true"]
    return main, warm


def fmt(v, d=3):
    return "n/a" if v is None else f"{v:.{d}f}"


def p95s(st, d=3):
    if st is None:
        return "n/a"
    return fmt(st["p95"], d) + ("" if st["p95_meaningful"] else "*")


STATS_LINES, FLAGS, OUTLIERS = [], [], []


def record(test, group, metric, st, warm_rows, unit="s"):
    if st is None:
        STATS_LINES.append(f"| {test} | {group} | {metric} | 0 | | | | | | | |")
        return
    rm = "; ".join(f"r{k}={fmt(v)}" for k, v in st["round_medians"].items())
    wu = "; ".join(fmt(fnum(r.get(metric))) for r in warm_rows if fnum(r.get(metric)) is not None)
    STATS_LINES.append(
        f"| {test} | {group} | {metric} ({unit}) | {st['n']} | {fmt(st['median'])} | {p95s(st)} | {fmt(st['min'])} | "
        f"{fmt(st['max'])} | {rm} | {st['max_round_dev'] * 100:.1f}% | {wu} |")
    if st["unstable_candidate"]:
        over = ", ".join(f"r{rd} {st['round_devs'][rd] * 100:.1f}%" for rd in st["over_rounds"])
        if st["resolved"]:
            ext = ", ".join(f"r{rd} {st['round_devs'][rd] * 100:.1f}%" for rd in st["extra_rounds"])
            FLAGS.append(f"{test} {group} {metric}: round median deviated >20% from the overall median ({over}); "
                         f"extra round run per section 7 ({ext}) is within 20%, so not flagged unstable.")
        elif st["extra_rounds"]:
            FLAGS.append(f"{test} {group} {metric}: UNSTABLE: round medians deviate >20% ({over}) even after the extra round.")
        else:
            FLAGS.append(f"{test} {group} {metric}: a round median deviates >20% ({over}); extra round NOT yet run.")


def outliers(test, group, rows, metric, st, id_keys):
    if st is None or not st["median"]:
        return
    for r in rows:
        v = fnum(r.get(metric))
        if v is not None and v > 3 * st["median"]:
            OUTLIERS.append(f"| {test} | {group} | {metric} | {fmt(v)} | {fmt(st['median'])} | "
                            + ", ".join(f"{k}={r.get(k, '')}" for k in id_keys) + " |")


def main():
    env = {}
    if os.path.exists(os.path.join(RES, "env.json")):
        env = json.load(open(os.path.join(RES, "env.json")))
    S = {}

    # ---- T1 ----
    t1 = load("t1.csv")
    t1m, t1w = split_warmup(t1)
    for rt in ("runc", "gvisor", "kata"):
        rows = [r for r in t1m if r["runtime"] == rt]
        wrows = [r for r in t1w if r["runtime"] == rt]
        for m in ("ready_s", "state_s"):
            st = stats(rows, m); S[("t1", rt, m)] = st
            record("T1", rt, m, st, wrows)
            outliers("T1", rt, rows, m, st, ["round", "iter", "pod", "node"])
        nc = [r for r in rows + wrows if r.get("cached") != "true"]
        if nc:
            FLAGS.append(f"T1 {rt}: {len(nc)} sample(s) where the image was not reported as cached: "
                         + ", ".join(f"r{r['round']}i{r['iter']}={r['cached']}" for r in nc))
    t1p2 = load("t1-pass2.csv")
    t1p2m, t1p2w = split_warmup(t1p2)
    for rt in ("runc", "gvisor", "kata"):
        for m in ("ready_s", "state_s"):
            st = stats([r for r in t1p2m if r["runtime"] == rt], m); S[("t1p2", rt, m)] = st
            record("T1 pass2", rt, m, st, [r for r in t1p2w if r["runtime"] == rt])
            a = S.get(("t1", rt, m))
            if st and a and a["median"] and abs(st["median"] - a["median"]) / a["median"] > 0.20:
                FLAGS.append(f"T1 second pass {rt} {m}: median {fmt(st['median'])} vs first pass {fmt(a['median'])} (>20% apart).")

    # ---- T2 ----
    t2m, t2w = split_warmup(load("t2.csv"))
    for m in ("ready_s", "state_s"):
        st = stats(t2m, m); S[("t2", m)] = st
        record("T2", "gvisor pool3", m, st, t2w)
        outliers("T2", "gvisor pool3", t2m, m, st, ["round", "iter", "sandbox"])
    cold = [r for r in t2m + t2w if r.get("launch_type") and r["launch_type"] != "warm"]
    if cold:
        FLAGS.append(f"T2: {len(cold)} claim(s) not served warm (launch_type != warm): "
                     + ", ".join(f"r{r['round']}i{r['iter']}={r['launch_type']}" for r in cold))

    # ---- T3 ----
    t3 = load("t3.csv"); t3n = load("t3-nodes.csv"); t3p = load("t3-pods.csv")
    counts = {(r["round"], r["runtime"]): int(r["count"]) for r in load("t3-counts.csv")}
    overhead = {}
    if os.path.exists(os.path.join(RES, "t3-overhead.json")):
        for rc in json.load(open(os.path.join(RES, "t3-overhead.json"))):
            overhead[rc["name"]] = (rc.get("overhead") or {}).get("podFixed") or {}
    kata_rc = env.get("kata_runtimeclass", "kata-qemu")
    rc_for = {"runc": None, "gvisor": "gvisor", "kata": kata_rc}
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts"))
    from util import cpu_m, mem_mib
    t3res = {}
    for rt in ("runc", "gvisor", "kata"):
        per_round = []
        for rd in sorted({r["round"] for r in t3 if r["runtime"] == rt}):
            b = [r for r in t3 if r["runtime"] == rt and r["round"] == rd and r["phase"] == "baseline"]
            l = [r for r in t3 if r["runtime"] == rt and r["round"] == rd and r["phase"] == "loaded"]
            if not b or not l:
                continue
            bc = statistics.median(float(r["node_cpu_m"]) for r in b); bm = statistics.median(float(r["node_mem_mib"]) for r in b)
            lc = statistics.median(float(r["node_cpu_m"]) for r in l); lm = statistics.median(float(r["node_mem_mib"]) for r in l)
            nb = [r for r in t3n if r["runtime"] == rt and r["round"] == rd and r["phase"] == "baseline"]
            pods = [r for r in t3p if r["runtime"] == rt and r["round"] == rd]
            cnt = counts.get((rd, rt), 10)
            per_round.append({"round": rd, "count": cnt, "cpu": (lc - bc) / cnt, "mem": (lm - bm) / cnt, "base_cpu": bc, "base_mem": bm,
                              "alloc_cpu": float(nb[0]["allocatable_cpu_m"]) if nb else None,
                              "alloc_mem": float(nb[0]["allocatable_mem_mib"]) if nb else None,
                              "pod_cpu_med": statistics.median(float(p["cpu_m"]) for p in pods) if pods else None,
                              "pod_mem_med": statistics.median(float(p["mem_mib"]) for p in pods) if pods else None})
        if not per_round:
            continue
        cpu = statistics.median(p["cpu"] for p in per_round); mem = statistics.median(p["mem"] for p in per_round)
        ov = overhead.get(rc_for[rt]) if rc_for[rt] else {}
        ov_cpu = cpu_m(ov["cpu"]) if ov and ov.get("cpu") else 0.0
        ov_mem = mem_mib(ov["memory"]) if ov and ov.get("memory") else 0.0
        a_cpu = statistics.median(p["alloc_cpu"] for p in per_round if p["alloc_cpu"] is not None)
        a_mem = statistics.median(p["alloc_mem"] for p in per_round if p["alloc_mem"] is not None)
        b_cpu = statistics.median(p["base_cpu"] for p in per_round); b_mem = statistics.median(p["base_mem"] for p in per_round)
        by_req = min(math.floor(a_cpu / (250 + ov_cpu)), math.floor(a_mem / (512 + ov_mem)))
        by_use_cpu = math.floor((a_cpu - b_cpu) / cpu) if cpu > 0 else None
        by_use_mem = math.floor((a_mem - b_mem) / mem) if mem > 0 else None
        cands = [v for v in (by_use_cpu, by_use_mem) if v is not None]
        t3res[rt] = {"cpu": cpu, "mem": mem, "rounds": per_round, "ov_cpu": ov_cpu, "ov_mem": ov_mem,
                     "alloc_cpu": a_cpu, "alloc_mem": a_mem, "base_cpu": b_cpu, "base_mem": b_mem,
                     "by_req": by_req, "by_use": min(cands) if cands else None,
                     "by_use_cpu": by_use_cpu, "by_use_mem": by_use_mem}
        for key, unit in (("cpu", "m"), ("mem", "MiB")):
            vals = [p[key] for p in per_round]
            med = statistics.median(vals)
            dev = max(abs(v - med) / abs(med) if med else 0 for v in vals)
            STATS_LINES.append(f"| T3 | {rt} | per-sandbox {key} ({unit}, node-level) | {len(vals)} rounds | {fmt(med)} | | {fmt(min(vals))} | {fmt(max(vals))} | "
                               + "; ".join(f"r{p['round']}={fmt(p[key])}" for p in per_round) + f" | {dev * 100:.1f}% | |")
            if round(dev, 9) > 0.20:
                FLAGS.append(f"T3 {rt} per-sandbox {key}: a round deviates {dev * 100:.1f}% from the median of rounds (>20%).")

    # ---- T4 ----
    def t4block(name, label):
        rows_all = load(name)
        m_rows, w_rows = split_warmup(rows_all)
        out = {"rows": m_rows, "warm": w_rows, "all": rows_all}
        for m, unit in (("snap_s", "s"), ("snapshot_bytes", "bytes"), ("suspend_s", "s"), ("freed_cpu_m", "m"),
                        ("freed_mem_mib", "MiB"), ("resume_ready_s", "s"), ("resume_tool_s", "s"), ("reconnect_s", "s")):
            st = stats(m_rows, m); out[m] = st
            record(label, "gvisor", m, st, w_rows, unit)
            if m.endswith("_s"):
                outliers(label, "gvisor", m_rows, m, st, ["round", "iter", "pod_pre", "pod_post"])
        return out
    T4 = t4block("t4.csv", "T4")
    T4p2 = t4block("t4-pass2.csv", "T4 pass2")
    for m in ("resume_ready_s", "resume_tool_s", "snap_s"):
        a, b = T4.get(m), T4p2.get(m)
        if a and b and a["median"] and abs(b["median"] - a["median"]) / a["median"] > 0.20:
            FLAGS.append(f"T4 second pass {m}: median {fmt(b['median'])} vs first pass {fmt(a['median'])} (>20% apart).")

    # ---- T6 ----
    t6 = load("t6-burst.csv")
    fig = ["N,p50_resume_tool_s,p95_resume_tool_s,p50_resume_ready_s,p95_resume_ready_s"]
    burst = {}
    for N in sorted({int(r["N"]) for r in t6}):
        rows = [r for r in t6 if int(r["N"]) == N]
        sts = {m: stats(rows, m) for m in ("resume_tool_s", "resume_ready_s")}
        for m, st in sts.items():
            record("T6 burst", f"N={N}", m, st, [])
            outliers("T6 burst", f"N={N}", rows, m, st, ["round", "sandbox"])
        pend = [r for r in rows if r.get("pending_events") or (r.get("wait_rc") not in ("0", "", None))]
        lost = [r for r in rows if r.get("boot_id_same") != "true"]
        burst[N] = (sts, len(pend), len(rows), len(lost))
        def pv(st, which):
            if st is None:
                return ""
            return f"{st['median']:.6f}" if which == "p50" else f"{st['p95']:.6f}"
        fig.append(f"{N},{pv(sts['resume_tool_s'], 'p50')},{pv(sts['resume_tool_s'], 'p95')},"
                   f"{pv(sts['resume_ready_s'], 'p50')},{pv(sts['resume_ready_s'], 'p95')}")
        if lost:
            FLAGS.append(f"T6 burst N={N}: {len(lost)} of {len(rows)} sandboxes did not keep boot_id across resume.")
    with open(os.path.join(RES, "t6-burst-figure.csv"), "w") as f:
        f.write("\n".join(fig) + "\n")

    dr = load("t6-drain.csv")
    pre = [r for r in dr if r.get("prewarmed") == "true"]; cld = [r for r in dr if r.get("prewarmed") != "true"]
    st_pre = stats(pre, "ready_s"); st_cold = stats(cld, "ready_s")
    record("T6 drain", "prewarmed", "ready_s", st_pre, [])
    record("T6 drain", "cold", "ready_s", st_cold, [])
    mism = [r for r in dr if r.get("launch_type") and ((r["launch_type"] == "warm") != (r.get("prewarmed") == "true"))]
    if mism:
        FLAGS.append(f"T6 drain: {len(mism)} claim(s) labelled launch-type=warm by the controller were served by a pool sandbox created "
                     f"in the same second as the claim (pool refill), so they are counted as not prewarmed: "
                     + ", ".join(f"{r['claim']} {fnum(r['ready_s']):.3f}s" for r in mism) + ".")

    # ---- write stats ----
    hdr = ("| test | group | metric | n | median | p95 | min | max | round medians | max round dev | warm-up samples |\n"
           "|---|---|---|---|---|---|---|---|---|---|---|")
    with open(os.path.join(RES, "summary-stats.md"), "w") as f:
        f.write("# Summary statistics\n\nGenerated by lab/summarize.py from the raw CSVs. Warm-up rows are excluded from the statistics "
                "and listed in the last column. `*` marks p95 values reported as max because n < 20 (p95 not meaningful).\n\n")
        f.write(hdr + "\n" + "\n".join(STATS_LINES) + "\n")
        if t3res:
            f.write("\n## T3 details\n\n| runtime | per-sandbox CPU m | per-sandbox MiB | RuntimeClass overhead (cpu m, MiB) | allocatable (m, MiB) | baseline usage (m, MiB) | fit by requests | fit by usage (cpu-bound, mem-bound) | container-level median (m, MiB) |\n|---|---|---|---|---|---|---|---|---|\n")
            for rt, v in t3res.items():
                pc = [p["pod_cpu_med"] for p in v["rounds"] if p["pod_cpu_med"] is not None]
                pm = [p["pod_mem_med"] for p in v["rounds"] if p["pod_mem_med"] is not None]
                f.write(f"| {rt} | {fmt(v['cpu'])} | {fmt(v['mem'])} | {fmt(v['ov_cpu'],0)}, {fmt(v['ov_mem'],0)} | {fmt(v['alloc_cpu'],0)}, {fmt(v['alloc_mem'],0)} | "
                        f"{fmt(v['base_cpu'],0)}, {fmt(v['base_mem'],0)} | {v['by_req']} | {v['by_use']} ({v['by_use_cpu']}, {v['by_use_mem']}) | "
                        f"{fmt(statistics.median(pc)) if pc else 'n/a'}, {fmt(statistics.median(pm)) if pm else 'n/a'} |\n")
    with open(os.path.join(RES, "outliers.md"), "w") as f:
        f.write("# Outliers (samples above 3x the metric median)\n\nNo sample was dropped. Raw events and logs for each sample are under "
                "`results/raw/<test>/`.\n\n")
        if OUTLIERS:
            f.write("| test | group | metric | value | median | sample |\n|---|---|---|---|---|---|\n" + "\n".join(OUTLIERS) + "\n")
        else:
            f.write("None.\n")

    # ---- summary.md (article template) ----
    def g(key, which="median"):
        st = S.get(key)
        return "n/a" if st is None else fmt(st[which] if which != "p95" else st["p95"]) + ("" if which != "p95" or st["p95_meaningful"] else "*")
    def n_of(key):
        st = S.get(key); return st["n"] if st else 0
    L = []
    L.append(f"LAB-SETUP: GKE {env.get('gke_version', '?')} (Rapid), n2-standard-4 nodes ({env.get('min_cpu_platform', '')}), "
             f"Agent Sandbox {env.get('agent_sandbox_version', '?')}, Kata {env.get('kata_version') or '?'} ({env.get('kata_runtimeclass', '?')}, "
             f"{env.get('kata_install_method', '?')}), agent image {fmt(env.get('agent_image_compressed_mb'), 2)} MB compressed, "
             f"requests 250m/512Mi. Harness overhead {fmt(env.get('harness_overhead_s'))} s.")
    L.append("")
    nmin = min([n_of(("t1", rt, "ready_s")) for rt in ("runc", "gvisor", "kata")] or [0])
    L.append(f"T1 cold start (cached image, n={nmin} per runtime excluding warm-ups, median / p95):")
    for rt, lab in (("runc", "runc  "), ("gvisor", "gVisor"), ("kata", "Kata  ")):
        L.append(f"  {lab} ready {g(('t1', rt, 'ready_s'))} / {g(('t1', rt, 'ready_s'), 'p95')}   "
                 f"first state {g(('t1', rt, 'state_s'))} / {g(('t1', rt, 'state_s'), 'p95')}")
    L.append(f"T2 warm pool claim (gVisor, pool of 3, n={n_of(('t2', 'ready_s'))}): ready {g(('t2', 'ready_s'))} / {g(('t2', 'ready_s'), 'p95')}, "
             f"first state {g(('t2', 'state_s'))} / {g(('t2', 'state_s'), 'p95')}")
    if t3res:
        L.append("T3 idle footprint per sandbox (median of 3 rounds, node-level): "
                 + "; ".join(f"{rt} {fmt(v['cpu'])} m CPU, {fmt(v['mem'])} MiB" for rt, v in t3res.items()))
        L.append("   RuntimeClass overhead: " + ", ".join(
            f"{rt} {json.dumps(overhead.get(rc_for[rt]) or {})}" for rt in ("gvisor", "kata")))
        L.append("   Idle sandboxes per n2-standard-4: by requests " + " / ".join(f"{rt} {v['by_req']}" for rt, v in t3res.items())
                 + "; by usage " + " / ".join(f"{rt} {v['by_use']}" for rt, v in t3res.items()))
        cnt_note = ", ".join(f"{rt} {sorted({p['count'] for p in v['rounds']})}" for rt, v in t3res.items())
        L.append(f"   Sandboxes per T3 round: {cnt_note}")
        cap = load("t3-kata-capacity.csv")
        if cap:
            L.append("   Kata scheduler-visible free CPU (largest schedulable probe pod): "
                     + ", ".join(f"{r['n_microvm']} microVM sandboxes -> {fnum(r['max_schedulable_probe_cpu_m']):.0f}m "
                                 f"(describe: {fnum(r['describe_requests_cpu_m']):.0f}m of {fnum(r['allocatable_cpu_m']):.0f}m requested)" for r in cap)
                     + ". Observed scheduling ceiling: 5 idle Kata sandboxes per node (5 of 10 scheduled in the aborted round 1; deviations.md #28).")
    if T4["rows"]:
        r = T4["rows"] + T4["warm"]
        n = len(r)
        bk = sum(1 for x in r if x["boot_id_same"] == "true")
        ck = sum(1 for x in r if fnum(x["counter_post"]) is not None and fnum(x["counter_pre"]) is not None and float(x["counter_post"]) >= float(x["counter_pre"]))
        fk = sum(1 for x in r if fnum(x["files_post"]) is not None and fnum(x["files_pre"]) is not None and float(x["files_post"]) >= float(x["files_pre"]))
        dk = sum(1 for x in r if x["mcp_dropped"] == "true")
        sb = T4["snapshot_bytes"]
        L.append(f"T4 gVisor suspend/resume (n={T4['resume_ready_s']['n'] if T4['resume_ready_s'] else 0} excl. warm-ups): snapshot {fmt(sb['median'] / 1e6 if sb else None, 1)} MB, "
                 f"snapshot ready in {fmt(T4['snap_s']['median'] if T4['snap_s'] else None)} s, pod gone in {fmt(T4['suspend_s']['median'] if T4['suspend_s'] else None)} s, "
                 f"freed {fmt(T4['freed_cpu_m']['median'] if T4['freed_cpu_m'] else None, 0)} m CPU and {fmt(T4['freed_mem_mib']['median'] if T4['freed_mem_mib'] else None, 0)} MiB requested,")
        def mp(m):
            st = T4[m]; return "n/a / n/a" if st is None else f"{fmt(st['median'])} / {p95s(st)}"
        L.append(f"   resume to Ready {mp('resume_ready_s')}, resume to first tool call {mp('resume_tool_s')}, "
                 f"MCP reconnect after {fmt(T4['reconnect_s']['median'] if T4['reconnect_s'] else None)} s")
        L.append(f"   State (all {n} iterations incl. warm-ups): boot_id kept {bk}/{n}, counter kept {ck}/{n}, files kept {fk}/{n}, MCP connection dropped {dk}/{n}")
    t5 = load("t5.csv")
    if t5:
        L.append(f"T5 Kata ({kata_rc}): snapshot trigger result \"{t5[0].get('trigger_status', '')}\" (snapshot name: {t5[0].get('snapshot_name') or 'none'}; verbatim in results/t5.md); "
                 f"suspend/resume: boot_id kept {sum(1 for r in t5 if r['boot_id_same'] == 'true')}/{len(t5)}, counter after resume "
                 + ", ".join(f"{r['counter_pre']}->{r['counter_post']}" for r in t5)
                 + f", resume to Ready median {fmt(statistics.median(float(r['resume_ready_s']) for r in t5))} s")
    if burst:
        parts = []
        for N, (sts, pend, tot, lost) in burst.items():
            st = sts["resume_tool_s"]
            parts.append(f"N={N} {fmt(st['median']) if st else 'n/a'}/{p95s(st) if st else 'n/a'}")
        L.append("T6 burst (resume to first tool call, p50 / p95): " + ", ".join(parts)
                 + f"; pending pods: {sum(v[1] for v in burst.values())}")
    if dr:
        L.append(f"   drain ({8} claims on a pool of 3, {len({r['round'] for r in dr})} rounds): {len(pre)} pre-warmed at {fmt(st_pre['median'] if st_pre else None)} s median, "
                 f"{len(cld)} cold at {fmt(st_cold['median'] if st_cold else None)} s median")
    L.append("Flags: " + (" ".join(FLAGS) if FLAGS else "none from the statistics; see deviations.md."))
    L.append("")
    L.append("`*` = p95 reported as max because n < 20 (p95 not meaningful). Full statistics: summary-stats.md.")
    with open(os.path.join(RES, "summary.md"), "w") as f:
        f.write("\n".join(L) + "\n")
    print("\n".join(L))


if __name__ == "__main__":
    main()
