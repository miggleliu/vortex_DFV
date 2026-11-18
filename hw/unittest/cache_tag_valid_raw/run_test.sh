#!/usr/bin/env bash
set -euo pipefail

test_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
rtl=$(cd "$test_dir/../../rtl" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# VIVADO selects untyped string parameters for Icarus. Without SYNTHESIS
# the RAM still takes its behavioral simulation branch.
# Icarus rejects the extra module-scope semicolon after STATIC_ASSERT.
# Strip it only from a temporary copy of the shift register.
sed '/STATIC_ASSERT/s/;[[:space:]]*$//' "$rtl/libs/VX_shift_register.sv" \
    > "$work/VX_shift_register.sv"
# Icarus 11 resolves $bits(dst) to zero in the tag-store generate scope.
# Both forwarding registers are one bit wide.
sed '/^`define BUFFER_EX(/,/^`define BUFFER(dst, src)/s/[$]bits(dst)/1/g' "$rtl/VX_define.vh" > "$work/VX_define.vh"
iverilog -g2012 -DSIMULATION -DVIVADO -s tb_cache_tag_valid_raw \
    -I"$work" -I"$rtl" -I"$rtl/cache" -I"$rtl/libs" \
    -o "$work/test.vvp" \
    "$rtl/VX_gpu_pkg.sv" \
    "$work/VX_shift_register.sv" \
    "$rtl/libs/VX_pipe_register.sv" \
    "$rtl/libs/VX_dp_ram.sv" \
    "$rtl/cache/VX_cache_tags.sv" \
    "$test_dir/VX_cache_tag_clear_check.sv" \
    "$test_dir/tb_cache_tag_valid_raw.sv"
vvp "$work/test.vvp"
