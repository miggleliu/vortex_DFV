# Vortex DFV methodology and the cache-tag RAW hazard

The DFV work on `master` makes timing an experimental variable. A regression runs its workload while programmable gates delay selected transfers. Separate observation logic measures what happened. The cache-tag experiment applies that method to a specific correctness question. When a cache bank reads a set on the edge that clears it, can the next lookup still report a hit in a cleared way?

## Commit history on master

This review covers all six commits authored by Boxi Liu in the history of `origin/master`. The GitHub tips verified on 2026-11-28 were `c8e43847` for `master` and `1eb2dc63` for `cache-tag-bug`. The former is an ancestor of the latter.

| Date | Change and its significance | Commit |
|---|---|---|
| 2025-12-19 | The commit titled “test” introduced warp-scheduler state, memory-blocked warp tracking, and a Q-table in `VX_schedule`. The selected action was hardwired to `RR_INSTR`. This is the scheduler project's starting point. | [439c4bff](https://github.com/miggleliu/vortex_DFV/commit/439c4bff) |
| 2025-12-19 | The scheduler project added decode and LSU-response information to identify long-latency memory operations and their completion. It also checked in alternative scheduling policies. The programmable DFV request gate first appears in the following May commit. | [34107417](https://github.com/miggleliu/vortex_DFV/commit/34107417) |
| 2026-05-26 | The first Type 1/2 submission added a reusable ready/valid gate, a collision counter, and a throttle counter. A CSR-programmed seed and threshold controlled an LFSR that stalled the fetch-to-I-cache request path. The gate suppressed downstream valid and upstream ready together, so both sides agreed whether a transfer occurred. | [1c098778](https://github.com/miggleliu/vortex_DFV/commit/1c098778) |
| 2026-05-26 | The second submission extended control to several pipeline and cache interfaces. Separate LFSRs selected when stalls began and when they released, with programmable release delays. Regressions gained DFV configuration and a sweep script that varied kernel CSR writes, ran RTL simulation, and collected collision, throttle, performance, and application results. | [676574f3](https://github.com/miggleliu/vortex_DFV/commit/676574f3) |
| 2026-06-06 | Type 3 added a bank mask to the D-cache fill-response gates. Masks such as `0x1`, `0x3`, and `0x7` made it possible to slow selected banks and measure the IPC change against the same application's baseline. | [2d63ef24](https://github.com/miggleliu/vortex_DFV/commit/2d63ef24) |
| 2026-06-07 | The register names identified the side and direction of each cache interface. This commit also gave D-cache core requests a dedicated stall CSR at `0x7CD`, updated kernels and sweep combinations, and recorded results. The core-request gate was already upstream of the bank-selection crossbar by this revision. | [c8e43847](https://github.com/miggleliu/vortex_DFV/commit/c8e43847) |

## What the original experiments measured

The archived `relu` runs show why the observation point matters. All three examples below passed the application's result check while producing different hardware observations.

| Experiment | Observation in the RTL | Example from the archived run |
|---|---|---|
| Type 1 — arbitration collisions | Count simultaneous **rising edges** of two valid signals. At L1 these are competing request streams. At a bank they are the fill response and core request. Counters distinguish periods with DFV enabled and disabled. | The L1 count during DFV-enabled periods went from 1 with no stalls selected to 4 with both I-cache and D-cache fill-request stalls selected. [Type 1 CSV](https://github.com/miggleliu/vortex_DFV/blob/c8e43847/logs_t32_type1_updated1/dfv_perf.csv) |
| Type 2 — backpressure | Count consecutive cycles that the observed request-valid signal is low and record when the counter reaches its threshold. This measures inactivity at that interface. | The throttle flag went from 0 in the baseline to 1 under I-cache fill-request backpressure. [Type 2 CSV](https://github.com/miggleliu/vortex_DFV/blob/c8e43847/logs_t32_type2_updated1/dfv_perf.csv) |
| Type 3 — asymmetric slowdown | Stall fill responses for selected banks and compare IPC with the no-stall run. | Selecting bank 0 changed IPC from 0.718087 to 0.706359, a reported 1.63% drop. [Type 3 CSV](https://github.com/miggleliu/vortex_DFV/blob/c8e43847/logs_t32_type3_updated1/dfv_perf.csv) |

The `none` label describes the selected stall combination. DFV observation can still be enabled during that run. Across the three archived CSVs, the status column reports `PASS` for 39 Type 1, 39 Type 2, and 52 Type 3 runs. Those records establish what the workloads and monitors observed. They contain no tag-clear assertion result. [Sweep and result classification](https://github.com/miggleliu/vortex_DFV/blob/c8e43847/tests/run_dfv_combos.py)

## How the cache-tag branch applies the method

**Published work.** Later branch history widened the set LFSR and its threshold, added software-readable observation CSRs, and brought the methodology to the KV260. The first tag-specific commit then isolated the failure in the real `VX_cache_tags` module. Its two-way test fills set 1, way 1, through the fill interface. A lookup immediately following the same-set clear returns `10` where `00` is expected. It covers init, flush, and a stalled lookup, with fresh and different-set lookups as controls. The next commit adapted the test and procedural checker for Icarus Verilog 10.3. [LFSR change](https://github.com/miggleliu/vortex_DFV/commit/40bb4ec1) · [Observation CSRs](https://github.com/miggleliu/vortex_DFV/commit/7252e7fc) · [KV260 enablement](https://github.com/miggleliu/vortex_DFV/commit/d4403c48) · [Tag-store test](https://github.com/miggleliu/vortex_DFV/commit/8137d043) · [Icarus adaptation](https://github.com/miggleliu/vortex_DFV/commit/1eb2dc63)

**Implementation as of 2026-11-30.** The local branch and its remote-tracking ref now point to `e26e9c5c`. That commit includes the bank-level experiment, DCR/CSR enable sharing, independent gate programming, runner integration, and tests. [Cache-tag DFV commit](https://github.com/miggleliu/vortex_DFV/commit/e26e9c5c)

### Enable, arm, and release

A kernel can write CSR `0x7C0` only after it starts executing. To reach cache init, the host writes DCR `0x00D` before launch. Bit 0 programs the same per-core `dfv_ctrl_enable` that the CSR reads and writes. Power-up defaults to off. A warm reset restores the last host setting. A decoded DCR write takes priority over a coincident CSR write. Between resets, a CSR write changes that core's live enable. The socket ORs its core enables for the shared D-cache. [DCR decoder](../hw/rtl/core/VX_dcr_data.sv) · [CSR register](../hw/rtl/core/VX_csr_data.sv) · [Socket wiring](../hw/rtl/VX_socket.sv)

| DCR | Host setting and effect |
|---|---|
| `0x00E` / `VX_DCR_BASE_DFV_TAG_CORE_REQ_ARM` | Replaces the 16-bit bank mask for the new core-request gate. Bit 0 arms bank 0. Writing zero disarms this gate for every bank. |
| `0x00F` / `VX_DCR_BASE_DFV_TAG_LAST_INIT_ARM` | Independently replaces the bank mask for the final-init gate, with the same bit numbering. |
| `0x006`–`0x009` | Combined hold, arm, release, and random-mode masks use bits 0–15 for core requests and 16–31 for final init. The host selects LFSR control of both bank-0 points with random mask `0x00010001`. |
| `0x00A`–`0x00C` | The launch helper writes packed thresholds `0x80008000`, set seed `0x00110022`, and release seed `0x00600000`. An armed point can then stall according to the seeded sequence. The two points share a release event. |

The original core-request gate is upstream of the bank-selection crossbar. The added gate controls request acceptance inside the target bank and uses the shared cache enable. The init gate uses `dfv_enable && last_init_set`. Earlier sets clear normally, and the final set remains pending until `init_fire`. Both gates use the existing `VX_dfv_req_gate` primitive. [Register map](../hw/rtl/VX_types.vh) · [DCR controller](../hw/rtl/cache/VX_dfv_tag_dcr.sv) · [Upstream gate](../hw/rtl/cache/VX_cache.sv) · [Bank gate](../hw/rtl/cache/VX_cache_bank.sv) · [Init gate](../hw/rtl/cache/VX_cache_flush.sv)

### Which regression run arms the gates

`cache_tag_raw` is the fifth entry in `STALL_TYPES` and the fourth run in the Type 1 sweep. The runner passes `-d` to every run to enable the regression's DFV path. The fifth tuple element independently determines the two pre-launch DCR arm writes. The first four elements select the original CSR stalls. [Runner](../tests/run_dfv_combos.py) · [Host launch helper](../runtime/include/vx_dfv_tag_launch.h)

| Type 1 run, in order | Original CSR stall selection | Core-request arm | Final-init arm |
|---|---|---:|---:|
| `none` | All off | 0 | 0 |
| `icache_fill_req_N_dcache_fill_req` | I-cache and D-cache fill requests | 0 | 0 |
| `dcache_fill_rsp_N_dcache_core_req` | D-cache fill response and core request | 0 | 0 |
| `cache_tag_raw` | All four off | 1 | 1 |

Every Type 2 and Type 3 combination writes zero to both arm registers. For a standalone regression, `-d` also defaults to both disarmed. The host recognizes `VORTEX_DFV_TAG_GATES=none|core_req|last_init|both` for explicit selection. For DFV-enabled launches the helper releases previous bank-0 holds, programs both arm values, writes the global enable, then calls `vx_start`. After a successful wait it clears the global enable and releases both points. Thus the pre-launch global enable can be high in the `none` run while both tag gates pass traffic. [Example regression launch](../tests/regression/demo/main.cpp) · [Host helper](../runtime/include/vx_dfv_tag_launch.h)

### Why the two gates can expose a false hit

| Prerequisite for a false hit | How the directed bank test establishes it | Why the `demo` regression may miss it |
|---|---|---|
| A way in the final set holds a valid, matching tag immediately before the clear. | Before warm reset, the test reads a fixed address in set 3, supplies the memory response, and waits for the returned word. This installs the line through the normal cache fill path. | The host uploads input buffers directly to simulated RAM. Warming the GPU's L1 D-cache requires a cacheable GPU access that fills the target line and leaves it resident until the clear. [Simulator upload](../runtime/rtlsim/vortex.cpp) |
| A core request is pending when the final init operation issues. | After warm reset, the test asserts `req_valid` and keeps it asserted while init clears sets 0–2. | The processor first fetches and executes instructions. The gate controller can release the final init operation before the first data request reaches bank 0. [Demo workload](../tests/regression/demo/kernel.cpp) · [Gate controller](../hw/rtl/cache/VX_dfv_tag_dcr.sv) |
| The bank accepts a lookup for that same set and old tag on the clear edge. | The pending request uses the same cache-line address as the preload. Init has priority on release. One edge later, the test checks that the stage-0 clear and `core_req_fire` coincide at set 3. | A request can arrive late, target another bank or set, or reach the correct set with a different tag. Even a same-set read/clear collision can yield a correct miss. [Bank test](../hw/unittest/cache_tag_valid_raw/tb_cache_bank_tag_hold.sv) · [Tag comparison](../hw/rtl/cache/VX_cache_tags.sv) |

With LFSR control disabled for both points, the armed gates can hold their operations until an explicit release. This makes the release timing controllable. A deterministic full-GPU reproducer also needs to fill a chosen line in the target bank's final set, retain it across warm reset, and arrange a second cacheable access to that same line in time for the clear. The existing bank test implements that sequence at the bank interface. Its one-clock-late control uses the same line and produces a miss.

## Detection and verification

Each simulated cache bank instantiates `VX_cache_tag_clear_check` alongside the tag store. It records which ways were cleared when the current clear and incoming read address the same set. It holds that mask across stalls. When the lookup advances, a hit in any recorded way triggers `Tag hit after clear`. The checker runs independently of the DFV enable and of the application's golden signature. Type 1's `HIT` coverage label measures collision-counter activity, so use the checker diagnostic to establish a false tag hit. [Checker](../hw/rtl/cache/VX_cache_tag_clear_check.sv) · [Bank connection](../hw/rtl/cache/VX_cache_bank.sv)

| Check performed | Result |
|---|---|
| Host and runner | The 22 runner, CSR-report, and multi-launch tests exercised in the last verification passed. A separate test ran the four Type 1 selections through the actual C++ launch helper with a mock runtime and observed the DCR write pairs in the table above. |
| Full RTL model generation | Verilator 5.028 generated the C++ model for `rtlsim_shim` with the reported RV32 integer-only configuration, one cluster, one core, four warps, four threads, 4 KiB I-cache and D-cache, four D-cache banks, and one platform memory bank. Both reported RTL lint warnings cleared with `-Wall -Wpedantic` enabled. Linking the Ubuntu driver and executing `demo` remain unverified. |
| Tag store, Icarus 10.3 | The checker flagged the three expected false hits. Fresh reads and the different-set control missed. |
| Cache bank, Icarus 10.3 and `sv2v` | CSR readback, DCR/CSR write priority, and warm-reset restoration passed. With both points disarmed and global DFV on, all four sets initialized and the request transferred at the first eligible edge. |
| Bank timing controls | Explicit release and both seeded releases reported `set=3 cleared=1 matches=1`. Release seeds `0x00600000` and `0x01800000` held the final init for four and six clocks respectively. Delaying the request one clock produced `tag_matches=0`. |

Run the directed checks from the repository root. The bank runner expects a checker failure for the collision cases and a successful simulation for the controls. [Test runner](../hw/unittest/cache_tag_valid_raw/run_test.sh)

```sh
bash hw/unittest/cache_tag_valid_raw/run_test.sh
bash hw/unittest/cache_tag_valid_raw/run_test.sh --bank
```

On a configured Ubuntu checkout with the demo build target, run the full-GPU Type 1 sweep from the repository root. The script invokes Verilator `rtlsim` with `demo -n16 -d`. Each run has a log and a companion `.csr.json` that records the gate selection. [Sweep and output paths](../tests/run_dfv_combos.py)

```sh
python3 tests/run_dfv_combos.py --type 1 --apps demo
grep -n 'Tag hit after clear' logs/dfv_type1/demo/run_*.log
```

The Ubuntu build reported on 2026-11-30 stopped before launch because Verilator 5.028 treated two warnings as fatal. The init gate intentionally leaves its `master_ready` output open, and cache configurations with fewer than 16 banks consume only part of `dfv_tag_hold`. The RTL now marks these connections with the project's unused-pin and unused-signal macros. The trailing missing-CSR-report message in that run was a consequence of the build failure.

**Scope of the result.** The bank test demonstrates controlled activation and local detection of the defect. It supplies a matching resident tag and a request at the final clear. The host gates control timing in an application run, while the workload determines the address and prior cache contents. Full-GPU activation, an architectural signature mismatch, and an FPGA run of these changes remain unverified. Current work is scoped to RTL simulation and its host tooling. FPGA sources are outside the requested edit scope.
