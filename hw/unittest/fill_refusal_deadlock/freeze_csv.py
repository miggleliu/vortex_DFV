#!/usr/bin/env python3
"""freeze_csv.py outprefix label1=sweep1.txt [label2=sweep2.txt ...]   (standard library only)
Writes <outprefix>_<label>.csv (seed, freeze cycle = detected_at - noprog, requests) per sweep
and <outprefix>_summary.csv. Open the CSVs in Excel or LibreOffice."""
import csv, re, statistics, sys

NOPROG = 5000
prefix, args = sys.argv[1], sys.argv[2:]
summ = [["sweep", "seeds run", "deadlocks", "mean freeze", "median freeze", "min", "max"]]
for label, path in (a.split("=", 1) for a in args):
    rows, total = [], 0
    for line in open(path):
        m = re.match(r"seed=(\d+) RESULT: (\w+)", line)
        if not m: continue
        total += 1
        if m.group(2) != "DEADLOCK": continue
        d = int(re.search(r"detected_at=(\d+)", line).group(1))
        r = re.search(r" requests=(\d+)", line)
        rows.append((int(m.group(1)), d - NOPROG, int(r.group(1)) if r else ""))
    rows.sort()
    with open(f"{prefix}_{label}.csv", "w", newline="") as fh:
        w = csv.writer(fh); w.writerow(["seed", "freeze cycle", "requests (at detection)"]); w.writerows(rows)
    f = [r[1] for r in rows]
    summ.append([label, total, len(rows)] + ([round(statistics.mean(f)), statistics.median(f), min(f), max(f)] if f else [""] * 4))
    print(f"wrote {prefix}_{label}.csv ({len(rows)} deadlocks of {total})")
with open(f"{prefix}_summary.csv", "w", newline="") as fh:
    csv.writer(fh).writerows(summ)
print(f"wrote {prefix}_summary.csv")
