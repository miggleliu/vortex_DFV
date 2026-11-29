`timescale 1ns/1ps

`include "VX_types.vh"

module tb_cache_bank_tag_hold;
    // One bank, four sets, one way. Line address 7 has tag 1 and set 3.
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;
    reg req_valid = 0, rsp_valid = 0;
    reg write_valid = 0;
    reg [11:0] write_addr;
    reg [31:0] write_data;
    wire [31:0] hold;
    wire dfv_enable;
    wire [31:0] csr_readback;
    reg csr_write = 0, csr_value = 0;
    tag_test_control global_control (
        .clk(clk), .reset(reset), .write_valid(write_valid), .write_addr(write_addr),
        .write_data(write_data), .csr_write(csr_write), .csr_value(csr_value),
        .dfv_enable(dfv_enable), .csr_readback(csr_readback)
    );
    VX_dfv_tag_dcr control (.clk(clk), .reset(reset), .write_valid(write_valid), .write_addr(write_addr),
                            .write_data(write_data), .hold(hold));

    // Called on a falling edge. The command takes effect on the next rising edge.
    task automatic command(input [11:0] addr, input [31:0] mask);
        write_addr = addr;
        write_data = mask;
        write_valid = 1;
        @(negedge clk);
        write_valid = 0;
    endtask
    reg [1:0] rsp_tag;
    wire req_ready, mem_req_valid, mem_rsp_ready, core_rsp_valid;
    wire [1:0] mem_req_tag;
    wire [31:0] core_rsp_data;
    localparam [31:0] WORD = 32'h1234abcd;
    VX_cache_bank #(
        .CACHE_SIZE(64), .LINE_SIZE(16), .NUM_WAYS(1), .WORD_SIZE(4),
        .WRITEBACK(1), .MSHR_SIZE(4), .MREQ_SIZE(4), .CRSQ_SIZE(2),
        .TAG_WIDTH(2), .MEM_TAG_WIDTH(2)
    ) bank (
        .clk(clk), .reset(reset), .dfv_enable(dfv_enable), .dfv_hold_core_req(hold[0]),
        .dfv_hold_last_init(hold[16]), .core_req_valid(req_valid),
        .core_req_addr(28'd7), .core_req_rw(1'b0), .core_req_wsel(2'b0),
        .core_req_byteen(4'hf), .core_req_data(32'b0), .core_req_tag(2'b0),
        .core_req_idx(1'b0), .core_req_flags(3'b0), .core_req_ready(req_ready),
        .core_rsp_ready(1'b1), .core_rsp_valid(core_rsp_valid), .core_rsp_data(core_rsp_data),
        .mem_req_valid(mem_req_valid), .mem_req_tag(mem_req_tag), .mem_req_ready(1'b1),
        .mem_rsp_valid(rsp_valid), .mem_rsp_tag(rsp_tag), .mem_rsp_data({4{WORD}}),
        .mem_rsp_ready(mem_rsp_ready), .flush_begin(1'b0), .flush_uuid('0)
    );

    initial begin
        repeat (200) @(posedge clk);
        $fatal(1, "Bank timeout");
    end

    reg late, random_mode;
    reg [31:0] release_seed;
    integer expected_wait, held_cycles;
    integer i;
    initial begin
        late = $test$plusargs("late");
        random_mode = $value$plusargs("seed=%h", release_seed);
        if (random_mode && !$value$plusargs("wait=%d", expected_wait))
            $fatal(1, "Specify expected final-init hold duration");
        repeat (3) @(negedge clk);
        // Armed gates must pass both the final init and the preload request
        // while the shared enable is zero.
        command(`VX_DCR_BASE_DFV_TAG_ARM, 32'h00010001);
        if (dfv_enable !== 0 || csr_readback !== 0) $fatal(1, "DFV should default to off");
        if ($test$plusargs("none")) begin
            // Start with both armed so a missing zero write is visible.
            command(`VX_DCR_BASE_DFV_TAG_CORE_REQ_ARM, 0);
            if (hold !== 32'h00010000) $fatal(1, "Clearing core gate changed init selection");
            command(`VX_DCR_BASE_DFV_TAG_CORE_REQ_ARM, 1);
            command(`VX_DCR_BASE_DFV_TAG_LAST_INIT_ARM, 0);
            if (hold !== 32'h00000001) $fatal(1, "Clearing init gate changed core selection");
            command(`VX_DCR_BASE_DFV_TAG_CORE_REQ_ARM, 0);
            command(`VX_DCR_BASE_DFV_CTRL, 1);
            @(negedge clk);
            reset = 0;
            req_valid = 1;
            for (i = 0; i < 4; i = i + 1) begin
                @(posedge clk);
                if (dfv_enable !== 1 || hold !== 0 || bank.init_fire !== 1 || bank.flush_sel !== i[1:0])
                    $fatal(1, "Disarmed gates delayed init at set %0d", i);
            end
            @(posedge clk);
            if (bank.core_req_fire !== 1) $fatal(1, "Disarmed core gate delayed the request");
            $display("PASS: none, both gates disarmed with global DFV enabled");
            $finish;
        end
        reset = 0;
        // Populate the target through a real read miss, memory fill and replay.
        repeat (8) @(negedge clk);
        req_valid = 1;
        do @(posedge clk); while (req_ready !== 1'b1);
        @(negedge clk);
        req_valid = 0;
        do @(posedge clk); while (mem_req_valid !== 1'b1);
        rsp_tag = mem_req_tag;
        @(negedge clk);
        rsp_valid = 1;
        do @(posedge clk); while (mem_rsp_ready !== 1'b1);
        @(negedge clk);
        rsp_valid = 0;
        do @(posedge clk); while (core_rsp_valid !== 1'b1);
        if (core_rsp_data !== WORD) $fatal(1, "Preload failed");

        @(negedge clk);
        command(`VX_DCR_BASE_DFV_TAG_RELEASE, 32'h00010001);
        csr_write = 1;
        csr_value = 1;
        @(negedge clk);
        csr_write = 0;
        if (dfv_enable !== 1 || csr_readback !== 1) $fatal(1, "CSR enable failed");
        command(`VX_DCR_BASE_DFV_CTRL, 0);
        @(negedge clk);
        if (dfv_enable !== 0 || csr_readback !== 0) $fatal(1, "DCR disable failed");
        csr_value = 0;
        command(`VX_DCR_BASE_DFV_CTRL, 1);
        // Local CSR writes can clear a live DCR enable. On a coincident
        // decoded DCR and CSR write, DCR wins.
        csr_write = 1;
        @(negedge clk);
        if (dfv_enable !== 1 || csr_readback !== 1) $fatal(1, "DCR enable/readback failed");
        @(negedge clk);
        csr_write = 0;
        if (dfv_enable !== 0 || csr_readback !== 0) $fatal(1, "CSR disable failed");
        if (random_mode) begin
            command(`VX_DCR_BASE_DFV_TAG_SET_SEED, 32'h00110022);
            command(`VX_DCR_BASE_DFV_TAG_REL_SEED, release_seed);
            command(`VX_DCR_BASE_DFV_TAG_THRESHOLDS, 32'h80008000);
            command(`VX_DCR_BASE_DFV_TAG_RANDOM, 32'h00010001);
        end
        command(`VX_DCR_BASE_DFV_TAG_LAST_INIT_ARM, 1);
        command(`VX_DCR_BASE_DFV_TAG_CORE_REQ_ARM, 1);
        if (!random_mode && hold !== 32'h00010001) $fatal(1, "Arm lost a previous selection");
        reset = 1;
        repeat (3) @(negedge clk);
        if (dfv_enable !== 1 || csr_readback !== 1) $fatal(1, "Warm reset lost the DCR enable");
        reset = 0;
        req_valid = 1;
        // Sets 0..2 issue even with the final-init gate closed.
        for (i = 0; i < 3; i = i + 1) begin
            @(posedge clk);
            if (bank.init_fire !== 1'b1 || bank.flush_sel !== i[1:0])
                $fatal(1, "Missing init for set %0d", i);
        end
        if (random_mode) begin
            // No post-reset DCR writes. Observe the two gates until the shared release.
            @(negedge clk);
            held_cycles = 0;
            while (bank.init_fire === 1'b0) begin
                if (hold !== 32'h00010001 || bank.init_valid !== 1'b1 ||
                    bank.flush_sel !== 2'd3 || req_ready !== 1'b0)
                    $fatal(1, "Incorrect random hold");
                held_cycles = held_cycles + 1;
                @(negedge clk);
            end
            if (held_cycles !== expected_wait || hold !== 0)
                $fatal(1, "Unexpected release: held=%0d expected=%0d", held_cycles, expected_wait);
        end else begin
            repeat (3) begin
                @(posedge clk);
                if (bank.init_valid !== 1'b1 || bank.flush_sel !== 2'd3
                    || bank.init_fire !== 1'b0 || req_ready !== 1'b0)
                    $fatal(1, "Final init did not stay pending");
            end

            @(negedge clk);
            command(`VX_DCR_BASE_DFV_TAG_RELEASE, late ? 32'h00010000 : 32'h00010001);
        end
        @(posedge clk);
        if (bank.init_fire !== 1'b1 || req_ready !== 1'b0)
            $fatal(1, "Final init release failed");
        @(negedge clk);
        if (late) begin
            write_addr = `VX_DCR_BASE_DFV_TAG_RELEASE;
            write_data = 32'h00000001;
            write_valid = 1;
        end
        @(posedge clk);
        if (bank.do_init_st0 !== 1'b1 || bank.line_idx_st0 !== 2'd3
            || bank.init_fire !== 1'b0 || bank.core_req_fire !== !late
            || bank.line_idx_sel !== 2'd3)
            $fatal(1, "Unexpected collision timing");
        if (late) begin
            @(negedge clk);
            write_valid = 0;
            @(posedge clk);
            if (bank.core_req_fire !== 1'b1 || bank.do_init_st0 !== 1'b0)
                $fatal(1, "Delayed request did not transfer after clear");
        end
        @(negedge clk);
        req_valid = 0;
        #1;
        if (bank.do_read_st0 !== 1'b1 || bank.tag_matches_st0 !== !late)
            $fatal(1, "Unexpected tag result: late=%b hit=%b", late, bank.tag_matches_st0);
        if (random_mode)
            $display("DCR LFSR release seed=%h final-init hold=%0d clocks", release_seed, held_cycles);
        @(posedge clk); // let the bank checker sample the consuming edge
        #1;
        if (!late) $fatal(1, "False hit escaped the bank checker");
        $display("PASS: late=1 tag_matches=0");
        $finish;
    end
endmodule
