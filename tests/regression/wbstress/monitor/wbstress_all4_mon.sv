// Passive monitor that counts the four deadlock conditions of the fill-refusal report on the SAME bank (bank 0)
// of every VX_cache instance, together with the memory port that bank uses (port 0). Bound by
// wbstress_all4_bind.sv; it only reads wires and drives nothing. One line is printed at the end of simulation:
//   WBMON4 <hierarchical path> cyc=... c1=... c2=... c3p=... c3=... c4=... held=... <overlaps> all4=...
//
//   C1  bank 0 refuses a fill only because of the watermark   (post-gate fill valid, ~ready, fill_grant, alm_full, ~pipe_stall)
//   C2  read data offered at the cache's memory port, refused  (mem_bus_if[0].rsp_valid & ~rsp_ready)
//   C3  a request is refused at the memory port while bank 0's oldest request waits (port: req_valid & ~req_ready,
//       bank: C4). C3 here is a PROXY for "shell at its read limit and refusing an AR": at this boundary only the
//       refusal is visible, not its cause or its type. In the full-Vortex rtlsim only reads are ever refused (the
//       read limit in processor.cpp); in the directed testbench a write-back can be the refused head because the
//       in-order converter holds it behind a refused read, so no read/write filter is applied. c3p is the
//       port-level version (any request refused at the port, whichever bank it comes from).
//   C4  bank 0's oldest request is offered and not taken      (mem_req_valid & ~mem_req_ready & ~mreq_queue_empty)
//   held = fill waiting at the DFV fill gate (crossbar side valid, bank side not valid); nonzero only when
//          the gate is armed. C1 cannot hold in those cycles because the bank sees no valid.
//
// all4 = C1 & C2 & C3 & C4 in the same cycle. A deadlock needs all4 to persist: max_all4_run is the longest run.
module wbstress_all4_mon (
    input wire clk,
    input wire reset,
    // bank 0
    input wire b_fill_valid,     // mem_rsp_valid (bank side of the gate)
    input wire b_fill_ready,     // mem_rsp_ready
    input wire b_fill_grant,
    input wire b_alm_full,       // mreq_queue_alm_full
    input wire b_pipe_stall,
    input wire b_req_valid,      // mem_req_valid
    input wire b_req_ready,      // mem_req_ready
    input wire b_req_empty,      // mreq_queue_empty
    input wire g_raw_valid,      // crossbar side of the fill gate, bank 0
    // memory port 0 of the cache
    input wire p_rsp_valid,
    input wire p_rsp_ready,
    input wire p_req_valid,
    input wire p_req_ready
);
    typedef logic [63:0] cnt_t;
    cnt_t cyc, n_c1, n_c2, n_c3p, n_c3, n_c4, n_held;
    cnt_t n_c1c2, n_c1c3, n_c1c4, n_c2c3, n_c2c3c4, n_c1c2c3, n_all4, n_all4_ep;
    cnt_t run_all4, max_all4_run, run_c234, max_c234_run;
    logic all4_q;
    bit   printed, persist_said;

    wire c1  = b_fill_valid && !b_fill_ready && b_fill_grant && b_alm_full && !b_pipe_stall;
    wire c2  = p_rsp_valid && !p_rsp_ready;
    wire c3p = p_req_valid && !p_req_ready;
    wire c4  = b_req_valid && !b_req_ready && !b_req_empty;
    wire c3  = c4 && p_req_valid && !p_req_ready;
    wire held = g_raw_valid && !b_fill_valid;
    wire all4 = c1 && c2 && c3 && c4;
    wire c234 = c2 && c3 && c4;

    always_ff @(posedge clk) begin
        if (reset) begin
            cyc <= 0; n_c1 <= 0; n_c2 <= 0; n_c3p <= 0; n_c3 <= 0; n_c4 <= 0; n_held <= 0;
            n_c1c2 <= 0; n_c1c3 <= 0; n_c1c4 <= 0; n_c2c3 <= 0; n_c2c3c4 <= 0; n_c1c2c3 <= 0;
            n_all4 <= 0; n_all4_ep <= 0; run_all4 <= 0; max_all4_run <= 0; run_c234 <= 0; max_c234_run <= 0;
            all4_q <= 1'b0; persist_said <= 1'b0;
        end else begin
            cyc <= cyc + 64'd1;
            if (c1)   n_c1   <= n_c1   + 64'd1;
            if (c2)   n_c2   <= n_c2   + 64'd1;
            if (c3p)  n_c3p  <= n_c3p  + 64'd1;
            if (c3)   n_c3   <= n_c3   + 64'd1;
            if (c4)   n_c4   <= n_c4   + 64'd1;
            if (held) n_held <= n_held + 64'd1;
            if (c1 && c2)        n_c1c2   <= n_c1c2   + 64'd1;
            if (c1 && c3)        n_c1c3   <= n_c1c3   + 64'd1;
            if (c1 && c4)        n_c1c4   <= n_c1c4   + 64'd1;
            if (c2 && c3)        n_c2c3   <= n_c2c3   + 64'd1;
            if (c234)            n_c2c3c4 <= n_c2c3c4 + 64'd1;
            if (c1 && c2 && c3)  n_c1c2c3 <= n_c1c2c3 + 64'd1;
            all4_q <= all4;
            if (all4) begin
                n_all4  <= n_all4 + 64'd1;
                run_all4 <= run_all4 + 64'd1;
                if (run_all4 + 64'd1 > max_all4_run) max_all4_run <= run_all4 + 64'd1;
                if (!all4_q) begin
                    n_all4_ep <= n_all4_ep + 64'd1;
                    if (n_all4_ep < 64'd6)
                        $display("WBMON4_EVT %m all4_episode=%0d starts time=%0t cyc=%0d", n_all4_ep + 64'd1, $time, cyc);
                end
                if (run_all4 == 64'd999 && !persist_said) begin
                    persist_said <= 1'b1;
                    $display("WBMON4_PERSIST %m all four conditions held for 1000 cycles in a row, time=%0t cyc=%0d", $time, cyc);
                end
            end else begin
                run_all4 <= 0;
            end
            if (c234) begin
                run_c234 <= run_c234 + 64'd1;
                if (run_c234 + 64'd1 > max_c234_run) max_c234_run <= run_c234 + 64'd1;
            end else begin
                run_c234 <= 0;
            end
        end
    end

    final begin
        if (!printed) begin
            printed = 1'b1;
            $display("WBMON4 %m cyc=%0d c1=%0d c2=%0d c3p=%0d c3=%0d c4=%0d held=%0d c1c2=%0d c1c3=%0d c1c4=%0d c2c3=%0d c2c3c4=%0d c1c2c3=%0d all4=%0d all4_episodes=%0d max_all4_run=%0d max_c2c3c4_run=%0d",
                     cyc, n_c1, n_c2, n_c3p, n_c3, n_c4, n_held, n_c1c2, n_c1c3, n_c1c4, n_c2c3, n_c2c3c4, n_c1c2c3,
                     n_all4, n_all4_ep, max_all4_run, max_c234_run);
        end
    end
endmodule
