// COPY of tb_sw_like_mem.sv: core read-data refusal REPLACED by the DFV D$ fill-response gate (0x7c6/0x7cc),
// armed/released by the same dual-LFSR logic as VX_csr_data.sv (emulated here because the CSR block is not part of
// the unit test). The DUT is VX_cache_top_dfv.sv, a test-local copy of VX_cache_top with the DFV ports exposed.
// Plusargs: +gate_en=1 +gate_set=1024 (set when lfsr1[47:32] < set) +gate_rel=65280 (release when lfsr2[15:0] >= rel)
//           +gate_mask=15 (banks whose fills are gated; 0xE = banks 1..3). Defaults give ~64 cycles open, ~256 closed.
// COPY of tb_fill_refusal_deadlock.sv: memory pauses removed, memory latency drawn from the distribution
// measured on the software workload (see WBMONLAT) instead of uniform 20..120. Everything else is unchanged.
// Baseline test for the write-back cache-bank fill-refusal deadlock described in
// "A Deadlock on the Fill Path of the Vortex Write-Back Cache Bank" (Nicolici, 2026-11-30).
//
// DUT (unmodified RTL; every DFV input is tied off inside VX_cache_top):
//   VX_cache_top   write-back L1D, 4 banks, 8 core channels, 16 MSHR, 16-entry bank request FIFO
//   VX_axi_adapter in-order, one request at a time (report: AXI converter)
//   VX_elastic_buffer (2 entries) on the fill path (report: socket response buffer)
// Testbench-side models (protocol compliant; they only use the waits AXI allows):
//   memory shell   accepts an AR only while fewer than +maxrd (4) reads are outstanding;
//                  has no read-data buffer: a read ends only when the GPU takes its last beat
//   memory model   in-order, answers a read 20..120 cycles after its address, may pause its
//                  answers (0.2%/cycle for 1..400 cycles, only while offering nothing)
//   traffic        report Section 7.1: two cores x 4 channels, 60% request rate per free slot,
//                  random word in a window of 8192 lines (16x cache capacity); core 0 half stores,
//                  90% of its stores to bank 0, loads to every bank; core 1 only loads to banks 1..3;
//                  each channel refuses read data with probability 0.5%/cycle for 1..300 cycles
//
// Verdicts (printed as RESULT/PASS/FAIL lines):
//   DEADLOCK  no progress for +noprog cycles while C1..C4 hold on one bank, and the state stays
//             frozen for +persist more cycles with the testbench fully ready
//   COMPLETE  traffic stops after +traffic cycles and every request drains
//
// Plusargs: +seed=N +traffic=N +maxrd=N +noprog=N +persist=N +loads_only=1 +expect=deadlock|complete
//           +maxcycles=N

`include "VX_define.vh"
`include "VX_cache_define.vh"

