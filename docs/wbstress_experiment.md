# The wbstress experiment: reaching the fill-refusal deadlock from software, with and without DFV

Self-contained summary of the `wbstress` workload experiment. Mechanism and conditions: `docs/fill_refusal_deadlock_bug.md`.
Full measurement log, including dead ends: `docs/wbstress_baseline_findings.md` (section numbers below refer to it).
Workload and monitor sources: `tests/regression/wbstress/`. No DUT RTL was changed.

## 1. Purpose

The directed testbench (`hw/unittest/fill_refusal_deadlock/`) reaches the deadlock, but it uses testbench-only
controls and a bespoke memory model. The question here: can an **ordinary software program** on the full Vortex
(rtlsim) reach the same deadlock, and what does DFV add to detection?

## 2. The deadlock being targeted

Four conditions must hold at the same time on one L1D bank, and then persist:

| | Condition | Observed as |
|---|---|---|
| C1 | the bank refuses a fill only because its request FIFO is at the watermark | `mem_rsp_valid & ~mem_rsp_ready & fill_grant & mreq_queue_alm_full & ~pipe_stall` (FIFO 16 entries, watermark 14) |
| C2 | the fill path behind the refused fill is full | `RVALID & ~RREADY` at the memory port (fill queue 4/4) |
| C3 | the memory shell is at its read limit and refuses a read | request `valid & ~ready` at the memory port |
| C4 | the oldest bank request is offered and not taken | `mem_req_valid & ~mem_req_ready & ~mreq_queue_empty` |

Cycle of the deadlock: the bank will not take the fill because its request FIFO is near full (C1); the FIFO cannot drain
because the oldest request is a read that the shell refuses (C3, C4); the shell will not accept it because its
read slots are held by responses that cannot be delivered, since the fill queue is full behind the refused fill (C2).
Nothing can move.

## 3. The workload (`tests/regression/wbstress`)

Only ordinary loads and stores; no DFV CSRs, RTL signals or testbench controls in `kernel.cpp`. Each thread runs `iters`
iterations of `mlp` independent memory operations; addresses come from a per-thread xorshift32 stream shared by the kernel
and the host model.

* Writer threads (first `-W`% of thread ids): `-p`% of ops are word stores to a *write region*, the rest loads from a *read region*.
  `-q`% of stores are steered to one cache bank (`-H`, bank = line index mod `-b`).
* Reader threads: loads from the read region, never the hot bank; 1 in 4 re-reads the write region.
* Footprint: two regions of `-w` KB each, far larger than the 16 KB L1D, so almost every access misses and stores evict dirty lines.
  A store miss reads the line (write-allocate) and, when the victim is dirty, later pushes a write-back, so bank 0 receives a heavy
  mix of read requests and write-backs.
* Checks: per-thread done magic, op count and checksum; whole write region compared with a host model; the host waits with a timeout
  (`-T`): no completion prints `TIMEOUT` / `FAILED! (timeout)` (exit 2), a data error exits 1, a pass prints `PASSED!`.

What the workload can and cannot supply:

| Condition side | Supplied by the workload? |
|---|---|
| Demand: write-back traffic and miss pressure on one bank (C1, C4) | Yes (`-W 100 -p 100 -q 100 -H 0`) |
| Supply: shell read limit (C3), a full fill queue (C2) | No, these are platform properties |

## 3a. Parameters used in all runs

`-t 16 -m 8 -W 100 -p 100 -q 100 -w 2048 -i 20 -r <seed>` (16 threads, 8 ops in flight, every store to bank 0, 2048 KB regions).

## 4. Setup

* 1 core, 4 warps, 4 threads; Verilator 5.046 (rtlsim). L1D: 4 banks (`-DLSU_LINE_SIZE=4`), 4 ways, 64 B lines, 16 KB, MSHR 16,
  bank request FIFO 16 (watermark 14), fill queue 4 per memory port, core response queue 2.
* `-DVERILATOR_RESET_VALUE=0` in all sweeps.
* **Read limit** `VX_MEM_RD_LIMIT=N` (environment variable, `sim/rtlsim/processor.cpp`): caps outstanding reads per memory port; writes are
  always accepted; a slot frees when the GPU takes the response. Unset = stock behaviour (always accepts). This is a **platform model**
  of a shell with a read-acceptance limit; it is not a DFV hook. It stands in for C3.
* **Passive monitor** (`monitor/wbstress_mon.sv`, `wbstress_all4_mon.sv`, built with `WBMON=1`): reads wires only, drives nothing.
  Reports C1 to C4 per bank, their overlaps, an `all4` counter (with `WBMON4_EVT` / `WBMON4_PERSIST` lines), the cache parameters
  (`WBMONCFG`) and a read-latency histogram (`WBMONLAT`).
* Two builds: **two memory ports** (default, `PLATFORM_MEMORY_NUM_BANKS=2`) and **one memory port**
  (`CFG="-DLSU_LINE_SIZE=4 -DVERILATOR_RESET_VALUE=0 -DPLATFORM_MEMORY_NUM_BANKS=1"`, `WBMONCFG` shows `mem_ports=1`).
