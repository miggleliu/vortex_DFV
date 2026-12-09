# DFV proposals for the write-back fill-refusal deadlock

**Status: design exploration. Nothing here is implemented, and no DUT RTL was changed.** Numbers marked
*measured* come from the baseline test in `hw/unittest/fill_refusal_deadlock/`. Everything marked *hypothesis*
is a prediction that the experiments below would have to confirm.

## 1. What the baseline test says about the problem

The deadlock needs C1 (bank refuses a fill at the 14-entry mark), C2 (fill path backed up to the AXI R channel),
C3 (shell at its 4-read limit) and C4 (bank's oldest request offered and not taken). Measured over the seed sweeps
(`hw/unittest/fill_refusal_deadlock/README.md`):

* C1, C3 and C4 are common. In seed 21, C1 held in about 105,000 of the 196,659 cycles before the freeze (53%; the run's 115,205 includes the 10,001 frozen cycles); in the loads-only control C1 held in 86,421 of 601,554 cycles (14%).
* C2 is the rare ingredient. In 63 non-deadlocking runs of the first 64-seed sweep it held for 0 cycles in 58 runs and for 4 to 7 cycles in the other 5.
* The baseline reproduction rate is 4 deadlocks in 256 seeds of 600k cycles (about one per 38M simulated cycles). That is the number to beat.
* C2 needs about 9 fills to arrive behind the refused one while the refusal lasts (report Section 3.2: 2 for bank 0's buffer, 2 for the buffer it shares with bank 1, 5 for the fill queue and socket buffer). In the frozen state of seed 21 exactly those buffers are full: `mem_rsp_xbar` switch 0 stage 0 out 0, switch 0 stage 1 out 0, the fill queue (4 of 4) and `socket_rsp_buf`.
* C1 at the full 14 needs write-backs in bank 0's FIFO. Reads alone are limited by the 16 MSHRs (a read in the FIFO holds an MSHR), which is why the report's traffic sends 90% of core 0's stores to bank 0.

## 2. Approach A: programmable effective almost-full threshold

### RTL involved

* `VX_cache_bank.sv`: FIFO `mem_req_queue` (`VX_fifo_queue`, `.ALM_FULL (MREQ_SIZE - PIPELINE_STAGES)` = 14, line 728). Its `size` output is currently `UNUSED_PIN`.
* `libs/VX_pending_size.sv`: `alm_full` is a **registered** flag, `alm_full_r <= (size_n >= ALM_FULL)` against a constant.
* The one flag `mreq_queue_alm_full` is consumed in the bank by `mem_rsp_ready` (write-back only), `flush_ready` (write-back only), `admitted_ready` (core requests, together with `~mshr_alm_full`) and `replay_ready` (write-through only), lines 235 to 249.

### Which conditions must use the programmed value

All consumers must see the same effective flag. The flag has two jobs that must not be split: it refuses fills and flushes (protecting the write-back a fill may bring) and it stops admitting requests (protecting room for the two requests in the pipeline). The overflow-safety rule is `effective threshold <= 14` for every consumer. Lowering is always overflow-safe, raising above 14 is not and is not proposed. A threshold of 0 or 1 would block admission almost entirely and create an artificial hang, so the range should be 2 to 14, default 14.

If only the fill gate used the low value, the bank would keep admitting up to 14 while refusing fills from the lower mark. That is also overflow-safe but it is a different policy (refuse early, admit late) and would have to be reported as such.

### Does it preserve the circular dependency?

The wait cycle is unchanged: fill waits for FIFO, FIFO head waits for a credit, credits wait for R, R waits behind the fill. Only the C1 predicate is weakened from `size >= 14` to `size >= th`. Two consequences:

1. The reachable set is a **superset**. A freeze at `th = 4` can occur in a state with 5 FIFO entries, which the shipped design (th = 14) never refuses. A freeze at low th is therefore evidence of a *related* circular wait, not a reproduction of the reported one. Reproduction at 14/16 has to be shown by replaying the same traffic with th = 14 (or by a freeze whose FIFO occupancy at the stall is >= 14).
2. Concurrency drops: fewer misses are admitted per bank, so fewer reads are in flight. C2 needs about 13 reads in flight (9 buffered fills plus 4 at the shell). With four banks admitting up to th entries each that is still reachable for th >= 4, but th = 2 may make C2 unreachable.

I do not expect a *different mechanism* (no new wait cycle appears), but a different failure *condition* is possible at very low th, so it must be checked rather than assumed.

### Conditions facilitated, preconditions, timing control

* Facilitates C1 directly (duty cycle up) and C4 indirectly. It does nothing for C2 except lengthen refusals, and nothing for C3.
* Precondition: only a miss-heavy workload; at low th reads alone reach the mark, so store-heavy bank-local traffic is no longer required. That is its main advantage for existing regression workloads.
* Timing control: a static register written before launch (a DCR beside 0x00D/0x00E/0x00F, whose host-programming path already exists), default 14 so the disarmed design is bit-identical to today. A dynamic variant (LFSR-modulated threshold) is possible but adds a second timing variable.

### Expected efficiency (hypothesis), overhead, side effects

* *Hypothesis:* a large gain for regression workloads whose C1 duty cycle is low (like the loads-only control at 14%), and a small gain for the store-to-bank-0 pattern that already has C1 for ~53% of cycles. Because C2 stays rare, the end-to-end gain depends on how often refusals last long enough, which I cannot predict.
* Overhead: one 5-bit register and one comparator on the exposed `size` (or in `VX_pending_size` in place of the constant), per cache or per bank. The flag stays registered, so the ready-path depth does not change.
* Side effects: lower MSHR concurrency and IPC when armed; changed arrival patterns for everything downstream.

### Compatibility

Needs a new input threaded `VX_cache_wrap` -> `VX_cache` -> `VX_cache_bank`, which `VX_cache_top` ties off like the other DFV inputs. Disarmed it is invisible to existing tests. It is not covered by the existing DFV pins, so every consumer file changes.

## 3. Approach B: ready/valid stall gates

### Existing mechanisms that can be reused

| Gate | Location | Control | Effect on this failure |
|---|---|---|---|
| Fill-response gate, per bank | `VX_cache.sv` `g_dfv_fill_gate[i]` (line 225), between `per_bank_mem_rsp_*_raw` and the bank | `dfv_stall_dcache_fill_rsp & dfv_fill_bank_mask[i]` | holds a bank's fill; fills back up in the crossbar route, fill queue and socket buffer: **C2** |
| Core-request gate | `VX_cache.sv` `g_core_req[i]` (before the request crossbar); bank `core_admission_gate` (`dfv_hold_core_req`) | `dfv_stall_dcache_core_req`, `dfv_tag_hold` | limits admission; useful only to shape traffic |
| Request-path gate | `VX_socket.sv` `dfv_dcache_fillreq_gate`, after the cache, before the socket arbiter | `dfv_stall_dcache_fill_req` | stops all banks' requests from leaving: raises FIFO occupancy (C1, C4) but blocks AR, which works against C3 |

All use `VX_dfv_req_gate`, which blocks `valid` and `ready` together, so the protocol stays correct and the payload stays at the source. The stall comes from the CSR dual-LFSR (set probability and release probability, `VX_csr_data.sv`), so holds are random and bounded in expectation.

### Proposed insertion points and the strategy

1. **Fill-response gate at the target bank (existing, no new RTL).** Close it for a bounded window. The fill path is expected to fill with the roughly 9 fills C2 needs, R to stop, the shell to stay at 4 outstanding reads and refuse AR (C3), and every FIFO's head to wait behind the refused read (C4) while admission continues until each FIFO reaches the mark. This chain follows from the RTL but has not been simulated. Release it. If bank X's FIFO is at or above 14 at that moment, the first fill after release is refused by the DUT itself (C1) and nothing moves: a persistent deadlock with all DFV gates transparent. Without needing a rare coincidence, the hold produces C2, C3 and C4, and C1 comes from the workload.
2. **Bank-local request gate before `mem_req_arb` (new gate, same module).** Holding bank X's oldest request while other banks proceed lets them take the credits ahead of bank X, which biases the round-robin toward the C3/C4 coincidence. Needed only if (1) does not saturate the target bank.
3. **Not recommended:** using the socket request-path gate first. If it closes before 4 reads are outstanding at the shell there is no AR for the shell to refuse, so C3 never forms. If it is used, the fill-response gate must close first.

### Precondition and the main limit

The target bank's FIFO must reach 14 by release. During the hold no fill is installed at that bank, so no new write-backs enter its FIFO; the FIFO holds reads (limited by the 16 MSHRs) plus write-backs pushed by earlier fills. Therefore the workload must be store-heavy to the target bank and the hold should start soon after a burst of dirty evictions, which is what the report's traffic does. The LFSR set/release alternation (hold, release so fills install and push write-backs, hold again) provides this naturally. *Hypothesis:* with such a workload the bank reaches the mark in most hold windows.

### Telling a DFV stall from a DUT deadlock

* Observe C1 on the **raw** side of the gate (`per_bank_mem_rsp_valid_raw` / `per_bank_mem_rsp_ready_raw`). Behind the gate the bank sees no valid at all, so a refusal there says nothing.
* Bound every hold (the release LFSR already makes it probabilistic; add a watchdog cap and log the hold length and gate id).
* Declare a deadlock only when, after `dfv_enable` is cleared (all gates transparent), no handshake occurs for much longer than any environment wait. This is the same rule the baseline test applies after it releases its stalls (no progress for 5000 cycles, then 5000 more with the testbench fully ready).
* A freeze reached this way is a real DUT state: a fill path that is slow for a while is behavior the environment is allowed to have. Confirm it by showing the post-release freeze satisfies the baseline checker's C1 to C4 on one bank.

### Expected efficiency (hypothesis), overhead, side effects

* *Hypothesis:* the hold converts C2 from a rare coincidence into a controlled setup, so the chance of a deadlock per hold-release episode should be far higher than the baseline 1 per ~38M cycles. I have not measured this, and the gain depends on how reliably the target bank reaches 14.
* Overhead: none for gate (1), which exists; a few LUTs per bank for gate (2).
* Side effects: throughput loss while holding; a gate that never releases would manufacture a hang, hence the bound; DFV observation counters should not count gated cycles as natural events.

### Compatibility

Gate (1) uses pins that already exist on `VX_cache_wrap` and the CSR/DCR plumbing and regression runner (`tests/run_dfv_combos.py`) that already drive them, so it applies to existing workloads unchanged (`dfv_stress -s64` is bank-local with a store per item and is the natural first workload; the notes also list `mstress`). `VX_cache_top` ties these pins off, so a unit-level evaluation would drive `VX_cache_wrap` directly from the testbench. That needs no RTL change.

## 4. Comparison

| | A: watermark | B: stall gates |
|---|---|---|
| C1 | direct, strong | from the workload (needs stores to the bank) |
| C2 | indirect (longer refusals) | direct: the hold builds the backlog |
| C3 | none | follows from the hold |
| C4 | indirect | follows from the hold |
| Fidelity | changes the DUT's policy; reachable set is a superset, must replay at 14 | environment-legal behavior; freeze occurs in the shipped configuration |
| New RTL | 1 register, 1 comparator, 3 files of plumbing | none for gate (1) |
| Targets the rare ingredient | no | yes |

**Combining:** A helps exactly where B is weakest (workloads that rarely reach the mark), and B supplies exactly what A cannot (the C2 backlog). The cost of combining is attribution: a freeze at low th plus a hold says little about the shipped 14/16 design. I would combine only if B alone cannot saturate the target bank on the regression workloads, and then keep th = 14 for the confirming run.

**Recommendation:** B first, using gate (1), because it targets the rare condition, needs no RTL change, and keeps the shipped watermark. Run A afterwards as a separate sensitivity experiment on low-store workloads.

## 5. Proposed evaluation (after approval)

1. Drive `VX_cache_wrap` from the existing testbench and add the report's traffic, so gate (1) can be scheduled from the testbench (pins only). Compare against the baseline 4 per 256 seeds of 600k cycles, same seeds.
2. Acceptance: freeze after release at th = 14 with the baseline checker's C1 to C4 on one bank; controls with `+maxrd=64` and with the gate armed but the traffic loads-only must not freeze.
3. Then the same on the full-GPU regression with `dfv_stress`, using a freeze checker over the existing DFV counters.

## 6. Questions for review

* Approve evaluating gate (1) at unit level by driving the existing `VX_cache_wrap` DFV pins from the testbench (no RTL change)?
* For A, is the 2 to 14 range acceptable, and should the fill and admission thresholds be allowed to differ?
* Are store-heavy bank-local regression workloads acceptable, or must the method work on workloads without stores?
