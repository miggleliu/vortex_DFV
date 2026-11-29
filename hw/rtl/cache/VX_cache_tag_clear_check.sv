// Observe stage 0 at the edge that consumes its lookup. The clear mask
// advances with the registered RAM readout and stays with it during stalls.
module VX_cache_tag_clear_check #(
    parameter integer NUM_WAYS = 1,
    parameter integer SET_WIDTH = 1,
    parameter integer WAY_WIDTH = (NUM_WAYS > 1) ? $clog2(NUM_WAYS) : 1,
    parameter bit WRITEBACK = 0,
    parameter bit FATAL_ON_FAILURE = 1
) (
    input wire clk, reset, stall,
    input wire init, flush,
    input wire lookup_valid,
    input wire [SET_WIDTH-1:0] line_idx, line_idx_n,
    input wire [WAY_WIDTH-1:0] evict_way,
    input wire [NUM_WAYS-1:0] tag_matches,
    output integer failures = 0
);
    reg [NUM_WAYS-1:0] pending_clear;

    genvar way;
    for (way = 0; way < NUM_WAYS; way = way + 1) begin : g_clear
        always @(posedge clk) begin
            if (reset)
                pending_clear[way] <= 1'b0;
            else if (!stall)
                pending_clear[way] <= (line_idx == line_idx_n)
                    && (init || (flush && (!WRITEBACK || NUM_WAYS == 1 || evict_way == WAY_WIDTH'(way))));
        end
    end

    // A lookup is a stage-0 request whose hit result is used, including
    // replays. The mask allows unaffected ways to hit.
    always @(posedge clk) begin
        // 10.3 needs a procedural check in place of immediate assert syntax.
        if (!reset && !stall && lookup_valid && pending_clear != '0
            && (tag_matches & pending_clear) !== {NUM_WAYS{1'b0}}) begin
            failures <= failures + 1;
            $display("ASSERTION FAILED: Tag hit after clear: %m set=%0d cleared=%b matches=%b",
                     line_idx, pending_clear, tag_matches);
            if (FATAL_ON_FAILURE) begin
`ifdef __ICARUS__
                // Icarus 10.3 can return success from $fatal.
                $finish_and_return(1);
`else
                $fatal(1, "Lookup hit a cleared cache way");
`endif
            end
        end
    end
endmodule
