#include <iostream>
#include <unistd.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <vortex.h>
#include <vector>
#include <algorithm>
#include "common.h"
#include "workload.h"

#define RT_CHECK(_expr)                                         \
   do {                                                         \
     int _ret = _expr;                                          \
     if (0 == _ret)                                             \
       break;                                                   \
     printf("Error: '%s' returned %d!\n", #_expr, (int)_ret);   \
     cleanup();                                                 \
     exit(-1);                                                  \
   } while (false)

///////////////////////////////////////////////////////////////////////////////

const char* kernel_file = "kernel.vxbin";

// workload parameters (defaults follow the directed fill-refusal testbench: 512 KB window, 4 banks,
// half of the writer ops are stores, 90% of those to one bank)
static uint32_t opt_threads   = 0;        // 0 = all hardware threads
static uint32_t opt_iters     = 200;
static uint32_t opt_window_kb = 512;      // per region
static uint32_t opt_stride    = 0;        // lines; 0 = random
static uint32_t opt_mlp       = 4;
static uint32_t opt_banks     = 4;
static uint32_t opt_line      = 0;        // bytes; 0 = ask the device
static uint32_t opt_hot_bank  = 0;
static bool     opt_no_hot    = false;
static uint32_t opt_hot_pct   = 90;
static uint32_t opt_store_pct = 50;
static uint32_t opt_writer_pct= 50;
static uint32_t opt_seed      = 1;
static uint32_t opt_timeout_s = 3600;
static bool     opt_profile   = false;

vx_device_h device = nullptr;
vx_buffer_h rd_buffer = nullptr;
vx_buffer_h wr_buffer = nullptr;
vx_buffer_h out_buffer = nullptr;
vx_buffer_h krnl_buffer = nullptr;
vx_buffer_h args_buffer = nullptr;
kernel_arg_t kernel_arg = {};

static void show_usage() {
  std::cout << "wbstress: write-back cache fill-path stress workload\n"
               "Usage: [-t threads] [-i iters] [-w window_KB] [-s stride_lines] [-m mlp]\n"
               "       [-b l1d_banks] [-l line_bytes] [-H hot_bank|-1] [-q hot_pct] [-p store_pct]\n"
               "       [-W writer_pct] [-r seed] [-T timeout_s] [-P: print traffic profile only] [-k kernel] [-h]\n"
               "  -t  software threads (0 = every hardware thread)           default 0\n"
               "  -i  iterations per thread (each issues -m memory ops)      default 200\n"
               "  -w  working set per region in KB (read region + write region) default 512\n"
               "  -s  line stride between a thread's consecutive ops (0=random) default 0\n"
               "  -m  independent memory ops in flight per thread (1..8)     default 4\n"
               "  -b  L1D banks used to steer traffic (bank = line index mod banks) default 4\n"
               "  -l  cache line bytes (0 = query the device)                default 0\n"
               "  -H  bank that receives most stores (-1 = no steering)      default 0\n"
               "  -q  percent of stores sent to the hot bank                 default 90\n"
               "  -p  percent of a writer thread's ops that are stores       default 50\n"
               "  -W  percent of threads that are writers (rest only read)   default 50\n"
               "  -r  seed; -T wall-clock timeout in seconds                 default 1 / 3600\n";
}

static void parse_args(int argc, char **argv) {
  int c;
  while ((c = getopt(argc, argv, "t:i:w:s:m:b:l:H:q:p:W:r:T:k:Ph")) != -1) {
    switch (c) {
    case 't': opt_threads = atoi(optarg); break;
    case 'i': opt_iters = atoi(optarg); break;
    case 'w': opt_window_kb = atoi(optarg); break;
    case 's': opt_stride = atoi(optarg); break;
    case 'm': opt_mlp = atoi(optarg); break;
    case 'b': opt_banks = atoi(optarg); break;
    case 'l': opt_line = atoi(optarg); break;
    case 'H': if (atoi(optarg) < 0) opt_no_hot = true; else opt_hot_bank = atoi(optarg); break;
    case 'q': opt_hot_pct = atoi(optarg); break;
    case 'p': opt_store_pct = atoi(optarg); break;
    case 'W': opt_writer_pct = atoi(optarg); break;
    case 'r': opt_seed = atoi(optarg); break;
    case 'T': opt_timeout_s = atoi(optarg); break;
    case 'k': kernel_file = optarg; break;
    case 'P': opt_profile = true; break;
    case 'h': show_usage(); exit(0);
    default:  show_usage(); exit(-1);
    }
  }
}

void cleanup() {
  if (device) {
    vx_mem_free(rd_buffer);
    vx_mem_free(wr_buffer);
    vx_mem_free(out_buffer);
    vx_mem_free(krnl_buffer);
    vx_mem_free(args_buffer);
    vx_dev_close(device);
  }
}

int main(int argc, char *argv[]) {
  parse_args(argc, argv);

  if (opt_mlp < 1 || opt_mlp > MAX_MLP || opt_banks < 1 || opt_hot_pct > 100 || opt_store_pct > 100 ||
      opt_writer_pct > 100 || opt_iters == 0 || (!opt_no_hot && opt_hot_bank >= opt_banks)) {
    std::cout << "invalid parameters" << std::endl;
    show_usage();
    return -1;
  }

  uint64_t num_cores = 1, num_warps = 1, num_threads = 1, line_bytes = opt_line ? opt_line : 64;
  if (!opt_profile) {
    std::cout << "open device connection" << std::endl;
    RT_CHECK(vx_dev_open(&device));
    RT_CHECK(vx_dev_caps(device, VX_CAPS_NUM_CORES, &num_cores));
    RT_CHECK(vx_dev_caps(device, VX_CAPS_NUM_WARPS, &num_warps));
    RT_CHECK(vx_dev_caps(device, VX_CAPS_NUM_THREADS, &num_threads));
    if (!opt_line) RT_CHECK(vx_dev_caps(device, VX_CAPS_CACHE_LINE_SIZE, &line_bytes));
  }

  const uint32_t hw_threads  = num_cores * num_warps * num_threads;
  const uint32_t num_tasks   = opt_threads ? opt_threads : hw_threads;
  const uint32_t line_words  = line_bytes / 4;
  uint32_t window_lines = (uint64_t)opt_window_kb * 1024 / line_bytes;
  window_lines -= window_lines % opt_banks;               // whole bank rows only
  if (window_lines == 0) window_lines = opt_banks;
  const uint32_t region_words = window_lines * line_words;
  const uint32_t region_bytes = region_words * 4;

  kernel_arg.num_tasks    = num_tasks;
  kernel_arg.iters        = opt_iters;
  kernel_arg.mlp          = opt_mlp;
  kernel_arg.window_lines = window_lines;
  kernel_arg.line_words   = line_words;
  kernel_arg.num_banks    = opt_banks;
  kernel_arg.hot_bank     = opt_no_hot ? NO_BANK : opt_hot_bank;
  kernel_arg.hot_pct      = opt_hot_pct;
  kernel_arg.store_pct    = opt_store_pct;
  kernel_arg.num_writers  = (uint32_t)(((uint64_t)num_tasks * opt_writer_pct + 99) / 100);
  kernel_arg.stride       = opt_stride;
  kernel_arg.seed         = opt_seed;

  std::cout << "CONFIG: threads=" << num_tasks << " (hw " << hw_threads << ") writers=" << kernel_arg.num_writers
            << " iters=" << opt_iters << " mlp=" << opt_mlp << " window=" << region_bytes / 1024 << "KB/region ("
            << window_lines << " lines) line=" << line_bytes << "B banks=" << opt_banks
            << " hot_bank=" << (opt_no_hot ? -1 : (int)opt_hot_bank) << " hot_pct=" << opt_hot_pct
            << " store_pct=" << opt_store_pct << " stride=" << opt_stride << " seed=" << opt_seed << std::endl;

  // ---- host reference model: replay every thread, build expected memory and checksums ----
  std::vector<uint32_t> h_rd(region_words), h_wr(region_words), exp_wr(region_words);
  for (uint32_t i = 0; i < region_words; ++i) {
    h_rd[i] = wl_init_rd(i);
    h_wr[i] = exp_wr[i] = wl_init_wr(i);
  }
  std::vector<thread_out_t> exp_out(num_tasks);
  std::vector<uint64_t> st_bank(opt_banks, 0), ld_bank(opt_banks, 0);
  uint64_t n_store = 0, n_ld_rd = 0, n_ld_wr = 0;
  std::vector<uint8_t> line_touched(window_lines, 0);
  for (uint32_t tid = 0; tid < num_tasks; ++tid) {
    wl_state_t st;
    wl_init(st, &kernel_arg, tid);
    uint32_t checksum = 0, ops = 0;
    for (uint32_t it = 0; it < opt_iters; ++it) {
      wl_op_t op[MAX_MLP];
      for (uint32_t j = 0; j < opt_mlp; ++j) op[j] = wl_gen(&kernel_arg, tid, st);
      for (uint32_t j = 0; j < opt_mlp; ++j) {
        const uint32_t widx = op[j].line * line_words + op[j].word;
        const uint32_t bank = op[j].line % opt_banks;
        line_touched[op[j].line] = 1;
        if (op[j].is_store) { exp_wr[widx] = wl_store_val(&kernel_arg, widx); ++st_bank[bank]; ++n_store; }
        else if (op[j].from_wr) { ++ld_bank[bank]; ++n_ld_wr; }
        else { checksum = wl_mix(checksum, h_rd[widx]); ++ld_bank[bank]; ++n_ld_rd; }
        ++ops;
      }
    }
    exp_out[tid] = {checksum, 0, DONE_MAGIC, ops};
  }
  uint64_t touched = 0;
  for (auto t : line_touched) touched += t;
  std::cout << "PROFILE: stores=" << n_store << " loads_ro=" << n_ld_rd << " loads_wr=" << n_ld_wr
            << " lines_touched=" << touched << "/" << window_lines << std::endl;
  std::cout << "PROFILE: per-bank stores/loads:";
  for (uint32_t b = 0; b < opt_banks; ++b) std::cout << " b" << b << "=" << st_bank[b] << "/" << ld_bank[b];
  std::cout << std::endl;
  if (opt_profile) return 0;

  // ---- device buffers ----
  std::cout << "allocate device memory" << std::endl;
  RT_CHECK(vx_mem_alloc(device, region_bytes, VX_MEM_READ, &rd_buffer));
  RT_CHECK(vx_mem_address(rd_buffer, &kernel_arg.rd_addr));
  RT_CHECK(vx_mem_alloc(device, region_bytes, VX_MEM_READ_WRITE, &wr_buffer));
  RT_CHECK(vx_mem_address(wr_buffer, &kernel_arg.wr_addr));
  const uint32_t out_bytes = num_tasks * sizeof(thread_out_t);
  RT_CHECK(vx_mem_alloc(device, out_bytes, VX_MEM_WRITE, &out_buffer));
  RT_CHECK(vx_mem_address(out_buffer, &kernel_arg.out_addr));
  {
    // The workload steers by line index; the cache selects the bank from the absolute address, so a write
    // region that does not start on a (line_bytes * banks) boundary shifts every "bank b" to bank b+offset.
    const uint64_t span = (uint64_t)line_bytes * opt_banks;
    std::cout << "PROFILE: wr_addr=0x" << std::hex << kernel_arg.wr_addr << " rd_addr=0x" << kernel_arg.rd_addr
              << std::dec << " bank_offset(wr)=" << ((kernel_arg.wr_addr % span) / line_bytes)
              << " bank_offset(rd)=" << ((kernel_arg.rd_addr % span) / line_bytes) << " (0 = steering exact)" << std::endl;
  }

  std::vector<thread_out_t> zero(num_tasks, thread_out_t{0, 0, 0, 0});
  RT_CHECK(vx_copy_to_dev(rd_buffer, h_rd.data(), 0, region_bytes));
  RT_CHECK(vx_copy_to_dev(wr_buffer, h_wr.data(), 0, region_bytes));
  RT_CHECK(vx_copy_to_dev(out_buffer, zero.data(), 0, out_bytes));

  std::cout << "upload kernel binary" << std::endl;
  RT_CHECK(vx_upload_kernel_file(device, kernel_file, &krnl_buffer));
  std::cout << "upload kernel argument" << std::endl;
  RT_CHECK(vx_upload_bytes(device, &kernel_arg, sizeof(kernel_arg_t), &args_buffer));

  // ---- run with a completion timeout ----
  std::cout << "start device" << std::endl;
  RT_CHECK(vx_start(device, krnl_buffer, args_buffer));
  std::cout << "wait for completion (timeout " << opt_timeout_s << " s)" << std::endl;
  int rc = vx_ready_wait(device, (uint64_t)opt_timeout_s * 1000);
  if (rc != 0) {
    // The simulation thread cannot be stopped cleanly; report and leave without touching the device.
    std::cout << "TIMEOUT: kernel did not complete within " << opt_timeout_s
              << " s (possible hang or deadlock; this is a verdict, not a correctness failure)" << std::endl;
    std::cout << "FAILED! (timeout)" << std::endl;
    fflush(stdout);
    _exit(2);
  }

  // ---- checks ----
  std::cout << "download results" << std::endl;
  std::vector<thread_out_t> h_out(num_tasks);
  std::vector<uint32_t> d_wr(region_words);
  RT_CHECK(vx_copy_from_dev(h_out.data(), out_buffer, 0, out_bytes));
  RT_CHECK(vx_copy_from_dev(d_wr.data(), wr_buffer, 0, region_bytes));

  uint32_t not_done = 0, bad_ops = 0, bad_sum = 0, bad_loads = 0, bad_mem = 0;
  for (uint32_t t = 0; t < num_tasks; ++t) {
    if (h_out[t].done != DONE_MAGIC) { ++not_done; continue; }
    if (h_out[t].ops != exp_out[t].ops) ++bad_ops;
    if (h_out[t].checksum != exp_out[t].checksum) {
      if (++bad_sum <= 5) printf("*** thread %u checksum 0x%08x expected 0x%08x\n", t, h_out[t].checksum, exp_out[t].checksum);
    }
    if (h_out[t].errors != 0) bad_loads += h_out[t].errors;
  }
  for (uint32_t i = 0; i < region_words; ++i) {
    if (d_wr[i] != exp_wr[i]) {
      if (++bad_mem <= 5) printf("*** write region word %u = 0x%08x expected 0x%08x\n", i, d_wr[i], exp_wr[i]);
    }
  }

  cleanup();

  std::cout << "CHECK: threads_not_done=" << not_done << " op_count_mismatch=" << bad_ops
            << " checksum_mismatch=" << bad_sum << " bad_loads=" << bad_loads
            << " write_region_mismatch=" << bad_mem << std::endl;
  if (not_done || bad_ops || bad_sum || bad_loads || bad_mem) {
    std::cout << "FAILED!" << std::endl;
    return 1;
  }
  std::cout << "PASSED!" << std::endl;
  return 0;
}