* The measured read latency on the two-port build is min 9, average 48, max 548 cycles (HBM2 via Ramulator). It was not re-measured on the
  one-port build.

## 5. Without DFV

No DFV CSRs are set and `kernel.vxbin` is used. The only variable is the read limit.

```bash
CFG="-DLSU_LINE_SIZE=4 -DVERILATOR_RESET_VALUE=0"          # add -DPLATFORM_MEMORY_NUM_BANKS=1 for the one-port build
find . -maxdepth 3 -name '*.obj_dir' -exec rm -rf {} + ; rm -f runtime/librtlsim.so
make -C runtime/rtlsim WBMON=1 CONFIGS="$CFG"
# one case
env VX_MEM_RD_LIMIT=1 make -C tests/regression/wbstress run-rtlsim \
    OPTS="-t 16 -m 8 -W 100 -p 100 -q 100 -w 2048 -i 20 -r 1" 2>&1 | tee run.log
# limit x seed sweep (from the build directory)
LIMITS="1 2 3 4 5 6 8 10 12" SEEDS="1 2 3 4" ITERS=20 bash ../tests/regression/wbstress/monitor/sweep.sh
```

Results (every run finished and passed its data check):

| Build / limit | Result |
|---|---|
| Two ports, limit unset | Request FIFO peaks at 7 of 16; C1 never occurs. The stock bus always accepts, so C3 and C4 cannot hold (section 1). |
| Two ports, limit 1 | Bank 0: C1 4048 cycles in 136 episodes, C1&C4 3871, FIFO peak 16, **C2 = 0** (section 2). |
| Two ports, limit 2 / 4 | C1 162 / 2 episodes; C2 = 0. |
| Two ports, limit 3 to 4, seeds 1 to 8 | C1 on most runs; `c2&c3` 0 in every run. |
| Two ports, limit 6 and above | C1 = 0 (limit removes the stall): 0 of 42 runs. |
| **One port, limit 1, seed 1** | **PASSED.** 436,022 cycles: C1 24,730, C3 223,108, C4 229,887, C1&C3 23,322, C1&C4 23,980, **C2 = 0**, all four = 0. |

Fill queues stayed at 0 or 1 entries in a waveform with limit 1: a read slot frees as soon as the GPU takes the data, so nothing piles up behind
a refused fill (section 4). Without a source of back-pressure on the fill path, C2 never comes, and without C2 the cycle cannot close.
The workload alone reaches C1, C3 and C4 together (the demand side), which is as far as an ungated run goes.

Conclusion for the ungated case: **0 deadlocks** in all runs; the workload and the read limit alone do not form the deadlock.

## 6. With DFV: the bank-0 fill-response gate

The gate is already in the RTL: `g_dfv_fill_gate[i]` in `hw/rtl/cache/VX_cache.sv`, between the fill crossbar and bank `i`, controlled by CSRs
(`VX_csr_data.sv`). It holds the head fill instead of delivering it, so the fill queue behind it fills up: this supplies C2 on demand.
It is armed when `lfsr1[47:32] < set_threshold` and released when `lfsr2[15:0] >= release_threshold`; with `release_forever` unset it re-arms
after each release. Preset used:

| CSR | Value | Meaning |
|---|---|---|
| 0x7c0 | 1 | DFV enable |
| 0x7c3 | 0x0400 | set threshold: roughly 64 cycles open |
| 0x7c6 | 1 | fill-response stall |
| 0x7c7 | 0xff00 | release threshold: roughly 256 cycles closed (about 80% of the time) |
| 0x7cc | 1 | bank mask: bank 0 only |

`kernel_dfv.cpp` is the same workload as `kernel.cpp`; it calls `vx_dfv_apply_host_config()` first and switches DFV off after the run. The
values come from the runtime environment variable `VORTEX_DFV_CSRS`. Nothing outside the RTL is added: the gate, LFSRs and CSRs are existing RTL.

```bash
make -C tests/regression/wbstress kernel_dfv.vxbin
# one case (one-port build, limit 1)
env VX_MEM_RD_LIMIT=1 VORTEX_DFV_CSRS="0x7c0=1,0x7c3=0x0400,0x7c6=1,0x7c7=0xff00,0x7cc=1" \
  make -C tests/regression/wbstress run-rtlsim \
  OPTS="-k kernel_dfv.vxbin -t 16 -m 8 -W 100 -p 100 -q 100 -w 2048 -i 20 -r 1" 2>&1 | tee gated.log
# sweep with the all-four monitor columns
LIMITS="1 2 3 4" SEEDS="1 2 3 4 5 6 7 8" ITERS=20 \
BASE="-k kernel_dfv.vxbin -t 16 -m 8 -W 100 -p 100 -q 100 -w 2048" \
VORTEX_DFV_CSRS="0x7c0=1,0x7c3=0x0400,0x7c6=1,0x7c7=0xff00,0x7cc=1" \
bash ../tests/regression/wbstress/monitor/sweep.sh
```

Results:

