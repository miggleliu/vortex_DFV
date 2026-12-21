# wbstress read-limit sweep: one memory port, bank-0 fill-response gate

Raw output of `tests/regression/wbstress/monitor/sweep.sh` (committed version 63cc11e1), run by the user on their machine.
Context: `docs/wbstress_experiment.md` (section 6) and `docs/wbstress_baseline_findings.md` (section 10).

## Setup

* Build: `CFG="-DLSU_LINE_SIZE=4 -DVERILATOR_RESET_VALUE=0 -DPLATFORM_MEMORY_NUM_BANKS=1"` with the monitor (`WBMON=1`). The scoreboard
  watchdog was the default `STALL_TIMEOUT` 500,000 cycles (`freeze` below = watchdog time / 2 - 500,000).
* Workload: `-k kernel_dfv.vxbin -t 16 -m 8 -W 100 -p 100 -q 100 -w 2048 -i 20`, seeds 1 to 4.
* Gate: `VORTEX_DFV_CSRS="0x7c0=1,0x7c3=0x0400,0x7c6=1,0x7c7=0xff00,0x7cc=1"` (bank-0 fill-response gate, about 64 cycles open and
  256 closed). Read limit `VX_MEM_RD_LIMIT` = `limit` per memory port (a platform model, not a DFV hook).

```bash
LIMITS="1 8 2 6 3 4" SEEDS="1 2 3 4" ITERS=20 BASE="-k kernel_dfv.vxbin -t 16 -m 8 -W 100 -p 100 -q 100 -w 2048" \
VORTEX_DFV_CSRS="0x7c0=1,0x7c3=0x0400,0x7c6=1,0x7c7=0xff00,0x7cc=1" \
bash ../tests/regression/wbstress/monitor/sweep.sh 2>&1 | tee sweep_onep_gated.txt
```

## Result table

```
limit seed pass      c1_cyc   c1#    c1&c4  maxQ   c2_rsp     c2&c3    c2c3c4    all4    maxA4   freeze
1     1    DEAD           -     -        -     0        0         0         -       -        -    89626
1     2    DEAD           -     -        -     0        0         0         -       -        -    56156
1     3    DEAD           -     -        -     0        0         0         -       -        -    87711
1     4    DEAD           -     -        -     0        0         0         -       -        -    90661
8     1    PASS         152    10      139    16   135932     89512     54677   54179     3552        -
8     2    PASS          77     6       71    16   150323     87231     52502   52052     3421        -
8     3    PASS         249    18      233    16   134213     86869     54222   53732     2010        -
8     4    PASS         121     8      109    16   128583     77787     48664   48245     2864        -
2     1    DEAD           -     -        -     0        0         0         -       -        -    73691
2     2    DEAD           -     -        -     0        0         0         -       -        -    50119
2     3    DEAD           -     -        -     0        0         0         -       -        -    73715
2     4    DEAD           -     -        -     0        0         0         -       -        -    44837
6     1    PASS         503    29      463    16   130781     82658     55701   55154     2060        -
6     2    DEAD           -     -        -     0        0         0         -       -        -   284509
6     3    PASS         350    40      302    16   124691     90552     71367   70752     2129        -
6     4    PASS         758    45      696    16   143575     91668     66016   65403     2952        -
3     1    DEAD           -     -        -     0        0         0         -       -        -    74148
3     2    DEAD           -     -        -     0        0         0         -       -        -    45916
3     3    DEAD           -     -        -     0        0         0         -       -        -    43490
3     4    DEAD           -     -        -     0        0         0         -       -        -    42296
4     1    DEAD           -     -        -     0        0         0         -       -        -    71304
4     2    DEAD           -     -        -     0        0         0         -       -        -    43218
4     3    DEAD           -     -        -     0        0         0         -       -        -    43393
4     4    DEAD           -     -        -     0        0         0         -       -        -   432019
```

## Summary by limit

| Limit | DEAD / 4 | Freeze cycles |
|---|---|---|
| 1 | 4 | 89,626 / 56,156 / 87,711 / 90,661 |
| 2 | 4 | 73,691 / 50,119 / 73,715 / 44,837 |
| 3 | 4 | 74,148 / 45,916 / 43,490 / 42,296 |
| 4 | 4 | 71,304 / 43,218 / 43,393 / 432,019 |
| 6 | 1 (seed 2) | 284,509 |
| 8 | 0 | n/a |

## Reading the table

* `DEAD` = the scoreboard watchdog fired (`STALL_TIMEOUT` cycles without progress). It is a proxy for a permanent freeze; only
  limit 1 seed 1 was confirmed in a waveform (bank 0 FIFO at 14, fill queue 4/4, no handshakes).
* The counter columns of a `DEAD` row are empty (`-` or `0`): the simulator aborts on the watchdog and the monitor report prints
  only at normal exit. They are not measurements.
* `all4` on `PASS` rows is large (up to about 70k cycles) because it counts a fill held at the gate as C1; it cannot separate a freeze from a
  long gate closure. `PASS` rows show C1 occurring (FIFO reaching 16) without a persistent freeze.
* 4 seeds per limit; the 6 and 8 rows are too few to give a rate. Freezes can come late (limit 4 seed 4 at cycle 432k, limit 6 seed 2 at 284k).
