#include <vx_spawn.h>
#include "common.h"
#include "workload.h"

void kernel_body(kernel_arg_t* __UNIFORM__ arg) {
	const uint32_t tid = blockIdx.x;
	const uint32_t* rd = reinterpret_cast<const uint32_t*>(arg->rd_addr);
	uint32_t* wr = reinterpret_cast<uint32_t*>(arg->wr_addr);
	thread_out_t* out = reinterpret_cast<thread_out_t*>(arg->out_addr);

	wl_state_t st;
	wl_init(st, arg, tid);

	uint32_t checksum = 0, errors = 0, ops = 0;
	for (uint32_t it = 0; it < arg->iters; ++it) {
		wl_op_t op[MAX_MLP];
		uint32_t widx[MAX_MLP];
		uint32_t val[MAX_MLP];

		// issue: stores are fire-and-forget, loads are independent so several misses are in flight at once
		for (uint32_t j = 0; j < arg->mlp; ++j) {
			op[j]   = wl_gen(arg, tid, st);
			widx[j] = op[j].line * arg->line_words + op[j].word;
			if (op[j].is_store) {
				wr[widx[j]] = wl_store_val(arg, widx[j]);
			} else if (op[j].from_wr) {
				val[j] = wr[widx[j]];
			} else {
				val[j] = rd[widx[j]];
			}
		}
		// consume
		for (uint32_t j = 0; j < arg->mlp; ++j) {
			if (op[j].is_store) {
				// nothing to check on the device
			} else if (op[j].from_wr) {
				if (val[j] != wl_init_wr(widx[j]) && val[j] != wl_store_val(arg, widx[j]))
					++errors;
			} else {
				checksum = wl_mix(checksum, val[j]);
			}
			++ops;
		}
	}

	out[tid].checksum = checksum;
	out[tid].errors   = errors;
	out[tid].ops      = ops;
	out[tid].done     = DONE_MAGIC;
}

int main() {
	kernel_arg_t* arg = (kernel_arg_t*)csr_read(VX_CSR_MSCRATCH);
	return vx_spawn_threads(1, &arg->num_tasks, nullptr, (vx_kernel_func_cb)kernel_body, arg);
}
