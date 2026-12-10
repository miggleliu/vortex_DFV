#!/usr/bin/env python3
"""Summarize WBMON lines printed by wbstress_mon.sv (one per cache bank instance).

usage: summarize.py [--filter SUBSTR] log [log ...]     (default filter: dcache)
Prints per-bank rates so different workloads or parameter sets can be compared on the same footing.
"""
import re, sys

def parse(path, flt):
    rows = []
    for line in open(path, errors="replace"):
        if not line.startswith("WBMON "):
            continue
        parts = line.split()
        name = parts[1]
        if flt and flt not in name:
            continue
        kv = {k: int(v) for k, v in re.findall(r"(\w+)=(-?\d+)", line)}
        kv["name"] = name
        rows.append(kv)
    return rows

def pct(a, b):
    return "%5.1f%%" % (100.0 * a / b) if b else "   n/a"

def main(argv):
    flt = "dcache"
    if "--filter" in argv:
        i = argv.index("--filter"); flt = argv[i + 1]; del argv[i:i + 2]
    if not argv:
        print(__doc__); return 2
    for path in argv:
        rows = parse(path, flt)
        print("== %s (%d banks matching '%s')" % (path, len(rows), flt))
        if not rows:
            print("   no WBMON lines; was the simulator built with WBMON=1 and did the device close cleanly?")
            continue
        print("%-34s %9s %7s %7s %6s %8s %8s %7s %6s" %
              ("bank", "cycles", "wmark", "c1", "c1#", "maxC1run", "c1&c4", "wb/push", "maxQ"))
        for r in rows:
            pushes = r["push_fillreq"] + r["push_wb"]
            short = r["name"].replace("TOP.", "").replace(".u_wbstress_mon", "")[-34:]
            print("%-34s %9d %7s %7s %6d %8d %8d %7s %6d" %
                  (short, r["cyc"], pct(r["alm_full"], r["cyc"]), pct(r["c1"], r["cyc"]), r["c1_episodes"],
                   r["max_c1_run"], r["c1_and_c4"], pct(r["push_wb"], pushes), r["max_fifo"]))
        hot = max(rows, key=lambda r: r["c1"])
        print("   hottest bank: %s  c1=%d cycles in %d episodes, longest %d; core requests blocked by watermark %s of its cycles" %
              (hot["name"].replace("TOP.", "").replace(".u_wbstress_mon", ""), hot["c1"], hot["c1_episodes"],
               hot["max_c1_run"], pct(hot["core_blk_watermark"], hot["cyc"]).strip()))
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
