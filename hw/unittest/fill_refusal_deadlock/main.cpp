// Verilator driver for fill_refusal_tb: clock, reset, optional VCD (+vcd=<file>).
#include "Vfill_refusal_tb.h"
#include "verilated.h"
#include "verilated_vcd_c.h"
#include <cstdio>
#include <cstring>
#include <cstdlib>

int main(int argc, char** argv) {
    VerilatedContext* ctx = new VerilatedContext;
    ctx->commandArgs(argc, argv);
    ctx->traceEverOn(true);
    Vfill_refusal_tb* top = new Vfill_refusal_tb{ctx};

    // +vcd=<file> [+vcd_start=<cycle> +vcd_end=<cycle>]: dump only a window of cycles
    // (cycle 0 = start of reset). Parsed from argv directly: Verilator's plusarg matcher
    // also matches +vcd_start= when asked for vcd=.
    VerilatedVcdC* tfp = nullptr;
    const char* vcd_file = nullptr;
    unsigned long long vcd_start = 0, vcd_end = ~0ULL;
    for (int i = 1; i < argc; ++i) {
        if (!std::strncmp(argv[i], "+vcd=", 5))            vcd_file  = argv[i] + 5;
        else if (!std::strncmp(argv[i], "+vcd_start=", 11)) vcd_start = std::strtoull(argv[i] + 11, nullptr, 10);
        else if (!std::strncmp(argv[i], "+vcd_end=", 9))    vcd_end   = std::strtoull(argv[i] + 9, nullptr, 10);
    }
    if (vcd_file && *vcd_file) {
        tfp = new VerilatedVcdC;
        top->trace(tfp, 99);
        tfp->open(vcd_file);
    }
    unsigned long long limit = 5000000ULL;
    top->clk = 0; top->reset = 1;
    unsigned long long cyc = 0;
    while (!ctx->gotFinish() && cyc < limit) {
        top->reset = (cyc < 20) ? 1 : 0;
        bool dump = tfp && cyc >= vcd_start && cyc <= vcd_end;
        top->clk = 0; top->eval(); if (dump) tfp->dump(ctx->time()); ctx->timeInc(5);
        top->clk = 1; top->eval(); if (dump) tfp->dump(ctx->time()); ctx->timeInc(5);
        ++cyc;
        if (cyc > 20 && top->done) break;
    }
    top->final();
    if (tfp) { tfp->close(); delete tfp; }
    int rc = (top->done && !top->fail) ? 0 : 1;
    delete top; delete ctx;
    return rc;
}
