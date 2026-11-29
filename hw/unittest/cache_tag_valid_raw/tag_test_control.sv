// Connect the bank test to the production DCR decoder and CSR enable register.
`include "VX_define.vh"
module tag_test_control import VX_gpu_pkg::*; (
    input wire clk, reset, write_valid,
    input wire [11:0] write_addr,
    input wire [31:0] write_data,
    input wire csr_write, csr_value,
    output wire dfv_enable,
    output wire [`XLEN-1:0] csr_readback
);
    VX_dcr_bus_if bus();
    assign {bus.write_valid, bus.write_addr, bus.write_data} = {write_valid, write_addr, write_data};
    base_dcrs_t base_dcrs;
    VX_dcr_data dcr (.clk(clk), .reset(reset), .dcr_bus_if(bus), .base_dcrs(base_dcrs));

    VX_commit_csr_if commit_if();
    assign commit_if.instret = '0;
    VX_csr_data csr (
        .clk(clk), .reset(reset), .base_dcrs(base_dcrs), .commit_csr_if(commit_if),
        .cycles('0), .active_warps('0), .thread_masks('0),
        .read_enable(1'b1), .read_uuid('0), .read_wid('0), .read_addr(12'h7c0),
        .read_data_rw(csr_readback),
        .write_enable(csr_write), .write_ready(1'b1), .write_uuid('0), .write_wid('0),
        .write_addr(12'h7c0), .write_data(`XLEN'(csr_value)), .dfv_enable(dfv_enable)
    );
endmodule
