# Fill-refusal deadlock: baseline test and waveform

Reproduces the deadlock of the report *A Deadlock on the Fill Path of the Vortex Write-Back Cache Bank*
(Nicolici, 2026-11-30) on this repository's **unmodified** RTL, with no DFV mechanism active.

## Run

```bash
cd hw/unittest/fill_refusal_deadlock
bash run_test.sh            # build (~30 s) + scenario + controls (~25 s); exit status 0 = all PASS
bash run_test.sh --wave     # waves/fill_refusal.vcd (window around the freeze) + fill_refusal_deadlock.gtkw
gtkwave waves/fill_refusal.vcd fill_refusal_deadlock.gtkw
SEEDS="1 2 3" bash run_test.sh --sweep      # per-seed verdicts
```

Needs Verilator 5.x. The default `verilator` on PATH (4.024) is too old for this RTL, so the script uses
`/tool/pandora64/.package/verilator-5.046` (override with `VERILATOR=`). The build adds `-DTRACING_ALL` so
the FIFOs, crossbars and AXI adapter, which Vortex excludes from traces by default, appear in the waveform.
Nothing under `hw/rtl` is modified.

## What is simulated

| | Report (tested design) | This test |
|---|---|---|
| L1D | 4 banks, write-back, 16 MSHR, 16-entry request queue, almost-full at 14, two-stage pipeline | same; read back from the elaborated RTL and printed as `CONFIG:` (`banks=4 ... MREQ_FIFO depth=16 alm_full=14 (16-2)`) |
| Core side | 2 cores x 4 channels | `VX_cache_top` with 8 channels, traffic as in report Section 7.1 |
| Fill path | fill queue 4, fill crossbar (2 stages, 2-entry outputs), socket response buffer 2 | `MRSQ_SIZE=4`, `VX_stream_omega` with 2-entry outputs, 2-entry `VX_elastic_buffer` named `socket_rsp_buf` |
| Request path | request crossbar, socket arbiter, AXI converter (in order, one at a time) | `VX_stream_arb`, `VX_axi_adapter` (in order, one at a time) |
| Memory shell | at most 4 reads outstanding; no read buffer, a read ends when the GPU takes its data | same behavior, written from the report's description (`epoch_axi_gateway.sv` is not in this repository) |
| Memory model | in order, answer 20 to 120 cycles after the address, pauses 0.2%/cycle x 1..400 | same |
| Traffic | 60% start rate per free slot, 8192-line window, core 0 half stores with 90% of them to bank 0, core 1 loads to banks 1 to 3, read-data refusal 0.5%/cycle x 1..300 | same, with an xorshift32 PRNG seeded by `+seed` (bit-exact across runs) |

Every testbench wait is one AXI allows: AR is refused only by the credit limit, R is offered as soon as it
is due (pauses start only while nothing is offered and an offered R is never withdrawn), and core responses
are refused only for bounded windows. Checkers (`tb_errors`) fail the run if any of this is violated.

## Verdict logic (distinguishing deadlock from back-pressure)

1. **No progress** for `+noprog` (5000) cycles: no core request/response, AR, R, AW/W or B handshake.
   The testbench's own stalls last at most 400 cycles, so this is more than 12x longer than any of them.
2. At detection the testbench **stops starting new stalls** (it releases its core-side refusals and memory pauses).
3. The state must then stay frozen for `+persist` (5000) more cycles, with all four conditions still holding
   on the same bank and the testbench fully ready (`tb_ready_all`). Only then is it `PASS: persistent deadlock`.

The four conditions are evaluated every cycle on the real signals (`VX_cache_bank` names, hierarchy
`dut.cache.g_cache.cache.g_banks[N].bank`):

| | Definition | Signals |
|---|---|---|
| C1 | bank refuses a fill only because of the watermark | `mem_rsp_valid & ~mem_rsp_ready & fill_grant & mreq_queue_alm_full & ~pipe_stall` |
| C2 | the refusal has backed up to the AXI R channel | `RVALID & ~RREADY` |
| C3 | shell holds its 4 reads and refuses another | `outstanding == limit & ARVALID & ~ARREADY` |
| C4 | the bank's oldest request is offered and not taken, whatever it waits for | `mem_req_valid & ~mem_req_ready & ~mreq_queue_empty` |

## Results (this repository, Verilator 5.046)

* **Scenario**: seed 21 freezes at testbench cycle 196,659 (report: 89,101 for its traced seed). Bank 0 FIFO is at 14,
  its fill is refused, the fill queue (4/4) and socket buffer are full, the two crossbar buffers on bank 0's route
  are full, 4 reads are outstanding, bank 0's oldest request is a write-back, and nothing moves for 10,001 cycles after
  the testbench releases its stalls. Seed 133 freezes at 548,590.
* **Controls** (same traffic, one necessary condition removed): `+maxrd=64` completes (no C1, no C3);
  `+loads_only=1` completes (C1 held 86k cycles, C2 never); `+maxrd=5` completes with C1, C3, C4 coexisting
  for 258k cycles, which is the report's "three of four recovers" behavior.
* **Seed sweep, 600k cycles each**: 4 of 256 seeds deadlock (21, 133, 141, 201), all on bank 0, all pass the
  persistence check, no testbench errors. The report saw 9 of 16 seeds within 140k to 486k cycles, so this
  setup is about 20x less likely per seed (see limits below).
* `+maxrd=8` (the report's memory-model limit, without the shell) also deadlocks, consistent with report Section 4.2:
  any limit below the caches' outstanding capacity can close the cycle.

## Waveform

`fill_refusal_deadlock.gtkw` is generated by `gen_gtkw.py`, which checks every one of its 114 signal paths
against the VCD header (it fails on a missing signal) and prints the final value of the key signals.
Groups: clock/reset/checker, C1, C2, C3, C4. The freeze starts at simulator time about 1,966,790 ps
(testbench cycle 196,659 + 20 reset cycles, 10 ps per cycle); the window covers 193,000 to 199,800 cycles.
The GUI was not opened in this environment (no display), so the layout is unreviewed.

`wb_hold` does not exist in this revision of `VX_cache_bank.sv` (the report's source has it); the C1 group
shows `pipe_stall` (= `crsp_queue_stall` here) and `mem_rsp_ready` instead.

## Limits

* The DUT is this repository's bank and `VX_axi_adapter`, not upstream commit 7b67f02's bank and
  `VX_mem_to_axi`; the shell and socket are modelled, not instantiated, and there is no instruction cache.
  The lower hit rate than the report may come from these differences, from my PRNG streams, or from
  the shell's exact timing; not investigated.
* The random run has no reference memory, so it checks progress, not data.
* The RTL's passive DFV collision counters print `DFV_COLLISION_NATURAL` lines even with `dfv_enable=0`;
  `run_test.sh` filters them. They do not affect behavior.
