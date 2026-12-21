# Fill-refusal deadlock in the Vortex write-back cache bank

Source report: *A Deadlock on the Fill Path of the Vortex Write-Back Cache Bank* (Nicolici, 2026-11-30).
Reproduction: `hw/unittest/fill_refusal_deadlock/` (unmodified RTL, no DFV mechanism). See its `README.md` for commands.

## Summary

With `WRITEBACK=1`, a `VX_cache_bank` refuses a memory fill when its memory-request FIFO is at the
almost-full watermark. The refused fill sits at the head of a shared fill queue. Behind it, the fill path
backs up all the way to the AXI R channel. The memory shell is then holding its maximum number of reads and
cannot accept the read the bank's oldest request is waiting to send. The FIFO cannot drain because that
request is stuck, and the fill cannot be accepted because the FIFO is full. Nothing moves permanently.

## Where it lives in the RTL

| Item | Location |
|---|---|
| Fill refusal | `hw/rtl/cache/VX_cache_bank.sv` (ready terms, lines ~218-249): `mem_rsp_ready = fill_grant && ~(WRITEBACK && mreq_queue_alm_full) && ~pipe_stall` |
| Memory-request FIFO | `VX_cache_bank.sv` (~721-740), `VX_fifo_queue`, depth `MREQ_SIZE` = 16 |
| Almost-full flag | `hw/rtl/libs/VX_pending_size.sv` (registered `alm_full_r`); `ALM_FULL = MREQ_SIZE - PIPELINE_STAGES` = 14 |
| In-order one-at-a-time converter | `hw/rtl/libs/VX_axi_adapter.sv` |

Configuration under study: 4 banks, 4 ways, 64 B lines, 16 KB, 16 MSHRs, 16-entry request FIFO, write-back.

## The four conditions (all must hold together)

| | Meaning | Signal expression |
|---|---|---|
| C1 | Bank refuses a fill only because of the watermark | `mem_rsp_valid & ~mem_rsp_ready & fill_grant & mreq_queue_alm_full & ~pipe_stall` |
| C2 | Refusal has backed up to the AXI R channel | `RVALID & ~RREADY` |
| C3 | Shell is at its read limit and refuses another AR | `outstanding == limit & ARVALID & ~ARREADY` |
| C4 | Bank's oldest request is offered and not taken | `mem_req_valid & ~mem_req_ready & ~mreq_queue_empty` |

Removing any one lets the system recover. C2 is the rare one: it needs roughly 9 fills to arrive behind
the refused one (2 for bank 0's crossbar output, 2 for the shared crossbar buffer, 5 for the fill queue
and socket response buffer).

## Mechanism

1. Stores to one bank produce write-backs, so its request FIFO sits near the watermark (13-16 entries).
2. A fill for that bank arrives while the FIFO is at 14: C1. The bank drives `mem_rsp_ready = 0`.
3. The fill is at the head of the shared fill queue, so fills for other banks queue behind it
   (head-of-line blocking). The fill queue, crossbar buffers and socket buffer fill up, and
   the shell cannot hand over its read data: C2. A read finishes only when the GPU takes its last beat,
   so the shell's outstanding reads cannot complete.
4. The shell is at its limit of 4 outstanding reads, so it refuses further ARs: C3.
5. The bank's oldest queued request is behind that refused AR (here, a write-back or read at the converter
   head, which handles one request at a time in order): C4. The FIFO cannot drain.
6. The FIFO never drops below 14, so C1 never clears. This is a cycle, and it is permanent.

The circular wait: fill refused → FIFO needs to drain → request needs AR accepted → AR needs a read slot →
read slot needs R data taken → R data needs the fill accepted.

## Reproduction results (this repository)

* Seed 21 freezes at testbench cycle 196,659 on bank 0 and stays frozen for 10,001 cycles after the
  testbench releases all its own stalls. Seed 133 freezes at about 548,590.
* 256-seed sweep, 600k cycles each: 4 deadlocks (21, 133, 141, 201), all on bank 0. The report saw 9 of
  16, so this setup is about 20x rarer; the reason was not investigated.
* Controls on the same traffic: `+maxrd=64` (no C3) completes; `+loads_only=1` (no write-backs, no C2)
  completes; `+maxrd=5` completes with C1, C3 and C4 together for ~258k cycles. `+maxrd=8` deadlocks.
* The FIFO occupancy is 0 at cycle 0 and starts rising at cycle 38 (reset ends at 20). The freeze comes
  after many episodes at the watermark that all recovered.

## Why a forward-progress checker is needed

Every testbench wait is one AXI allows. Core read-data refusals last at most 300 cycles and memory pauses at
most 400. The checker declares "no progress" after 5000 idle cycles, then stops the testbench's own
stalls and requires the frozen state, with all four conditions on the same bank, to persist for another
5000 cycles with the testbench fully ready. This separates a deadlock from back-pressure.

## Fix direction (from the report; not implemented here)

Reserve request-FIFO room at admission instead of refusing a fill at the fill port, so a fill that has
reached the head of the queue can always be accepted. DFV proposals for provoking the condition more often
are in `docs/dfv_fill_refusal_proposals.md` and are awaiting review.

## Limits of the reproduction

* The DUT is this repository's bank and `VX_axi_adapter`, not upstream commit 7b67f02 or `VX_mem_to_axi`.
* The shell and socket are modelled from the report's text, not instantiated.
* The random runs check progress, not data.
* `wb_hold` does not exist in this revision; `pipe_stall` is used.

## Status in full-Vortex rtlsim (2026-12-19)

The deadlock was also reproduced in the software run (`tests/regression/wbstress`) on a one-memory-port build, read limit 1,
with the existing bank-0 D$ fill-response gate: bank 0's request FIFO stuck at 14, port 0's fill queue full, no handshakes, core
frozen from cycle about 89,600. The default two-port build did not deadlock. Details and caveats (C3 not yet checked in the
waveform, rate not measured) are in `docs/wbstress_baseline_findings.md`, sections 8 to 10.
