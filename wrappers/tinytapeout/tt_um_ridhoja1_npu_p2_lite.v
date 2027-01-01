`timescale 1ns / 1ps

// Tiny Tapeout SKY130A 6x2 Tile Wrapper for Scalable INT8 NPU (Phase 2 Lite)
// Instantiates the exact npu_p2_simd4_ppu core configured for Tiny Tapeout 6x2 (1007.40 x 225.76 um):
//   MEM_TYPE="DFF", PPU_MODE=0 (2-stage Lite RNE), SRAM_ADDR_W=4 (16x32b = 64 B: 32 B Act + 32 B Wt)
// Supports arbitrary K via hardware CLEAR_ACC=0 multi-tile accumulation over 4-wire SPI Mode 0.
module tt_um_ridhoja1_npu_p2_lite (
`ifdef USE_POWER_PINS
    inout  wire       VPWR,
    inout  wire       VGND,
`endif
    input  wire [7:0] ui_in,    // [0]=spi_cs_n, [1]=spi_sck, [2]=spi_mosi
    output wire [7:0] uo_out,   // [0]=spi_miso, [1]=irq_o, [2]=wb_cyc, [3]=spi_active, [4]=wb_ack, [5]=wb_we
    input  wire [7:0] uio_in,   // Unused bidirectional inputs
    output wire [7:0] uio_out,  // Tied low
    output wire [7:0] uio_oe,   // All inputs (high-Z safe)
    input  wire       ena,      // Always 1 when selected
    input  wire       clk,      // System clock (40 MHz)
    input  wire       rst_n     // Active-low reset
);
    wire        spi_miso;
    wire        spi_active;
    wire        wb_cyc;
    wire        wb_stb;
    wire        wb_we;
    wire [3:0]  wb_sel;
    wire [15:0] wb_adr;
    wire [31:0] wb_dat_w;
    wire [31:0] wb_dat_r;
    wire        wb_ack;
    wire        npu_irq;

    tt_spi_to_wb u_spi_wb (
        .clk          (clk),
        .rst_n        (rst_n),
        .spi_cs_n_i   (ui_in[0]),
        .spi_sck_i    (ui_in[1]),
        .spi_mosi_i   (ui_in[2]),
        .spi_miso_o   (spi_miso),
        .spi_active_o (spi_active),
        .wb_cyc_o     (wb_cyc),
        .wb_stb_o     (wb_stb),
        .wb_we_o      (wb_we),
        .wb_sel_o     (wb_sel),
        .wb_adr_o     (wb_adr),
        .wb_dat_o     (wb_dat_w),
        .wb_dat_i     (wb_dat_r),
        .wb_ack_i     (wb_ack)
    );

    npu_p2_simd4_ppu #(
        .MEM_TYPE    ("DFF"),
        .PPU_MODE    (0),
        .SRAM_ADDR_W (4),
        .OUT_BUF_AW  (2)
    ) u_npu_core (
`ifdef USE_POWER_PINS
        .vccd1    (VPWR),
        .vssd1    (VGND),
`endif
        .clk      (clk),
        .rst_n    (rst_n),
        .wb_cyc_i (wb_cyc),
        .wb_stb_i (wb_stb),
        .wb_we_i  (wb_we),
        .wb_sel_i (wb_sel),
        .wb_adr_i (wb_adr),
        .wb_dat_i (wb_dat_w),
        .wb_dat_o (wb_dat_r),
        .wb_ack_o (wb_ack),
        .irq_o    (npu_irq)
    );

    assign uo_out  = {2'b00, wb_we, wb_ack, spi_active, wb_cyc, npu_irq, spi_miso};
    assign uio_out = 8'd0;
    assign uio_oe  = 8'd0;

    // Suppress unused input lint warnings cleanly
    wire _unused = &{1'b0, ena, ui_in[7:3], uio_in};

endmodule
