`timescale 1ns / 1ps

// Single-Clock Oversampled SPI Mode 0 (CPOL=0, CPHA=0) to 32-bit Wishbone-Lite Master Bridge
// Designed for Tiny Tapeout 24-pin wrapper (zero CDC; requires f_sck <= f_clk / 4).
//
// Frame protocol (MSB-first, cs_n active low):
//   WRITE (7 bytes / 56 bits): [8'h01][wb_adr[15:0]][wb_dat[31:0]]
//   READ  (8 bytes / 64 bits): [8'h02][wb_adr[15:0]][8'h00 turnaround][wb_rdata[31:0] on MISO]
module tt_spi_to_wb (
    input  wire        clk,
    input  wire        rst_n,
    // SPI Slave Pins (sampled in clk domain)
    input  wire        spi_cs_n_i,
    input  wire        spi_sck_i,
    input  wire        spi_mosi_i,
    output reg         spi_miso_o,
    output wire        spi_active_o,
    // 32-bit Wishbone-Lite Master -> npu_p2_simd4_ppu
    output reg         wb_cyc_o,
    output reg         wb_stb_o,
    output reg         wb_we_o,
    output wire [3:0]  wb_sel_o,
    output reg  [15:0] wb_adr_o,
    output reg  [31:0] wb_dat_o,
    input  wire [31:0] wb_dat_i,
    input  wire        wb_ack_i
);
    localparam [7:0] CMD_WB_WRITE = 8'h01;
    localparam [7:0] CMD_WB_READ  = 8'h02;

    // 2-FF input synchronizers + 3rd stage on SCK for clean edge detection
    reg [1:0] cs_sync_q;
    reg [2:0] sck_sync_q;
    reg [1:0] mosi_sync_q;

    wire cs_n_s   = cs_sync_q[1];
    wire sck_rise = (sck_sync_q[2:1] == 2'b01);
    wire sck_fall = (sck_sync_q[2:1] == 2'b10);
    wire mosi_s   = mosi_sync_q[1];

    assign spi_active_o = ~cs_n_s;
    assign wb_sel_o     = 4'b1111;

    reg [5:0]  bit_cnt_q;
    reg [7:0]  cmd_q;
    reg [15:0] adr_q;
    reg [31:0] wdata_q;
    reg [31:0] tx_shift_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cs_sync_q   <= 2'b11;
            sck_sync_q  <= 3'b000;
            mosi_sync_q <= 2'b00;
            bit_cnt_q   <= 6'd0;
            cmd_q       <= 8'd0;
            adr_q       <= 16'd0;
            wdata_q     <= 32'd0;
            tx_shift_q  <= 32'd0;
            spi_miso_o  <= 1'b0;
            wb_cyc_o    <= 1'b0;
            wb_stb_o    <= 1'b0;
            wb_we_o     <= 1'b0;
            wb_adr_o    <= 16'd0;
            wb_dat_o    <= 32'd0;
        end else begin
            cs_sync_q   <= {cs_sync_q[0], spi_cs_n_i};
            sck_sync_q  <= {sck_sync_q[1:0], spi_sck_i};
            mosi_sync_q <= {mosi_sync_q[0], spi_mosi_i};

            // Complete any in-flight Wishbone transaction regardless of CS_N deassertion
            if (wb_cyc_o && wb_ack_i) begin
                wb_cyc_o <= 1'b0;
                wb_stb_o <= 1'b0;
                if (!wb_we_o) begin
                    tx_shift_q <= wb_dat_i;
                end
            end

            if (cs_n_s) begin
                bit_cnt_q  <= 6'd0;
                spi_miso_o <= 1'b0;
            end else begin
                if (sck_rise) begin
                    if (bit_cnt_q < 6'd8) begin
                        cmd_q <= {cmd_q[6:0], mosi_s};
                    end else if (bit_cnt_q < 6'd24) begin
                        adr_q <= {adr_q[14:0], mosi_s};
                        if ((bit_cnt_q == 6'd23) && (cmd_q == CMD_WB_READ)) begin
                            wb_cyc_o <= 1'b1;
                            wb_stb_o <= 1'b1;
                            wb_we_o  <= 1'b0;
                            wb_adr_o <= {adr_q[14:0], mosi_s};
                        end
                    end else if ((bit_cnt_q < 6'd56) && (cmd_q == CMD_WB_WRITE)) begin
                        wdata_q <= {wdata_q[30:0], mosi_s};
                        if (bit_cnt_q == 6'd55) begin
                            wb_cyc_o <= 1'b1;
                            wb_stb_o <= 1'b1;
                            wb_we_o  <= 1'b1;
                            wb_adr_o <= adr_q;
                            wb_dat_o <= {wdata_q[30:0], mosi_s};
                        end
                    end

                    if (bit_cnt_q != 6'd63) begin
                        bit_cnt_q <= bit_cnt_q + 6'd1;
                    end
                end else if (sck_fall) begin
                    if ((cmd_q == CMD_WB_READ) && (bit_cnt_q >= 6'd32)) begin
                        spi_miso_o <= tx_shift_q[31];
                        tx_shift_q <= {tx_shift_q[30:0], 1'b0};
                    end else begin
                        spi_miso_o <= 1'b0;
                    end
                end
            end
        end
    end

endmodule
