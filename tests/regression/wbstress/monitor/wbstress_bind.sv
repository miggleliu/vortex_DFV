// Attach wbstress_mon to every VX_cache_bank (I$, D$, L2, L3 banks alike; filter on the printed path).
bind VX_cache_bank wbstress_mon #(.BANK_ID(BANK_ID)) u_wbstress_mon (
    .clk        (clk),
    .reset      (reset),
    .fill_valid (mem_rsp_valid),
    .fill_ready (mem_rsp_ready),
    .fill_grant (fill_grant),
    .alm_full   (mreq_queue_alm_full),
    .pipe_stall (pipe_stall),
    .req_valid  (mem_req_valid),
    .req_ready  (mem_req_ready),
    .req_empty  (mreq_queue_empty),
    .push       (mreq_queue_push),
    .push_is_wb (mreq_queue_rw),
    .pop        (mreq_queue_pop),
    .core_valid (core_req_valid),
    .core_ready (core_req_ready),
    .mshr_full  (mshr_alm_full)
);
