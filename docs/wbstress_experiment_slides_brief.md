# Slide brief: the wbstress experiment (reaching a cache deadlock from software with DFV)

Input for whoever (or whatever tool) builds the deck. Everything needed is in this file; sources are listed at the end.
Target: **6 main slides (about 8 minutes) plus backup slides** that hold the detail. The main deck is a summary of the work: short
bullets, one idea per slide. Put the explanations, tables and numbers behind them in the backup slides. Plain, factual tone.

## Rules for the deck

* Use only numbers from this file. Do not round, extrapolate or turn counts into percentages. Say "of 4 seeds".
* Main slides: at most 4 bullets, no table with more than 6 rows, no paragraphs. If a point needs explaining, it goes to a backup slide, and the
  main slide points to it ("Backup B3").
* Portability to emulation and silicon is a **theoretical argument, not tested**. Say so wherever it appears.
* Do not present the directed-testbench numbers as the full-system result; they appear only in backup slide B6.
* Charts: two (main slide 4 and backup B4). Neutral palette; label axes and units.

## Main slides

### 1. Title
"Reaching a Vortex write-back cache fill-refusal deadlock from software, with DFV". Subtitle: wbstress experiment and read-limit sweep.

### 2. The problem and the approach
* Four conditions on one L1D bank (C1 to C4) form a deadlock: the bank refuses a fill, its request FIFO cannot drain, the shell cannot accept the read.
* A directed testbench reaches it. Question: can a normal program reach it in the full Vortex rtlsim?
* Approach: the `wbstress` workload (plain loads and stores, all stores to bank 0) on a one-memory-port build with a read limit, plus the existing in-RTL
  fill-response gate (DFV) on bank 0.
* Visual: four-box loop, "fill refused (C1) -> FIFO cannot drain (C4) -> shell refuses the read (C3) -> response slots held, fill queue full (C2) -> back to C1".
  Details: Backup B1.

### 3. Without DFV: no deadlock
* The workload gets C1, C3 and C4 together; the fill path never backs up (C2 = 0).
* One port, limit 1, seed 1: PASSED. Two-port build: every run passed.
* Without a source of back-pressure on the fill path, the cycle cannot close. Details: Backup B3.

### 4. With DFV (bank-0 fill-response gate): deadlock (chart)
* The gate holds the head fill, so the fill queue fills up: it supplies C2 on demand. It is existing RTL, set by a few CSR writes.
* One memory port, 4 seeds per limit. DEAD = the core stopped making progress (scoreboard watchdog).
* Chart: bar chart. X axis: read limit (1, 2, 3, 4, 6, 8). Y axis: seeds deadlocked, 0 to 4. Values 4, 4, 4, 4, 1, 0.
  Title "Deadlocks per read limit (4 seeds each)". Note under the chart: "two-port build: no deadlock in 32 gated runs".
* Takeaway line: limits 1 to 4 deadlock for every seed (16 of 16); the threshold lies between 4 and 8. Details: Backup B4.

### 5. What DFV adds to deadlock detection
* It supplies the missing condition (C2) from inside the RTL; the platform alone never does.
* The symptom is software-visible: the program does not finish. No internal signal is needed to detect it.
* Same program, seed and limit: passes with the gate off, freezes with it on. The cause is identified, not just the hang.
* The method uses only RTL, CSRs and plain software, so it should carry over to emulation and silicon. **Theoretical, not tested.** Details: Backup B7.

### 6. Limits and next steps
* The one-port, limit 4 platform is not fragile for the other four apps: 48 of 48 combos pass; only wbstress hangs (Backup B9).
* One workload, one core, one gate preset; 4 seeds per limit; the deadlock verdict is a watchdog proxy.
* Why two memory ports do not deadlock is not explained.
* Next: more seeds and limits; confirm the combo-run hangs with the monitor.

## Backup slides

### B1. The four conditions
| | Condition | In words |
|---|---|---|
| C1 | fill refused only because of the watermark | bank request FIFO (16 entries) at watermark 14 |
| C2 | read data offered and refused at the memory port | fill queue (4 entries) full |
| C3 | memory shell at its read limit, refusing a read | outstanding reads at the limit |
| C4 | oldest bank request offered and not taken | FIFO head waits for the shell |

All four must hold on one bank and persist. Nothing can move once the loop closes. Mechanism: `docs/fill_refusal_deadlock_bug.md`.

### B2. The workload and the setup
* wbstress: only loads and stores; 16 threads, 8 independent ops each; every op is a store (`-W 100 -p 100`), every store to bank 0 (`-q 100`).
  Two 2048 KB regions against a 16 KB L1D, so nearly every access misses and stores evict dirty lines.
  A store miss reads the line and, if the victim is dirty, later pushes a write-back.
* Self-checking: per-thread checksum, whole write-region compare against the host model, host timeout.
* Parameters: `-t 16 -m 8 -W 100 -p 100 -q 100 -w 2048 -i 20 -r <seed>`.
* Platform: one core, 4 warps, 4 threads; L1D 4 banks, 4 ways, 64 B lines, 16 KB, MSHR 16, request FIFO 16 (watermark 14), fill queue 4.
  Build flags `-DLSU_LINE_SIZE=4 -DVERILATOR_RESET_VALUE=0 -DPLATFORM_MEMORY_NUM_BANKS=1` (one memory port).
* Read limit `VX_MEM_RD_LIMIT=N`: opt-in cap on outstanding reads per memory port, a platform model of a shell, not a DFV hook. No DUT RTL was changed.
* Passive monitor (`WBMON=1`) reads wires and counts C1 to C4; it drives nothing.

