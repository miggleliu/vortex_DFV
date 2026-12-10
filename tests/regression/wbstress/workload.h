#ifndef _WORKLOAD_H_
#define _WORKLOAD_H_

// Traffic generator shared, bit for bit, by the kernel (device) and the host reference model.
// Integer arithmetic only, so the host can replay every thread exactly.

#include "common.h"

struct wl_op_t {
  bool     is_store;
  bool     from_wr;   // load from the write region (value checked) instead of the read region
  uint32_t line;
  uint32_t word;
};

struct wl_state_t {
  uint32_t rng;
  uint32_t cursor;
};

static inline uint32_t wl_next(uint32_t& s) {
  s ^= s << 13;
  s ^= s >> 17;
  s ^= s << 5;
  return s;
}

static inline void wl_init(wl_state_t& st, const kernel_arg_t* a, uint32_t tid) {
  uint32_t s = a->seed ^ (tid * 0x9E3779B9u) ^ 0xA5A5A5A5u;
  st.rng = s ? s : 1u;
  for (int i = 0; i < 4; ++i) wl_next(st.rng);  // decorrelate neighbouring thread ids
  st.cursor = wl_next(st.rng) % a->window_lines;
}

static inline uint32_t wl_init_rd(uint32_t widx) { return widx * 2654435761u + 0x01234567u; }
static inline uint32_t wl_init_wr(uint32_t widx) { return widx * 0x85EBCA6Bu + 0x7F4A7C15u; }
// Stored value depends only on the address, so racing stores from different threads still leave a known result.
static inline uint32_t wl_store_val(const kernel_arg_t* a, uint32_t widx) {
  return (widx ^ a->seed) * 0xC2B2AE35u + (widx >> 7) + 1u;
}

static inline wl_op_t wl_gen(const kernel_arg_t* a, uint32_t tid, wl_state_t& st) {
  const uint32_t r1 = wl_next(st.rng);
  const uint32_t r2 = wl_next(st.rng);
  const uint32_t r3 = wl_next(st.rng);
  const bool writer = tid < a->num_writers;
  wl_op_t op;
  op.is_store = writer && ((r1 & 0xFFu) * 100u < a->store_pct * 256u);
  op.from_wr  = !writer && (((r1 >> 8) & 3u) == 0u);   // readers re-read 1/4 of the time from the write region

  uint32_t base;
  if (a->stride == 0) {
    base = r2 % a->window_lines;
  } else {
    st.cursor = (st.cursor + a->stride) % a->window_lines;
    base = st.cursor;
  }

  uint32_t line = base;
  if (a->hot_bank != NO_BANK && a->num_banks > 1) {
    const uint32_t nb = a->num_banks;
    uint32_t bank;
    if (op.is_store) {
      bank = (((r3 & 0xFFu) * 100u) < a->hot_pct * 256u) ? a->hot_bank : ((r3 >> 8) % nb);
    } else if (!writer) {
      bank = (a->hot_bank + 1u + ((r3 >> 8) % (nb - 1u))) % nb;   // readers avoid the hot bank
    } else {
      bank = (r3 >> 8) % nb;                                      // writer loads go to any bank
    }
    line = base - (base % nb) + bank;                             // bank = line index mod num_banks
  }
  op.line = line;
  op.word = (r3 >> 16) % a->line_words;
  return op;
}

static inline uint32_t wl_mix(uint32_t sum, uint32_t v) {
  return ((sum << 5) | (sum >> 27)) ^ (v + 0x9E3779B9u);
}

#endif
