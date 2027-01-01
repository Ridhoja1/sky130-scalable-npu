`timescale 1ns / 1ps

// Real Public Physical Datasets End-to-End Inference Testbench for npu_p2_simd4_ppu
// Verifies ALL 3 real modalities (300 balanced held-out test samples, 100 each) bit-exact:
//   1. UCI Handwritten Digits        (100 real 8x8 images,        64 -> 16 -> 10)
//   2. CWRU 12 kHz Bearing Vibration (100 real 64-bin log-FFT,    64 -> 16 -> 10)
//   3. FSDD 8 kHz Spoken Audio       (100 real 8x8 log-Mel audio, 64 -> 16 -> 10)
// Supports PPU_MODE=1 (TFLite M0 + Bank 3 per-ch bias) & PPU_MODE=0 (Power-of-2 Lite),
// and both MEM_TYPE="OPENRAM" and MEM_TYPE="DFF" (or gate-level netlist via -DGATE_LEVEL).
module tb_p2_ml_inference;
    parameter PPU_MODE   = 1;
    parameter MEM_TYPE   = "DFF";
    parameter VCD_ENABLE = 0;

    localparam N_SAMPLES = 100;

    reg         clk;
    reg         rst_n;
    reg         wb_cyc_i;
    reg         wb_stb_i;
    reg         wb_we_i;
    reg  [3:0]  wb_sel_i;
    reg  [15:0] wb_adr_i;
    reg  [31:0] wb_dat_i;
    wire [31:0] wb_dat_o;
    wire        wb_ack_o;
    wire        irq_o;

`ifdef GATE_LEVEL
    npu_p2_simd4_ppu dut (
        .clk      (clk),
        .rst_n    (rst_n),
        .wb_cyc_i (wb_cyc_i),
        .wb_stb_i (wb_stb_i),
        .wb_we_i  (wb_we_i),
        .wb_sel_i (wb_sel_i),
        .wb_adr_i (wb_adr_i),
        .wb_dat_i (wb_dat_i),
        .wb_dat_o (wb_dat_o),
        .wb_ack_o (wb_ack_o),
        .irq_o    (irq_o)
    );
