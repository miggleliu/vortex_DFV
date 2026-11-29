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

**Staged local work.** The checkout extends the published tag test to a cache-bank experiment and regression launch path. The following links point into this checkout. These changes were staged locally when this report was written.

| Design decision | Application to the cache-tag experiment |
|---|---|
| Program the gates before the event | On `master`, the kernel executes CSR writes. The final cache-init clear can occur before kernel code runs. In the staged version, the 22 regression hosts that support `-d` program device configuration registers (DCRs) before `vx_start`. The socket controller retains the settings across warm reset and restarts its LFSRs from their programmed seeds. The kernel can still run its existing CSR experiment. [Host launch helper](../runtime/include/vx_dfv_tag_launch.h) · [Controller](../hw/rtl/cache/VX_dfv_tag_dcr.sv) |
| Hold a request where its acceptance can be observed | The original D-cache core-request gate precedes the crossbar. A request that has already crossed it can still be waiting at a bank. The added `core_admission_gate` controls acceptance at that bank. The current host mask selects bank 0. Both placements use the original `VX_dfv_req_gate` primitive. [Upstream gate](../hw/rtl/cache/VX_cache.sv) · [Bank-local gate](../hw/rtl/cache/VX_cache_bank.sv) |
| Delay the other side of the collision | The second gate holds the final init operation pending. Earlier sets clear normally. The init counter and state machine advance past the last set when `init_fire` issues it. Mask `0x00010001` selects the bank-0 request gate (bit 0) and its final-init gate (bit 16). A shared LFSR release can open both on one clock. [Init controller](../hw/rtl/cache/VX_cache_flush.sv) · [Bank mask wiring](../hw/rtl/cache/VX_cache.sv) |
| Check the result at the point of use | The checker records which ways were cleared when the tag RAM read and clear addressed the same set. It holds that mask through pipeline stalls. When a lookup advances, a reported hit in a recorded way triggers the simulation diagnostic. Installing the checker in `VX_cache_bank` under `SIMULATION` makes it available independently of the DFV enable flag. [Checker](../hw/rtl/cache/VX_cache_tag_clear_check.sv) · [Bank connection](../hw/rtl/cache/VX_cache_bank.sv) |

### Why the two gates can expose a false hit

1. The bank test installs a line in set 3 through a read miss, memory response, and replay. It then warm-resets the bank and presents another request for the same line.
2. On release, init retains priority. The bank issues the final init operation into stage 0 while the core request remains pending.
3. On the next edge, stage 0 writes the clear for set 3 while the bank accepts the request and reads the same set. The read-first tag RAM returns the previous valid bit and tag. The hit logic forwards a fill but has no corresponding clear override. With a matching resident tag, that lookup reports a false hit. [Bank test](../hw/unittest/cache_tag_valid_raw/tb_cache_bank_tag_hold.sv) · [Tag RAM and hit computation](../hw/rtl/cache/VX_cache_tags.sv)

## What the evidence establishes

In the previously run Icarus 10.3 bank test, explicit release and both seeded releases produced `set=3 cleared=1 matches=1`. Release seeds `0x00600000` and `0x01800000` held the final init for four and six clocks respectively in that configuration. Moving the request one clock later yielded `tag_matches=0`. The tag-store logic is the same as on `origin/master`. The gates change transfer timing, and the checker samples the resulting hit. The two test commands are shown below. The bank test also requires `sv2v`. [Test runner](../hw/unittest/cache_tag_valid_raw/run_test.sh)

```sh
bash hw/unittest/cache_tag_valid_raw/run_test.sh
bash hw/unittest/cache_tag_valid_raw/run_test.sh --bank
```

For the thesis, the bank result supports **controlled activation and local detection of a known defect**. The directed test supplies two prerequisites that an ordinary workload must produce for itself: a resident matching tag and a request for that line at the final clear. The staged launch helper controls timing but supplies neither prerequisite. Full-GPU regression activation, an architectural signature mismatch, and reproduction on a KV260 build containing these gates remain unverified here. A full-GPU run that records the checker diagnostic would establish workload-level activation even if the application never produces a final signature.
