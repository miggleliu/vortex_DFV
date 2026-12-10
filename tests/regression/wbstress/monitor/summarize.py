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

def short_name(n):
    """sockN.dcache.bankM from the full hierarchical path (falls back to the tail of the path)."""
    s = re.search(r"g_sockets\[(\d+)\]", n); c = re.search(r"\.(icache|dcache)\.", n); b = re.search(r"g_banks\[(\d+)\]", n)
    if s and c and b:
        return "sock%s.%s.bank%s" % (s.group(1), c.group(1), b.group(1))
    return n.replace("TOP.", "").replace(".u_wbstress_mon", "")[-34:]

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
        print("%-34s %9s %7s %8s %7s %8s %6s %8s %8s %7s %9s %9s %6s" %
              ("bank", "cycles", "wmark", "wm_cyc", "c1", "c1_cyc", "c1#", "maxC1run", "c1&c4", "wb/push", "wb", "fillreq", "maxQ"))
        for r in rows:
            pushes = r["push_fillreq"] + r["push_wb"]
            short = short_name(r["name"])
            print("%-34s %9d %7s %8d %7s %8d %6d %8d %8d %7s %9d %9d %6d" %
                  (short, r["cyc"], pct(r["alm_full"], r["cyc"]), r["alm_full"], pct(r["c1"], r["cyc"]), r["c1"], r["c1_episodes"],
                   r["max_c1_run"], r["c1_and_c4"], pct(r["push_wb"], pushes), r["push_wb"], r["push_fillreq"], r["max_fifo"]))
        hot = max(rows, key=lambda r: r["c1"])
        print("   hottest bank: %s  c1=%d cycles in %d episodes, longest %d; core requests blocked by watermark %s of its cycles" %
              (short_name(hot["name"]), hot["c1"], hot["c1_episodes"],
               hot["max_c1_run"], pct(hot["core_blk_watermark"], hot["cyc"]).strip()))
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
