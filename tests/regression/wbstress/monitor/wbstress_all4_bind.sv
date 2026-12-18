// Attach wbstress_all4_mon to every VX_cache (bank 0 and memory port 0 of each). Filter on the printed path
// (".dcache." for the L1 data cache). Needs g_banks[0].bank, per_bank_mem_rsp_*_raw and mem_bus_if[0] in VX_cache.
bind VX_cache wbstress_all4_mon u_wbstress_all4_mon (
    .clk          (clk),
    .reset        (reset),
    .b_fill_valid (g_banks[0].bank.mem_rsp_valid),
    .b_fill_ready (g_banks[0].bank.mem_rsp_ready),
    .b_fill_grant (g_banks[0].bank.fill_grant),
    .b_alm_full   (g_banks[0].bank.mreq_queue_alm_full),
    .b_pipe_stall (g_banks[0].bank.pipe_stall),
    .b_req_valid  (g_banks[0].bank.mem_req_valid),
    .b_req_ready  (g_banks[0].bank.mem_req_ready),
    .b_req_empty  (g_banks[0].bank.mreq_queue_empty),
    .g_raw_valid  (per_bank_mem_rsp_valid_raw[0]),
    .p_rsp_valid  (mem_bus_if[0].rsp_valid),
    .p_rsp_ready  (mem_bus_if[0].rsp_ready),
    .p_req_valid  (mem_bus_if[0].req_valid),
    .p_req_ready  (mem_bus_if[0].req_ready),
    .p_req_rw     (mem_bus_if[0].req_data.rw),
    .p_req_tag    (64'(mem_bus_if[0].req_data.tag)),
    .p_rsp_tag    (64'(mem_bus_if[0].rsp_data.tag))
);
