#!/usr/bin/env bash
# Extended stress driver for wbstress. Run from a configured build tree, e.g.
#   cd <build>/tests/regression/wbstress && make
#   DRIVER=rtlsim SEEDS="$(seq 1 20)" ITERS=20000 bash <src>/tests/regression/wbstress/run_stress.sh
# Environment:
#   DRIVER   simx | rtlsim | opae... (VORTEX_DRIVER value; default rtlsim)
#   SEEDS    seeds to run (default 1..8)          ITERS   iterations per thread (default 5000)
#   TIMEOUT  per-run host timeout, seconds (default 3600; a timeout is reported as HANG)
#   ARGS     extra wbstress options, e.g. ARGS="-t 8 -m 8 -w 1024 -s 0 -H 0 -q 90 -p 50"
#   LOGDIR   per-run logs (default ./stress_logs)
# Verdicts: PASS, FAIL (data/completion check failed), HANG (no completion before TIMEOUT).
# Exit status is non-zero if any run is not PASS.
DRIVER=${DRIVER:-rtlsim}; SEEDS=${SEEDS:-$(seq 1 8)}; ITERS=${ITERS:-5000}
TIMEOUT=${TIMEOUT:-3600}; ARGS=${ARGS:-}; LOGDIR=${LOGDIR:-./stress_logs}
RT=${VORTEX_RT_PATH:-../../../runtime}
mkdir -p "$LOGDIR"
status=0; n=0; pass=0; fail=0; hang=0
for s in $SEEDS; do
    log="$LOGDIR/${DRIVER}_seed${s}_it${ITERS}.log"
    LD_LIBRARY_PATH="$RT:${LD_LIBRARY_PATH:-}" VORTEX_DRIVER=$DRIVER \
        ./wbstress -i "$ITERS" -r "$s" -T "$TIMEOUT" $ARGS > "$log" 2>&1
    rc=$?
    case $rc in
        0) v=PASS; pass=$((pass+1)) ;;
        2) v=HANG; hang=$((hang+1)); status=1 ;;
        *) v=FAIL; fail=$((fail+1)); status=1 ;;
    esac
    n=$((n+1))
    printf 'seed=%s iters=%s driver=%s: %s  (%s)\n' "$s" "$ITERS" "$DRIVER" "$v" "$log"
done
echo "SUMMARY: runs=$n pass=$pass fail=$fail hang=$hang"
exit $status
