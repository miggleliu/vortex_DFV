#!/usr/bin/env bash
# Build and run the write-back fill-refusal deadlock test (Verilator 5.x, no DUT RTL changes).
#   bash run_test.sh            build, then run the deadlock scenario and its controls
#   bash run_test.sh --wave     build, then write waves/fill_refusal.vcd (window around the freeze)
#                               and regenerate fill_refusal_deadlock.gtkw from it
#   bash run_test.sh --build    build only (prints the simulator path)
# Environment: TB_FILE (default: tb_fill_refusal_deadlock.sv; e.g. tb_no_core_refusal.sv),
#              VERILATOR (default: 5.046 under /tool/pandora64/.package; the PATH default is too old),
#              BUILD_DIR (default: ./build), SEEDS (seed sweep list for --sweep).
set -euo pipefail
test_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
rtl=$(cd "$test_dir/../../rtl" && pwd)
dpi=$(cd "$test_dir/../../dpi" && pwd)
VERILATOR=${VERILATOR:-/tool/pandora64/.package/verilator-5.046/bin/verilator}
build=${BUILD_DIR:-$test_dir/build}
mkdir -p "$build" "$test_dir/waves"

# -DTRACING_ALL keeps the TRACING_OFF modules (FIFOs, crossbars, AXI adapter) in the waveform.
"$VERILATOR" --cc --exe --build -j 0 --trace --language 1800-2009 --assert \
    -Wno-fatal -Wno-DECLFILENAME -Wno-REDEFMACRO -Wno-GENUNNAMED -Wno-lint -Wno-style \
    --x-initial unique --x-assign unique -DSIMULATION -DSV_DPI -DNDEBUG -DTRACING_ALL \
    -I"$rtl" -I"$dpi" -I"$rtl/libs" -I"$rtl/interfaces" -I"$rtl/mem" -I"$rtl/cache" \
    "$rtl/VX_gpu_pkg.sv" "${TB_FILE:-$test_dir/tb_fill_refusal_deadlock.sv}" "$test_dir/main.cpp" \
    ${EXTRA_VFLAGS:-} --top-module fill_refusal_tb -Mdir "$build" -o fill_refusal_sim > "$build/verilate.log" 2>&1 \
    || { tail -40 "$build/verilate.log"; exit 1; }
sim="$build/fill_refusal_sim"

# The RTL's passive DFV collision counters print DFV_COLLISION_NATURAL lines even with dfv_enable=0
# (they only observe); they are not part of the verdict, so they are filtered here.
quiet() { grep -v 'DFV_COLLISION_NATURAL'; }

case "${1:-}" in
--build)
    echo "$sim"; exit 0 ;;
--wave)
    # Seed 21 freezes at testbench cycle 196659 (= simulator cycle 196679). Detection and persistence are
    # shortened so the window is small; everything before detection is identical to the default run.
    "$sim" +seed=21 +traffic=600000 +noprog=1500 +persist=1500 \
        +vcd="$test_dir/waves/fill_refusal.vcd" +vcd_start=193000 +vcd_end=199800 | quiet
    python3 "$test_dir/gen_gtkw.py" "$test_dir/waves/fill_refusal.vcd" "$test_dir/fill_refusal_deadlock.gtkw"
    echo "open with: gtkwave $test_dir/waves/fill_refusal.vcd $test_dir/fill_refusal_deadlock.gtkw"
    exit 0 ;;
--sweep)
    # Seed sweep for the baseline hit rate: SEEDS="1 2 3" bash run_test.sh --sweep
    for s in ${SEEDS:-$(seq 1 16)}; do
        echo -n "seed=$s: "; "$sim" +seed=$s +traffic=600000 | quiet | grep '^RESULT' | cut -c1-120
    done
    exit 0 ;;
esac

status=0
run() {  # run <plusargs...>; the simulator prints PASS/FAIL against +expect and returns non-zero on FAIL
    echo "--- $*"
    local rc=0 out
    out=$("$sim" "$@" 2>&1) || rc=$?
    echo "$out" | quiet | grep -E '^(CONFIG|NO PROGRESS|  |RESULT|PASS|FAIL|TB ERROR)' || true
    if [[ $rc != 0 ]]; then status=1; fi
}

# Scenario: all four conditions on bank 0, then a permanent freeze (report Section 3).
run +seed=21  +traffic=600000 +expect=deadlock
run +seed=133 +traffic=600000 +expect=deadlock
# Controls on the same traffic: remove one necessary condition at a time.
run +seed=21 +traffic=600000 +maxrd=64     +expect=complete   # no read-acceptance limit: C3 (and so C2/C4 wait) cannot hold
run +seed=21 +traffic=600000 +loads_only=1 +expect=complete   # no stores: no write-backs, the fill path never stays blocked
# Near miss: a limit of 5 lets C1, C3 and C4 coexist for hundreds of thousands of cycles and still recover.
run +seed=21 +traffic=600000 +maxrd=5      +expect=complete
exit $status
