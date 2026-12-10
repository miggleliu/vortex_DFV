#pragma once
#include <stdint.h>
#define __UNIFORM__
struct { uint32_t x; } static blockIdx;
#define VX_CSR_MSCRATCH 0
typedef void (*vx_kernel_func_cb)(void*);
static void* g_arg;
static inline long csr_read(int) { return (long)g_arg; }
static inline int vx_spawn_threads(int, uint32_t* n, void*, vx_kernel_func_cb f, void* a) {
  for (uint32_t i = 0; i < *n; ++i) { blockIdx.x = i; f(a); }
  return 0;
}
