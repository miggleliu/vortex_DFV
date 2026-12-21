# wbstress baseline: does a regular workload reach the fill-refusal deadlock in rtlsim?

Companion to `docs/fill_refusal_deadlock_bug.md` (mechanism, conditions C1 to C4) and
`tests/regression/wbstress/README.md` (workload, monitor, commands). No DUT RTL was changed. Sections 1 to 5 use
no DFV mechanism; sections 6, 7, 9 and 10 use the existing in-RTL D$ fill-response gate (0x7c6, mask 0x7cc) driven by
its LFSR set/release logic. The only simulator change is the opt-in read limit in `sim/rtlsim/processor.cpp`
(a platform model, not a DFV hook).

**Status (2026-12-19): the deadlock was reproduced in full-Vortex rtlsim** on a one-memory-port build with read limit 1
and the bank-0 fill-response gate (section 10). On the default two-port build it was not (sections 1 to 7).

## Question

The directed testbench (`hw/unittest/fill_refusal_deadlock`) reaches the deadlock. Does an ordinary
software workload on the full Vortex rtlsim press the same fill path hard enough that the four conditions
occur together?

| | Condition | Measured by |
|---|---|---|
| C1 | bank refuses a fill only because of the watermark | passive monitor in each L1D bank (`wbstress_mon.sv`) |
| C2 | read data offered and refused (`RVALID & ~RREADY`) | `processor.cpp` memory model (`c2_rsp_refused`) |
| C3 | shell at its read limit and refusing a read | `processor.cpp` (`refused_cycles`, `c2_and_c3`) |
| C4 | oldest bank request offered and not taken | monitor (`c1_and_c4`) |

## Setup

* Workload `wbstress`: 16 threads, `-m 8 -W 100 -p 100 -q 100 -w 2048` (every store steered to bank 0; the
  steering check reports offset 0). All runs passed their data check.
* Platform: 1 core, 4 warps, 4 threads, built with `-DLSU_LINE_SIZE=4` so the L1D has 4 natural banks, with
  2 memory ports. Sweeps built with `-DVERILATOR_RESET_VALUE=0`.
* Verilator 5.046. The memory model is rtlsim's native bus with in-order responses.
* The L1D request FIFO has 16 entries with the watermark at 14.

## Results

### 1. Stock rtlsim cannot reach the watermark

The stock memory model always accepts a read (`mem_req_ready = 1`), so nothing ever stalls the request
path. The request FIFO (`maxQ`) peaked at 7 of 16 even with all stores aimed at one bank, and C1 never
occurred. The platform, not the workload, is what prevents it.

### 2. An opt-in read-outstanding limit (`VX_MEM_RD_LIMIT`) makes C1 and C4 appear

The limit caps outstanding reads per memory port. Writes are always accepted. A response frees its slot when
the GPU takes it. Default behaviour (limit unset) is unchanged. Runs at `-i 100` unless stated:

| limit | bank 0 C1 | longest C1 | C1 & C4 | `maxQ` | C2 |
|---|---|---|---|---|---|
| 1 | 4048 cycles in 136 episodes | 126 | 3871 | 16 | 0 |
| 2 | 162 cycles in 26 episodes | 44 | 132 | 16 | 0 |
| 4 (`-i 20`) | 2 episodes | 12 | 10 | 16 | 0 |

So C1 overlapping C4 on a regular workload is reachable: the request FIFO reaches 16 and the watermark is hit
repeatedly. C1 comes from the limit stalling the request path, which makes a refused read at the head hold up
the write-backs behind it.

### 3. The boundary: C1 needs a low limit, C2 needs a high one

Sweep at `-i 20`, seeds 1 to 4 (3 to 5) and 1 to 8 (8 to 12), `c1&c4` and `c2&c3` as in the sweep script:

| limit | runs with bank-0 C1 > 0 | max C1 cycles | max C1 & C4 | `maxQ` range |
|---|---|---|---|---|
| 3 | 4 of 4 | 111 | 101 | 15 to 16 |
| 4 | 3 of 4 | 88 | 83 | 14 to 16 |
| 5 | 1 of 4 | 1 | 0 | 11 to 14 |
| 6 to 12 | 0 of 42 (distinct) | 0 | 0 | 5 to 12 |
| 16, 32, 64 (one run each) | 0 of 3 | 0 | 0 | 7 |

`c2&c3` was 0 in every run (C2 and C3 never in the same cycle). All runs passed.

