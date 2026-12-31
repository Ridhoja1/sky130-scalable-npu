`timescale 1ns / 1ps

module tb_npu_ppu;
    reg                clk;
    reg                rst_n;
    reg                valid_i;
    reg  signed [31:0] acc_i;
    reg  signed [31:0] bias_i;
    reg                relu_en_i;
    reg                quant_en_i;
    reg  [5:0]         shift_amt_i;
    reg  signed [7:0]  zero_point_i;
    reg  [15:0]        mult_m0_i;

    // Mode 0 (Lite, 2-cycle registered pipeline)
    wire               m0_valid_o;
    wire signed [7:0]  m0_int8_o;
    wire signed [31:0] m0_raw32_o;
    wire               m0_sat_o;

    npu_ppu #(
        .PPU_MODE (0)
    ) dut_m0 (
        .clk          (clk),
        .rst_n        (rst_n),
        .valid_i      (valid_i),
        .acc_i        (acc_i),
        .bias_i       (bias_i),
        .relu_en_i    (relu_en_i),
        .quant_en_i   (quant_en_i),
        .shift_amt_i  (shift_amt_i),
        .zero_point_i (zero_point_i),
        .mult_m0_i    (mult_m0_i),
        .valid_o      (m0_valid_o),
        .out_int8_o   (m0_int8_o),
        .out_raw32_o  (m0_raw32_o),
        .sat_flag_o   (m0_sat_o)
    );

    // Mode 1 (Full TFLite/PyTorch, 4-cycle registered pipeline)
    wire               m1_valid_o;
    wire signed [7:0]  m1_int8_o;
    wire signed [31:0] m1_raw32_o;
    wire               m1_sat_o;

    npu_ppu #(
        .PPU_MODE (1)
    ) dut_m1 (
        .clk          (clk),
        .rst_n        (rst_n),
        .valid_i      (valid_i),
        .acc_i        (acc_i),
        .bias_i       (bias_i),
        .relu_en_i    (relu_en_i),
        .quant_en_i   (quant_en_i),
        .shift_amt_i  (shift_amt_i),
        .zero_point_i (zero_point_i),
        .mult_m0_i    (mult_m0_i),
        .valid_o      (m1_valid_o),
        .out_int8_o   (m1_int8_o),
        .out_raw32_o  (m1_raw32_o),
        .sat_flag_o   (m1_sat_o)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer checks;

    task run_case(
        input signed [31:0] t_acc,
        input signed [31:0] t_bias,
        input               t_relu,
        input               t_quant,
        input [5:0]         t_shift,
        input signed [7:0]  t_zp,
        input [15:0]        t_m0,
        input signed [31:0] exp_raw32,
        input signed [7:0]  exp_m0_i8,
        input               exp_m0_sat,
        input signed [7:0]  exp_m1_i8,
        input               exp_m1_sat,
        input [127:0]       label
    );
        begin
            @(negedge clk);
            valid_i      = 1'b1;
            acc_i        = t_acc;
            bias_i       = t_bias;
            relu_en_i    = t_relu;
            quant_en_i   = t_quant;
            shift_amt_i  = t_shift;
            zero_point_i = t_zp;
            mult_m0_i    = t_m0;

            // Cycle 1: Mode 0 in S1 (NOT yet valid), Mode 1 NOT yet valid
            @(posedge clk); #1;
            if (m0_valid_o !== 1'b0 || m1_valid_o !== 1'b0) begin
                $display("FAIL %s latency cyc1 m0_v=%b m1_v=%b", label, m0_valid_o, m1_valid_o);
                $fatal(1);
            end

            @(negedge clk);
            valid_i = 1'b0;

            // Cycle 2: Mode 0 valid (2-cycle pipeline), Mode 1 NOT yet valid
            @(posedge clk); #1;
            if (m0_valid_o !== 1'b1 || m1_valid_o !== 1'b0) begin
                $display("FAIL %s latency cyc2 m0_v=%b m1_v=%b", label, m0_valid_o, m1_valid_o);
                $fatal(1);
            end
            if (m0_raw32_o !== exp_raw32 || m0_int8_o !== exp_m0_i8 || m0_sat_o !== exp_m0_sat) begin
                $display("FAIL %s M0 raw=%0d(exp %0d) i8=%0d(exp %0d) sat=%b(exp %b)",
                         label, m0_raw32_o, exp_raw32, m0_int8_o, exp_m0_i8, m0_sat_o, exp_m0_sat);
                $fatal(1);
            end

            // Cycle 3: Mode 0 idle & sat cleared, Mode 1 NOT yet valid (4-cycle pipeline)
            @(posedge clk); #1;
            if (m0_valid_o !== 1'b0 || m1_valid_o !== 1'b0 || m0_sat_o !== 1'b0) begin
                $display("FAIL %s latency cyc3 m0_v=%b m1_v=%b m0_s=%b", label, m0_valid_o, m1_valid_o, m0_sat_o);
                $fatal(1);
            end

            // Cycle 4: Mode 0 idle, Mode 1 valid
            @(posedge clk); #1;
            if (m0_valid_o !== 1'b0 || m1_valid_o !== 1'b1) begin
                $display("FAIL %s latency cyc4 m0_v=%b m1_v=%b", label, m0_valid_o, m1_valid_o);
                $fatal(1);
            end
            if (m1_raw32_o !== exp_raw32 || m1_int8_o !== exp_m1_i8 || m1_sat_o !== exp_m1_sat) begin
                $display("FAIL %s M1 raw=%0d(exp %0d) i8=%0d(exp %0d) sat=%b(exp %b)",
                         label, m1_raw32_o, exp_raw32, m1_int8_o, exp_m1_i8, m1_sat_o, exp_m1_sat);
                $fatal(1);
            end

            // Cycle 5: both idle, sat_flag cleared
            @(posedge clk); #1;
            if (m0_valid_o !== 1'b0 || m1_valid_o !== 1'b0 || m0_sat_o !== 1'b0 || m1_sat_o !== 1'b0) begin
                $display("FAIL %s cyc5 deassert m0_v=%b m1_v=%b m0_s=%b m1_s=%b",
                         label, m0_valid_o, m1_valid_o, m0_sat_o, m1_sat_o);
                $fatal(1);
            end

            checks = checks + 1;
        end
    endtask

    task test_rne_shift(input integer sh);
        reg signed [31:0] half_val;
        begin
            half_val = 32'sd1 <<< (sh - 1);
            // +0.5 -> 0, -0.5 -> 0
            run_case( half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd1,  half_val, 8'sd0, 1'b0, 8'sd0, 1'b0, "RNE+0.5");
            run_case(-half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd1, -half_val, 8'sd0, 1'b0, 8'sd0, 1'b0, "RNE-0.5");
            if (sh <= 24) begin
                // +1.5 -> 2, -1.5 -> -2, +2.5 -> 2, -2.5 -> -2
                run_case( 3 * half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd1,  3 * half_val,  8'sd2, 1'b0,  8'sd2, 1'b0, "RNE+1.5");
                run_case(-3 * half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd1, -3 * half_val, -8'sd2, 1'b0, -8'sd2, 1'b0, "RNE-1.5");
                run_case( 5 * half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd1,  5 * half_val,  8'sd2, 1'b0,  8'sd2, 1'b0, "RNE+2.5");
                run_case(-5 * half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd1, -5 * half_val, -8'sd2, 1'b0, -8'sd2, 1'b0, "RNE-2.5");
            end else begin
                // sh == 31: test +1.5/-1.5/+2.5/-2.5 in Mode 1 via mult_m0=3,5 (Mode 0 gets half_val -> 0)
                run_case( half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd3,  half_val, 8'sd0, 1'b0,  8'sd2, 1'b0, "RNE31+1.5");
                run_case(-half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd3, -half_val, 8'sd0, 1'b0, -8'sd2, 1'b0, "RNE31-1.5");
                run_case( half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd5,  half_val, 8'sd0, 1'b0,  8'sd2, 1'b0, "RNE31+2.5");
                run_case(-half_val, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd5, -half_val, 8'sd0, 1'b0, -8'sd2, 1'b0, "RNE31-2.5");
            end
            // Non-ties: check sticky bit at shifts >= 2
            if (sh >= 2) begin
                run_case( half_val + 1, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd1,  half_val + 1,  8'sd1, 1'b0,  8'sd1, 1'b0, "RNE+0.5+s");
                run_case(-half_val - 1, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd1, -half_val - 1, -8'sd1, 1'b0, -8'sd1, 1'b0, "RNE-0.5-s");
                run_case(-half_val + 1, 32'sd0, 1'b0, 1'b1, sh[5:0], 8'sd0, 16'd1, -half_val + 1,  8'sd0, 1'b0,  8'sd0, 1'b0, "RNE-0.5+s");
            end
        end
    endtask

    initial begin
        rst_n = 0; valid_i = 0; acc_i = 0; bias_i = 0;
        relu_en_i = 0; quant_en_i = 0; shift_amt_i = 0; zero_point_i = 0; mult_m0_i = 16'd1;
        checks = 0;

        repeat (2) @(posedge clk);
        @(negedge clk); rst_n = 1;

        // 1. Shift = 0 identity (with quant_en=1, mult_m0=1)
        run_case( 32'sd42,  32'sd0, 1'b0, 1'b1, 6'd0, 8'sd0, 16'd1,  32'sd42,  8'sd42, 1'b0,  8'sd42, 1'b0, "SH0_POS");
        run_case(-32'sd42,  32'sd0, 1'b0, 1'b1, 6'd0, 8'sd0, 16'd1, -32'sd42, -8'sd42, 1'b0, -8'sd42, 1'b0, "SH0_NEG");

        // 2. RNE ties (+0.5/+1.5/+2.5/-0.5/-1.5/-2.5) at shifts 1,2,7,15,24,31
        test_rne_shift(1);
        test_rne_shift(2);
        test_rne_shift(7);
        test_rne_shift(15);
        test_rne_shift(24);
        test_rne_shift(31);

        // 3. ReLU ON vs OFF
        run_case(-32'sd50,  32'sd10, 1'b1, 1'b0, 6'd4, 8'sd9, 16'd5,  32'sd0,   8'sd0,  1'b0,  8'sd0,  1'b0, "RELU_ON_NEG");
        run_case(-32'sd50,  32'sd10, 1'b0, 1'b0, 6'd4, 8'sd9, 16'd5, -32'sd40, -8'sd40, 1'b0, -8'sd40, 1'b0, "RELU_OFF_NEG");
        run_case( 32'sd50, -32'sd10, 1'b1, 1'b0, 6'd4, 8'sd9, 16'd5,  32'sd40,  8'sd40, 1'b0,  8'sd40, 1'b0, "RELU_ON_POS");

        // 4. quant_en=0 bypasses shift & zero_point, still clamps [-128,+127]
        run_case( 32'sd200,  32'sd0, 1'b0, 1'b0, 6'd4,  8'sd50, 16'd9,  32'sd200,  8'sd127, 1'b1,  8'sd127, 1'b1, "Q0_CLAMP_HI");
        run_case(-32'sd200,  32'sd0, 1'b0, 1'b0, 6'd4, -8'sd50, 16'd9, -32'sd200, -8'sd128, 1'b1, -8'sd128, 1'b1, "Q0_CLAMP_LO");
        run_case( 32'sd127,  32'sd0, 1'b0, 1'b0, 6'd4,  8'sd10, 16'd9,  32'sd127,  8'sd127, 1'b0,  8'sd127, 1'b0, "Q0_EXACT_HI");
        run_case(-32'sd128,  32'sd0, 1'b0, 1'b0, 6'd4, -8'sd10, 16'd9, -32'sd128, -8'sd128, 1'b0, -8'sd128, 1'b0, "Q0_EXACT_LO");

        // 5. Negative & positive zero_point + INT8 clamp boundaries
        run_case( 32'sd100,  32'sd0, 1'b0, 1'b1, 6'd0,  8'sd27, 16'd1,  32'sd100,  8'sd127, 1'b0,  8'sd127, 1'b0, "ZP_POS_EXACT");
        run_case( 32'sd100,  32'sd0, 1'b0, 1'b1, 6'd0,  8'sd28, 16'd1,  32'sd100,  8'sd127, 1'b1,  8'sd127, 1'b1, "ZP_POS_CLAMP");
        run_case(-32'sd100,  32'sd0, 1'b0, 1'b1, 6'd0, -8'sd28, 16'd1, -32'sd100, -8'sd128, 1'b0, -8'sd128, 1'b0, "ZP_NEG_EXACT");
        run_case(-32'sd100,  32'sd0, 1'b0, 1'b1, 6'd0, -8'sd29, 16'd1, -32'sd100, -8'sd128, 1'b1, -8'sd128, 1'b1, "ZP_NEG_CLAMP");
        run_case( 32'sd0,    32'sd0, 1'b0, 1'b1, 6'd0, -8'sd128, 16'd1, 32'sd0,   -8'sd128, 1'b0, -8'sd128, 1'b0, "ZP_MIN_I8");
        run_case( 32'sd1000, 32'sd0, 1'b0, 1'b1, 6'd3, -8'sd10,  16'd1, 32'sd1000, 8'sd115, 1'b0,  8'sd115, 1'b0, "ZP_NEG_SHIFT");

        // 6. Bias INT32 positive and negative saturation (sat_flag stays 1 even after shift)
        run_case(32'sh7FFF_FFFF,  32'sd10, 1'b0, 1'b1, 6'd24, 8'sd0, 16'd1, 32'sh7FFF_FFFF,  8'sd127, 1'b1,  8'sd127, 1'b1, "BIAS_SAT_POS");
        run_case(32'sh8000_0000, -32'sd10, 1'b0, 1'b1, 6'd24, 8'sd0, 16'd1, 32'sh8000_0000, -8'sd128, 1'b1, -8'sd128, 1'b1, "BIAS_SAT_NEG");
        run_case(32'sh7FFF_FFFF,  32'sd1,  1'b0, 1'b1, 6'd31, 8'sd0, 16'd1, 32'sh7FFF_FFFF,  8'sd1,   1'b1,  8'sd1,   1'b1, "BIAS_SAT_FLAG");
        run_case(32'sh8000_0000, -32'sd1,  1'b1, 1'b1, 6'd31, 8'sd0, 16'd1, 32'sd0,           8'sd0,   1'b1,  8'sd0,   1'b1, "BIAS_SAT_RELU");

        // 7. Full TFLite/PyTorch 49-bit multiplier path (shift > 31, max m0=65535)
        // 32'sd1000 * 16'd32768 = 32,768,000 -> >> 15 = 1000; >> 18 = 125
        run_case(32'sd1000, 32'sd0, 1'b0, 1'b1, 6'd18, 8'sd0, 16'd32768, 32'sd1000, 8'sd0, 1'b0, 8'sd125, 1'b0, "M1_M0_32768");
        // Max positive INT32 * 65535 >> 47: (2^31-1)*(2^16-1)/2^47 ~= 0.999985 -> rounds to 1
        run_case(32'sh7FFF_FFFF, 32'sd0, 1'b0, 1'b1, 6'd47, 8'sd0, 16'd65535, 32'sh7FFF_FFFF, 8'sd1, 1'b0, 8'sd1, 1'b0, "M1_SH47_MAX");
        // Shift clamp (>47 -> 47 for Mode 1, >31 -> 31 for Mode 0)
        run_case(32'sh7FFF_FFFF, 32'sd0, 1'b0, 1'b1, 6'd63, 8'sd0, 16'd65535, 32'sh7FFF_FFFF, 8'sd1, 1'b0, 8'sd1, 1'b0, "M1_SH63_CLMP");
        // Min negative INT32 * 65535 >> 47: (-2^31)*(2^16-1)/2^47 ~= -0.999985 -> rounds to -1
        run_case(32'sh8000_0000, 32'sd0, 1'b0, 1'b1, 6'd47, 8'sd0, 16'd65535, 32'sh8000_0000, -8'sd1, 1'b0, -8'sd1, 1'b0, "M1_SH47_MIN");
        // Exact 49-bit RNE tie at sh=47: acc = 2^30, m0 = 2^16 (not representable), test acc=2^30, m0=32768 -> 2^45 (0.25 -> 0); acc=2^31-1, m0=32769 -> test sticky
        run_case(32'sh4000_0000, 32'sd0, 1'b0, 1'b1, 6'd40, 8'sd0, 16'd1024, 32'sh4000_0000, 8'sd0, 1'b0, 8'sd1, 1'b0, "M1_SH40_EX1");
        // Exact tie at sh=41: 2^30 * 1024 = 2^40 = 0.5 * 2^41 -> RNE to 0
        run_case(32'sh4000_0000, 32'sd0, 1'b0, 1'b1, 6'd41, 8'sd0, 16'd1024, 32'sh4000_0000, 8'sd0, 1'b0, 8'sd0, 1'b0, "M1_SH41_TIE");

        // 8. Back-to-back streaming alignment check (3 consecutive valid cycles; M0=2cyc, M1=4cyc)
        @(negedge clk);
        valid_i = 1'b1; acc_i = 32'sd10; bias_i = 32'sd5; relu_en_i = 1'b1; quant_en_i = 1'b1;
        shift_amt_i = 6'd0; zero_point_i = 8'sd0; mult_m0_i = 16'd2; // raw=15, m0=15, m1=30
        @(posedge clk); #1;
        if (m0_valid_o !== 1'b0 || m1_valid_o !== 1'b0) begin
            $display("FAIL STREAM cyc1 m0_v=%b m1_v=%b", m0_valid_o, m1_valid_o);
            $fatal(1);
        end
        @(negedge clk);
        acc_i = -32'sd20; bias_i = 32'sd0; relu_en_i = 1'b1; mult_m0_i = 16'd5; // raw=0, m0=0, m1=0
        @(posedge clk); #1;
        if (m0_valid_o !== 1'b1 || m0_int8_o !== 8'sd15 || m1_valid_o !== 1'b0) begin
            $display("FAIL STREAM cyc2 m0_v=%b m0_i8=%0d m1_v=%b", m0_valid_o, m0_int8_o, m1_valid_o);
            $fatal(1);
        end
        @(negedge clk);
        acc_i = 32'sd300; bias_i = 32'sd0; relu_en_i = 1'b0; mult_m0_i = 16'd1; // raw=300, sat=1
        @(posedge clk); #1;
        if (m0_valid_o !== 1'b1 || m0_int8_o !== 8'sd0 || m1_valid_o !== 1'b0) begin
            $display("FAIL STREAM cyc3 m0_v=%b m0_i8=%0d m1_v=%b", m0_valid_o, m0_int8_o, m1_valid_o);
            $fatal(1);
        end
        @(negedge clk);
        valid_i = 1'b0;
        @(posedge clk); #1;
        if (m0_valid_o !== 1'b1 || m0_int8_o !== 8'sd127 || m0_sat_o !== 1'b1 || m1_valid_o !== 1'b1 || m1_int8_o !== 8'sd30 || m1_raw32_o !== 32'sd15 || m1_sat_o !== 1'b0) begin
            $display("FAIL STREAM cyc4 m0_v=%b m0_i8=%0d m0_sat=%b m1_v=%b m1_i8=%0d m1_raw=%0d",
                     m0_valid_o, m0_int8_o, m0_sat_o, m1_valid_o, m1_int8_o, m1_raw32_o);
            $fatal(1);
        end
        @(posedge clk); #1;
        if (m0_valid_o !== 1'b0 || m0_sat_o !== 1'b0 || m1_valid_o !== 1'b1 || m1_int8_o !== 8'sd0 || m1_raw32_o !== 32'sd0 || m1_sat_o !== 1'b0) begin
            $display("FAIL STREAM cyc5 m0_v=%b m0_s=%b m1_v=%b m1_i8=%0d m1_raw=%0d",
                     m0_valid_o, m0_sat_o, m1_valid_o, m1_int8_o, m1_raw32_o);
            $fatal(1);
        end
        @(posedge clk); #1;
        if (m0_valid_o !== 1'b0 || m1_valid_o !== 1'b1 || m1_int8_o !== 8'sd127 || m1_sat_o !== 1'b1 || m1_raw32_o !== 32'sd300) begin
            $display("FAIL STREAM cyc6 m1_v=%b m1_i8=%0d m1_sat=%b m1_raw=%0d",
                     m1_valid_o, m1_int8_o, m1_sat_o, m1_raw32_o);
            $fatal(1);
        end
        @(posedge clk); #1;
        if (m0_valid_o !== 1'b0 || m1_valid_o !== 1'b0 || m1_sat_o !== 1'b0) begin
            $display("FAIL STREAM cyc7 m1_v=%b m1_sat=%b", m1_valid_o, m1_sat_o);
            $fatal(1);
        end
        checks = checks + 1;

        $display("TB_NPU_PPU_PASS checks=%0d", checks);
        $finish;
    end
endmodule
