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
module wbstress_all4_mon #(
    // Parameters of the VX_cache this monitor is bound to (passed by wbstress_all4_bind.sv); printed as WBMONCFG
    parameter P_NUM_REQS = 0, P_MEM_PORTS = 0, P_CACHE_SIZE = 0, P_LINE_SIZE = 0, P_NUM_BANKS = 0, P_NUM_WAYS = 0,
    parameter P_WORD_SIZE = 0, P_CRSQ_SIZE = 0, P_MSHR_SIZE = 0, P_MRSQ_SIZE = 0, P_MREQ_SIZE = 0, P_WRITEBACK = 0
) (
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
    input wire p_req_ready,
    input wire p_req_rw,
    input wire [63:0] p_req_tag,
    input wire [63:0] p_rsp_tag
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
    // With a DFV fill gate armed, C1 is invisible while the gate holds the fill (the bank sees no valid), so all4 flickers
    // even in a permanent freeze. all4h counts a cycle as frozen if C2, C3, C4 hold and the fill is either refused at
    // the watermark (C1) or held at the gate: it is the persistence measure to use for gated runs.
    wire all4h = (c1 || held) && c2 && c3 && c4;
    cnt_t run_all4h, max_all4h_run, n_all4h;
    bit   persist_h_said;

    // Read latency at memory port 0: from the cycle a read is accepted (req_valid & req_ready & ~rw) to the cycle
    // its response is taken (rsp_valid & rsp_ready), matched by tag. It therefore includes any time the response
    // sits refused (C2). Writes get no response and are not tracked. Bins: <=16 <=32 <=64 <=128 <=256 <=512 >512.
    // Fixed-size table indexed by the low tag bits (no associative array: the earlier associative-array version aborted the WBMON build at startup with
    // "free(): invalid pointer", cause not isolated). The full tag is stored and compared, so an index
    // collision is counted as "unmatched" and never gives a wrong latency.
    localparam LAT_N = 256;
    cnt_t              lat_cyc   [LAT_N];
    logic [63:0]       lat_tag   [LAT_N];
    logic [LAT_N-1:0]  lat_valid;
    cnt_t lat_n, lat_sum, lat_min, lat_max, lat_unmatched;
    cnt_t lat_bin [7];
    wire  rd_fire  = p_req_valid && p_req_ready && !p_req_rw;
    wire  rsp_fire = p_rsp_valid && p_rsp_ready;
    wire [7:0] lat_wi = p_req_tag[7:0];
    wire [7:0] lat_ri = p_rsp_tag[7:0];
    wire       lat_hit = lat_valid[lat_ri] && (lat_tag[lat_ri] == p_rsp_tag);
    wire cnt_t lat_now = cyc - lat_cyc[lat_ri];

    always_ff @(posedge clk) begin
        if (reset) begin
            lat_valid <= '0;
            lat_n <= 0; lat_sum <= 0; lat_min <= 64'hFFFF_FFFF_FFFF_FFFF; lat_max <= 0; lat_unmatched <= 0;
            for (int i = 0; i < 7; i++) lat_bin[i] <= 0;
        end else begin
            if (rd_fire) begin
                lat_valid[lat_wi] <= 1'b1;
                lat_tag[lat_wi]   <= p_req_tag;
                lat_cyc[lat_wi]   <= cyc;
            end
            if (rsp_fire) begin
                if (lat_hit && !(rd_fire && lat_wi == lat_ri)) begin
                    lat_valid[lat_ri] <= 1'b0;
                    lat_n <= lat_n + 64'd1; lat_sum <= lat_sum + lat_now;
                    if (lat_now < lat_min) lat_min <= lat_now;
                    if (lat_now > lat_max) lat_max <= lat_now;
                    if      (lat_now <= 16)  lat_bin[0] <= lat_bin[0] + 64'd1;
                    else if (lat_now <= 32)  lat_bin[1] <= lat_bin[1] + 64'd1;
                    else if (lat_now <= 64)  lat_bin[2] <= lat_bin[2] + 64'd1;
                    else if (lat_now <= 128) lat_bin[3] <= lat_bin[3] + 64'd1;
                    else if (lat_now <= 256) lat_bin[4] <= lat_bin[4] + 64'd1;
                    else if (lat_now <= 512) lat_bin[5] <= lat_bin[5] + 64'd1;
                    else                     lat_bin[6] <= lat_bin[6] + 64'd1;
                end else begin
                    lat_unmatched <= lat_unmatched + 64'd1;
                end
            end
        end
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            cyc <= 0; n_c1 <= 0; n_c2 <= 0; n_c3p <= 0; n_c3 <= 0; n_c4 <= 0; n_held <= 0;
            n_c1c2 <= 0; n_c1c3 <= 0; n_c1c4 <= 0; n_c2c3 <= 0; n_c2c3c4 <= 0; n_c1c2c3 <= 0;
            n_all4 <= 0; n_all4_ep <= 0; run_all4 <= 0; max_all4_run <= 0; run_c234 <= 0; max_c234_run <= 0;
            all4_q <= 1'b0; persist_said <= 1'b0;
            run_all4h <= 0; max_all4h_run <= 0; n_all4h <= 0; persist_h_said <= 1'b0;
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
            if (all4h) begin
                n_all4h <= n_all4h + 64'd1;
                run_all4h <= run_all4h + 64'd1;
                if (run_all4h + 64'd1 > max_all4h_run) max_all4h_run <= run_all4h + 64'd1;
                if (run_all4h == 64'd999 && !persist_h_said) begin
                    persist_h_said <= 1'b1;
                    $display("WBMON4_PERSISTH %m C2,C3,C4 and (C1 or fill held at the gate) held for 1000 cycles in a row, time=%0t cyc=%0d", $time, cyc);
                end
            end else begin
                run_all4h <= 0;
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
            $display("WBMON4H %m all4h_cycles=%0d max_all4h_run=%0d", n_all4h, max_all4h_run);
            $display("WBMONCFG %m reqs=%0d mem_ports=%0d cache=%0dB line=%0dB banks=%0d ways=%0d word=%0dB crsq=%0d mshr=%0d mrsq=%0d mreq=%0d writeback=%0d",
                     P_NUM_REQS, P_MEM_PORTS, P_CACHE_SIZE, P_LINE_SIZE, P_NUM_BANKS, P_NUM_WAYS, P_WORD_SIZE,
                     P_CRSQ_SIZE, P_MSHR_SIZE, P_MRSQ_SIZE, P_MREQ_SIZE, P_WRITEBACK);
            $display("WBMONLAT %m reads=%0d unmatched=%0d min=%0d avg=%0d max=%0d le16=%0d le32=%0d le64=%0d le128=%0d le256=%0d le512=%0d gt512=%0d",
                     lat_n, lat_unmatched, (lat_n == 0) ? 64'd0 : lat_min, (lat_n == 0) ? 64'd0 : lat_sum / lat_n, lat_max,
                     lat_bin[0], lat_bin[1], lat_bin[2], lat_bin[3], lat_bin[4], lat_bin[5], lat_bin[6]);
        end
    end
endmodule
