#!/usr/bin/env python3
"""Compare bench results: a baseline set of runs against a candidate set.

  tools/bench/compare.py --base <json>... --new <json>... [--md]

Each <json> is one run ({"metrics": {name: {p50, mad, n, unit}}}): a lab
bench (lab-bench.json) or a host bench (host-bench.json). Several runs per
side give the run-to-run noise. A metric moves only when its candidate p50
differs from the baseline's by more than every one of:

  * twice the noise: the spread of the baseline runs' p50s, or the
    within-run MAD when there is one run;
  * 5 % of the baseline (10 % for one-number-per-run metrics: CPU
    ticks, RSS), since sub-noise drifts of a VM are not a result;
  * an absolute floor per unit (1 ms, 0.2 % CPU, 512 kB, 1 count).

Lower is better for every metric. Exit status: 0 always; the table says.
"""

import argparse
import json
import statistics
import sys

FLOOR = {"ms": 1.0, "us": 0.5, "%": 0.2, "kB": 512, "count": 1}


def load(paths):
    runs = []
    for path in paths:
        with open(path) as handle:
            data = json.load(handle)
        runs.append(data.get("metrics", {}))
    return runs


def gather(runs, name, stat="p50"):
    p50s, mads, unit = [], [], None
    for run in runs:
        m = run.get(name)
        if not isinstance(m, dict) or stat not in m:
            continue
        p50s.append(m[stat])
        mads.append(m.get("mad", 0.0) if m.get("n", 1) > 1 else None)
        unit = m.get("unit", unit)
    return p50s, mads, unit


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", nargs="+", required=True)
    ap.add_argument("--new", nargs="+", required=True)
    ap.add_argument("--json", action="store_true", help="machine-readable")
    ap.add_argument("--stat", default="p50", choices=["p50", "min"],
                    help="min for host micro-benches on a shared, busy machine")
    args = ap.parse_args()
    base, new = load(args.base), load(args.new)
    names = sorted({n for run in base + new for n in run if not n.startswith("_")})
    rows = []
    for name in names:
        bp, bm, unit = gather(base, name, args.stat)
        np_, nm, unit2 = gather(new, name, args.stat)
        unit = unit or unit2 or ""
        if not bp or not np_:
            rows.append({"metric": name, "unit": unit, "base": None,
                         "new": statistics.median(np_) if np_ else None,
                         "delta_pct": None, "call": "missing"})
            continue
        b, n = statistics.median(bp), statistics.median(np_)
        single = all(v is None for v in bm + nm)
        if len(bp) > 1:
            noise = max(bp) - min(bp)
        else:
            noise = bm[0] or 0.0
        if len(np_) > 1:
            noise = max(noise, max(np_) - min(np_))
        # One number per run (CPU ticks, RSS) carries no within-run spread:
        # a wider relative gate.
        rel = 0.10 if single else 0.05
        floor = FLOOR.get(unit, 0.0)
        # CPU time per event is read in 10 ms ticks over a few dozen events:
        # the A/A runs moved the helper's ~4 ms per toggle by 1-2 ms, while
        # the shell's ~65 ms stayed within 5 ms.
        if name.startswith("cpu_ms_per"):
            floor = 3.0
        threshold = max(2 * noise, rel * abs(b), floor)
        delta = n - b
        call = "~"
        if abs(delta) > threshold:
            call = "better" if delta < 0 else "WORSE"
        rows.append({"metric": name, "unit": unit, "base": round(b, 3),
                     "new": round(n, 3),
                     "delta_pct": round(100 * delta / b, 1) if b else None,
                     "threshold": round(threshold, 3), "call": call})
    if args.json:
        json.dump(rows, sys.stdout, indent=1)
        print()
        return
    print(f"| metric | unit | base {args.stat} | new {args.stat} | Δ% | noise gate | call |")
    print("|---|---|---:|---:|---:|---:|---|")
    for r in rows:
        print(f"| {r['metric']} | {r['unit']} | {r['base']} | {r['new']} | "
              f"{r['delta_pct'] if r['delta_pct'] is not None else ''} | "
              f"{r.get('threshold', '')} | {r['call']} |")
    worse = [r["metric"] for r in rows if r["call"] == "WORSE"]
    better = [r["metric"] for r in rows if r["call"] == "better"]
    print()
    print(f"better: {', '.join(better) or '-'}")
    print(f"WORSE: {', '.join(worse) or '-'}")


if __name__ == "__main__":
    main()
