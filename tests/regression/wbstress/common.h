#ifndef _COMMON_H_
#define _COMMON_H_

#include <stdint.h>

// wbstress: write-back cache fill-path stress workload.
// Kernel arguments shared by host and device. The workload is plain software; the DFV CSR names below are used
// only by kernel_dfv.cpp (same names and addresses as tests/regression/demo/common.h).

// DFV CSRs (kernel_dfv.cpp)
#define VX_CSR_DFV_CTRL                  0x7C0  // DFV global enable (bit 0)
#define VX_CSR_DFV_SET_THRESHOLD         0x7C3  // arm when lfsr1 slice < threshold (16-bit)
#define VX_CSR_DFV_DCACHE_FILL_RSP_STALL 0x7C6  // fill-response gate enable (bit 0)
#define VX_CSR_DFV_RELEASE_THRESHOLD     0x7C7  // release when lfsr2[15:0] >= threshold
#define VX_CSR_DFV_RELEASE_FOREVER       0x7CA  // 1: once released, stalls stay off
#define VX_CSR_DFV_FILL_BANK_MASK        0x7CC  // fill gate per-bank enable (bit N = bank N)

#define MAX_MLP    8             // max independent memory ops issued back to back per thread
#define NO_BANK    0xFFFFFFFFu   // hot_bank value meaning "no bank steering"
#define DONE_MAGIC 0xD0E5C0DEu   // written by every thread when its loop has finished

typedef struct {
  uint32_t checksum;  // order-dependent hash of every value loaded from the read-only region
  uint32_t errors;    // loads from the write region that returned neither the initial nor the stored value
  uint32_t done;      // DONE_MAGIC when the thread finished
  uint32_t ops;       // number of memory operations the thread executed
} thread_out_t;

typedef struct {
  uint32_t num_tasks;     // total software threads
  uint32_t iters;         // iterations per thread
  uint32_t mlp;           // memory ops per iteration (1..MAX_MLP)
  uint32_t window_lines;  // lines per region (multiple of num_banks)
  uint32_t line_words;    // 32-bit words per cache line
  uint32_t num_banks;     // L1D banks assumed by the bank-steering arithmetic
  uint32_t hot_bank;      // bank receiving most stores, or NO_BANK
  uint32_t hot_pct;       // % of stores sent to hot_bank
  uint32_t store_pct;     // % of a writer thread's ops that are stores
  uint32_t num_writers;   // threads [0, num_writers) are writers, the rest are readers
  uint32_t stride;        // line stride between consecutive ops of a thread; 0 = random lines
  uint32_t seed;
  uint64_t rd_addr;       // read-only region (never written by the kernel)
  uint64_t wr_addr;       // write region (stores plus checked loads)
  uint64_t out_addr;      // thread_out_t[num_tasks]
} kernel_arg_t;

#endif
