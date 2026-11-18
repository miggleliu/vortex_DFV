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
    "$test_dir/VX_cache_tag_clear_check.sv" \
    "$test_dir/tb_cache_tag_valid_raw.sv"
vvp "$work/test.vvp"
