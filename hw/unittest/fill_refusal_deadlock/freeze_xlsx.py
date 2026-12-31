#!/usr/bin/env python3
"""freeze_xlsx.py out.xlsx label1=sweep1.txt [label2=sweep2.txt ...]
One sheet per sweep (seed, freeze cycle = detected_at - noprog, requests) plus a Summary sheet."""
import re, statistics, sys
from openpyxl import Workbook
from openpyxl.styles import Font

NOPROG = 5000
out, args = sys.argv[1], sys.argv[2:]
wb = Workbook(); summ = wb.active; summ.title = "Summary"
summ.append(["sweep", "seeds run", "deadlocks", "mean freeze", "median freeze", "min", "max"])
for label, path in (a.split("=", 1) for a in args):
    rows, total = [], 0
    for line in open(path):
        m = re.match(r"seed=(\d+) RESULT: (\w+)", line)
        if not m: continue
        total += 1
        if m.group(2) != "DEADLOCK": continue
        d = int(re.search(r"detected_at=(\d+)", line).group(1))
        r = re.search(r" requests=(\d+)", line)
        rows.append((int(m.group(1)), d - NOPROG, int(r.group(1)) if r else None))
    rows.sort()
    ws = wb.create_sheet(label[:31])
    ws.append(["seed", "freeze cycle", "requests (at detection)"])
    for r in rows: ws.append(list(r))
    ws.column_dimensions["A"].width = 8; ws.column_dimensions["B"].width = 14; ws.column_dimensions["C"].width = 24
    f = [r[1] for r in rows]
    summ.append([label, total, len(rows)] + ([round(statistics.mean(f)), statistics.median(f), min(f), max(f)] if f else [None]*4))
for c in summ[1]: c.font = Font(bold=True)
for ws in wb.worksheets: ws[1][0].font = Font(bold=True)
for col, w in zip("ABCDEFG", (22, 10, 11, 13, 14, 10, 10)): summ.column_dimensions[col].width = w
wb.save(out); print("wrote", out)
