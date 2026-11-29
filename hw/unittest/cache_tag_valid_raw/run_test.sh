#!/usr/bin/env bash
set -euo pipefail

test_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
rtl=$(cd "$test_dir/../../rtl" && pwd)
# Use the same compiler and runtime version as the Ubuntu verification setup.
for tool in iverilog vvp; do
    if ! version=$("$tool" -V 2>&1) || ! [[ "$version" =~ version[[:space:]]10\.3([[:space:]]|$) ]]; then
        printf '%s\n' "Icarus Verilog 10.3 is required. Put its $tool on PATH." >&2
        exit 1
    fi
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [[ $# == 1 && $1 == --bank ]]; then
    # Translate the bank's SystemVerilog into Verilog for the 10.3 frontend.
    # SYNTHESIS selects Vortex's synthesizable popcount and read-first RAM.
    # Icarus 10.3 cannot elaborate $sformatf in diagnostic string parameters.
    sed 's/^`define SFORMATF(x) [$]sformatf x$/`define SFORMATF(x) ""/' \
        "$rtl/VX_platform.vh" > "$work/VX_platform.vh"
    sv2v --top=VX_cache_bank -E SeverityTask -D__ICARUS__ -DSIMULATION -DSYNTHESIS -DNDEBUG \
        -I"$rtl" -I"$rtl/cache" -y"$rtl/cache" -y"$rtl/libs" \
        "$work/VX_platform.vh" "$rtl/VX_gpu_pkg.sv" "$rtl/cache/VX_cache_bank.sv" > "$work/bank.v"
    sv2v --top=tag_test_control -DEXT_F_DISABLE -DSYNTHESIS -DNDEBUG \
        -I"$rtl" -y"$rtl/core" -y"$rtl/interfaces" -y"$rtl/libs" \
        "$work/VX_platform.vh" "$rtl/VX_gpu_pkg.sv" "$test_dir/tag_test_control.sv" > "$work/control.v"
    iverilog -g2012 -I"$rtl" -s tb_cache_bank_tag_hold -o "$work/test.vvp" \
        "$work/bank.v" "$work/control.v" "$rtl/cache/VX_dfv_tag_dcr.sv" "$test_dir/tb_cache_bank_tag_hold.sv"
    # A buggy lookup must stop the bank with this checker's specific diagnostic.
    expect_tag_failure() {
        local log="$work/bank.log"
        if vvp "$work/test.vvp" "$@" > "$log" 2>&1; then
            cat "$log"
            echo "Expected the tag-clear checker to stop the simulation" >&2
            return 1
        fi
        cat "$log"
        grep -Eq 'Tag hit after clear: .*tag_clear_check.* set=3 cleared=1 matches=1' "$log"
    }
    vvp "$work/test.vvp" +none | tee "$work/none.log"
    grep -Fq 'PASS: none, both gates disarmed' "$work/none.log"
    expect_tag_failure
    vvp "$work/test.vvp" +late | tee "$work/control.log"
    grep -Fq 'PASS: late=1 tag_matches=0' "$work/control.log"
    expect_tag_failure +seed=00600000 +wait=4
    expect_tag_failure +seed=01800000 +wait=6
    exit 0
elif [[ $# != 0 ]]; then
    echo "Usage: bash run_test.sh [--bank]" >&2
    exit 2
fi

# VIVADO selects untyped string parameters for Icarus. Without SYNTHESIS
# the RAM still takes its behavioral simulation branch.
# Normalize syntax in temporary RTL copies for the 10.3 parser.
generate_loop='s/for \(genvar ([[:alnum:]_]+) =/genvar \1; for (\1 =/
    /genvar /s/\+\+([[:alnum:]_]+)\)/\1 = \1 + 1)/'
sed -E -e "$generate_loop" -e '/STATIC_ASSERT/s/;[[:space:]]*$//' \
    -e 's/always_ff/always/g' \
    "$rtl/libs/VX_shift_register.sv" > "$work/VX_shift_register.sv"

# The tag store uses no symbols from VX_gpu_pkg. Skip the unused import
# because 10.3 cannot elaborate unrelated casts in that package.
sed -E -e "$generate_loop" -e 's/ import VX_gpu_pkg::\*;//' \
    "$rtl/cache/VX_cache_tags.sv" > "$work/VX_cache_tags.sv"

# 10.3 resolves $bits(dst) incorrectly here. Both tag forwarding registers
# are one bit wide.
sed '/^`define BUFFER_EX(/,/^`define BUFFER(dst, src)/s/[$]bits(dst)/1/g' "$rtl/VX_define.vh" > "$work/VX_define.vh"
# Predeclare loop counters in the RAM initialization and byte-write paths.
sed -e 's/initial begin[[:space:]]*\\$/initial begin : g_init_loop integer i; \\/' \
    -e 's/for (integer i = 0; i < SIZE; ++i)/for (i = 0; i < SIZE; i = i + 1)/' \
    -e '/reg \[DATAW-1:0\] wdata_n;/a\
        integer i;
' -e 's/for (integer i = 0; i < WRENW; ++i)/for (i = 0; i < WRENW; i = i + 1)/' \
    "$rtl/libs/VX_dp_ram.sv" > "$work/VX_dp_ram.sv"

# The tag RAM leaves RESET_RAM and RDW_ASSERT disabled. Leave SIMULATION
# undefined to avoid native assertions, which 10.3 cannot parse.
iverilog -g2012 -DVIVADO -s tb_cache_tag_valid_raw \
    -I"$work" -I"$rtl" -I"$rtl/cache" -I"$rtl/libs" \
    -o "$work/test.vvp" \
    "$work/VX_shift_register.sv" \
    "$rtl/libs/VX_pipe_register.sv" \
    "$work/VX_dp_ram.sv" \
    "$work/VX_cache_tags.sv" \
    "$rtl/cache/VX_cache_tag_clear_check.sv" \
    "$test_dir/tb_cache_tag_valid_raw.sv"
vvp "$work/test.vvp"