### 4. The fill path never backs up

With a limit of 1 on a case that has C1 on bank 0 (about time 22335), the waveform shows:

* Both memory ports' fill queues (4 entries each): `ready_in` was 1 all the time and occupancy was 0 or 1.
* C1 and C4 as expected on bank 0.

So only the single refused fill is in the fill path. Nothing queues behind it. C2 needs about 9 fills behind
the refused one (bank crossbar output 2, shared crossbar 2, fill queue and socket buffer 5).

Why not: a read slot frees as soon as the GPU takes the data, so the limit caps reads *in flight*, not the
total fills that can arrive behind a refused one. Each absorbed fill lets the next read start. The directed
testbench shows this: at a limit of 4, about 9 fills do pile up behind the refused one. What the regular
workload lacks is a long enough C1: its episodes are short (the longest single run was 126 cycles at limit 1,
and episodes at limits 3 and 4 were shorter still), so too few reads are issued and returned during one
episode. Raising the limit does not help: it removes the stall and C1 with it (section 3).
The request-side behaviour (other banks' reads held behind a stuck request) was inferred and not looked at in a waveform.
An earlier version of this note said the limit alone capped the fill supply. That was incomplete.

### 4b. The memory models differ

* **Directed testbench** (`tb_fill_refusal_deadlock.sv`): one AXI memory. A read is accepted while fewer than
  `maxrd` (4) are outstanding, and the slot frees when the GPU takes the last R beat. Answers are in order, 20 to
  120 cycles after the address, with random pauses (0.2% per cycle for 1 to 400 cycles). Writes are always
  accepted. The request path goes through `VX_axi_adapter`, which handles one request at a time.
* **rtlsim** (`sim/common/dram_sim.cpp`): Ramulator, HBM2 (`HBM2_2Gbps`), FR-FCFS, open-row policy, all-bank
  refresh, `MEM_CLOCK_RATIO` 1. Latency varies with row hits, refresh and queueing. There is no `VX_axi_adapter`
  on the native bus, no pauses, and the stock bus always accepts. The latency was measured later (section 8).

Latency alone is not expected to fill the request FIFO, because the pop rate depends only on `mem_req_ready`.
The testbench's slow, in-order request path with pauses is the likely gap, which is a hypothesis.

### 5. The stray C2 cycles: one-cycle events, probably a momentarily full fill queue

Three runs show a single C2 cycle (limit 8 seed 5, limit 12 seed 5, limit 5 seed 1), always with no C1 at that
point. For limit 5 seed 1 the diagnostic print gave `time=475802 outstanding=1 ready_now=1 req_valid=0`.
`outstanding` counts reads in flight at the memory, not fills already taken into the cache's fill queue, so it says
nothing about the queue. The memory port's `rsp_ready` is the fill queue's `ready_in`, which is `~full`
(`VX_elastic_buffer`, `g_ebN`), so a refused read response means the 4-entry queue was full in that cycle. An earlier
version of this note said one read in flight meant the queue could not be full; that was wrong. These are most
likely single-cycle full-queue events that cleared at once, not a backup. Not traced.

### 6. The existing DFV bank-0 fill gate makes C2 common (no RTL change)

The wbstress kernel can switch on the existing fill-response gate (`g_dfv_fill_gate[0]`, between the fill
crossbar and bank 0) through the DFV CSRs: `kernel_dfv.vxbin`, with the host staging
`VORTEX_DFV_CSRS="0x7c0=1,0x7c3=0x0400,0x7c6=1,0x7c7=0xff00,0x7cc=1"` (enable, set threshold, fill-response stall,
release threshold, bank 0 only; `release_forever` unset so the gate re-arms after each release). The gate holds the
head fill, so the fill queue behind it fills up.

* With the gate closed, the port-0 fill queue reaches 4 entries (checked in a waveform at time 22156, limit 8):
  `RVALID & ~RREADY` is the queue being full, since the port's `rsp_ready` is the queue's `ready_in`.
* At limit 8 the request FIFO stayed at 0 or 1 in that window (`outstanding=3`, request path not stalled): C2 alone.
* At limit 3 the same window showed C2 with a refused read at the port (C3), but bank 0's request FIFO still
  stayed at 0 or 1.

Why the FIFO stayed low in these windows: it receives both write-backs (from installing a fill that evicts a
dirty line) and read requests for new misses. While the gate is closed no fill is installed in bank 0, so no
write-backs are produced, and in the windows examined too few new bank-0 read misses were being pushed for the FIFO
to rise (16 threads, at most 16 MSHRs, admission stops at the watermark). This is a property of the workload, not a
structural limit; `push_fillreq` and `push_wb` in the `WBMON` line give the split per bank. It was not measured here.

### 7. All four conditions on one bank (`wbstress_all4_mon.sv`)

A second passive monitor (bound on `VX_cache`, built with `WBMON=1`) evaluates all four conditions on bank 0 in the
same cycle. Its C3 is a proxy: the request is refused at the memory port while bank 0's oldest request is waiting.
It was validated on the directed testbench (all4 = 10115 cycles, longest run 10001, matching its checker).
`sweep.sh` prints its `c2c3c4`, `all4` and `maxA4` columns.

Single run, limit 1, seed 1, gate on (dcache bank 0, 506255 cycles): C1 914, C2 108204, C3 87015, C4 88388,
gate closed 337423; C1&C3 861, C1&C4 879, C2&C3&C4 30912 (longest run 2530), **C1&C2 0, all four 0**.

Sweep, gate on, limits 1 to 4, seeds 1 to 8 (32 runs, all PASS):

| limit | C1 cycles (range over seeds) | `maxQ` | C2&C3&C4 cycles | all four |
|---|---|---|---|---|
| 1 | 459 to 1224 | 16 | 21k to 38k | 1 cycle in 1 run (seed 5), 0 in the rest |
| 2 | 8 to 487 | 15 to 16 | 10k to 26k | 0 |
| 3 | 1 to 154 | 15 to 16 | 9k to 17k | 0 |
| 4 | 0 to 26 | 13 to 16 | 3k to 9k | 0 |

The single all-four cycle (limit 1, seed 5) was not examined; it may be a coincidence at a gate edge.

### Why the conditions do not overlap here (inferred, not seen in a waveform)

C1 needs the request FIFO at 14 or more. It is filled by write-backs (which come from installing fills) and by
read requests for new misses; with the gate closed only the second source remains, and the data show it is small
here. C2 needs the 4-entry fill queue full, which happens while fills are held or refused.

* Hold the fills with the gate: the queue fills (C2), but no fills are installed, so the FIFO stays near empty.
* Release the gate: fills are installed and the FIFO rises, but installing about 14 of them drains the queue, so C2
  is gone by the time the FIFO reaches the watermark.

The workload itself does stress the write-back path (every store goes to bank 0, 100% writes): at limit 1 the
FIFO reaches 16 and C1 fires about 900 times even without the gate. What is missing is a full fill queue at the
same time. When the FIFO is high because the port is stalled, fills arrive slowly (about the rate the limit
allows) and the bank accepts them as fast as they come, so the queue does not back up. C1 and C2 together need
fills to arrive faster than the bank can accept them while the FIFO is at the watermark. The directed testbench
gets this (FIFO at 13 to 14 in steady state, then a burst of fills behind a refused one); the memory model and
the gate here do not (inferred, not seen in a waveform). Raising the read limit removes the stall behind C1 and C3. Lowering it
keeps C1 but leaves fewer reads in flight, so fewer fills pile up behind a refused one. A longer gate hold does
not help, because the FIFO stays empty during the hold.

Measurement caveat: for the same case the monitor reports C2 = 108204 (port 0) and C2&C3 = 30912, while the
C++ counters in `processor.cpp` report 78409 and 76422 (summed over both ports). The monitor measures at the
cache boundary and the C++ counters at the system bus with the ready sampled at the falling edge. The
difference was not resolved; compare conditions using the monitor's numbers only.

### 8. The platform and the read latency, as measured (`WBMONCFG`, `WBMONLAT`)

The monitor prints the parameters of the cache it is bound to and a read-latency histogram at memory port 0 (request
accepted to response taken, matched by tag, so it includes time a response sits refused).

| | Software run (`-DLSU_LINE_SIZE=4`, default memory banks) | Directed testbench |
|---|---|---|
| Core channels / word size | 4 / 4 B | 8 / 16 B |
| Memory ports | 2 | 1 |
| Banks, ways, line, cache | 4, 4, 64 B, 16 KB | same |
| MSHR, request FIFO, fill queue, core response queue | 16, 16, 4, 2 | same |

Read latency on the two-port build (port 0, 7667 reads, no read limit): min 9, average 48, max 548 cycles; 0.07% take
16 or fewer, 27% 17 to 32, 57% 33 to 64, 14% 65 to 128, 1.9% 129 to 256, 8 reads more than 256. The directed testbench
draws 20 to 120 cycles uniformly (average about 70) and adds pauses of up to 400 cycles.

A first latency measurement (average 26, maximum 114) was taken on a default build with one bank and one request
channel that also did not finish its run; it does not describe this platform and is not used. Two testbench variants
below used that distribution (labelled), so their latency model is too short by about a factor of two.

### 9. Directed-testbench experiments: which stall source matters (`hw/unittest/fill_refusal_deadlock`)

All runs: 600,000 traffic cycles, seeds 1 to 256 unless stated, read limit 4. A deadlock verdict needs 5000 idle
cycles, then 5000 more with the testbench's own stalls released, all four conditions still holding on one bank, and
no handshake at all; `tb_errors=0` in every run. Controls (`+maxrd=64`, `+loads_only=1`) complete on every variant that was checked.

| Variant | Memory | Stall source | Deadlocks / 256 |
|---|---|---|---|
| `tb_fill_refusal_deadlock.sv` (original) | uniform 20 to 120, pauses | core read-data refusal | 4 (seeds 21, 133, 141, 201) |
| `tb_no_core_refusal.sv` | as original | none | sweep not completed (3 seen) |
| `tb_sw_like_mem.sv` | short distribution (avg 26, see section 8), no pauses | core read-data refusal | 256 |
| `tb_sw_like_mem_nocr.sv` | same | none | 6 |
| `tb_sw_like_mem_gate.sv` | same | D$ fill-response gate, all banks, LFSR preset (about 64 open, 256 closed) | 256 |

With the gate variant and `+gate_mask` 1 (bank 0 only), 14 (banks 1 to 3) and 15 (all), 64 of 64 seeds deadlock for each
mask. A 256-seed gate run also passed the longer persistence check (`+noprog=20000 +persist=200000`) on the seeds tried.

* The testbench's own stalls are what produce the deadlock: with none, 6 of 256 seeds. The core read-data refusal
  and the existing fill-response gate are interchangeable here (256 of 256 each).
* Which bank is gated does not matter in this testbench: gating bank 0 alone is enough. Fills held at the gate for
  any bank block the shared fill queue, so the fills behind them back up to the AXI port.
* `pipe_stall` trace (`+trace_ps=N +trace_bank=B`): bank 0 never stalls its pipeline in these runs (its stores
  produce no core read data to refuse); banks 1 to 3 do (seed 1: 2873, 618 and 1030 cycles). In seed 1 the freeze begins within
  about 40 cycles after the last stall on banks 1 and 3 ends (cycles 9199 to 9215, freeze detected at 14237). The
  mechanism consistent with this: a stall (or the gate) lets the fill path back up while bank 0's FIFO sits near the
  watermark; when it ends, the next bank-0 fill meets the watermark (C1) and the cycle closes. Bank 0's FIFO trajectory around the
  start of the freeze was not traced, so this is a hypothesis.
* A stalled pipeline does not accept new requests: `mreq_queue_push` is gated by `~pipe_stall`
  (`VX_cache_bank.sv`), while the pop (`mem_req_valid && mem_req_ready`) is not.

### 10. The deadlock in full-Vortex rtlsim (one memory port)

Build: `CFG="-DLSU_LINE_SIZE=4 -DVERILATOR_RESET_VALUE=0 -DPLATFORM_MEMORY_NUM_BANKS=1"`. `WBMONCFG` then reads
`reqs=4 mem_ports=1 banks=4`. (`PLATFORM_MEMORY_NUM_BANKS` also sets Ramulator's channel count, so the latency differs from
section 8 and was not re-measured.)

* **Ungated, limit 1:** passes. In 436,022 cycles: C1 24,730 cycles, C3 223,108, C4 229,887, C1&C3 23,322, C1&C4 23,980,
  C2 = 0, all four = 0. The same near miss as the two-port runs, with much longer C1 episodes.
* **Gated (bank 0, preset `0x7c0=1,0x7c3=0x0400,0x7c6=1,0x7c7=0xff00,0x7cc=1`), limit 1:** the run does not finish. The
  core's scoreboard watchdog (`VX_scoreboard.sv:239`, `STALL_TIMEOUT` 500,000 cycles) fires at time 1,179,253 for warp 2,
  so the core stopped making progress at about cycle 89,626. The first strict all-four episode starts at cycle 89,855.
  Sweep seeds 1 and 2 at limit 1 fail the same way (seed 2 not examined).
* **Waveform (window around cycle 90,000):** bank 0's request FIFO reaches 14 and stays at 14; port 0's fill queue stays at
  4 of 4; no handshakes happen; bank 0's fill valid pulses whenever the gate is open while its ready stays 0 (C1); C4 is
  set. C3 (port `req_valid` with `req_ready` low) was expected and was not checked in the waveform.
* The read limit is the platform shell model (`VX_MEM_RD_LIMIT`), not a DFV hook. The gate is the existing in-RTL one.
  No RTL changed.
* Two-port build, same gate and limits: no deadlock (sections 6 and 7).

Monitor and run lessons:
* `WBMON4_PERSIST` fires once. With a gate armed C1 is invisible while the gate holds the fill, so `all4` now counts a
  cycle with the fill held at the gate as C1 (`all4 = (c1 || held) && c2 && c3 && c4`); a gate closure of 1000 cycles
  gave a false `PERSIST` at cycle 53,960 in this run, before the real freeze. The reliable freeze time is the scoreboard
  timeout time minus 500,000 cycles (2 time units per cycle). `all4` values from the earlier gated tables used the strict C1.
* The WBMON build crashed at startup (`free(): invalid pointer`, later a segfault) with an associative array in
  the latency tracker and with an extra counter; the committed version uses a fixed 256-entry table. Always do a hard clean
  (`find . -name '*.obj_dir' -exec rm -rf {} +`, remove `librtlsim.so`) and keep `CFG` identical between builds.

## Conclusion

* Default two-port platform: a regular workload presses the request FIFO to the watermark and gets C1, C3 and C4
  together, but only with a low read limit (1 to 4 per port); the stock bus never does. The existing bank-0 fill gate
  adds C2 with C3 and C4, but C1 and C2 almost never coincide (all four: 1 cycle in 32 runs, none persistent). Not
  reproduced; every run passed.
* One-port platform (`-DPLATFORM_MEMORY_NUM_BANKS=1`), read limit 1, bank-0 fill-response gate with the LFSR preset:
  **reproduced.** The core freezes at cycle about 89,600 with bank 0's request FIFO at 14, port 0's fill queue full and
  no handshakes. Without the gate the same build passes. C1, C2 and C4 are seen; C3 is expected but not yet checked in
  the waveform.
* In the directed testbench the deadlock needs a stall source: 6 of 256 seeds with none, 256 of 256 with the core
  read-data refusal or with the fill-response gate, independent of which banks are gated.
* The earlier structural explanation for the two-port negative result (section 7) is a hypothesis; the one-port result shows
  that sharing one fill path makes the overlap reachable with the gate. Why two ports prevent it was not examined.

The result is for this workload, platform, read-limit model and gate preset. Its rate over seeds and limits has not been measured.

## Limits and open items

* One workload family, 16 threads, one core, in-order memory with the limit as the only throttle. Seeds 1 to 8
  and `-i 20` for the sweeps; only seed 1 above limit 12.
* The directed testbench gets the overlap with much heavier, bank-0-concentrated traffic and long, variable
  memory latency (20 to 120 cycles with pauses). rtlsim's DRAM latency was not varied.
* Steps 3 to 5 of the mechanism (head-of-line blocking behind the refused fill) were inferred, not seen in a
  waveform. The waveform that was reviewed showed C1, C4 and the empty fill queues.
* The GTKWave layouts (`gen_gtkw_rtlsim.py`) were reviewed on one run only.
* The kernel's stack arrays create much non-data store traffic. This probably explains the write-back ratios on banks 1 to 3 even with all data
  stores on bank 0, but it was not verified (the `-t 4` check was never run).
* Latency was measured on the two-port build only (section 8); the one-port build's was not.
* The one-port reproduction is one seed with a waveform (cycle about 89,600) and one more failing seed not examined; limits 2 to 4 and
  more seeds were not run. C3 was not checked in the waveform.
* Directed-testbench variants with the short latency distribution (section 9) should be repeated with the measured one.

## Possible next steps (none done)

1. Rate: sweep limits 1 to 4 and more seeds with the gate on the one-port build; classify a scoreboard `timeout:` as a deadlock
   (`sweep.sh` currently reports FAIL) and build with `-DSTALL_TIMEOUT=20000` so each case ends in about 110,000 cycles.
2. Check C3 and the full condition set in the waveform; trace bank 0's FIFO and the fill-queue head around the freeze start.
3. Why two ports do not deadlock: gate the bank on the other port, or a mask covering both ports' banks.
4. Re-measure latency on the one-port build and repeat the directed variants with the measured distribution.
5. A state-triggered gate sequencer (proposal first, no RTL until approved) if the plain LFSR gate is too slow or too rare.

## Reproduce

```bash
# fast build with the monitor; keep CFG identical between builds
CFG="-DLSU_LINE_SIZE=4 -DVERILATOR_RESET_VALUE=0"
make -C runtime/rtlsim clean && make -C runtime/rtlsim WBMON=1 CONFIGS="$CFG"
# limit x seed sweep (from the build directory)
LIMITS="3 4 5 6 8 10 12" SEEDS="1 2 3 4" ITERS=20 bash ../tests/regression/wbstress/monitor/sweep.sh
# a single case with the C2 diagnostic print
env VX_MEM_RD_LIMIT=5 make -C tests/regression/wbstress run-rtlsim \
    OPTS="-t 16 -m 8 -W 100 -p 100 -q 100 -w 2048 -i 20 -r 1"
```

```bash
# gate on (bank 0), with the all-four monitor columns
make -C tests/regression/wbstress kernel_dfv.vxbin
LIMITS="1 2 3 4" SEEDS="1 2 3 4 5 6 7 8" ITERS=20 \
BASE="-k kernel_dfv.vxbin -t 16 -m 8 -W 100 -p 100 -q 100 -w 2048" \
VORTEX_DFV_CSRS="0x7c0=1,0x7c3=0x0400,0x7c6=1,0x7c7=0xff00,0x7cc=1" \
bash ../tests/regression/wbstress/monitor/sweep.sh
```

Waveform: rebuild with `DEBUG=1 WBMON=1` and `-DTRACING_ALL -DTRACE_START_TIME=<t0>ull -DTRACE_STOP_TIME=<t1>ull`
added to `CFG`, then `monitor/gen_gtkw_rtlsim.py trace.vcd out.gtkw --banks 4`. Episode times come from the
`WBMON_EVT` lines. See the wbstress README for details.

One-port build, ungated check, gated run and freeze waveform (section 10):

```bash
CFG="-DLSU_LINE_SIZE=4 -DVERILATOR_RESET_VALUE=0 -DPLATFORM_MEMORY_NUM_BANKS=1"
find . -maxdepth 3 -name '*.obj_dir' -exec rm -rf {} + ; rm -f runtime/librtlsim.so
make -C runtime/rtlsim WBMON=1 CONFIGS="$CFG"
make -C tests/regression/wbstress run-rtlsim OPTS="-t 16 -m 8 -W 100 -p 100 -q 100 -w 2048 -i 20 -r 1"   # PASSED
grep -E 'WBMONCFG|WBMONLAT' run.log | grep dcache                  # mem_ports=1, latency histogram
env VX_MEM_RD_LIMIT=1 VORTEX_DFV_CSRS="0x7c0=1,0x7c3=0x0400,0x7c6=1,0x7c7=0xff00,0x7cc=1" \
  make -C tests/regression/wbstress run-rtlsim \
  OPTS="-k kernel_dfv.vxbin -t 16 -m 8 -W 100 -p 100 -q 100 -w 2048 -i 20 -r 1"   # scoreboard timeout, WBMON4_EVT lines
# waveform: add -DTRACING_ALL -DSTALL_TIMEOUT=20000 -DTRACE_START_TIME=178000 -DTRACE_STOP_TIME=200000 to CFG, build with DEBUG=1
```

Directed-testbench variants (from `hw/unittest/fill_refusal_deadlock`, `VERILATOR` pointing at a Verilator 5.x):

```bash
TB_FILE=$PWD/tb_sw_like_mem_gate.sv EXTRA_VFLAGS="$PWD/VX_cache_top_dfv.sv" BUILD_DIR=$PWD/build_gate bash run_test.sh --build
seq 1 256 | xargs -P 16 -I{} sh -c "./build_gate/fill_refusal_sim +seed={} +traffic=600000 +gate_mask=15 2>&1 | grep '^RESULT'" | grep -c DEADLOCK
# other variants: TB_FILE=tb_no_core_refusal.sv, tb_sw_like_mem.sv, tb_sw_like_mem_nocr.sv (no EXTRA_VFLAGS needed)
```
