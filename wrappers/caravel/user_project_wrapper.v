`timescale 1ns / 1ps

// Standard Efabless Caravel user_project_wrapper (2,920 x 3,520 um SKY130A)
// Drops the signed-off Phase 2 OpenRAM macro npu_p2_simd4_ppu (760 x 720 um, PPU_MODE=1)
// onto Caravel's 32-bit Wishbone Slave bus at base address 0x3000_0000 - 0x3000_FFFF.
module user_project_wrapper #(
    parameter BITS = 32
) (
`ifdef USE_POWER_PINS
    inout wire vdda1,
    inout wire vdda2,
    inout wire vssa1,
    inout wire vssa2,
    inout wire vccd1,
    inout wire vccd2,
    inout wire vssd1,
    inout wire vssd2,
`endif
    // Wishbone Slave ports (WB MI A — 0x3000_0000 window)
    input  wire         wb_clk_i,
    input  wire         wb_rst_i,
    input  wire         wbs_stb_i,
    input  wire         wbs_cyc_i,
    input  wire         wbs_we_i,
    input  wire [3:0]   wbs_sel_i,
    input  wire [31:0]  wbs_dat_i,
    input  wire [31:0]  wbs_adr_i,
    output wire         wbs_ack_o,
    output wire [31:0]  wbs_dat_o,
    // Logic Analyzer Signals
    input  wire [127:0] la_data_in,
    output wire [127:0] la_data_out,
    input  wire [127:0] la_oenb,
    // IOs (all kept high-Z input safe)
    input  wire [37:0]  io_in,
    output wire [37:0]  io_out,
    output wire [37:0]  io_oeb,
    // Independent clock & IRQ
    input  wire         user_clock2,
    output wire [2:0]   user_irq
);
    wire        npu_sel = (wbs_adr_i[31:16] == 16'h3000);
    wire        npu_cyc = wbs_cyc_i && npu_sel;
    wire        npu_stb = wbs_stb_i && npu_sel;
    wire        npu_rst_n = ~wb_rst_i;
    wire [31:0] npu_dat_o;
    wire        npu_ack_o;
    wire        npu_irq;

    // Hardened Phase 2 OpenRAM 1 KB 4-Lane SIMD + Full TFLite PPU Macro
    npu_p2_simd4_ppu u_npu_p2 (
`ifdef USE_POWER_PINS
        .vccd1    (vccd1),
        .vssd1    (vssd1),
`endif
        .clk      (wb_clk_i),
        .rst_n    (npu_rst_n),
        .wb_cyc_i (npu_cyc),
        .wb_stb_i (npu_stb),
        .wb_we_i  (wbs_we_i),
        .wb_sel_i (wbs_sel_i),
        .wb_adr_i (wbs_adr_i[15:0]),
        .wb_dat_i (wbs_dat_i),
        .wb_dat_o (npu_dat_o),
        .wb_ack_o (npu_ack_o),
        .irq_o    (npu_irq)
    );

    assign wbs_ack_o   = npu_ack_o;
    assign wbs_dat_o   = npu_dat_o;
    assign user_irq    = {2'b00, npu_irq};
    assign la_data_out = {94'd0, npu_irq, npu_ack_o, npu_dat_o};
    assign io_out      = 38'd0;
    assign io_oeb      = {38{1'b1}}; // Active-low OE = 1 -> all 38 GPIO pads high-Z safe

    wire _unused = &{1'b0, la_data_in, la_oenb, io_in, user_clock2};

endmodule
