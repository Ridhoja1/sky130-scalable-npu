`timescale 1ns / 1ps

module npu_ppu #(
    parameter PPU_MODE = 1 // 0=Lite (2-cycle pipeline), 1=Full TFLite/PyTorch (4-cycle pipeline)
) (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               valid_i,
    input  wire signed [31:0] acc_i,
    input  wire signed [31:0] bias_i,
    input  wire               relu_en_i,
    input  wire               quant_en_i,
    input  wire [5:0]         shift_amt_i,
    input  wire signed [7:0]  zero_point_i,
    input  wire [15:0]        mult_m0_i,
    output reg                valid_o,
    output reg  signed [7:0]  out_int8_o,
    output reg  signed [31:0] out_raw32_o,
    output reg                sat_flag_o
);
    // Stage 0 (combinational): 33-bit saturating signed bias add + ReLU
    wire signed [32:0] acc_plus_bias_s33 = $signed({acc_i[31], acc_i}) + $signed({bias_i[31], bias_i});
    wire               bias_sat_pos      = (acc_plus_bias_s33[32:31] == 2'b01);
    wire               bias_sat_neg      = (acc_plus_bias_s33[32:31] == 2'b10);
    wire               bias_sat          = bias_sat_pos || bias_sat_neg;
    wire signed [31:0] biased_s32        = bias_sat_pos ? 32'sh7FFF_FFFF :
                                           (bias_sat_neg ? 32'sh8000_0000 : acc_plus_bias_s33[31:0]);
    wire signed [31:0] after_relu_s32    = (relu_en_i && biased_s32[31]) ? 32'sd0 : biased_s32;

    generate
        if (PPU_MODE == 0) begin : gen_ppu_lite
            // 2-cycle registered pipeline (raises Tang Nano 4K f_max from 27.39 MHz -> >40 MHz):
            // S1: 33b saturating bias add + ReLU + 32-bit RNE barrel shift + guard/sticky/round_up
            wire [5:0]         sh_m0        = (shift_amt_i > 6'd31) ? 6'd31 : shift_amt_i;
            wire [5:0]         sh_m0_m1     = (sh_m0 > 6'd0) ? (sh_m0 - 6'd1) : 6'd0;
            wire signed [31:0] q0_quot      = after_relu_s32 >>> sh_m0;
            wire               q0_guard     = (sh_m0 > 6'd0) ? after_relu_s32[sh_m0_m1] : 1'b0;
            wire [31:0]        q0_smask     = (sh_m0 > 6'd1) ? ~(32'hFFFF_FFFF << sh_m0_m1) : 32'd0;
            wire               q0_sticky    = (sh_m0 > 6'd1) ? (|(after_relu_s32 & q0_smask)) : 1'b0;
            wire               q0_round_up  = q0_guard && (q0_sticky || q0_quot[0]);

            reg signed [31:0]  s1_quot_q;
            reg                s1_round_up_q;
            reg signed [31:0]  s1_raw32_q;
            reg                s1_bias_sat_q;
            reg                s1_quant_en_q;
            reg signed [7:0]   s1_zp_q;
            reg                s1_valid_q;

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    s1_quot_q     <= 32'sd0;
                    s1_round_up_q <= 1'b0;
                    s1_raw32_q    <= 32'sd0;
                    s1_bias_sat_q <= 1'b0;
                    s1_quant_en_q <= 1'b0;
                    s1_zp_q       <= 8'sd0;
                    s1_valid_q    <= 1'b0;
                end else begin
                    s1_valid_q <= valid_i;
                    if (valid_i) begin
                        s1_quot_q     <= q0_quot;
                        s1_round_up_q <= q0_round_up;
                        s1_raw32_q    <= after_relu_s32;
                        s1_bias_sat_q <= bias_sat;
                        s1_quant_en_q <= quant_en_i;
                        s1_zp_q       <= zero_point_i;
                    end
                end
            end

            // S2: 34-bit signed RNE rounding + zero_point add + INT8 clamp (registered output)
            wire signed [33:0] q0_sum_s34   = $signed({{2{s1_quot_q[31]}}, s1_quot_q}) +
                                              $signed({{26{s1_zp_q[7]}}, s1_zp_q}) +
                                              (s1_round_up_q ? 34'sd1 : 34'sd0);

            wire               q0_hi        = !q0_sum_s34[33] && (|q0_sum_s34[32:7]);
            wire               q0_lo        =  q0_sum_s34[33] && !(&q0_sum_s34[32:7]);
            wire               b0_hi        = !s1_raw32_q[31] && (|s1_raw32_q[30:7]);
            wire               b0_lo        =  s1_raw32_q[31] && !(&s1_raw32_q[30:7]);

            wire signed [7:0]  next_int8    = s1_quant_en_q ?
                                              (q0_hi ? 8'sd127 : (q0_lo ? -8'sd128 : q0_sum_s34[7:0])) :
                                              (b0_hi ? 8'sd127 : (b0_lo ? -8'sd128 : s1_raw32_q[7:0]));
            wire               next_clamp   = s1_quant_en_q ? (q0_hi || q0_lo) : (b0_hi || b0_lo);

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    valid_o     <= 1'b0;
                    out_int8_o  <= 8'sd0;
                    out_raw32_o <= 32'sd0;
                    sat_flag_o  <= 1'b0;
                end else begin
                    valid_o <= s1_valid_q;
                    if (s1_valid_q) begin
                        out_int8_o  <= next_int8;
                        out_raw32_o <= s1_raw32_q;
                        sat_flag_o  <= s1_bias_sat_q || next_clamp;
                    end else begin
                        sat_flag_o  <= 1'b0;
                    end
                end
            end
        end else begin : gen_ppu_full
            // 4-cycle registered pipeline (40 MHz / 9-corner PVT closure):
            // S1a: register 33b saturating bias add + ReLU + metadata (isolates macro-detour bias mux from mult)
            reg signed [31:0] s1a_raw32_q;
            reg               s1a_bias_sat_q;
            reg [15:0]        s1a_mult_m0_q;
            reg               s1a_quant_en_q;
            reg [5:0]         s1a_shift_q;
            reg signed [7:0]  s1a_zp_q;
            reg               s1a_valid_q;

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    s1a_raw32_q    <= 32'sd0;
                    s1a_bias_sat_q <= 1'b0;
                    s1a_mult_m0_q  <= 16'd0;
                    s1a_quant_en_q <= 1'b0;
                    s1a_shift_q    <= 6'd0;
                    s1a_zp_q       <= 8'sd0;
                    s1a_valid_q    <= 1'b0;
                end else begin
                    s1a_valid_q <= valid_i;
                    if (valid_i) begin
                        s1a_raw32_q    <= after_relu_s32;
                        s1a_bias_sat_q <= bias_sat;
                        s1a_mult_m0_q  <= mult_m0_i;
                        s1a_quant_en_q <= quant_en_i;
                        s1a_shift_q    <= shift_amt_i;
                        s1a_zp_q       <= zero_point_i;
                    end
                end
            end

            // S1b: register 32x16->49-bit signed product + metadata
            reg signed [48:0] s1_prod_q;
            reg signed [31:0] s1_raw32_q;
            reg               s1_bias_sat_q;
            reg               s1_quant_en_q;
            reg [5:0]         s1_shift_q;
            reg signed [7:0]  s1_zp_q;
            reg               s1_valid_q;

            // Explicit 49-bit signed operands ensure full-width product in Verilog-2005
            wire signed [48:0] mul_a_s49 = {{17{s1a_raw32_q[31]}}, s1a_raw32_q};
            wire signed [48:0] mul_b_s49 = {33'd0, s1a_mult_m0_q};
            wire signed [48:0] prod_s49  = mul_a_s49 * mul_b_s49;

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    s1_prod_q     <= 49'sd0;
                    s1_raw32_q    <= 32'sd0;
                    s1_bias_sat_q <= 1'b0;
                    s1_quant_en_q <= 1'b0;
                    s1_shift_q    <= 6'd0;
                    s1_zp_q       <= 8'sd0;
                    s1_valid_q    <= 1'b0;
                end else begin
                    s1_valid_q <= s1a_valid_q;
                    if (s1a_valid_q) begin
                        s1_prod_q     <= prod_s49;
                        s1_raw32_q    <= s1a_raw32_q;
                        s1_bias_sat_q <= s1a_bias_sat_q;
                        s1_quant_en_q <= s1a_quant_en_q;
                        s1_shift_q    <= s1a_shift_q;
                        s1_zp_q       <= s1a_zp_q;
                    end
                end
            end

            // S2: exact 49-bit two's-complement RNE barrel shift + guard/sticky/round_up (registered)
            wire [5:0]         sh_m1        = (s1_shift_q > 6'd47) ? 6'd47 : s1_shift_q;
            wire [5:0]         sh_m1_m1     = (sh_m1 > 6'd0) ? (sh_m1 - 6'd1) : 6'd0;
            wire signed [48:0] q1_quot      = s1_prod_q >>> sh_m1;
            wire               q1_guard     = (sh_m1 > 6'd0) ? s1_prod_q[sh_m1_m1] : 1'b0;
            wire [48:0]        q1_smask     = (sh_m1 > 6'd1) ? ~(49'h1_FFFF_FFFF_FFFF << sh_m1_m1) : 49'd0;
            wire               q1_sticky    = (sh_m1 > 6'd1) ? (|(s1_prod_q & q1_smask)) : 1'b0;
            wire               q1_round_up  = q1_guard && (q1_sticky || q1_quot[0]);

            reg signed [48:0] s2_quot_q;
            reg               s2_round_up_q;
            reg signed [31:0] s2_raw32_q;
            reg               s2_bias_sat_q;
            reg               s2_quant_en_q;
            reg signed [7:0]  s2_zp_q;
            reg               s2_valid_q;

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    s2_quot_q     <= 49'sd0;
                    s2_round_up_q <= 1'b0;
                    s2_raw32_q    <= 32'sd0;
                    s2_bias_sat_q <= 1'b0;
                    s2_quant_en_q <= 1'b0;
                    s2_zp_q       <= 8'sd0;
                    s2_valid_q    <= 1'b0;
                end else begin
                    s2_valid_q <= s1_valid_q;
                    if (s1_valid_q) begin
                        s2_quot_q     <= q1_quot;
                        s2_round_up_q <= q1_round_up;
                        s2_raw32_q    <= s1_raw32_q;
                        s2_bias_sat_q <= s1_bias_sat_q;
                        s2_quant_en_q <= s1_quant_en_q;
                        s2_zp_q       <= s1_zp_q;
                    end
                end
            end

            // S3: 50-bit signed RNE rounding + zero_point add + INT8 clamp (registered output)
            wire signed [49:0] q1_sum_s50   = $signed({s2_quot_q[48], s2_quot_q}) +
                                              $signed({{42{s2_zp_q[7]}}, s2_zp_q}) +
                                              (s2_round_up_q ? 50'sd1 : 50'sd0);

            wire               q1_hi        = !q1_sum_s50[49] && (|q1_sum_s50[48:7]);
            wire               q1_lo        =  q1_sum_s50[49] && !(&q1_sum_s50[48:7]);
            wire               b1_hi        = !s2_raw32_q[31] && (|s2_raw32_q[30:7]);
            wire               b1_lo        =  s2_raw32_q[31] && !(&s2_raw32_q[30:7]);

            wire signed [7:0]  next_int8    = s2_quant_en_q ?
                                              (q1_hi ? 8'sd127 : (q1_lo ? -8'sd128 : q1_sum_s50[7:0])) :
                                              (b1_hi ? 8'sd127 : (b1_lo ? -8'sd128 : s2_raw32_q[7:0]));
            wire               next_clamp   = s2_quant_en_q ? (q1_hi || q1_lo) : (b1_hi || b1_lo);

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    valid_o     <= 1'b0;
                    out_int8_o  <= 8'sd0;
                    out_raw32_o <= 32'sd0;
                    sat_flag_o  <= 1'b0;
                end else begin
                    valid_o <= s2_valid_q;
                    if (s2_valid_q) begin
                        out_int8_o  <= next_int8;
                        out_raw32_o <= s2_raw32_q;
                        sat_flag_o  <= s2_bias_sat_q || next_clamp;
                    end else begin
                        sat_flag_o  <= 1'b0;
                    end
                end
            end
        end
    endgenerate

endmodule