| Build | Result |
|---|---|
| Two ports, limit 1 to 4, seeds 1 to 8 (32 runs) | All PASS. The gate makes C2 common (port-0 fill queue 4/4 while the gate holds) and C2&C3&C4 reaches 9k to 38k cycles, but C1 and C2 almost never coincide: all four in 1 cycle of 1 run, none persistent (section 7). **No deadlock.** |
| **One port, limit 1, seed 1** | **Deadlock.** The core's scoreboard watchdog (`STALL_TIMEOUT` 500,000 cycles, `VX_scoreboard.sv:239`) aborts at time 1,179,253, so progress stopped at about cycle 89,626. First strict all-four episode at cycle 89,855. |
| One port, limit 1, seed 2 | Same failure (not examined further). |

Waveform around cycle 90,000 (one port, seed 1), reviewed by the user: bank 0's request FIFO sits at 14 and does not move; port 0's fill queue sits
at 4 of 4; no handshakes at the bank fill, request or memory ports; the bank-0 fill valid pulses when the gate is open while its ready stays 0 (C1);
C4 is set. C3 is expected (it follows from the read limit and C4) but was **not checked** in the waveform.

The ungated run on the same build, seed and limit passes (section 5), so the gate is what changes the outcome.

## 7. How detection benefits from DFV

1. **It supplies the missing condition from inside the RTL.** The workload gives the demand side (C1, C4) and the shell model gives C3,
   but the platform never backs up the fill path (C2 = 0 ungated). The gate creates a full fill queue on demand, with a few CSR writes, and the
   deadlock then forms in a full-system run. Ungated: 0 deadlocks; gated, one-port, limit 1: freeze in the seeds tried.
2. **The symptom is software-visible.** A program that never finishes (host `TIMEOUT`, the scoreboard watchdog) is enough to detect the freeze; it needs no
   internal signal. Internal observation (monitor `all4`, the waveform) is for diagnosis, not for detection.
3. **It separates cause from workload.** The same software, same seed, same limit passes with the gate off and freezes with it on, so the stall source is
   identified, not just the hang. The directed testbench says the same: 6 of 256 seeds without a stall source, 256 of 256 with the core read-data refusal or
   the fill-response gate.
4. **A cheap, controllable stress knob.** Set and release thresholds and the bank mask turn the stress up or down without a rebuild; the gate re-arms by itself.
5. **It shows what the platform hides.** Same gate on the two-port build: no deadlock. That is a result a plain regression, which runs ungated, would not
   reveal.

Limits of the evidence: one workload, one core, one gate preset; the one-port reproduction is one seed with a waveform plus a second failing seed; the rate
over seeds and limits has not been measured; why two ports do not deadlock has not been examined. The detection used here is a blunt long watchdog; a
dedicated no-progress monitor would give an exact freeze time.

## 8. Portability to emulation and silicon (theoretical, not tested)

Nothing below has been run on an FPGA or chip.

* **What is portable.** The gate, LFSRs and thresholds are RTL controlled by CSRs. The workload is plain loads and stores, with the host checker and timeout. Enabling the stress is a handful
  of CSR writes (`vx_dfv_apply_host_config()` in the kernel, fed from `VORTEX_DFV_CSRS` here). Detection needs only a program that fails to finish; no simulator
  feature. The gate is synthesizable logic; its cost is a small amount of logic per bank and a few CSRs, and it is dormant when DFV is disabled.
* **What changes per platform.**
  * *C3:* on emulation and silicon the memory shell (AXI or similar) has a real outstanding-read limit, so `VX_MEM_RD_LIMIT` is not needed; the
    shell supplies it. A shell without a tight limit will make C3 rarer, just as the stock rtlsim bus did.
  * *Memory ports and latency:* the one-port result depends on a single shared fill path. A multi-port platform may not deadlock (two ports did not
    here), and real latency differs from Ramulator.
  * *Observation:* the passive monitors are simulation-only (bind). On hardware, detection is the hang plus a watchdog (the scoreboard timeout or a host timeout);
    internal counters would need to be added as ordinary debug registers or ILA probes.
  * *CSR path:* the host staging via `VORTEX_DFV_CSRS` is a runtime feature of the rtlsim driver; the equivalent on other platforms is the
    kernel (or driver) writing the CSRs before the workload.
* **Why this should carry over.** The method uses no testbench-only signals: the stall comes from RTL that is already in the design, the demand comes from
  software, and the verdict comes from program completion. The directed testbench, by contrast, relies on its own memory shell and core refusal, which are not
  available outside simulation.
* **What must be shown before claiming it.** Run on an emulator with the real shell and check that the deadlock reproduces; measure the rate and its dependence on the
  gate thresholds; confirm the watchdog or timeout reports it; check the DFV CSRs are reachable by the kernel on that platform.

## 9. Reproducing and open items

Full command blocks are at the end of `docs/wbstress_baseline_findings.md` (Reproduce). Open: rate sweep on the one-port gated build (teach `sweep.sh` to treat a
scoreboard `timeout:` as a deadlock; build with `-DSTALL_TIMEOUT=20000`); check C3 and bank 0's FIFO trajectory in a waveform; examine why two ports do not
deadlock; re-measure the one-port latency; a state-triggered gate sequencer proposal (no RTL until approved).