module fill_refusal_tb import VX_gpu_pkg::*; #(
    parameter MRSQ_SIZE = 4          // socket default DCACHE_MRSQ_SIZE
) (
    input  wire clk,
    input  wire reset,
    output reg  done,
    output reg  fail
);
    // ---------------------------------------------------------------- config
    localparam NUM_REQS   = 8;       // two cores x four channels (report Section 7.2)
    localparam NUM_BANKS  = 4;
    localparam NUM_WAYS   = 4;
    localparam LINE_SIZE  = 64;
    localparam WORD_SIZE  = 16;
    localparam CACHE_SIZE = 16384;   // 256 lines; the 8192-line window is 32x this
    localparam MSHR_SIZE  = 16;
    localparam MREQ_SIZE  = 16;      // write-back: MREQ_SIZE = MSHR_SIZE (VX_socket.sv)
    localparam CRSQ_SIZE  = 2;
    localparam TAG_WIDTH  = 32;
    localparam MEM_PORTS  = 1;
    localparam MEM_TAG_WIDTH = `CACHE_MEM_TAG_WIDTH(MSHR_SIZE, NUM_BANKS, MEM_PORTS, UUID_WIDTH);
    localparam WORD_ADDR_W = `MEM_ADDR_WIDTH - `CLOG2(WORD_SIZE);
    localparam MEM_ADDR_W  = `MEM_ADDR_WIDTH - `CLOG2(LINE_SIZE);
    localparam LINE_W      = LINE_SIZE * 8;
    localparam WORD_W      = WORD_SIZE * 8;
    localparam WINDOW_LINES= 8192;
    localparam MEMLINES    = WINDOW_LINES;
    localparam SLOTS       = 8;                         // outstanding loads per channel
    localparam RQ_DEPTH    = 256;

    // --------------------------------------------------------------- plusargs
    integer seed, traffic, maxrd, noprog, persist, maxcycles, loads_only;
    reg     expect_deadlock;
    initial begin
        string s;
        if (!$value$plusargs("seed=%d", seed))           seed = 1;
        if (!$value$plusargs("traffic=%d", traffic))     traffic = 600000;
        if (!$value$plusargs("maxrd=%d", maxrd))         maxrd = 4;
        if (!$value$plusargs("noprog=%d", noprog))       noprog = 5000;
        if (!$value$plusargs("persist=%d", persist))     persist = 5000;
        if (!$value$plusargs("maxcycles=%d", maxcycles)) maxcycles = 2000000;
        if (!$value$plusargs("loads_only=%d", loads_only)) loads_only = 0;
        expect_deadlock = 1'b1;
        if ($value$plusargs("expect=%s", s)) expect_deadlock = (s == "deadlock");
    end

    // ------------------------------------------------------------ DUT wires
    logic                     core_req_valid [NUM_REQS];
    logic                     core_req_rw    [NUM_REQS];
    logic [WORD_SIZE-1:0]     core_req_byteen[NUM_REQS];
    logic [WORD_ADDR_W-1:0]   core_req_addr  [NUM_REQS];
    logic [MEM_FLAGS_WIDTH-1:0] core_req_flags [NUM_REQS];
    logic [WORD_W-1:0]        core_req_data  [NUM_REQS];
    logic [TAG_WIDTH-1:0]     core_req_tag   [NUM_REQS];
    wire                      core_req_ready [NUM_REQS];
    wire                      core_rsp_valid [NUM_REQS];
    wire  [WORD_W-1:0]        core_rsp_data  [NUM_REQS];
    wire  [TAG_WIDTH-1:0]     core_rsp_tag   [NUM_REQS];
    logic                     core_rsp_ready [NUM_REQS];

    wire                      mem_req_valid [MEM_PORTS];
    wire                      mem_req_rw    [MEM_PORTS];
    wire [LINE_SIZE-1:0]      mem_req_byteen[MEM_PORTS];
    wire [MEM_ADDR_W-1:0]     mem_req_addr  [MEM_PORTS];
    wire [LINE_W-1:0]         mem_req_data  [MEM_PORTS];
    wire [MEM_TAG_WIDTH-1:0]  mem_req_tag   [MEM_PORTS];
    wire                      mem_req_ready [MEM_PORTS];
    wire                      mem_rsp_valid [MEM_PORTS];
    wire [LINE_W-1:0]         mem_rsp_data  [MEM_PORTS];
    wire [MEM_TAG_WIDTH-1:0]  mem_rsp_tag   [MEM_PORTS];
    wire                      mem_rsp_ready [MEM_PORTS];

    // DFV fill-response gate control (emulates VX_csr_data.sv: LFSR1 sets, LFSR2 releases)
    integer gate_en, gate_set, gate_rel, gate_mask;
    initial begin
        if (!$value$plusargs("gate_en=%d", gate_en))     gate_en = 1;
        if (!$value$plusargs("gate_set=%d", gate_set))   gate_set = 1024;
        if (!$value$plusargs("gate_rel=%d", gate_rel))   gate_rel = 65280;
        if (!$value$plusargs("gate_mask=%d", gate_mask)) gate_mask = 15;
    end
    reg [63:0] g_lfsr1;
    reg [31:0] g_lfsr2;
    reg        g_active;
    wire       dfv_stall_w;

    VX_cache_top_dfv #(
        .INSTANCE_ID ("fr"),
        .NUM_REQS    (NUM_REQS),
        .MEM_PORTS   (MEM_PORTS),
        .CACHE_SIZE  (CACHE_SIZE),
        .LINE_SIZE   (LINE_SIZE),
        .NUM_BANKS   (NUM_BANKS),
        .NUM_WAYS    (NUM_WAYS),
        .WORD_SIZE   (WORD_SIZE),
        .CRSQ_SIZE   (CRSQ_SIZE),
        .MSHR_SIZE   (MSHR_SIZE),
        .MRSQ_SIZE   (MRSQ_SIZE),
        .MREQ_SIZE   (MREQ_SIZE),
        .WRITE_ENABLE(1),
        .WRITEBACK   (1),
        .DIRTY_BYTES (1),
        .TAG_WIDTH   (TAG_WIDTH),
        .CORE_OUT_BUF(3),
        .MEM_OUT_BUF (2),
        .MEM_TAG_WIDTH (MEM_TAG_WIDTH)
    ) dut (
        .clk(clk), .reset(reset),
        .dfv_enable_in(gate_en != 0), .dfv_stall_dcache_fill_rsp_in(dfv_stall_w), .dfv_fill_bank_mask_in(16'(gate_mask)),
        .core_req_valid(core_req_valid), .core_req_rw(core_req_rw),
        .core_req_byteen(core_req_byteen), .core_req_addr(core_req_addr),
        .core_req_flags(core_req_flags), .core_req_data(core_req_data),
        .core_req_tag(core_req_tag), .core_req_ready(core_req_ready),
        .core_rsp_valid(core_rsp_valid), .core_rsp_data(core_rsp_data),
        .core_rsp_tag(core_rsp_tag), .core_rsp_ready(core_rsp_ready),
        .mem_req_valid(mem_req_valid), .mem_req_rw(mem_req_rw),
        .mem_req_byteen(mem_req_byteen), .mem_req_addr(mem_req_addr),
        .mem_req_data(mem_req_data), .mem_req_tag(mem_req_tag),
        .mem_req_ready(mem_req_ready),
        .mem_rsp_valid(mem_rsp_valid), .mem_rsp_data(mem_rsp_data),
        .mem_rsp_tag(mem_rsp_tag), .mem_rsp_ready(mem_rsp_ready)
    );

    // ------------------------------------------------------- AXI adapter
    wire        awvalid [1]; wire        awready [1];
    wire [`MEM_ADDR_WIDTH-1:0] awaddr [1]; wire [MEM_TAG_WIDTH-1:0] awid [1];
    wire [7:0]  awlen [1];   wire [2:0]  awsize [1];  wire [1:0] awburst [1];
    wire [1:0]  awlock [1];  wire [3:0]  awcache [1]; wire [2:0] awprot [1];
    wire [3:0]  awqos [1];   wire [3:0]  awregion [1];
    wire        wvalid [1];  wire        wready [1];
    wire [LINE_W-1:0] wdata [1]; wire [LINE_SIZE-1:0] wstrb [1]; wire wlast [1];
    logic       bvalid [1];  wire        bready [1];
    logic [MEM_TAG_WIDTH-1:0] bid [1];   wire [1:0] bresp [1];
    wire        arvalid [1]; wire        arready [1];
    wire [`MEM_ADDR_WIDTH-1:0] araddr [1]; wire [MEM_TAG_WIDTH-1:0] arid [1];
    wire [7:0]  arlen [1];   wire [2:0]  arsize [1];  wire [1:0] arburst [1];
    wire [1:0]  arlock [1];  wire [3:0]  arcache [1]; wire [2:0] arprot [1];
    wire [3:0]  arqos [1];   wire [3:0]  arregion [1];
    wire        rvalid [1];  wire        rready [1];
    wire [LINE_W-1:0] rdata [1]; wire rlast [1];
    wire [MEM_TAG_WIDTH-1:0] rid [1]; wire [1:0] rresp [1];

    // adapter-side fill path, before the socket response buffer
    wire                     ad_rsp_valid [1];
    wire [LINE_W-1:0]        ad_rsp_data  [1];
    wire [MEM_TAG_WIDTH-1:0] ad_rsp_tag   [1];
    wire                     ad_rsp_ready [1];

    VX_axi_adapter #(
        .DATA_WIDTH     (LINE_W),
        .ADDR_WIDTH_IN  (MEM_ADDR_W),
        .ADDR_WIDTH_OUT (`MEM_ADDR_WIDTH),
        .TAG_WIDTH_IN   (MEM_TAG_WIDTH),
        .TAG_WIDTH_OUT  (MEM_TAG_WIDTH),
        .NUM_PORTS_IN   (MEM_PORTS),
        .NUM_BANKS_OUT  (1),
        .REQ_OUT_BUF    (0),
        .RSP_OUT_BUF    (0)
    ) axi_adapter (
        .clk(clk), .reset(reset),
        .mem_req_valid(mem_req_valid), .mem_req_rw(mem_req_rw),
        .mem_req_byteen(mem_req_byteen), .mem_req_addr(mem_req_addr),
        .mem_req_data(mem_req_data), .mem_req_tag(mem_req_tag),
        .mem_req_ready(mem_req_ready),
        .mem_rsp_valid(ad_rsp_valid), .mem_rsp_data(ad_rsp_data),
        .mem_rsp_tag(ad_rsp_tag), .mem_rsp_ready(ad_rsp_ready),
        .m_axi_awvalid(awvalid), .m_axi_awready(awready), .m_axi_awaddr(awaddr),
        .m_axi_awid(awid), .m_axi_awlen(awlen), .m_axi_awsize(awsize),
        .m_axi_awburst(awburst), .m_axi_awlock(awlock), .m_axi_awcache(awcache),
        .m_axi_awprot(awprot), .m_axi_awqos(awqos), .m_axi_awregion(awregion),
        .m_axi_wvalid(wvalid), .m_axi_wready(wready), .m_axi_wdata(wdata),
        .m_axi_wstrb(wstrb), .m_axi_wlast(wlast),
        .m_axi_bvalid(bvalid), .m_axi_bready(bready), .m_axi_bid(bid), .m_axi_bresp(bresp),
        .m_axi_arvalid(arvalid), .m_axi_arready(arready), .m_axi_araddr(araddr),
        .m_axi_arid(arid), .m_axi_arlen(arlen), .m_axi_arsize(arsize),
        .m_axi_arburst(arburst), .m_axi_arlock(arlock), .m_axi_arcache(arcache),
        .m_axi_arprot(arprot), .m_axi_arqos(arqos), .m_axi_arregion(arregion),
        .m_axi_rvalid(rvalid), .m_axi_rready(rready), .m_axi_rdata(rdata),
        .m_axi_rlast(rlast), .m_axi_rid(rid), .m_axi_rresp(rresp)
    );
    assign bresp[0] = 2'b00;
    `UNUSED_VAR ({awlen[0], awsize[0], awburst[0], awlock[0], awcache[0], awprot[0], awqos[0], awregion[0], wlast[0]})
    `UNUSED_VAR ({arlen[0], arsize[0], arburst[0], arlock[0], arcache[0], arprot[0], arqos[0], arregion[0]})
    `UNUSED_VAR (bready[0])

    // Socket response buffer: 2 entries between the AXI converter and the cache
    // (VX_socket.sv, RSP_OUT_BUF = 3 gives the data cache's response buffer 2 entries).
    VX_elastic_buffer #(
        .DATAW (LINE_W + MEM_TAG_WIDTH),
        .SIZE  (2)
    ) socket_rsp_buf (
        .clk       (clk),
        .reset     (reset),
        .valid_in  (ad_rsp_valid[0]),
        .data_in   ({ad_rsp_data[0], ad_rsp_tag[0]}),
        .ready_in  (ad_rsp_ready[0]),
        .valid_out (mem_rsp_valid[0]),
        .data_out  ({mem_rsp_data[0], mem_rsp_tag[0]}),
        .ready_out (mem_rsp_ready[0])
    );

    // --------------------------------------------- PRNG (xorshift32, seeded)
    function automatic logic [31:0] xs(input logic [31:0] x);
        logic [31:0] y;
        y = x ^ (x << 13);
        y = y ^ (y >> 17);
        y = y ^ (y << 5);
        xs = y;
    endfunction

    // --------------------------------------------- AXI shell + memory model
    // Shell: arready is the ONLY read-side back-pressure the testbench applies
    // besides the memory's bounded pauses; the shell holds no read data.
    logic [LINE_W-1:0]        mem  [0:MEMLINES-1];
    logic [LINE_W-1:0]        rq_data [0:RQ_DEPTH-1];
    logic [MEM_TAG_WIDTH-1:0] rq_id   [0:RQ_DEPTH-1];
    longint                   rq_due  [0:RQ_DEPTH-1];
    integer rq_head, rq_tail;
    integer outstanding_rd;           // AR accepted, last R beat not yet taken
    longint cyc;
    logic [31:0] mrng;
    integer      mem_pause;           // memory answers paused for this many more cycles
    longint      last_due;
    reg          deadlock;            // set when a freeze is detected: the TB then stops starting new stalls

    function automatic logic [LINE_W-1:0] init_line(input integer line);
        for (int w = 0; w < LINE_SIZE/4; w++)
            init_line[w*32 +: 32] = 32'(line) * 32'h9E3779B1 + 32'(w) * 32'h85EBCA6B + 32'h1;
    endfunction
    initial begin
        for (int i = 0; i < MEMLINES; i++) mem[i] = init_line(i);
    end

    wire rq_nonempty = (rq_head != rq_tail);
    wire rq_due_now  = rq_nonempty && (cyc >= rq_due[rq_head % RQ_DEPTH]);
    // The answer is offered as soon as it is due, unless the memory is inside a pause that
    // began while it offered nothing; an offered answer is never withdrawn (AXI rule).
    reg  r_offered_prev;
    assign arready[0] = (outstanding_rd < maxrd);
    assign rvalid[0]  = rq_due_now && (mem_pause == 0 || r_offered_prev);
    assign rdata[0]   = rq_data[rq_head % RQ_DEPTH];
    assign rid[0]     = rq_id[rq_head % RQ_DEPTH];
    assign rlast[0]   = 1'b1;
    assign rresp[0]   = 2'b00;
    assign awready[0] = 1'b1;
    assign wready[0]  = 1'b1;

    wire [12:0] ar_line = 13'(araddr[0] >> `CLOG2(LINE_SIZE));
    wire [12:0] aw_line = 13'(awaddr[0] >> `CLOG2(LINE_SIZE));
    wire ar_fire = arvalid[0] && arready[0];
    wire r_fire  = rvalid[0] && rready[0];
    wire aw_fire = awvalid[0] && awready[0] && wvalid[0] && wready[0];

    logic [31:0] mr1, mr2;
    longint      d_new;
    always @(posedge clk) begin
        if (reset) begin
            rq_head <= 0; rq_tail <= 0; outstanding_rd <= 0; cyc <= 0;
            bvalid[0] <= 1'b0; bid[0] <= '0; mrng <= 32'(seed) * 32'h2545F491 + 32'h1234567;
            mem_pause <= 0; last_due <= 0; r_offered_prev <= 1'b0;
        end else begin
            cyc <= cyc + 1;
            mr1 = xs(mrng); mr2 = xs(mr1); mrng <= xs(mr2);
            r_offered_prev <= rvalid[0] && !rready[0];
            if (ar_fire) begin
                // in order: each answer is due 20..120 cycles after its address, never before the previous
                // software-workload-like latency (measured WBMONLAT, D$ port 0, Ramulator HBM2, no read limit):
                //   1% 6..16, 71% 17..32, 27.7% 33..64, 0.3% 65..114 (avg ~26). Still in order.
                case (mr1[16:0] % 1000)
                    0, 1, 2, 3, 4, 5, 6, 7, 8, 9:     d_new = cyc + 6  + longint'(mr2[15:0] % 11);
                    10, 11, 12:                        d_new = cyc + 65 + longint'(mr2[15:0] % 50);
                    default: begin
                        if ((mr1[16:0] % 1000) < 720)  d_new = cyc + 17 + longint'(mr2[15:0] % 16);
                        else                           d_new = cyc + 33 + longint'(mr2[15:0] % 32);
                    end
                endcase
                if (d_new < last_due) d_new = last_due;
                last_due <= d_new;
                rq_data[rq_tail % RQ_DEPTH] <= mem[ar_line];
                rq_id  [rq_tail % RQ_DEPTH] <= arid[0];
                rq_due [rq_tail % RQ_DEPTH] <= d_new;
                rq_tail <= rq_tail + 1;
            end
            if (r_fire) rq_head <= rq_head + 1;
            outstanding_rd <= outstanding_rd + (ar_fire ? 1 : 0) - (r_fire ? 1 : 0);
            // pauses: 0.2% per cycle for 1..400 cycles, started only while nothing is offered
            if (mem_pause != 0) mem_pause <= mem_pause - 1;
            // EXPERIMENT: memory pauses removed
            bvalid[0] <= aw_fire;
            bid[0]    <= awid[0];
            if (aw_fire) begin
                for (int b = 0; b < LINE_SIZE; b++)
                    if (wstrb[0][b]) mem[aw_line][b*8 +: 8] <= wdata[0][b*8 +: 8];
            end
        end
    end

    // --------------------------------------------------------- core traffic
    // Channel c: core = c / 4. Each channel keeps one request at a time on the bus,
    // held (stable) until accepted, started in 60% of the cycles while it has a free slot.
    logic [31:0] crng [NUM_REQS];
    integer      c_outst [NUM_REQS];       // loads waiting for their response
    integer      rsp_refuse [NUM_REQS];    // cycles left in which this channel refuses read data
    longint      reqs_issued, rsps_taken;
    wire         traffic_stop = (cyc >= longint'(traffic));
    wire         traffic_on = !traffic_stop;

    always @(*) begin
        for (int i = 0; i < NUM_REQS; i++) core_rsp_ready[i] = (rsp_refuse[i] == 0);
    end

    always @(posedge clk) begin
        if (reset) begin
            for (int i = 0; i < NUM_REQS; i++) begin
                crng[i] <= 32'(seed) * 32'h9E3779B1 + 32'(i + 1) * 32'h85EBCA6B + 32'h2F6E2B1;
                c_outst[i] <= 0; rsp_refuse[i] <= 0;
                core_req_valid[i] <= 1'b0; core_req_rw[i] <= 1'b0; core_req_byteen[i] <= '0;
                core_req_addr[i] <= '0; core_req_flags[i] <= '0; core_req_data[i] <= '0; core_req_tag[i] <= '0;
            end
            reqs_issued <= 0; rsps_taken <= 0;
        end else begin
            for (int i = 0; i < NUM_REQS; i++) begin
                automatic logic [31:0] r1 = xs(crng[i]);
                automatic logic [31:0] r2 = xs(r1);
                automatic logic [31:0] r3 = xs(r2);
                automatic integer nout = c_outst[i];
                automatic integer core = i / 4;
                automatic integer bank, lin, w;
                automatic logic is_store;
                crng[i] <= xs(r3);
                // read data refusal: 0.5% per cycle, 1..300 cycles
                if (rsp_refuse[i] != 0) rsp_refuse[i] <= rsp_refuse[i] - 1;
                // core read-data refusal removed (replaced by the DFV fill-response gate model below)
                if (core_rsp_valid[i] && core_rsp_ready[i]) begin
                    nout = nout - 1; rsps_taken <= rsps_taken + 1;
                end
                if (core_req_valid[i] && core_req_ready[i]) begin
                    core_req_valid[i] <= 1'b0;
                    if (!core_req_rw[i]) nout = nout + 1;
                    reqs_issued <= reqs_issued + 1;
                end else if (!core_req_valid[i] && traffic_on && nout < SLOTS && (r2[15:0] % 100) < 60) begin
                    // new request: core 0 half stores (90% of them to bank 0), core 1 loads to banks 1..3
                    is_store = (core == 0) && (loads_only == 0) && r2[16];
                    if (core == 1)          bank = 1 + int'(r3[1:0] % 3);
                    else if (is_store)      bank = ((r3[9:2] % 100) < 90) ? 0 : int'(r3[1:0]);
                    else                    bank = int'(r3[1:0]);
                    lin = int'(r3[20:10]);            // line within bank: 2048 lines x 4 banks = 8192-line window
                    w   = int'(r3[22:21]);
                    core_req_valid[i] <= 1'b1;
                    core_req_rw[i]    <= is_store;
                    core_req_byteen[i]<= '1;
                    core_req_addr[i]  <= (WORD_ADDR_W'(lin) << (`CLOG2(NUM_BANKS) + `CLOG2(LINE_SIZE/WORD_SIZE)))
                                       | (WORD_ADDR_W'(bank) << `CLOG2(LINE_SIZE/WORD_SIZE)) | WORD_ADDR_W'(w);
                    core_req_data[i]  <= {r1, r2, r3, r1 ^ r3};
                    core_req_tag[i]   <= TAG_WIDTH'(reqs_issued);
                end
                c_outst[i] <= nout;
            end
        end
    end

    // ------------------------------------------------- observation points
    // All hierarchical paths below are real RTL names (also used in the .gtkw).
    // C1 and C4 are evaluated per bank; the refusing bank is the one satisfying both.
    `define BANK0 dut.cache.g_cache.cache.g_banks[0].bank
    wire [NUM_BANKS-1:0] c1_b, c4_b;
    wire [NUM_BANKS-1:0] af_b, rsp_v_b, rsp_r_b, rq_v_b, rq_rw_b, rq_r_b, ps_b;
    for (genvar b = 0; b < NUM_BANKS; ++b) begin : g_obs
        `define BANK dut.cache.g_cache.cache.g_banks[b].bank
        assign af_b[b]    = `BANK.mreq_queue_alm_full;
        assign rsp_v_b[b] = `BANK.mem_rsp_valid;
        assign rsp_r_b[b] = `BANK.mem_rsp_ready;
        assign rq_v_b[b]  = `BANK.mem_req_valid;
        assign rq_rw_b[b] = `BANK.mem_req_rw;
        assign rq_r_b[b]  = `BANK.mem_req_ready;
        assign ps_b[b]    = `BANK.pipe_stall;
        // C1: the bank refuses a pending fill solely because of the FIFO watermark
        assign c1_b[b] = `BANK.mem_rsp_valid && !`BANK.mem_rsp_ready && `BANK.fill_grant &&
                         `BANK.mreq_queue_alm_full && !`BANK.pipe_stall;
        // C4: the bank's oldest memory request is offered and not taken, whatever it waits for
        // (a read, or a write-back held behind a read the shell refuses at the in-order converter)
        assign c4_b[b] = `BANK.mem_req_valid && !`BANK.mem_req_ready && !`BANK.mreq_queue_empty;
    end
    // C2: the refusal has back-pressured all the way to the AXI R channel
    wire c2 = rvalid[0] && !rready[0];
    // C3: the shell is at its outstanding-read limit and refuses AR
    wire c3 = (outstanding_rd >= maxrd) && arvalid[0] && !arready[0];
    wire [NUM_BANKS-1:0] all4_b = c1_b & c4_b & {NUM_BANKS{c2 && c3}};
    wire c1 = |c1_b;
    wire c4 = |c4_b;
    wire all4 = |all4_b;
    integer ref_bank;
    always @(*) begin
        ref_bank = -1;
        for (int b = NUM_BANKS-1; b >= 0; b--) if (all4_b[b]) ref_bank = b;
    end

    // ------------------------------------------------ pipe_stall trace (bank 0), off by default
    // +trace_ps=N prints up to N pipe_stall episodes of bank 0:
    //   PS_START: when the stall begins   PS_END: when it ends (length, what changed)   PS_POST: 8 and 32 cycles later
    // Fields: fifo = request FIFO size, head = rd/wr/- (rw of the FIFO head), outst = reads outstanding at the shell,
    //         c2 = R valid & ~ready, fill_v/fill_r = bank 0 mem_rsp_valid/ready, af = alm_full, c1 = bank 0 C1.
    integer trace_ps, ps_events;
    reg     ps_prev;
    longint ps_start_cyc;
    integer ps_start_fifo, ps_post;
    initial begin
        if (!$value$plusargs("trace_ps=%d", trace_ps)) trace_ps = 0;
    end
    integer trace_bank;
    initial begin
        if (!$value$plusargs("trace_bank=%d", trace_bank)) trace_bank = 0;
    end
    wire [4:0] fifo_b [NUM_BANKS];
    for (genvar b = 0; b < NUM_BANKS; ++b) begin : g_psobs
        assign fifo_b[b] = 5'(dut.cache.g_cache.cache.g_banks[b].bank.mem_req_queue.size);
    end
    wire [4:0] ps_fifo   = fifo_b[trace_bank];
    wire       ps_head_v = rq_v_b[trace_bank];
    wire       ps_head_w = rq_rw_b[trace_bank];
    wire       ps_sel    = ps_b[trace_bank];
    always @(posedge clk) begin
        if (reset) begin
            ps_prev <= 1'b0; ps_events <= 0; ps_post <= 0; ps_start_cyc <= 0; ps_start_fifo <= 0;
        end else if (trace_ps != 0) begin
            ps_prev <= ps_sel;
            if (ps_sel && !ps_prev) begin
                ps_start_cyc <= cyc; ps_start_fifo <= int'(ps_fifo);
                if (ps_events < trace_ps)
                    $display("PS_START cyc=%0d fifo=%0d head=%s outst=%0d c2=%b fill_v=%b af=%b",
                             cyc, ps_fifo, ps_head_v ? (ps_head_w ? "wr" : "rd") : "-", outstanding_rd, c2, rsp_v_b[trace_bank], af_b[trace_bank]);
            end
            if (!ps_sel && ps_prev) begin
                if (ps_events < trace_ps) begin
                    $display("PS_END   cyc=%0d len=%0d fifo=%0d (was %0d at start) head=%s outst=%0d c2=%b fill_v=%b fill_r=%b af=%b c1=%b",
                             cyc, cyc - ps_start_cyc, ps_fifo, ps_start_fifo, ps_head_v ? (ps_head_w ? "wr" : "rd") : "-",
                             outstanding_rd, c2, rsp_v_b[trace_bank], rsp_r_b[trace_bank], af_b[trace_bank], c1_b[trace_bank]);
                    ps_post <= 32;
                end
                ps_events <= ps_events + 1;
            end
            if (ps_post != 0) begin
                ps_post <= ps_post - 1;
                if (ps_post == 24 || ps_post == 1)
                    $display("PS_POST  cyc=%0d fifo=%0d head=%s outst=%0d c2=%b fill_v=%b fill_r=%b af=%b c1=%b",
                             cyc, ps_fifo, ps_head_v ? (ps_head_w ? "wr" : "rd") : "-", outstanding_rd, c2, rsp_v_b[trace_bank], rsp_r_b[trace_bank], af_b[trace_bank], c1_b[trace_bank]);
            end
        end
    end

    longint ps_cycles_total [NUM_BANKS];
    always @(posedge clk) begin
        for (int b = 0; b < NUM_BANKS; b++) begin
            if (reset) ps_cycles_total[b] <= 0;
            else if (ps_b[b]) ps_cycles_total[b] <= ps_cycles_total[b] + 1;
        end
    end
    final begin
        if (trace_ps != 0) $display("PS_TOTAL pipe_stall cycles per bank: b0=%0d b1=%0d b2=%0d b3=%0d (traced bank %0d: %0d episodes)",
                                    ps_cycles_total[0], ps_cycles_total[1], ps_cycles_total[2], ps_cycles_total[3], trace_bank, ps_events);
    end

    // ---------------------------------------------- DFV fill-response gate model (as in VX_csr_data.sv)
    // The gate is forced open once a freeze has been detected, as the testbench does for its other stalls.
    assign dfv_stall_w = g_active && !deadlock;
    longint g_closed_cycles, g_episodes;
    always @(posedge clk) begin
        if (reset || gate_en == 0) begin
            g_lfsr1 <= 64'h123456789ABCDEF0; g_lfsr2 <= 32'h87654321; g_active <= 1'b0;
            g_closed_cycles <= 0; g_episodes <= 0;
        end else begin
            g_lfsr1 <= {1'b0, g_lfsr1[63:1]} ^ (g_lfsr1[0] ? 64'hD000000000000001 : 64'h0);
            g_lfsr2 <= {1'b0, g_lfsr2[31:1]} ^ (g_lfsr2[0] ? 32'hB4000001 : 32'h0);
            if (g_lfsr2[15:0] >= 16'(gate_rel))                       g_active <= 1'b0;   // release has priority
            else if (!g_active && g_lfsr1[47:32] < 16'(gate_set)) begin g_active <= 1'b1; g_episodes <= g_episodes + 1; end
            if (dfv_stall_w) g_closed_cycles <= g_closed_cycles + 1;
        end
    end
    final begin
        $display("GATE_TOTAL en=%0d mask=0x%0h episodes=%0d closed_cycles=%0d", gate_en, gate_mask, g_episodes, g_closed_cycles);
    end

    // Configuration banner: parameters read from the elaborated RTL (not from this file)
    initial begin
        $display("CONFIG: banks=%0d ways=%0d line=%0dB cache=%0dB writeback=%0d dirty_bytes=%0d core channels=%0d",
                 dut.cache.g_cache.cache.NUM_BANKS, dut.cache.g_cache.cache.NUM_WAYS, dut.cache.g_cache.cache.LINE_SIZE,
                 dut.cache.g_cache.cache.CACHE_SIZE, dut.cache.g_cache.cache.WRITEBACK, dut.cache.g_cache.cache.DIRTY_BYTES,
                 dut.cache.g_cache.cache.NUM_REQS);
        $display("CONFIG: MSHR=%0d MREQ_FIFO depth=%0d alm_full=%0d (MREQ-PIPELINE_STAGES=%0d-%0d) MRSQ=%0d CRSQ=%0d MEM_OUT_BUF=%0d socket rsp buf=2",
                 dut.cache.g_cache.cache.MSHR_SIZE, `BANK0.mem_req_queue.DEPTH, `BANK0.mem_req_queue.ALM_FULL,
                 `BANK0.MREQ_SIZE, `BANK0.PIPELINE_STAGES, dut.cache.g_cache.cache.MRSQ_SIZE,
                 dut.cache.g_cache.cache.CRSQ_SIZE, dut.cache.g_cache.cache.MEM_OUT_BUF);
        $display("CONFIG: shell read limit=%0d, memory latency like the software workload (avg ~26, in order), no pauses, no core rsp refusal, fill-rsp gate en=%0d set=%0d rel=%0d mask=0x%0h, window=%0d lines",
                 maxrd, gate_en, gate_set, gate_rel, gate_mask, WINDOW_LINES);
        $display("CONFIG: seed=%0d traffic=%0d cycles loads_only=%0d noprog=%0d persist=%0d", seed, traffic, loads_only, noprog, persist);
    end

    // ----------------------------------------------- forward-progress checker
    reg any_req_fire, any_rsp_valid, any_req_valid;
    reg no_outst;
    always @(*) begin
        any_req_fire = 1'b0; any_rsp_valid = 1'b0; any_req_valid = 1'b0; no_outst = 1'b1;
        for (int i = 0; i < NUM_REQS; i++) begin
            any_req_fire  = any_req_fire  | (core_req_valid[i] & core_req_ready[i]);
            any_rsp_valid = any_rsp_valid | core_rsp_valid[i];
            any_req_valid = any_req_valid | core_req_valid[i];
            if (c_outst[i] != 0) no_outst = 1'b0;
        end
    end
    wire progress = any_req_fire || any_rsp_valid || ar_fire || r_fire || aw_fire || bvalid[0];

    // Testbench obligations; if any fires the verdict is invalid because the
    // testbench (not the DUT) would be withholding a handshake.
    reg r_prev_stalled; reg [LINE_W-1:0] r_prev_data; reg [MEM_TAG_WIDTH-1:0] r_prev_id;
    reg                   r_core_prev_v [NUM_REQS];
    reg [WORD_ADDR_W-1:0] r_core_prev_a [NUM_REQS];
    integer tb_errors;
    always @(posedge clk) begin
        if (reset) begin
            r_prev_stalled <= 1'b0; tb_errors <= 0;
            for (int i = 0; i < NUM_REQS; i++) r_core_prev_v[i] <= 1'b0;
        end else begin
            r_prev_stalled <= rvalid[0] && !rready[0];
            r_prev_data <= rdata[0]; r_prev_id <= rid[0];
            if (r_prev_stalled && !(rvalid[0] && rdata[0] === r_prev_data && rid[0] === r_prev_id)) begin
                tb_errors <= tb_errors + 1; $display("TB ERROR: R changed/withdrawn while stalled @%0d", cyc);
            end
            if (arvalid[0] && !arready[0] && outstanding_rd < maxrd) begin
                tb_errors <= tb_errors + 1; $display("TB ERROR: AR refused without credit limit @%0d", cyc);
            end
            for (int i = 0; i < NUM_REQS; i++) begin
                if (r_core_prev_v[i] && !(core_req_valid[i] && core_req_addr[i] === r_core_prev_a[i])) begin
                    tb_errors <= tb_errors + 1; $display("TB ERROR: core req withdrawn/changed ch%0d @%0d", i, cyc);
                end
                r_core_prev_v[i] <= core_req_valid[i] && !core_req_ready[i];
                r_core_prev_a[i] <= core_req_addr[i];
            end
        end
    end

    longint last_progress, all4_run, all4_total, c1_total, c2_total, c3_total, c4_total, three_total;
    longint dl_cycle, persist_left, quiet;
    wire [2:0] nconds = {2'b0, c1} + {2'b0, c2} + {2'b0, c3} + {2'b0, c4};
    reg tb_ready_all;
    always @(*) begin
        tb_ready_all = (mem_pause == 0) && !dfv_stall_w;
        for (int i = 0; i < NUM_REQS; i++) tb_ready_all = tb_ready_all & core_rsp_ready[i];
    end

    always @(posedge clk) begin
        if (reset) begin
            done <= 1'b0; fail <= 1'b0; deadlock <= 1'b0;
            last_progress <= 0; all4_run <= 0; all4_total <= 0; three_total <= 0;
            c1_total <= 0; c2_total <= 0; c3_total <= 0; c4_total <= 0;
            dl_cycle <= 0; persist_left <= 0; quiet <= 0;
        end else if (!done) begin
            if (progress) last_progress <= cyc;
            quiet <= progress ? 0 : quiet + 1;
            all4_run   <= all4 ? all4_run + 1 : 0;
            all4_total <= all4_total + (all4 ? 1 : 0);
            three_total<= three_total + ((nconds == 3) ? 1 : 0);
            c1_total <= c1_total + (c1 ? 1 : 0);
            c2_total <= c2_total + (c2 ? 1 : 0);
            c3_total <= c3_total + (c3 ? 1 : 0);
            c4_total <= c4_total + (c4 ? 1 : 0);

            if (!deadlock && traffic_stop && !any_req_valid && no_outst && quiet >= 500) begin
                done <= 1'b1;
                $display("RESULT: COMPLETE cycles=%0d requests=%0d responses=%0d tb_errors=%0d c1=%0d c2=%0d c3=%0d c4=%0d exactly3=%0d all4=%0d",
                         cyc, reqs_issued, rsps_taken, tb_errors, c1_total, c2_total, c3_total, c4_total, three_total, all4_total);
                fail <= expect_deadlock || tb_errors != 0;
                $display("%s: expected %s, observed completion", (expect_deadlock || tb_errors != 0) ? "FAIL" : "PASS",
                         expect_deadlock ? "deadlock" : "complete");
            end else if (!deadlock && (cyc - last_progress) >= longint'(noprog)) begin
                deadlock <= 1'b1; dl_cycle <= cyc; persist_left <= longint'(persist);
                $display("NO PROGRESS for %0d cycles at cycle %0d (requests=%0d responses=%0d)", noprog, cyc, reqs_issued, rsps_taken);
                $display("  C1 fill refused at watermark (per-bank mask) : %b  alm_full=%b rsp_valid=%b rsp_ready=%b pipe_stall=%b", c1_b, af_b, rsp_v_b, rsp_r_b, ps_b);
                $display("  C2 AXI R valid & !ready                       : %b  (rvalid=%b rready=%b)", c2, rvalid[0], rready[0]);
                $display("  C3 shell at read limit, AR refused            : %b  (outstanding=%0d limit=%0d arvalid=%b arready=%b)", c3, outstanding_rd, maxrd, arvalid[0], arready[0]);
                $display("  C4 bank oldest request offered, not taken (mask) : %b  req_valid=%b rw=%b ready=%b", c4_b, rq_v_b, rq_rw_b, rq_r_b);
                $display("  refusing bank (C1&C4&C2&C3) = %0d, all four held for the last %0d consecutive cycles", ref_bank, all4_run);
                $display("  testbench now releases its own random stalls (core read-data refusals <=300 cycles, memory pauses <=400 cycles); no new ones start");
            end else if (deadlock) begin
                if (persist_left != 0) persist_left <= persist_left - 1;
                else begin
                    done <= 1'b1;
                    fail <= !expect_deadlock || tb_errors != 0 || !all4 || !tb_ready_all || (cyc - last_progress) < longint'(persist + noprog);
                    $display("RESULT: DEADLOCK cycles=%0d detected_at=%0d frozen_for=%0d requests=%0d responses=%0d tb_errors=%0d c1=%0d c2=%0d c3=%0d c4=%0d exactly3=%0d all4=%0d bank=%0d",
                             cyc, dl_cycle, cyc - last_progress, reqs_issued, rsps_taken, tb_errors, c1_total, c2_total, c3_total, c4_total, three_total, all4_total, ref_bank);
                    $display("%s: expected %s, observed persistent deadlock after the testbench released its stalls (all4 still held=%b, testbench fully ready=%b)",
                             (!expect_deadlock || tb_errors != 0 || !all4 || !tb_ready_all || (cyc - last_progress) < longint'(persist + noprog)) ? "FAIL" : "PASS",
                             expect_deadlock ? "deadlock" : "complete", all4, tb_ready_all);
                end
            end else if (cyc >= longint'(maxcycles)) begin
                done <= 1'b1; fail <= 1'b1;
                $display("FAIL: max cycle limit reached without a verdict");
            end
        end
    end
endmodule
