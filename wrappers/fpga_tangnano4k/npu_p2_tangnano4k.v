`timescale 1ns / 1ps

// Standalone Sipeed Tang Nano 4K (GW1NSR-LV4CQN48PC6/I5) hardware self-test wrapper
// for Phase 2 npu_p2_simd4_ppu (MEM_TYPE="FPGA_BSRAM", PPU_MODE=0 Lite).
// Runs 8 built-in self-tests over internal Wishbone-Lite master (no external USB-TTL):
//   0..3: 4 YEKVO8 unsigned parity workloads (56, 1110, 0, 65153)
//   4:    Signed 4-lane INT8 dot-product (-700)
//   5:    PPU Lite Bias+ReLU+RNE Shift+ZP -> 70 (verified in out_buf[0] 0x3000)
//   6:    PPU Lite ReLU clamp-to-0 + ZP -> 3 (verified in out_buf[1] 0x3004)
//   7:    PPU Lite 2-word (8-elem) + INT8 +127 saturation (verified in out_buf[2] 0x3008)
// Solid active-high LED near HDMI (Pin 10) ON = PASS; OFF on reset; slow blink = FAIL.
module npu_p2_tangnano4k (
    input  wire clk_27m,
    input  wire btn_rst_n,
    input  wire btn_next_n,
    output wire led_pass
);
    // Two-flop synchronizers for active-low buttons
    reg [1:0] rst_sync_q;
    reg [1:0] next_sync_q;
    reg       next_prev_q;
    always @(posedge clk_27m) begin
        rst_sync_q  <= {rst_sync_q[0], btn_rst_n};
        next_sync_q <= {next_sync_q[0], btn_next_n};
        next_prev_q <= next_sync_q[1];
    end
    wire rst_n       = rst_sync_q[1];
    wire rerun_pulse = next_prev_q && !next_sync_q[1];

    // Internal Wishbone-Lite master signals
    reg         wb_cyc_q;
    reg         wb_stb_q;
    reg         wb_we_q;
    reg  [15:0] wb_adr_q;
    reg  [31:0] wb_dat_q;
    wire [31:0] wb_dat_i;
    wire        wb_ack_i;
    wire        irq_unused;

    npu_p2_simd4_ppu #(
        .MEM_TYPE ("FPGA_BSRAM"),
        .PPU_MODE (0)
    ) u_npu (
        .clk      (clk_27m),
        .rst_n    (rst_n),
        .wb_cyc_i (wb_cyc_q),
        .wb_stb_i (wb_stb_q),
        .wb_we_i  (wb_we_q),
        .wb_sel_i (4'b1111),
        .wb_adr_i (wb_adr_q),
        .wb_dat_i (wb_dat_q),
        .wb_dat_o (wb_dat_i),
        .wb_ack_o (wb_ack_i),
        .irq_o    (irq_unused)
    );

    // Built-in 8-test ROM
    reg [2:0]  test_idx_q;
    reg [31:0] rom_act0, rom_wt0, rom_act1, rom_wt1;
    reg [15:0] rom_k_words;
    reg        rom_uns;
    reg [31:0] rom_cfg_ppu;
    reg [31:0] rom_bias;
    reg [31:0] rom_exp_acc;
    reg [31:0] rom_exp_ppu;
    reg [15:0] rom_out_adr;
    reg        rom_check_sat;

    always @(*) begin
        rom_act1      = 32'd0;
        rom_wt1       = 32'd0;
        rom_k_words   = 16'd1;
        rom_cfg_ppu   = 32'd0;
        rom_bias      = 32'd0;
        rom_out_adr   = 16'h3000;
        rom_check_sat = 1'b0;
        case (test_idx_q)
            3'd0: begin // YEKVO W1: [2,3,4].[5,6,7] = 56
                rom_act0    = 32'h0004_0302;
                rom_wt0     = 32'h0007_0605;
                rom_uns     = 1'b1;
                rom_exp_acc = 32'd56;
                rom_exp_ppu = 32'd56;
            end
            3'd1: begin // YEKVO W2: [200,255].[3,2] = 1110
                rom_act0    = 32'h0000_FFC8;
                rom_wt0     = 32'h0000_0203;
                rom_uns     = 1'b1;
                rom_exp_acc = 32'd1110;
                rom_exp_ppu = 32'd127; // raw32=1110 clamped to +127 in ppu_int8
            end
            3'd2: begin // YEKVO W3: [0].[255] = 0
                rom_act0    = 32'h0000_0000;
                rom_wt0     = 32'h0000_00FF;
                rom_uns     = 1'b1;
                rom_exp_acc = 32'd0;
                rom_exp_ppu = 32'd0;
            end
            3'd3: begin // YEKVO W4: [127,1,255].[1,1,255] = 65153
                rom_act0    = 32'h00FF_017F;
                rom_wt0     = 32'h00FF_0101;
                rom_uns     = 1'b1;
                rom_exp_acc = 32'd65153;
                rom_exp_ppu = 32'd127;
            end
            3'd4: begin // Signed 4-lane INT8: [-10,20,-30,40].[5,-6,7,-8] = -700
                rom_act0    = 32'h28E2_14F6;
                rom_wt0     = 32'hF807_FA05;
                rom_uns     = 1'b0;
                rom_exp_acc = 32'hFFFF_FD44;
                rom_exp_ppu = 32'h0000_0080; // -128 byte
            end
            3'd5: begin // PPU Lite: -700 + 1000 = 300 -> ReLU -> >>2 (75) + zp(-5) = 70 -> out_buf[0]
                rom_act0    = 32'h28E2_14F6;
                rom_wt0     = 32'hF807_FA05;
                rom_uns     = 1'b0;
                rom_bias    = 32'd1000;
                // ch_idx=0, per_ch=0, zp=0xFB(-5), shift=2, quant=1, relu=1
                rom_cfg_ppu = {15'd0, 8'hFB, 6'd2, 2'b11};
                rom_exp_acc = 32'hFFFF_FD44;
                rom_exp_ppu = 32'd70;
                rom_out_adr = 16'h3000;
            end
            3'd6: begin // PPU Lite: -700 + 100 = -600 -> ReLU(0) -> >>2 (0) + zp(+3) = 3 -> out_buf[1]
                rom_act0    = 32'h28E2_14F6;
                rom_wt0     = 32'hF807_FA05;
                rom_uns     = 1'b0;
                rom_bias    = 32'd100;
                // ch_idx=1, per_ch=0, zp=0x03, shift=2, quant=1, relu=1
                rom_cfg_ppu = {11'd0, 4'd1, 1'b0, 8'h03, 6'd2, 2'b11};
                rom_exp_acc = 32'hFFFF_FD44;
                rom_exp_ppu = 32'd3;
                rom_out_adr = 16'h3004;
            end
            default: begin // 2-word (8 elems): 8*(10*5)=400 + 200 = 600 -> >>1 (300) -> sat 127 -> out_buf[2]
                rom_act0      = 32'h0A0A_0A0A;
                rom_wt0       = 32'h0505_0505;
                rom_act1      = 32'h0A0A_0A0A;
                rom_wt1       = 32'h0505_0505;
                rom_k_words   = 16'd2;
                rom_uns       = 1'b0;
                rom_bias      = 32'd200;
                // ch_idx=2, per_ch=0, zp=0, shift=1, quant=1, relu=1
                rom_cfg_ppu   = {11'd0, 4'd2, 1'b0, 8'h00, 6'd1, 2'b11};
                rom_exp_acc   = 32'd400;
                rom_exp_ppu   = 32'd127;
                rom_out_adr   = 16'h3008;
                rom_check_sat = 1'b1;
            end
        endcase
    end

    localparam [3:0]
        ST_WR_ACT0 = 4'd0,
        ST_WR_WT0  = 4'd1,
        ST_WR_ACT1 = 4'd2,
        ST_WR_WT1  = 4'd3,
        ST_WR_BIAS = 4'd4,
        ST_WR_PPU  = 4'd5,
        ST_WR_DIM  = 4'd6,
        ST_CLR_ST  = 4'd7,
        ST_WR_CTRL = 4'd8,
        ST_POLL    = 4'd9,
        ST_RD_ACC  = 4'd10,
        ST_RD_PPU  = 4'd11,
        ST_RD_BUF  = 4'd12,
        ST_DONE    = 4'd13;

    reg [3:0]  fsm_q;
    reg        wb_busy_q;
    reg        test_done_q;
    reg        all_pass_q;
    reg        sat_seen_q;
    reg [23:0] blink_cnt_q;

    always @(posedge clk_27m or negedge rst_n) begin
        if (!rst_n) begin
            fsm_q       <= ST_WR_ACT0;
            test_idx_q  <= 3'd0;
            wb_cyc_q    <= 1'b0;
            wb_stb_q    <= 1'b0;
            wb_we_q     <= 1'b0;
            wb_adr_q    <= 16'd0;
            wb_dat_q    <= 32'd0;
            wb_busy_q   <= 1'b0;
            test_done_q <= 1'b0;
            all_pass_q  <= 1'b1;
            sat_seen_q  <= 1'b0;
            blink_cnt_q <= 24'd0;
        end else begin
            blink_cnt_q <= blink_cnt_q + 24'd1;

            if (fsm_q == ST_DONE) begin
                wb_cyc_q  <= 1'b0;
                wb_stb_q  <= 1'b0;
                wb_busy_q <= 1'b0;
                if (rerun_pulse) begin
                    fsm_q       <= ST_WR_ACT0;
                    test_idx_q  <= 3'd0;
                    test_done_q <= 1'b0;
                    all_pass_q  <= 1'b1;
                    sat_seen_q  <= 1'b0;
                end
            end else if (!wb_busy_q) begin
                wb_cyc_q  <= 1'b1;
                wb_stb_q  <= 1'b1;
                wb_busy_q <= 1'b1;
                case (fsm_q)
                    ST_WR_ACT0: begin wb_we_q <= 1'b1; wb_adr_q <= 16'h1000; wb_dat_q <= rom_act0; end
                    ST_WR_WT0:  begin wb_we_q <= 1'b1; wb_adr_q <= 16'h2000; wb_dat_q <= rom_wt0;  end
                    ST_WR_ACT1: begin wb_we_q <= 1'b1; wb_adr_q <= 16'h1004; wb_dat_q <= rom_act1; end
                    ST_WR_WT1:  begin wb_we_q <= 1'b1; wb_adr_q <= 16'h2004; wb_dat_q <= rom_wt1;  end
                    ST_WR_BIAS: begin wb_we_q <= 1'b1; wb_adr_q <= 16'h0014; wb_dat_q <= rom_bias; end
                    ST_WR_PPU:  begin wb_we_q <= 1'b1; wb_adr_q <= 16'h000C; wb_dat_q <= rom_cfg_ppu; end
                    ST_WR_DIM:  begin wb_we_q <= 1'b1; wb_adr_q <= 16'h0008; wb_dat_q <= {16'h0401, rom_k_words}; end
                    ST_CLR_ST:  begin wb_we_q <= 1'b1; wb_adr_q <= 16'h0004; wb_dat_q <= 32'h0000_0006; end
                    ST_WR_CTRL: begin wb_we_q <= 1'b1; wb_adr_q <= 16'h0000; wb_dat_q <= {27'd0, rom_uns, 1'b0, 1'b0, 1'b1, 1'b1}; end
                    ST_POLL:    begin wb_we_q <= 1'b0; wb_adr_q <= 16'h0004; wb_dat_q <= 32'd0; end
                    ST_RD_ACC:  begin wb_we_q <= 1'b0; wb_adr_q <= 16'h0010; wb_dat_q <= 32'd0; end
                    ST_RD_PPU:  begin wb_we_q <= 1'b0; wb_adr_q <= 16'h0020; wb_dat_q <= 32'd0; end
                    ST_RD_BUF:  begin wb_we_q <= 1'b0; wb_adr_q <= rom_out_adr; wb_dat_q <= 32'd0; end
                    default: begin
                        wb_cyc_q  <= 1'b0;
                        wb_stb_q  <= 1'b0;
                        wb_busy_q <= 1'b0;
                    end
                endcase
            end else if (wb_ack_i) begin
                wb_cyc_q  <= 1'b0;
                wb_stb_q  <= 1'b0;
                wb_busy_q <= 1'b0;
                case (fsm_q)
                    ST_WR_ACT0: fsm_q <= ST_WR_WT0;
                    ST_WR_WT0:  fsm_q <= (rom_k_words > 16'd1) ? ST_WR_ACT1 : ST_WR_BIAS;
                    ST_WR_ACT1: fsm_q <= ST_WR_WT1;
                    ST_WR_WT1:  fsm_q <= ST_WR_BIAS;
                    ST_WR_BIAS: fsm_q <= ST_WR_PPU;
                    ST_WR_PPU:  fsm_q <= ST_WR_DIM;
                    ST_WR_DIM:  fsm_q <= ST_CLR_ST;
                    ST_CLR_ST:  fsm_q <= ST_WR_CTRL;
                    ST_WR_CTRL: fsm_q <= ST_POLL;
                    ST_POLL: begin
                        if (wb_dat_i[1]) begin
                            sat_seen_q <= wb_dat_i[2];
                            fsm_q      <= ST_RD_ACC;
                        end
                    end
                    ST_RD_ACC: begin
                        if (wb_dat_i !== rom_exp_acc) begin
                            all_pass_q <= 1'b0;
                        end
                        if (rom_check_sat && !sat_seen_q) begin
                            all_pass_q <= 1'b0;
                        end
                        fsm_q <= ST_RD_PPU;
                    end
                    ST_RD_PPU: begin
                        if (wb_dat_i !== rom_exp_ppu) begin
                            all_pass_q <= 1'b0;
                        end
                        fsm_q <= rom_cfg_ppu[1] ? ST_RD_BUF : (test_idx_q == 3'd7 ? ST_DONE : ST_WR_ACT0);
                        if (!rom_cfg_ppu[1]) begin
                            if (test_idx_q == 3'd7) begin
                                test_done_q <= 1'b1;
                            end else begin
                                test_idx_q <= test_idx_q + 3'd1;
                            end
                        end
                    end
                    ST_RD_BUF: begin
                        if (wb_dat_i !== rom_exp_ppu) begin
                            all_pass_q <= 1'b0;
                        end
                        if (test_idx_q == 3'd7) begin
                            test_done_q <= 1'b1;
                            fsm_q       <= ST_DONE;
                        end else begin
                            test_idx_q <= test_idx_q + 3'd1;
                            fsm_q      <= ST_WR_ACT0;
                        end
                    end
                    default: fsm_q <= ST_DONE;
                endcase
            end
        end
    end

    // Active-high User LED (Pin 10, near HDMI): solid ON (1) when PASS, OFF on reset, slow blink on FAIL
    assign led_pass = (test_done_q && all_pass_q) ? 1'b1 : blink_cnt_q[23];
endmodule
