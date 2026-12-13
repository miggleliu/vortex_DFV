# wbstress: write-back cache fill-path stress workload

Software-level regression workload derived from the traffic of the directed fill-refusal testbench
(`hw/unittest/fill_refusal_deadlock/`). It uses only ordinary loads and stores: no DFV CSRs, no RTL signals,
no testbench controls, so it runs unchanged on simx, rtlsim, emulation and silicon. It does not modify any RTL.

**Status: the sources have not been built with the Vortex toolchain or run on any Vortex simulator yet.**
They were checked only on the host CPU (`hostcheck/`), which exercises the generator, the host reference model
and the checkers, not the GPU.

## What it does

Each software thread runs `iters` iterations of `mlp` independent memory operations. Addresses come from a
per-thread xorshift32 stream (`workload.h`), shared bit for bit by the kernel and the host model.

* **Writer threads** (first `-W`% of thread ids): `-p`% of ops are word stores to the *write region*; the rest are loads
  from the *read region*. `-q`% of stores are steered to one cache bank (`-H`), by line index modulo `-b`.
* **Reader threads**: loads from the read region, never from the hot bank; 1 in 4 loads re-reads the write region.
* **Footprint**: two regions of `-w` KB each (default 512 KB = 8,192 lines, as in the testbench), far larger than a 16 KB L1D,
  so nearly every access misses and stores evict dirty lines.
* `-s` sets a line stride between consecutive ops of a thread (0 = random), `-t` the thread count, `-i` the iterations.

## Checks

* Every thread writes `DONE_MAGIC`, its op count and a checksum of all read-region loads; the host compares each with its model.
* Stored values depend only on the address, so racing stores still give one known final value. The host compares the
  **whole write region** word by word after the run.
* Loads from the write region must return the initial or the stored value (counted on the device as `bad_loads`).
* The host waits with a timeout (`-T`, seconds). No completion in time prints `TIMEOUT`, `FAILED! (timeout)` and exits 2:
  a possible hang, reported separately from a data error (exit 1). A pass prints `PASSED!`.

## Directed-test traffic vs this workload

| Directed testbench | In software | Guaranteed? |
|---|---|---|
| 512 KB window against a 16 KB cache | `-w` | Yes (address footprint); the cache size is whatever the build configures |
| 90% of stores to bank 0, loads to all banks | `-H -q -b`, bank = line index mod banks (`VX_cache_define.vh`: bank bits sit just above the line offset) | Yes at the address level, if `-b` matches the L1D bank count |
| Core 0 stores, core 1 loads to banks 1-3 | writer and reader threads | **No**: which core runs which thread is chosen by `vx_spawn_threads`; with one core they share it |
| Stores produce no response, loads do | same | Yes |
| Several misses in flight per channel | `-m` independent ops per thread | **No**: actual concurrency depends on LSU, warp scheduling and MSHRs |
| 60% start rate, bounded random issue gaps | none | **No**: the core pipeline decides issue timing |
| Shell: at most 4 outstanding reads, no read buffer, read ends when the GPU takes the data (C3) | nothing | **No**: platform property. Without it the deadlock cannot form (`+maxrd=64` control) |
| Memory latency 20-120 cycles, random pauses | nothing | **No**: platform property |
| Core read-data refusal 0.5% of cycles | nothing | **No** |
| Fill queue, crossbar and socket buffer depths (C2) | nothing | **No**: hardware configuration |
| No instruction fetches | the kernel fetches instructions | **No**: I$ traffic shares the memory path |

So the workload can supply the demand side of C1 (write-back traffic and miss pressure on one bank) and
spread loads over the other banks. It cannot supply the supply-side conditions (C2 to C4), which come from the
platform. Whether a run deadlocks is therefore not guaranteed and has not been measured.

## Run

```bash
# build (from a configured build tree; add `$(MAKE) -C wbstress` to tests/regression/Makefile if wanted)
make -C tests/regression/wbstress
# host-only self-check, no toolchain needed (CORRUPT=1 shows the checker catching a flipped bit)
bash tests/regression/wbstress/hostcheck/run.sh -t 32 -i 100
# simulators
make -C tests/regression/wbstress run-simx
make -C tests/regression/wbstress run-rtlsim OPTS="-t 8 -i 2000 -w 512 -m 4 -H 0 -q 90 -p 50 -r 1"
# traffic profile only (no device)
./wbstress -P -b 4 -H 0 -q 90
# extended stress: many seeds, long runs; verdict per seed PASS/FAIL/HANG
cd <build>/tests/regression/wbstress
DRIVER=rtlsim SEEDS="$(seq 1 50)" ITERS=50000 TIMEOUT=7200 bash <src>/tests/regression/wbstress/run_stress.sh
```

