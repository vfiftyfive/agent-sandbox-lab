#!/usr/bin/env python3
"""Small helpers called from the bash harness. All arithmetic on raw timestamps happens here.

  util.py sub <a> <b>                       b - a, 6 decimals
  util.py cpu <quantity>                    millicores
  util.py mem <quantity>                    MiB
  util.py first_event <log> <event> <t_after> [key=value ...]   ts of first JSON line with event and ts > t_after
  util.py has_event <log> <event> <t_after> [key=value ...]     true/false
  util.py jget <json_file> <key>            top-level value from a JSON file
  util.py median <v1> <v2> ...
  util.py older <ts_a> <ts_b>               true if RFC3339 ts_a < ts_b
"""
import json, statistics, sys
from datetime import datetime


def cpu_m(q):
    q = q.strip()
    if q.endswith("m"):
        return float(q[:-1])
    if q.endswith("n"):
        return float(q[:-1]) / 1e6
    if q.endswith("u"):
        return float(q[:-1]) / 1e3
    return float(q) * 1000


MEM = {"Ki": 1 / 1024, "Mi": 1, "Gi": 1024, "Ti": 1024 ** 2,
       "k": 1e3 / 2 ** 20, "K": 1e3 / 2 ** 20, "M": 1e6 / 2 ** 20, "G": 1e9 / 2 ** 20, "T": 1e12 / 2 ** 20}


def mem_mib(q):
    q = q.strip()
    for suf in ("Ki", "Mi", "Gi", "Ti", "k", "K", "M", "G", "T"):
        if q.endswith(suf):
            return float(q[: -len(suf)]) * MEM[suf]
    return float(q) / 2 ** 20


DEC = json.JSONDecoder()


def events(path):
    # Concurrent writers in the stub can put several JSON objects on one line.
    with open(path, errors="replace") as f:
        for line in f:
            i = line.find("{")
            while 0 <= i < len(line):
                try:
                    obj, end = DEC.raw_decode(line, i)
                except ValueError:
                    i = line.find("{", i + 1)
                    continue
                if isinstance(obj, dict):
                    yield obj
                i = line.find("{", end)


def match(ev, name, t_after, filters):
    if ev.get("event") != name or float(ev.get("ts", 0)) <= t_after:
        return False
    for f in filters:
        k, v = f.split("=", 1)
        if str(ev.get(k)) not in v.split("|"):
            return False
    return True


def first_event(path, name, t_after, filters):
    best = None
    for ev in events(path):
        if match(ev, name, t_after, filters):
            ts = float(ev["ts"])
            if best is None or ts < best:
                best = ts
    return best


def rfc(ts):
    return datetime.fromisoformat(ts.replace("Z", "+00:00"))


def main(a):
    c = a[0]
    if c == "sub":
        print(f"{float(a[2]) - float(a[1]):.6f}")
    elif c == "cpu":
        print(f"{cpu_m(a[1]):.3f}")
    elif c == "mem":
        print(f"{mem_mib(a[1]):.3f}")
    elif c == "first_event":
        r = first_event(a[1], a[2], float(a[3]), a[4:])
        print("" if r is None else f"{r:.6f}")
    elif c == "has_event":
        print("true" if first_event(a[1], a[2], float(a[3]), a[4:]) is not None else "false")
    elif c == "jget":
        v = json.load(open(a[1])).get(a[2])
        print("" if v is None else (json.dumps(v) if isinstance(v, (dict, list, bool)) else v))
    elif c == "median":
        print(f"{statistics.median(float(x) for x in a[1:]):.6f}")
    elif c == "older":
        print("true" if rfc(a[1]) < rfc(a[2]) else "false")
    else:
        sys.exit(f"unknown {c}")


if __name__ == "__main__":
    main(sys.argv[1:])
