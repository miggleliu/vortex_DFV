`timescale 1ns/1ps
`include "VX_cache_define.vh"

module tb_cache_tag_valid_raw;
    localparam CACHE_SIZE = 64;
    localparam LINE_SIZE = 16;
    localparam NUM_BANKS = 1;
    localparam NUM_WAYS = 2;
    localparam WORD_SIZE = 4;
    localparam [`CS_TAG_SEL_BITS-1:0] TAG = 'h12;

    reg clk = 0;
    always #5 clk = ~clk;

    reg reset, init, flush, fill, read;
    reg stall = 0;
    wire [31:0] assertion_failures;
    reg [`CS_LINE_SEL_BITS-1:0] line_idx, line_idx_n;
    wire [NUM_WAYS-1:0] tag_matches;

    VX_cache_tags #(
        .CACHE_SIZE (CACHE_SIZE),
        .LINE_SIZE  (LINE_SIZE),
        .NUM_BANKS  (NUM_BANKS),
        .NUM_WAYS   (NUM_WAYS),
        .WORD_SIZE  (WORD_SIZE),
        .WRITEBACK  (1)
    ) dut (
        .clk, .reset,
        .stall,
        .init, .flush, .fill, .read,
        .write (1'b0),
        .line_idx, .line_idx_n,
        .line_tag (TAG),
        .evict_way (1'b1),
        .tag_matches,
        .evict_dirty (),
        .evict_tag ()
    );

    VX_cache_tag_clear_check #(
        .NUM_WAYS (NUM_WAYS),
        .SET_WIDTH (`CS_LINE_SEL_BITS),
        .WRITEBACK (1),
        .FATAL_ON_FAILURE (0)
    ) clear_check (
        .clk, .reset, .stall, .init, .flush,
        .lookup_valid (read),
        .line_idx, .line_idx_n,
        .evict_way (1'b1),
        .tag_matches,
        .failures (assertion_failures)
    );

    // Drive stage 0 and the look-ahead address before the rising edge.
    task automatic cycle(
        input bit do_reset, do_init, do_flush, do_fill, do_read,
        input bit current_set, next_set
    );
        @(negedge clk);
        {reset, init, flush, fill, read} =
            {do_reset, do_init, do_flush, do_fill, do_read};
        line_idx = current_set;
        line_idx_n = next_set;
    endtask

    task automatic check_hit(input string label, input logic [1:0] expected);
        #1;
        if (tag_matches !== expected)
            $fatal(1, "%s: expected %b, observed %b", label, expected, tag_matches);
        $display("%s: tag_matches=%b", label, tag_matches);
    endtask

    initial begin
        {reset, init, flush, fill, read, line_idx, line_idx_n} = '0;
        cycle(1, 0, 0, 0, 0, 0, 0);
        cycle(0, 1, 0, 0, 0, 0, 1);
        cycle(0, 1, 0, 0, 0, 1, 1);

        cycle(0, 0, 0, 1, 0, 1, 1);
        cycle(0, 0, 0, 0, 1, 1, 1);
        check_hit("Fill followed by a lookup (forwarding control)", 2'b10);
        cycle(0, 0, 0, 0, 1, 1, 1);
        check_hit("Resident line before warm reset", 2'b10);

        cycle(1, 0, 0, 0, 0, 0, 0);
        cycle(0, 1, 0, 0, 0, 0, 1);
        cycle(0, 1, 0, 0, 0, 1, 1);
        cycle(0, 0, 0, 0, 1, 1, 1);
        check_hit("REPRODUCED: false hit after last init clear (correct: 00)", 2'b10);
        cycle(0, 0, 0, 0, 1, 1, 1);
        check_hit("Fresh lookup after init clear", 2'b00);

        cycle(0, 0, 0, 1, 0, 1, 1);
        cycle(0, 0, 1, 0, 0, 1, 1);
        cycle(0, 0, 0, 0, 1, 1, 1);
        check_hit("REPRODUCED: false hit after same-set flush (correct: 00)", 2'b10);
        cycle(0, 0, 0, 0, 1, 1, 1);
        check_hit("Fresh lookup after flush", 2'b00);

        cycle(0, 0, 0, 1, 0, 1, 1);
        cycle(0, 0, 1, 0, 0, 1, 0);
        cycle(0, 0, 0, 0, 1, 0, 0);
        check_hit("Different-set lookup after flush", 2'b00);

        cycle(0, 0, 0, 1, 0, 1, 1);
        cycle(0, 0, 1, 0, 0, 1, 1);
        cycle(0, 0, 0, 0, 1, 1, 1);
        stall = 1;
        repeat (2) @(negedge clk);
        if (assertion_failures !== 32'd2)
            $fatal(1, "Expected two violations before the stalled lookup advances");
        stall = 0;
        check_hit("REPRODUCED: false hit after stalled lookup resumes (correct: 00)", 2'b10);
        cycle(0, 0, 0, 0, 1, 1, 1);
        check_hit("Fresh lookup after stalled lookup", 2'b00);

        if (assertion_failures !== 32'd3)
            $fatal(1, "Expected three violations, observed %0d", assertion_failures);
        $display("PASS: checker flagged all three expected false hits");
        $finish;
    end
endmodule
