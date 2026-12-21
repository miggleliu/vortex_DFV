#!/usr/bin/env bash
# Limit x seed sweep for the read-outstanding limit (VX_MEM_RD_LIMIT). Run from the build directory that
# holds tests/regression/wbstress, after building rtlsim with WBMON=1 (fast build, no DEBUG).
#   LIMITS="6 7 8 9 10 11" SEEDS="1 2 3 4" ITERS=20 bash <path>/sweep.sh
# One line per run: PASSED?, bank-0 C1 cycles/episodes, C1&C4, max FIFO, and the C2 / C2&C3 counters summed over ports.
# Verdict: PASS (PASSED!), DEAD (scoreboard watchdog or host TIMEOUT: the core froze), FAIL (anything else).
# freeze = estimated cycle where progress stopped: watchdog time / 2 - STALL_TIMEOUT (set STALL_TIMEOUT to the
# value the simulator was built with, default 500000; build with -DSTALL_TIMEOUT=20000 to end a freeze quickly).
# Logs go to sweep_logs/L<limit>_r<seed>_i<iters>.log.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LIMITS=${LIMITS:-"6 7 8 9 10 11"}; SEEDS=${SEEDS:-"1 2 3 4"}; ITERS=${ITERS:-20}
BASE=${BASE:-"-t 16 -m 8 -W 100 -p 100 -q 100 -w 2048"}
mkdir -p sweep_logs
printf '%-5s %-4s %-6s %9s %5s %8s %5s %8s %9s %9s %7s %8s %8s\n' limit seed pass c1_cyc 'c1#' 'c1&c4' maxQ c2_rsp 'c2&c3' c2c3c4 all4 maxA4 freeze
for L in $LIMITS; do for r in $SEEDS; do
  log=sweep_logs/L${L}_r${r}_i${ITERS}.log
  env VX_MEM_RD_LIMIT=$L make -C tests/regression/wbstress run-rtlsim OPTS="$BASE -i $ITERS -r $r" > "$log" 2>&1
  STALL_TIMEOUT=${STALL_TIMEOUT:-500000} python3 -I - "$log" "$L" "$r" "$here" <<'PY'
import os, re, sys
log, L, r, here = sys.argv[1:5]
sys.path.insert(0, here)
txt = open(log, errors='replace').read()
ok = 'PASSED' in txt
freeze = '-'
m = re.search(r'^\s*(\d+):\s+\*\*\* .*timeout: wid=', txt, re.M)
dead = bool(m) or 'TIMEOUT: kernel did not complete' in txt
if m:
    freeze = str(int(m.group(1)) // 2 - int(os.environ['STALL_TIMEOUT']))
rows = {}
for line in txt.splitlines():
    if line.startswith('WBMON ') and 'dcache' in line:
        m = re.search(r'g_banks\[(\d+)\]', line)
        rows[int(m.group(1))] = {k: int(v) for k, v in re.findall(r'(\w+)=(-?\d+)', line)}
b = rows.get(0, {})
c2 = c23 = 0
for line in txt.splitlines():
    if line.startswith('MEMLIMIT bank='):
        kv = dict(re.findall(r'(\w+)=(-?\d+)', line))
        c2 += int(kv.get('c2_rsp_refused', 0)); c23 += int(kv.get('c2_and_c3', 0))
mx = max((v.get('max_fifo', 0) for v in rows.values()), default=0)
a4 = {}
for line in txt.splitlines():
    if line.startswith('WBMON4 ') and '.dcache.' in line:
        a4 = {k: int(v) for k, v in re.findall(r'(\w+)=(-?\d+)', line)}
print('%-5s %-4s %-6s %9s %5s %8s %5s %8d %9d %9s %7s %8s %8s' % (L, r, 'DEAD' if dead else 'PASS' if ok else 'FAIL',
      b.get('c1', '-'), b.get('c1_episodes', '-'), b.get('c1_and_c4', '-'), mx, c2, c23,
      a4.get('c2c3c4', '-'), a4.get('all4', '-'), a4.get('max_all4_run', '-'), freeze))
PY
done; done
