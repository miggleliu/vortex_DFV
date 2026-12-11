// Passive per-bank cache monitor for measuring how hard a workload presses on the write-back fill path.
// It only observes VX_cache_bank wires through a bind (see wbstress_bind.sv); it drives nothing and adds
// no DFV mechanism. Counters are printed at the end of simulation, one line per bank instance:
//   WBMON <hierarchical path> cyc=... full=... ...
// Definitions match the directed testbench (hw/unittest/fill_refusal_deadlock):
//   C1 = fill refused only because of the watermark; C4 = oldest request offered and not taken.
// C2 and C3 live outside the bank (AXI R and AR channels) and cannot be observed here.
module wbstress_mon #(
    parameter int BANK_ID = 0
) (
    input wire clk,
    input wire reset,
    input wire fill_valid,       // mem_rsp_valid
    input wire fill_ready,       // mem_rsp_ready
    input wire fill_grant,
    input wire alm_full,         // mreq_queue_alm_full
    input wire pipe_stall,
    input wire req_valid,        // mem_req_valid
    input wire req_ready,        // mem_req_ready
    input wire req_empty,        // mreq_queue_empty
    input wire push,             // mreq_queue_push
    input wire push_is_wb,       // mreq_queue_rw (1 = write-back, 0 = fill request)
    input wire pop,              // mreq_queue_pop
    input wire core_valid,       // core_req_valid
    input wire core_ready,       // core_req_ready
    input wire mshr_full         // mshr_alm_full
);
    typedef logic [63:0] cnt_t;
    cnt_t cyc, n_full, run_full, max_run_full;
    cnt_t n_c1, n_c1_ep, run_c1, max_run_c1;
    cnt_t n_c4, n_c1c4;
    cnt_t n_push_rd, n_push_wb, n_fill, n_core, blk_full, blk_mshr, blk_other;
    logic [31:0] occ, max_occ;
    logic c1_q;
    bit   printed;   // final blocks may run twice (explicit final() plus destructor); print once

    wire c1 = fill_valid && !fill_ready && fill_grant && alm_full && !pipe_stall;
    wire c4 = req_valid && !req_ready && !req_empty;

    always_ff @(posedge clk) begin
        if (reset) begin
            cyc <= '0; n_full <= '0; run_full <= '0; max_run_full <= '0;
            n_c1 <= '0; n_c1_ep <= '0; run_c1 <= '0; max_run_c1 <= '0;
            n_c4 <= '0; n_c1c4 <= '0;
            n_push_rd <= '0; n_push_wb <= '0; n_fill <= '0; n_core <= '0;
            blk_full <= '0; blk_mshr <= '0; blk_other <= '0;
            occ <= '0; max_occ <= '0; c1_q <= 1'b0;
        end else begin
            cyc  <= cyc + 64'd1;
            c1_q <= c1;
            if (alm_full) begin
                n_full   <= n_full + 64'd1;
                run_full <= run_full + 64'd1;
                if (run_full + 64'd1 > max_run_full) max_run_full <= run_full + 64'd1;
            end else begin
                run_full <= '0;
            end
            if (c1) begin
                n_c1    <= n_c1 + 64'd1;
                run_c1  <= run_c1 + 64'd1;
                if (!c1_q) begin
                    n_c1_ep <= n_c1_ep + 64'd1;
                    // first few episodes: time to centre a waveform window on (compare with rtlsim's timestamp)
                    if (n_c1_ep < 64'd6)
                        $display("WBMON_EVT %m c1_episode=%0d starts time=%0t cyc=%0d fifo=%0d", n_c1_ep + 64'd1, $time, cyc, occ);
                end
                if (run_c1 + 64'd1 > max_run_c1) max_run_c1 <= run_c1 + 64'd1;
            end else begin
                run_c1 <= '0;
            end
            if (c4) n_c4 <= n_c4 + 64'd1;
            if (c1 && c4) n_c1c4 <= n_c1c4 + 64'd1;
            if (push && push_is_wb) n_push_wb <= n_push_wb + 64'd1;
            if (push && !push_is_wb) n_push_rd <= n_push_rd + 64'd1;
            if (fill_valid && fill_ready) n_fill <= n_fill + 64'd1;
            if (core_valid && core_ready) n_core <= n_core + 64'd1;
            if (core_valid && !core_ready) begin
                if (alm_full) blk_full <= blk_full + 64'd1;
                else if (mshr_full) blk_mshr <= blk_mshr + 64'd1;
                else blk_other <= blk_other + 64'd1;
            end
            // FIFO occupancy from its own push/pop
            begin
                logic [31:0] nxt;
                nxt = occ + 32'(push) - 32'(pop);
                occ <= nxt;
                if (nxt > max_occ) max_occ <= nxt;
            end
        end
    end

    final begin
        if (cyc != 0 && !printed) begin
            printed = 1'b1;
            $display("WBMON %m bank=%0d cyc=%0d alm_full=%0d max_alm_full_run=%0d c1=%0d c1_episodes=%0d max_c1_run=%0d c4=%0d c1_and_c4=%0d push_fillreq=%0d push_wb=%0d fills=%0d core_fire=%0d core_blk_watermark=%0d core_blk_mshr=%0d core_blk_other=%0d max_fifo=%0d",
                     BANK_ID, cyc, n_full, max_run_full, n_c1, n_c1_ep, max_run_c1, n_c4, n_c1c4,
                     n_push_rd, n_push_wb, n_fill, n_core, blk_full, blk_mshr, blk_other, max_occ);
        end
    end
endmodule