Options for sweeps: `-t` threads, `-i` iterations, `-w` working set KB, `-s` stride (lines), `-m` ops in flight,
`-b` banks, `-H` hot bank (-1 none), `-q` hot-bank store %, `-p` store %, `-W` writer %, `-r` seed.

## Step 2: measuring how hard the workload presses on the cache

Before spending long runs, measure the workload's demand on the write-back fill path. `monitor/` holds a passive,
bind-attached monitor (`wbstress_mon.sv`, `wbstress_bind.sv`). It only reads `VX_cache_bank` wires, drives nothing and
uses no DFV mechanism; it is off by default. Per bank it counts: cycles at the watermark, C1 (fill refused only
because of the watermark: cycles, episodes, longest run), bank-level C4, C1 and C4 together, fill-request and
write-back pushes, and core requests blocked by the watermark or by a full MSHR file. Definitions match the
directed testbench. C2 and C3 are outside the bank and are not observable here.

```bash
# one-time: refresh the build tree's copy of sim/rtlsim/Makefile, then rebuild the simulator with the monitor
cd build && ../configure
make -C runtime/rtlsim WBMON=1      # rebuilds librtlsim.so with -DWBMON and the two monitor files (the runtime builds it)
# run (the report prints when the device closes), then summarize the D$ banks
make -C tests/regression/wbstress run-rtlsim OPTS="-t 8 -i 2000 -r 1" 2>&1 | tee run.log
python3 <src>/tests/regression/wbstress/monitor/summarize.py run.log    # --filter picks other caches
```

`WBMON=1` also adds `device_->final()` to the rtlsim destructor so that the report prints. Rebuild without
`WBMON` to return to the stock simulator. Both edits (`sim/rtlsim/Makefile`, `sim/rtlsim/processor.cpp`) are guarded,
so a default build is unchanged. No RTL under `hw/rtl` is touched.

**Reference numbers** (directed testbench, seed 21, first 60k cycles, bank 0 / bank 1): watermark 95.6% / 76.6% of
cycles, C1 43.9% / 20.2%, write-backs 42% / 1.5% of pushes, FIFO peak 16. A workload that never gets near these
figures on its hottest bank is not pressing on the fill path in the way the report describes.

**Platform ceiling.** The stock rtlsim memory model (`sim/rtlsim/processor.cpp`) sets `mem_req_ready` to 1 after reset and
never lowers it, so it accepts any number of outstanding reads. C3 (the shell's read limit) therefore cannot hold in
stock rtlsim, and the deadlock cannot form there whatever the workload does (the `+maxrd=64` control completes for the
same reason). In rtlsim the monitor measures the demand side only. Reproducing the deadlock needs a platform with a
read-acceptance limit, such as the testbench shell or an AXI shell.

### Waveform of a stock-rtlsim run

rtlsim only writes a VCD when it is built with `DEBUG=1` (this also makes it slower, `-O0`). Use a short run.

```bash
cd build && ../configure
make -C runtime/rtlsim DEBUG=1 WBMON=1          # WBMON adds the occupancy/C1/C4 signals to the wave
make -C tests/regression/wbstress run-rtlsim OPTS="-t 8 -i 50 -r 1"   # writes trace.vcd in the run directory
python3 <src>/tests/regression/wbstress/monitor/gen_gtkw_rtlsim.py trace.vcd wbstress.gtkw
gtkwave trace.vcd wbstress.gtkw
```

The generator finds the L1D bank scopes in the VCD header (`--bank-re`, `--socket` select another cache or
socket) and fails if a required bank signal is missing. FIFO size (needs `-DTRACING_ALL`) and the WBMON
signals are optional. Expected picture: FIFO occupancy of the hot bank reaches 13..16 and returns,
`alm_full` high for long stretches, short C1 pulses that always clear, and `mem_req_ready` stuck at 1 (so C4
never holds): stock rtlsim cannot freeze.

## Step 3: hold bank 0's fills with the existing DFV fill-response gate

No RTL change. `kernel_dfv.cpp` is the same workload as `kernel.cpp`, with `vx_dfv_apply_host_config()` called before it
starts and DFV switched off after it ends. The DFV CSRs come from the runtime's `VORTEX_DFV_CSRS` environment variable.
The gate is `g_dfv_fill_gate[i]` in `hw/rtl/cache/VX_cache.sv`, between the fill crossbar and bank `i`. It is armed when
`lfsr1[47:32] < set_threshold` (CSR 0x7c3) and released when `lfsr2[15:0] >= release_threshold` (CSR 0x7c7); with
`release_forever` (0x7ca) left at 0 it re-arms after every release, so it alternates hold and release. Mean hold is
about 65536 / (65536 - release_threshold) cycles, mean open time about 65536 / set_threshold. Bank mask 0x7cc = 0x1
gates bank 0 only. See the docs for the commands.
