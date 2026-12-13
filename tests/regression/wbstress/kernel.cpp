#include <vx_spawn.h>
#ifdef WBSTRESS_DFV
#include <vx_dfv_host.h>   // kernel_dfv.cpp only: applies the host-staged DFV CSRs (VORTEX_DFV_CSRS) before the workload
#endif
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
		uint32_t kind[MAX_MLP];   // 0 = store, 1 = read-region load, 2 = write-region load
		uint32_t widx[MAX_MLP];
		uint32_t val[MAX_MLP];

		// issue: stores are fire-and-forget, loads are independent so several misses are in flight at once.
		// The op decision is used right where it is generated (registers), so the compiler's divergence
		// analysis sees it and wraps these branches in split/join.
		for (uint32_t j = 0; j < arg->mlp; ++j) {
			const wl_op_t op = wl_gen(arg, tid, st);
			const uint32_t w = op.line * arg->line_words + op.word;
			widx[j] = w;
			if (op.is_store) {
				wr[w] = wl_store_val(arg, w);
				kind[j] = 0;
				val[j]  = 0;
			} else if (op.from_wr) {
				kind[j] = 2;
				val[j]  = wr[w];
			} else {
				kind[j] = 1;
				val[j]  = rd[w];
			}
		}
		// consume: branch-free. Values reloaded from the stack are not tracked by the divergence analysis,
		// so no branch may depend on them; selects are done with masks instead.
		for (uint32_t j = 0; j < arg->mlp; ++j) {
			const uint32_t v     = val[j];
			const uint32_t m_ro  = 0u - (uint32_t)(kind[j] == 1u);
			const uint32_t is_wr = (uint32_t)(kind[j] == 2u);
			const uint32_t bad   = (uint32_t)(v != wl_init_wr(widx[j])) & (uint32_t)(v != wl_store_val(arg, widx[j]));
			checksum = (wl_mix(checksum, v) & m_ro) | (checksum & ~m_ro);
			errors  += bad & is_wr;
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
#ifdef WBSTRESS_DFV
	// The workload below is unchanged. DFV is only switched on here and off again afterwards.
	if (vx_dfv_apply_host_config()) return -1;
	const int rc = vx_spawn_threads(1, &arg->num_tasks, nullptr, (vx_kernel_func_cb)kernel_body, arg);
	csr_write(0x7c0, 0);   // DFV control CSR: all gates transparent
	return rc;
#else
	return vx_spawn_threads(1, &arg->num_tasks, nullptr, (vx_kernel_func_cb)kernel_body, arg);
#endif
}
