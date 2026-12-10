#!/usr/bin/env bash
# Host-only self-check: compiles main.cpp and kernel.cpp natively against a stub runtime that "runs the device"
# on the CPU, so the traffic generator, host reference model and checkers can be exercised without the Vortex
# toolchain or any simulator. This validates the software model, not the GPU. Set CORRUPT=1 to confirm the
# checker catches a flipped bit.
set -euo pipefail
d=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
g++ -std=c++17 -Wall -Wextra -pedantic -O2 -I"$d/inc" -I"$d/../../../../runtime/include" -I"$d/.." \
    "$d/../main.cpp" "$d/stub.cpp" -o "$d/wb_host"
"$d/wb_host" "$@"
