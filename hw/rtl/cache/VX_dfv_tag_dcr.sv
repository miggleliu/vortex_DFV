`include "VX_types.vh"

// Host-programmed state persists across GPU warm reset.
module VX_dfv_tag_dcr (
    input wire clk, reset,
    input wire write_valid,
    input wire [`VX_DCR_ADDR_BITS-1:0] write_addr,
    input wire [31:0] write_data,
    output wire [31:0] hold
);
    reg [31:0] armed = 0, random_mask = 0;
    reg [15:0] set_threshold = 16'hf000, release_threshold = 16'd16;
    reg [31:0] set_seed = 32'h12345678, release_seed = 32'h87654321;

    always @(posedge clk) begin
        if (write_valid) begin
            case (write_addr)
                `VX_DCR_BASE_DFV_TAG_HOLD:    armed <= write_data;
                `VX_DCR_BASE_DFV_TAG_ARM:     armed <= armed | write_data;
                `VX_DCR_BASE_DFV_TAG_RELEASE: armed <= armed & ~write_data;
                `VX_DCR_BASE_DFV_TAG_CORE_REQ_ARM:  armed[15:0]  <= write_data[15:0];
                `VX_DCR_BASE_DFV_TAG_LAST_INIT_ARM: armed[31:16] <= write_data[15:0];
                `VX_DCR_BASE_DFV_TAG_RANDOM: random_mask <= write_data;
                `VX_DCR_BASE_DFV_TAG_THRESHOLDS: {release_threshold, set_threshold} <= write_data;
                `VX_DCR_BASE_DFV_TAG_SET_SEED: set_seed <= write_data;
                `VX_DCR_BASE_DFV_TAG_REL_SEED: release_seed <= write_data;
                default:;
            endcase
        end
    end

    // Match the CSR controller's Galois polynomials and release priority.
    // Reload the programmed seeds at warm reset and between random runs.
    reg [63:0] set_lfsr;
    reg [31:0] release_lfsr;
    reg [31:0] active;
    wire [31:0] selected = armed & random_mask;
    wire [31:0] set_events = {{16{set_lfsr[31:16] < set_threshold}},
                              {16{set_lfsr[15:0] < set_threshold}}};

    always @(posedge clk) begin
        if (reset || selected == 0) begin
            set_lfsr <= {set_seed ^ 32'ha5a5a5a5, set_seed};
            // The all-zero Galois state would never advance.
            release_lfsr <= (release_seed == 0) ? 32'd1 : release_seed;
            active <= 0;
        end else begin
            set_lfsr <= (set_lfsr >> 1) ^ (set_lfsr[0] ? 64'hd000000000000001 : 64'd0);
            release_lfsr <= (release_lfsr >> 1) ^ (release_lfsr[0] ? 32'hb4000001 : 32'd0);
            if (release_lfsr[15:0] >= release_threshold)
                active <= 0;
            else
                active <= selected & (active | set_events);
        end
    end

    assign hold = armed & (~random_mask | active);
endmodule