### B3. Without DFV: results
| Build / limit | Result |
|---|---|
| Two ports, limit unset | request FIFO peaks at 7 of 16; no C1 |
| Two ports, limit 1 | bank 0: C1 4,048 cycles in 136 episodes, FIFO peak 16, **C2 = 0** |
| Two ports, limits 6 and above | C1 = 0 (0 of 42 runs) |
| **One port, limit 1, seed 1** | **PASSED**; C1 24,730, C3 223,108, C4 229,887, C2 = 0 |

A read slot frees as soon as the GPU takes the data, so fills do not pile up behind a refused one: C2 never comes.

### B4. With DFV: the sweep table and freeze times (chart)
Gate preset: `0x7c0=1` enable, `0x7c3=0x0400` set threshold (about 64 cycles open), `0x7c6=1` fill-response stall, `0x7c7=0xff00` release
threshold (about 256 cycles closed), `0x7cc=1` bank 0 only. Re-arms after each release.

Freeze cycle = watchdog time / 2 - 500,000.

| Limit | Seed 1 | Seed 2 | Seed 3 | Seed 4 | DEAD of 4 |
|---|---|---|---|---|---|
| 1 | 89,626 | 56,156 | 87,711 | 90,661 | 4 |
| 2 | 73,691 | 50,119 | 73,715 | 44,837 | 4 |
| 3 | 74,148 | 45,916 | 43,490 | 42,296 | 4 |
| 4 | 71,304 | 43,218 | 43,393 | 432,019 | 4 |
| 6 | PASS | 284,509 | PASS | PASS | 1 |
| 8 | PASS | PASS | PASS | PASS | 0 |

Chart: dot plot, x = read limit, y = freeze cycle (log scale), one dot per deadlocked seed (do not plot PASS cells).
Most freezes come before cycle 100,000; a few are late (432k, 284k), so a short run can miss it. Four seeds at limits 6 and 8 give no rate.

### B5. The freeze in a waveform
Limit 1, seed 1, around cycle 90,000: bank 0's request FIFO stuck at 14; port-0 fill queue 4 of 4; no handshakes; the bank-0 fill valid pulses when the gate is
open while its ready stays 0 (C1); C3 and C4 are set. All four conditions hold.

### B6. The directed testbench (separate experiment)
Original testbench: 4 of 256 seeds deadlock. With a core read-data refusal or the fill-response gate: 256 of 256. With neither: 6 of 256.
Limit 4 in the testbench, matching the full-system limit 4 result (16 of 16 in section 4 above). Its memory-latency model was too short by about a factor of two and should be repeated.

### B7. Portability to emulation and silicon (theoretical, not tested)
* Portable: the gate, LFSRs and thresholds are synthesizable RTL behind CSRs; the workload is plain loads and stores; the verdict is whether the program finishes.
* Changes per platform: the real shell supplies C3 (no `VX_MEM_RD_LIMIT` needed); memory ports and latency differ; the passive monitors are simulation-only,
  so detection on hardware is the hang plus a watchdog; the CSR path is the kernel or driver writing the CSRs.
* To claim it: run on an emulator with the real shell, measure the rate against the gate thresholds, confirm the watchdog reports it.

### B8. Measurement caveats
* DEAD is a 500,000-cycle watchdog proxy for a permanent freeze; the waveform in B5 covers limit 1 seed 1.
* Counters on DEAD rows are empty: the simulator aborts before the monitor report prints.
* The `all4` counter on PASS rows includes fills held at the gate as C1, so it cannot separate a freeze from a long gate closure.
* Combo-run hangs (B9) are watchdog-classified only; the monitor was not in those runs.
* Read latency on the two-port build: average 48 cycles, max 548; not re-measured on the one-port build.

### B9. One-port fragility check: full combo run
`tests/run_dfv_combos.py --platform wbstress --rd-limit 4`, types 1 to 3, apps vecadd, demo, mstress, dfv_stress, wbstress (4 combos each per type).

| App | Type 1 | Type 2 | Type 3 |
|---|---|---|---|
| vecadd, demo, mstress, dfv_stress | 4 of 4 PASS each | 4 of 4 PASS each | 4 of 4 PASS each |
| wbstress | 4 of 4 PASS | 2 PASS (`none`, `icache_fill_req_backpressure`), 2 HANG (`dcache_fill_rsp_backpressure`, `dcache_fill_rsp_bank0_deadlock`) | 1 PASS (`none`), 3 HANG (bank 0, banks 0-1, banks 0-2 slowdowns) |

* The other four apps passed all 48 combos (the bank-0 deadlock setting cost 0.1% to 1.7% more cycles). They are small and probably do not press the fill path, so this
  shows the platform does not break normal programs, not that they are immune.
* `wbstress` `none` passes; the hangs come from the fill-response gate. All three bank masks hang it, as in the directed testbench.
* All 5 hangs are the scoreboard watchdog. The bank-0 deadlock combo froze at cycle 71,304, the same as limit 4 seed 1 in the sweep (B4).
  The other four froze much later (813,647 to 1,976,527) with longer gate holds.
* Not verified: no monitor in these runs; only the bank-0 case is matched to a waveform.

## Sources

* `docs/wbstress_experiment.md`, `docs/wbstress_limit_sweep_onep_gated.md` (raw sweep table), `docs/wbstress_baseline_findings.md`,
  `docs/fill_refusal_deadlock_bug.md`. Workload and monitor: `tests/regression/wbstress/`. Runner: `tests/run_dfv_combos.py`.