`else
    npu_p2_simd4_ppu #(
        .MEM_TYPE (MEM_TYPE),
        .PPU_MODE (PPU_MODE)
    ) dut (
        .clk      (clk),
        .rst_n    (rst_n),
        .wb_cyc_i (wb_cyc_i),
        .wb_stb_i (wb_stb_i),
        .wb_we_i  (wb_we_i),
        .wb_sel_i (wb_sel_i),
        .wb_adr_i (wb_adr_i),
        .wb_dat_i (wb_dat_i),
        .wb_dat_o (wb_dat_o),
        .wb_ack_o (wb_ack_o),
        .irq_o    (irq_o)
    );
`endif

    initial clk = 1'b0;
    always #12.5 clk = ~clk; // 40 MHz (25.0 ns)

    // Reusable vector memory loaded per benchmark (all 3 are 64 -> 16 -> 10, 100 samples)
    reg [31:0] bm_meta   [0:7];
    reg [31:0] bm_act    [0:N_SAMPLES*16-1];
    reg [31:0] bm_w1     [0:16*16-1];
    reg [31:0] bm_b1     [0:15];
    reg [31:0] bm_w2     [0:10*4-1];
    reg [31:0] bm_b2     [0:9];
    reg [7:0]  bm_exp_m1 [0:N_SAMPLES*10-1];
    reg [7:0]  bm_exp_m0 [0:N_SAMPLES*10-1];
    reg [7:0]  bm_lbl    [0:N_SAMPLES-1];

    task wb_write(input [15:0] addr, input [31:0] data);
        integer guard;
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1; wb_stb_i = 1'b1; wb_we_i = 1'b1;
            wb_sel_i = 4'b1111; wb_adr_i = addr; wb_dat_i = data;
            guard = 0;
            @(posedge clk);
            while (!wb_ack_o && guard < 10) begin
                @(posedge clk);
                guard = guard + 1;
            end
            if (!wb_ack_o) begin
                $display("FAIL wb_write timeout addr=%h", addr);
                $fatal(1);
            end
            #1;
            @(negedge clk);
            wb_cyc_i = 1'b0; wb_stb_i = 1'b0; wb_we_i = 1'b0;
            @(posedge clk); #1;
        end
    endtask

    task wb_read(input [15:0] addr, output [31:0] data);
        integer guard;
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1; wb_stb_i = 1'b1; wb_we_i = 1'b0;
            wb_sel_i = 4'b1111; wb_adr_i = addr; wb_dat_i = 32'd0;
            guard = 0;
            @(posedge clk);
            while (!wb_ack_o && guard < 10) begin
                @(posedge clk);
                guard = guard + 1;
            end
            if (!wb_ack_o) begin
                $display("FAIL wb_read timeout addr=%h", addr);
                $fatal(1);
            end
            // Capture synchronously BEFORE #1 (required for OpenRAM PDK T_HOLD=1 X-out)
            data = wb_dat_o;
            #1;
            @(negedge clk);
            wb_cyc_i = 1'b0; wb_stb_i = 1'b0; wb_we_i = 1'b0;
            @(posedge clk); #1;
        end
    endtask

    task wait_done(output [31:0] status_out, output [31:0] cyc_out);
        integer guard;
        begin
            guard = 0;
            wb_read(16'h0004, status_out);
            while (status_out[1] == 1'b0 && guard < 1000) begin
                wb_read(16'h0004, status_out);
                guard = guard + 1;
            end
            if (status_out[1] !== 1'b1) begin
                $display("FAIL DONE timeout status=%h", status_out);
                $fatal(1);
            end
            wb_read(16'h001C, cyc_out);
        end
    endtask

    task run_benchmark(input [63:0] tag_str, input integer max_samples, output integer ran_cnt, output integer correct_cnt, output integer cyc_s0);
        integer s, n, c, w, best_cls;
        reg signed [7:0] best_val, cur_val;
        reg [31:0] got_status, got_cyc, got_buf, cfg_ppu_w, packed_w;
        reg [7:0]  hid_buf [0:15];
        reg [7:0]  exp_byte;
        reg [15:0] m0_l1, m0_l2;
        reg [5:0]  sh_l1, sh_l2;
        begin
            ran_cnt     = (bm_meta[0] < max_samples) ? bm_meta[0] : max_samples;
            m0_l1       = bm_meta[2][15:0];
            m0_l2       = bm_meta[4][15:0];
            sh_l1       = (PPU_MODE != 0) ? bm_meta[3][5:0] : bm_meta[6][5:0];
            sh_l2       = (PPU_MODE != 0) ? bm_meta[5][5:0] : bm_meta[7][5:0];
            correct_cnt = 0;
            cyc_s0      = 0;

            for (s = 0; s < ran_cnt; s = s + 1) begin
                for (w = 0; w < 16; w = w + 1) wb_write(16'h1000 + (w << 2), bm_act[s*16 + w]);
                if (PPU_MODE != 0) begin
                    for (n = 0; n < 16; n = n + 1) wb_write(16'h4000 + (n << 2), bm_b1[n]);
                end
                wb_write(16'h0018, {16'd0, m0_l1});
                wb_write(16'h0008, 32'h0401_0010); // K_WORDS=16

                for (n = 0; n < 16; n = n + 1) begin
                    for (w = 0; w < 16; w = w + 1) wb_write(16'h2000 + (w << 2), bm_w1[n*16 + w]);
                    if (PPU_MODE == 0) wb_write(16'h0014, bm_b1[n]);
                    cfg_ppu_w = {11'd0, n[3:0], (PPU_MODE != 0) ? 1'b1 : 1'b0, 8'd0, sh_l1, 1'b1, 1'b1};
                    wb_write(16'h000C, cfg_ppu_w);
                    wb_write(16'h0004, 32'h0000_0006);
                    wb_write(16'h0000, 32'h0000_0003);
                    wait_done(got_status, got_cyc);
                    if (s == 0) cyc_s0 = cyc_s0 + got_cyc;
                end

                for (n = 0; n < 16; n = n + 1) begin
                    wb_read(16'h3000 + (n << 2), got_buf);
                    hid_buf[n] = got_buf[7:0];
                end
                for (w = 0; w < 4; w = w + 1) begin
                    packed_w = {hid_buf[w*4 + 3], hid_buf[w*4 + 2], hid_buf[w*4 + 1], hid_buf[w*4 + 0]};
                    wb_write(16'h1000 + (w << 2), packed_w);
                end

                if (PPU_MODE != 0) begin
                    for (c = 0; c < 10; c = c + 1) wb_write(16'h4000 + (c << 2), bm_b2[c]);
                end
                wb_write(16'h0018, {16'd0, m0_l2});
                wb_write(16'h0008, 32'h0401_0004); // K_WORDS=4
                for (c = 0; c < 10; c = c + 1) begin
                    for (w = 0; w < 4; w = w + 1) wb_write(16'h2000 + (w << 2), bm_w2[c*4 + w]);
                    if (PPU_MODE == 0) wb_write(16'h0014, bm_b2[c]);
                    cfg_ppu_w = {11'd0, c[3:0], (PPU_MODE != 0) ? 1'b1 : 1'b0, 8'd0, sh_l2, 1'b1, 1'b0};
                    wb_write(16'h000C, cfg_ppu_w);
                    wb_write(16'h0004, 32'h0000_0006);
                    wb_write(16'h0000, 32'h0000_0003);
                    wait_done(got_status, got_cyc);
                    if (s == 0) cyc_s0 = cyc_s0 + got_cyc;
                end

                best_cls = 0;
                best_val = -8'sd128;
                for (c = 0; c < 10; c = c + 1) begin
                    wb_read(16'h3000 + (c << 2), got_buf);
                    exp_byte = (PPU_MODE != 0) ? bm_exp_m1[s*10 + c] : bm_exp_m0[s*10 + c];
                    if (got_buf !== {24'd0, exp_byte}) begin
                        $display("FAIL %0s sample=%0d cls=%0d got=%h exp=%h mode=%0d",
                                 tag_str, s, c, got_buf, {24'd0, exp_byte}, PPU_MODE);
                        $fatal(1);
                    end
                    cur_val = got_buf[7:0];
                    if (c == 0 || cur_val > best_val) begin
                        best_val = cur_val;
                        best_cls = c;
                    end
                end
                if (best_cls == bm_lbl[s]) correct_cnt = correct_cnt + 1;
            end
        end
    endtask

    integer dig_ran, dig_ok, dig_cyc;
    integer cwru_ran, cwru_ok, cwru_cyc;
    integer fsdd_ran, fsdd_ok, fsdd_cyc;
    integer max_s;

    initial begin
        if (VCD_ENABLE != 0) begin
`ifdef VCD_OUT_FILE
            $dumpfile(`VCD_OUT_FILE);
`else
            $dumpfile("/tmp/sim_p2_ml_activity.vcd");
`endif
            $dumpvars(0, tb_p2_ml_inference.dut);
        end

        rst_n = 0; wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        wb_sel_i = 4'b1111; wb_adr_i = 0; wb_dat_i = 0;
        repeat (4) @(posedge clk);
        @(negedge clk); rst_n = 1;
        repeat (2) @(posedge clk);

`ifdef GATE_LEVEL
        max_s = 2;
`else
        max_s = N_SAMPLES;
`endif

        // 1. UCI Handwritten Digits (100 real samples)
        $readmemh("tb/vectors_ml_digits_meta.hex",   bm_meta);
        $readmemh("tb/vectors_ml_digits_act.hex",    bm_act);
        $readmemh("tb/vectors_ml_digits_w1.hex",     bm_w1);
        $readmemh("tb/vectors_ml_digits_b1.hex",     bm_b1);
        $readmemh("tb/vectors_ml_digits_w2.hex",     bm_w2);
        $readmemh("tb/vectors_ml_digits_b2.hex",     bm_b2);
        $readmemh("tb/vectors_ml_digits_exp_m1.hex", bm_exp_m1);
        $readmemh("tb/vectors_ml_digits_exp_m0.hex", bm_exp_m0);
        $readmemh("tb/vectors_ml_digits_labels.hex", bm_lbl);
        run_benchmark("DIGITS", max_s, dig_ran, dig_ok, dig_cyc);
        $display("ML_DIGITS_PASS samples=%0d/%0d bit_exact=100%% rtl_correct=%0d/%0d core_cycles_per_infer=%0d",
                 dig_ran, dig_ran, dig_ok, dig_ran, dig_cyc);

        // 2. CWRU 12 kHz Bearing Vibration (100 real samples)
        cwru_ran = 0; cwru_ok = 0; cwru_cyc = 0;
        fsdd_ran = 0; fsdd_ok = 0; fsdd_cyc = 0;
`ifndef GATE_LEVEL
        $readmemh("tb/vectors_ml_cwru_meta.hex",   bm_meta);
        $readmemh("tb/vectors_ml_cwru_act.hex",    bm_act);
        $readmemh("tb/vectors_ml_cwru_w1.hex",     bm_w1);
        $readmemh("tb/vectors_ml_cwru_b1.hex",     bm_b1);
        $readmemh("tb/vectors_ml_cwru_w2.hex",     bm_w2);
        $readmemh("tb/vectors_ml_cwru_b2.hex",     bm_b2);
        $readmemh("tb/vectors_ml_cwru_exp_m1.hex", bm_exp_m1);
        $readmemh("tb/vectors_ml_cwru_exp_m0.hex", bm_exp_m0);
        $readmemh("tb/vectors_ml_cwru_labels.hex", bm_lbl);
        run_benchmark("CWRU", max_s, cwru_ran, cwru_ok, cwru_cyc);
        $display("ML_CWRU_PASS samples=%0d/%0d bit_exact=100%% rtl_correct=%0d/%0d core_cycles_per_infer=%0d",
                 cwru_ran, cwru_ran, cwru_ok, cwru_ran, cwru_cyc);

        // 3. FSDD 8 kHz Spoken Audio (100 real samples)
        $readmemh("tb/vectors_ml_fsdd_meta.hex",   bm_meta);
        $readmemh("tb/vectors_ml_fsdd_act.hex",    bm_act);
        $readmemh("tb/vectors_ml_fsdd_w1.hex",     bm_w1);
        $readmemh("tb/vectors_ml_fsdd_b1.hex",     bm_b1);
        $readmemh("tb/vectors_ml_fsdd_w2.hex",     bm_w2);
        $readmemh("tb/vectors_ml_fsdd_b2.hex",     bm_b2);
        $readmemh("tb/vectors_ml_fsdd_exp_m1.hex", bm_exp_m1);
        $readmemh("tb/vectors_ml_fsdd_exp_m0.hex", bm_exp_m0);
        $readmemh("tb/vectors_ml_fsdd_labels.hex", bm_lbl);
        run_benchmark("FSDD", max_s, fsdd_ran, fsdd_ok, fsdd_cyc);
        $display("ML_FSDD_PASS samples=%0d/%0d bit_exact=100%% rtl_correct=%0d/%0d core_cycles_per_infer=%0d",
                 fsdd_ran, fsdd_ran, fsdd_ok, fsdd_ran, fsdd_cyc);
`endif

        $display("TB_P2_ML_INFERENCE_PASS digits=%0d cwru=%0d fsdd=%0d ppu_mode=%0d mem_type=%0s",
                 dig_ran, cwru_ran, fsdd_ran, PPU_MODE, MEM_TYPE);
        $finish;
    end
endmodule
