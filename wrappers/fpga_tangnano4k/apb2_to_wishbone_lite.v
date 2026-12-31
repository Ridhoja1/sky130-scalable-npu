`timescale 1ns / 1ps

// APB2-to-Wishbone-Lite 32-bit Bridge for Sipeed Tang Nano 4K Hard ARM Cortex-M3 (EMCU)
// Pure Verilog-2005; maps npu_p2_simd4_ppu (16-bit WB addr) inside EMCU's APBTARGEXP2 window
// strictly at >= 0x4000_2400 (zero overlap with 0x4000_2000..0x4000_23FF):
//   0x4000_2400 - 0x4000_24FF (paddr 0x400..0x4FF) -> Local Board Diag CSRs:
//       0x400 LED_CTRL (R/W, bit 0) | 0x404 ECHO_REG (R/W, ~wdata)
//       0x408 ID_REG (RO, 0x4E505532 "NPU2") | 0x40C BTN_STAT (RO, {30'd0, key_i})
//   0x4000_2500 - 0x4000_25FF (paddr 0x500..0x5FF) -> WB 0x0000..0x00FF (NPU CSRs)
//   0x4000_2600 - 0x4000_27FF (paddr 0x600..0x7FF) -> WB 0x3000..0x31FF (NPU Out Buffer)
//   0x4000_2800 - 0x4000_29FF (paddr 0x800..0x9FF) -> WB 0x1000..0x11FF (NPU Act SRAM 512 B)
//   0x4000_2A00 - 0x4000_2BFF (paddr 0xA00..0xBFF) -> WB 0x2000..0x21FF (NPU Wt  SRAM 512 B)
module apb2_to_wishbone_lite (
    input  wire        clk,
    input  wire        rst_n,
    // APB2 Slave Interface (EMCU APBTARGEXP2)
    input  wire        apb_psel_i,
    input  wire        apb_penable_i,
    input  wire [11:0] apb_paddr_i,
    input  wire        apb_pwrite_i,
    input  wire [31:0] apb_pwdata_i,
    input  wire [3:0]  apb_pstrb_i,
    output reg  [31:0] apb_prdata_o,
    output reg         apb_pready_o,
    // Local Board Diagnostic I/O
    input  wire [1:0]  key_i,
    output reg         led_ctrl_o,
    // 32-bit Wishbone-Lite Master Interface -> npu_p2_simd4_ppu
    output reg         wb_cyc_o,
    output reg         wb_stb_o,
    output reg         wb_we_o,
    output reg  [3:0]  wb_sel_o,
    output reg  [15:0] wb_adr_o,
    output reg  [31:0] wb_dat_o,
    input  wire [31:0] wb_dat_i,
    input  wire        wb_ack_i
);
    localparam [31:0] BOARD_ID = 32'h4E50_5532; // ASCII "NPU2"

    localparam [1:0] S_IDLE    = 2'd0;
    localparam [1:0] S_WB_WAIT = 2'd1;
    localparam [1:0] S_RESP    = 2'd2;

    reg [1:0]  state_q;
    reg [31:0] echo_reg_q;

    wire is_diag    = (apb_paddr_i[11:8] == 4'h4);
    wire is_npu_csr = (apb_paddr_i[11:8] == 4'h5);
    wire is_npu_out = (apb_paddr_i[11:9] == 3'b011);
    wire is_npu_act = (apb_paddr_i[11:9] == 3'b100);
    wire is_npu_wt  = (apb_paddr_i[11:9] == 3'b101);
    wire is_npu     = is_npu_csr || is_npu_out || is_npu_act || is_npu_wt;

    reg [15:0] mapped_wb_adr;
    always @(*) begin
        if (is_npu_csr) begin
            mapped_wb_adr = {8'h00, apb_paddr_i[7:0]};
        end else if (is_npu_act) begin
            mapped_wb_adr = {4'h1, 3'b000, apb_paddr_i[8:0]};
        end else if (is_npu_wt) begin
            mapped_wb_adr = {4'h2, 3'b000, apb_paddr_i[8:0]};
        end else begin
            mapped_wb_adr = {4'h3, 3'b000, apb_paddr_i[8:0]};
        end
    end

    wire [3:0] eff_sel = (apb_pwrite_i && (apb_pstrb_i != 4'b0000)) ? apb_pstrb_i : 4'b1111;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q      <= S_IDLE;
            apb_prdata_o <= 32'd0;
            apb_pready_o <= 1'b0;
            led_ctrl_o   <= 1'b0;
            echo_reg_q   <= 32'd0;
            wb_cyc_o     <= 1'b0;
            wb_stb_o     <= 1'b0;
            wb_we_o      <= 1'b0;
            wb_sel_o     <= 4'b1111;
            wb_adr_o     <= 16'd0;
            wb_dat_o     <= 32'd0;
        end else begin
            case (state_q)
                S_IDLE: begin
                    apb_pready_o <= 1'b0;
                    wb_cyc_o     <= 1'b0;
                    wb_stb_o     <= 1'b0;
                    if (apb_psel_i && !apb_penable_i) begin
                        if (is_diag) begin
                            apb_pready_o <= 1'b1;
                            if (apb_pwrite_i) begin
                                case (apb_paddr_i[3:2])
                                    2'b00: led_ctrl_o <= apb_pwdata_i[0];
                                    2'b01: echo_reg_q <= ~apb_pwdata_i;
                                    default: ;
                                endcase
                                apb_prdata_o <= 32'd0;
                            end else begin
                                case (apb_paddr_i[3:2])
                                    2'b00: apb_prdata_o <= {31'd0, led_ctrl_o};
                                    2'b01: apb_prdata_o <= echo_reg_q;
                                    2'b10: apb_prdata_o <= BOARD_ID;
                                    2'b11: apb_prdata_o <= {30'd0, key_i};
                                endcase
                            end
                            state_q <= S_RESP;
                        end else if (is_npu) begin
                            wb_cyc_o <= 1'b1;
                            wb_stb_o <= 1'b1;
                            wb_we_o  <= apb_pwrite_i;
                            wb_sel_o <= eff_sel;
                            wb_adr_o <= mapped_wb_adr;
                            wb_dat_o <= apb_pwdata_i;
                            state_q  <= S_WB_WAIT;
                        end else begin
                            // Unmapped APB2 offset: complete cleanly without bus hang
                            apb_prdata_o <= 32'd0;
                            apb_pready_o <= 1'b1;
                            state_q      <= S_RESP;
                        end
                    end
                end

                S_WB_WAIT: begin
                    if (wb_ack_i) begin
                        wb_cyc_o     <= 1'b0;
                        wb_stb_o     <= 1'b0;
                        apb_prdata_o <= wb_dat_i;
                        apb_pready_o <= 1'b1;
                        state_q      <= S_RESP;
                    end
                end

                S_RESP: begin
                    // PREADY is sampled by APB2 master on posedge (PSEL=1, PENABLE=1); recover if PSEL drops
                    if (!apb_psel_i || apb_penable_i) begin
                        apb_pready_o <= 1'b0;
                        state_q      <= S_IDLE;
                    end
                end

                default: begin
                    state_q      <= S_IDLE;
                    apb_pready_o <= 1'b0;
                    wb_cyc_o     <= 1'b0;
                    wb_stb_o     <= 1'b0;
                end
            endcase
        end
    end

endmodule
