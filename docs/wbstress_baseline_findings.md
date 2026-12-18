# wbstress baseline: does a regular workload reach the fill-refusal deadlock in rtlsim?

Companion to `docs/fill_refusal_deadlock_bug.md` (mechanism, conditions C1 to C4) and
`tests/regression/wbstress/README.md` (workload, monitor, commands). No DUT RTL was changed and no DFV
mechanism was used. The only simulator change is the opt-in read limit in `sim/rtlsim/processor.cpp`.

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
  on the native bus, no pauses, and the stock bus always accepts. The latency was **not measured**.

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

## Conclusion

* A regular software workload on this platform presses the request FIFO to the watermark and gets C1, C3 and C4
  together, but only when a low read limit throttles the memory bus (1 to 4 per port here). The stock bus never does.
* The existing bank-0 fill gate gives C2 together with C3 and C4 for tens of thousands of cycles at the same
  limits, but C1 and C2 almost never coincide (all four: 1 cycle in 32 runs, none persistent). The deadlock was
  not reproduced, and every run passed.
* The likely reason is structural (section 7): the request FIFO is raised by installing fills, which empties
  the fill queue, and holding fills keeps the FIFO empty.

This is a negative result for this workload, platform, memory model and gate presets. It does not show that the
overlap is impossible on a regular workload.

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
* rtlsim's memory latency distribution was not measured. A small opt-in measurement in `processor.cpp`
  (accept time to response time, per port) would give it.

## Possible next steps (none done)

1. Done in sections 6 and 7: the existing fill gate was used with no RTL change. It gives C2 but not C1&C2.
   Open: the single all-four cycle (limit 1, seed 5) was not examined in a waveform.
2. A write-acceptance throttle in `processor.cpp`, so write-backs raise the request FIFO toward the watermark
   while reads still flow, then combine it with the gate. Simulator change only, off by default. Not written.
   (Shrinking the FIFO to 4 was considered and dropped: with write-back on its size is `DCACHE_MSHR_SIZE`, so a
   define would also shrink the MSHRs, and decoupling them would need an RTL change.)
3. Port upstream's `AXI_BUS` mode and `axi_latency_pipe.h`, or add a latency knob.
4. A heavier platform (more cores). The all-four-on-one-bank overlap is not measurable with the current monitor.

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
