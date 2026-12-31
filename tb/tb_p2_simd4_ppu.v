`timescale 1ns / 1ps

// Phase 2 Full Integration Testbench for npu_p2_simd4_ppu
// Parameterized via -P overrides:
//   - PPU_MODE (0=Lite 1-cyc, 1=Full TFLite M0 + per-ch bias 2-cyc)
//   - MEM_TYPE ("DFF" | "FPGA_BSRAM" | "OPENRAM")
//   - VCD_ENABLE (1 to emit compact VCD for first 8 cases, 0 to skip)
//
// CRITICAL OpenRAM timing: sky130_sram_1kbyte_1rw1r_32x256_8.v clears dout to X
// at posedge+#1 and updates on negedge+#3. wb_read captures wb_dat_o synchronously
// AT the posedge where wb_ack_o == 1 (BEFORE #1).
module tb_p2_simd4_ppu;
    parameter PPU_MODE   = 1;
    parameter MEM_TYPE   = "DFF";
    parameter VCD_ENABLE = 1;

    localparam NUM_VEC_CASES = 126; // 4 YEKVO + 100 rand + 16 FC + 6 edge
    localparam MAX_K_WORDS   = 128;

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

    initial clk = 1'b0;
    always #12.5 clk = ~clk; // 25.0 ns (40 MHz)

    reg [255:0] meta_mem    [0:NUM_VEC_CASES-1];
    reg [31:0]  act_mem     [0:NUM_VEC_CASES*MAX_K_WORDS-1];
    reg [31:0]  wt_mem      [0:NUM_VEC_CASES*MAX_K_WORDS-1];
    reg [31:0]  fc_bias_mem [0:15];

    task wb_write(input [15:0] addr, input [31:0] data);
        integer guard;
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1;
            wb_stb_i = 1'b1;
            wb_we_i  = 1'b1;
            wb_sel_i = 4'b1111;
            wb_adr_i = addr;
            wb_dat_i = data;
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
            wb_cyc_i = 1'b0;
            wb_stb_i = 1'b0;
            wb_we_i  = 1'b0;
            @(posedge clk); #1;
        end
    endtask

    task wb_read(input [15:0] addr, output [31:0] data);
        integer guard;
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1;
            wb_stb_i = 1'b1;
            wb_we_i  = 1'b0;
            wb_sel_i = 4'b1111;
            wb_adr_i = addr;
            wb_dat_i = 32'd0;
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
            wb_cyc_i = 1'b0;
            wb_stb_i = 1'b0;
            wb_we_i  = 1'b0;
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

    integer c, w, n, rep;
    integer total_passed;
    integer words_to_load;
    reg [31:0] w0, w1, w2, w3, w4, w5, w6, w7;
    reg [15:0] k_words;
    reg        flag_uns, flag_clr;
    reg [5:0]  m1_sh;
    reg [31:0] cfg_ppu_eff;
    reg [31:0] exp_acc, exp_raw32, exp_outbuf;
    reg [7:0]  exp_int8;
    reg        exp_sat, quant_en_c;
    reg [3:0]  ch_idx_c;
    reg [31:0] got_status, got_cyc, got_acc, got_ppu_out, got_raw32, got_buf, got_sram_rb;
    reg [31:0] ctrl_word;
    reg [31:0] fc_exp_buf [0:15];

    initial begin
        if (VCD_ENABLE != 0) begin
            $dumpfile("results/p2_simd4/sim_p2.vcd");
            $dumpvars(1, tb_p2_simd4_ppu.dut);
        end

        $readmemh("tb/vectors_p2_meta.hex", meta_mem);
        $readmemh("tb/vectors_p2_act.hex", act_mem);
        $readmemh("tb/vectors_p2_wt.hex", wt_mem);
        $readmemh("tb/vectors_p2_fc_bias.hex", fc_bias_mem);

        rst_n = 0; wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        wb_sel_i = 4'b1111; wb_adr_i = 0; wb_dat_i = 0;
        total_passed = 0;

        repeat (4) @(posedge clk);
        @(negedge clk); rst_n = 1;
        repeat (2) @(posedge clk);

        // Verify STATUS ID fields: PHASE_ID=0x02, ARRAY_N=0x04, PPU_MODE_CAP=PPU_MODE[0]
        wb_read(16'h0004, got_status);
        if (got_status[31:24] !== 8'h02 || got_status[23:16] !== 8'h04 ||
            got_status[3] !== ((PPU_MODE != 0) ? 1'b1 : 1'b0)) begin
            $display("FAIL STATUS header=%h exp PHASE=02 N=04 CAP=%0d", got_status, (PPU_MODE != 0));
            $fatal(1);
        end

        // Preload FC per-channel biases into Bank 3 (0x4000..0x403C) when PPU_MODE == 1
        if (PPU_MODE != 0) begin
            for (n = 0; n < 16; n = n + 1) begin
                wb_write(16'h4000 + (n << 2), fc_bias_mem[n]);
            end
            // Read back one bias entry to confirm bank 3 mux
            wb_read(16'h4004, got_buf);
            if (got_buf !== fc_bias_mem[1]) begin
                $display("FAIL bias_tbl[1] readback got=%h exp=%h", got_buf, fc_bias_mem[1]);
                $fatal(1);
            end
        end

        // -----------------------------------------------------------------
        // Part A: 126 Golden-Generated Vectorized Cases
        //   0..3:     4 YEKVO parity workloads
        //   4..103:   100 random signed 4-lane INT8 dot-products
        //   104..119: 16-neuron Quantized FC Layer (K_WORDS=16, 64x16)
        //   120..125: 6 edge cases
        // -----------------------------------------------------------------
        for (c = 0; c < NUM_VEC_CASES; c = c + 1) begin
            w0 = meta_mem[c][255:224];
            w1 = meta_mem[c][223:192];
            w2 = meta_mem[c][191:160];
            w3 = meta_mem[c][159:128];
            w4 = meta_mem[c][127:96];
            w5 = meta_mem[c][95:64];
            w6 = meta_mem[c][63:32];
            w7 = meta_mem[c][31:0];

            k_words   = w0[15:0];
            flag_uns  = w0[16];
            flag_clr  = w0[17];
            m1_sh     = w0[29:24];
            exp_acc   = w4;
            quant_en_c = w1[1];
            ch_idx_c   = w1[20:17];

            if (PPU_MODE != 0) begin
                cfg_ppu_eff = {w1[31:8], m1_sh, w1[1:0]};
                exp_int8    = w6[15:8];
                exp_raw32   = w7;
                exp_sat     = w6[17];
            end else begin
                cfg_ppu_eff = w1;
                exp_int8    = w6[7:0];
                exp_raw32   = w5;
                exp_sat     = w6[16];
            end
            exp_outbuf = quant_en_c ? {24'd0, exp_int8} : exp_raw32;

            words_to_load = (k_words == 0) ? 1 : ((k_words > MAX_K_WORDS) ? MAX_K_WORDS : k_words);
            for (w = 0; w < words_to_load; w = w + 1) begin
                wb_write(16'h1000 + (w << 2), act_mem[c*MAX_K_WORDS + w]);
                wb_write(16'h2000 + (w << 2), wt_mem[c*MAX_K_WORDS + w]);
            end

            // Verify SRAM Port 0 readback for both Bank 0 and Bank 1 on first & full-depth cases
            if (c == 0 || c == 122) begin
                wb_read(16'h1000, got_sram_rb);
                if (got_sram_rb !== act_mem[c*MAX_K_WORDS]) begin
                    $display("FAIL SRAM Act[0] readback c=%0d got=%h exp=%h", c, got_sram_rb, act_mem[c*MAX_K_WORDS]);
                    $fatal(1);
                end
                wb_read(16'h2000, got_sram_rb);
                if (got_sram_rb !== wt_mem[c*MAX_K_WORDS]) begin
                    $display("FAIL SRAM Wt[0] readback c=%0d got=%h exp=%h", c, got_sram_rb, wt_mem[c*MAX_K_WORDS]);
                    $fatal(1);
                end
            end

            // Reload full FC per-channel bias table into Bank 3 right before FC layer (104..119)
            // so random cases 4..103 cannot mask any FC entry, and prove Bank 3 retention across 16 runs.
            if (PPU_MODE != 0 && c == 104) begin
                for (n = 0; n < 16; n = n + 1) begin
                    wb_write(16'h4000 + (n << 2), fc_bias_mem[n]);
                end
            end
            // For non-FC cases with per_ch_bias_en=1, load bias_tbl[ch_idx] explicitly.
            if (PPU_MODE != 0 && !(c >= 104 && c <= 119) && cfg_ppu_eff[16]) begin
                wb_write(16'h4000 + (ch_idx_c << 2), w3);
            end
            wb_write(16'h0014, w3);             // BIAS_VAL
            wb_write(16'h0018, w2);             // QUANT_MULT_M0
            wb_write(16'h000C, cfg_ppu_eff);    // CFG_PPU
            wb_write(16'h0008, {16'h0401, k_words}); // CFG_DIM

            // Clear sticky DONE/SAT before launch
            wb_write(16'h0004, 32'h0000_0006);
            ctrl_word = {27'd0, flag_uns, 1'b1, 1'b0, flag_clr, 1'b1};
            wb_write(16'h0000, ctrl_word);

            wait_done(got_status, got_cyc);
            wb_read(16'h0010, got_acc);
            wb_read(16'h0020, got_ppu_out);
            wb_read(16'h0024, got_raw32);
            wb_read(16'h3000 + (ch_idx_c << 2), got_buf);

            if (got_acc !== exp_acc || got_ppu_out !== {24'd0, exp_int8} ||
                got_raw32 !== exp_raw32 || got_buf !== exp_outbuf ||
                got_status[2] !== exp_sat) begin
                $display("FAIL c=%0d mode=%0d kw=%0d acc=%h/%h i8=%h/%h r32=%h/%h buf=%h/%h sat=%b/%b",
                         c, PPU_MODE, k_words, got_acc, exp_acc,
                         got_ppu_out[7:0], exp_int8, got_raw32, exp_raw32,
                         got_buf, exp_outbuf, got_status[2], exp_sat);
                $fatal(1);
            end

            if (c >= 104 && c <= 119) begin
                fc_exp_buf[c - 104] = exp_outbuf;
            end
            if (c < 4) begin
                $display("YEKVO_PARITY case=%0d k_words=%0d acc32=%0d mod256=%0d cycles=%0d",
                         c + 1, k_words, got_acc, got_acc[7:0], got_cyc);
            end
            if (c == 122) begin
                $display("SIMD4_512B_BENCH mode=%0d k_words=128 elems=512 acc32=%0d cycles=%0d",
                         PPU_MODE, got_acc, got_cyc);
            end
            if (VCD_ENABLE != 0 && c == 7) begin
                $dumpoff;
            end
            total_passed = total_passed + 1;
        end

        // Re-run FC Layer clean sweep to assert entire 0x3000..0x303C simultaneously untouched
        if (PPU_MODE != 0) begin
            for (n = 0; n < 16; n = n + 1) begin
                wb_write(16'h4000 + (n << 2), fc_bias_mem[n]);
            end
        end
        for (n = 0; n < 16; n = n + 1) begin
            c = 104 + n;
            w0 = meta_mem[c][255:224];
            w1 = meta_mem[c][223:192];
            w2 = meta_mem[c][191:160];
            w3 = meta_mem[c][159:128];
            m1_sh = w0[29:24];
            cfg_ppu_eff = (PPU_MODE != 0) ? {w1[31:8], m1_sh, w1[1:0]} : w1;
            if (n == 0) begin
                for (w = 0; w < 16; w = w + 1) begin
                    wb_write(16'h1000 + (w << 2), act_mem[c*MAX_K_WORDS + w]);
                end
            end
            for (w = 0; w < 16; w = w + 1) begin
                wb_write(16'h2000 + (w << 2), wt_mem[c*MAX_K_WORDS + w]);
            end
            wb_write(16'h0014, w3);
            wb_write(16'h0018, w2);
            wb_write(16'h000C, cfg_ppu_eff);
            wb_write(16'h0008, 32'h0401_0010);
            wb_write(16'h0004, 32'h0000_0006);
            wb_write(16'h0000, 32'h0000_0003);
            wait_done(got_status, got_cyc);
        end
        for (n = 0; n < 16; n = n + 1) begin
            wb_read(16'h3000 + (n << 2), got_buf);
            if (got_buf !== fc_exp_buf[n]) begin
                $display("FAIL FC out_buf[%0d] got=%h exp=%h", n, got_buf, fc_exp_buf[n]);
                $fatal(1);
            end
        end
        $display("FC_LAYER_16N_PASS mode=%0d mem=%0s out0=%0d out1=%0d",
                 PPU_MODE, MEM_TYPE, $signed(fc_exp_buf[0][7:0]), $signed(fc_exp_buf[1][7:0]));

        // -----------------------------------------------------------------
        // Part B (Case 127): Multi-Tile Accumulate (CLEAR_ACC=0) + Busy-Write Guard
        // -----------------------------------------------------------------
        wb_write(16'h0014, 32'd0);
        wb_write(16'h0018, 32'd1);
        wb_write(16'h000C, 32'h0000_0000); // raw32, no ReLU, ch_idx=0
        wb_write(16'h1000, 32'h0A0A_0A0A);
        wb_write(16'h1004, 32'h0A0A_0A0A);
        wb_write(16'h2000, 32'h0505_0505);
        wb_write(16'h2004, 32'h0505_0505);
        wb_write(16'h0008, 32'h0401_0002); // K_WORDS=2 (8 elems -> 400)
        wb_write(16'h0004, 32'h0000_0006);
        wb_write(16'h0000, 32'h0000_0003); // START=1, CLEAR_ACC=1
        wait_done(got_status, got_cyc);
        wb_read(16'h0010, got_acc);
        if (got_acc !== 32'd400) begin
            $display("FAIL Case 127 tile0 got=%0d exp=400", $signed(got_acc));
            $fatal(1);
        end

        // Tile 1: 16 words (64 bytes) of Act=-3 (0xFD), Wt=2 -> -384 plus 16 zero-padded words
        // (K_WORDS=32 keeps BUSY=1 for 36+ cycles so all 6 illegal writes land solidly mid-run).
        for (w = 0; w < 32; w = w + 1) begin
            wb_write(16'h1000 + (w << 2), (w < 16) ? 32'hFDFD_FDFD : 32'd0);
            wb_write(16'h2000 + (w << 2), (w < 16) ? 32'h0202_0202 : 32'd0);
        end
        wb_write(16'h0008, 32'h0401_0020); // K_WORDS=32
        wb_write(16'h0004, 32'h0000_0006);
        wb_write(16'h0000, 32'h0000_0001); // START=1, CLEAR_ACC=0

        // Attempt illegal writes while BUSY=1
        wb_write(16'h1000, 32'h7F7F_7F7F);
        wb_write(16'h2000, 32'h7F7F_7F7F);
        wb_write(16'h3000, 32'hDEAD_BEEF);
        wb_write(16'h4000, 32'hCAFE_BABE);
        wb_write(16'h000C, 32'h0000_00FF);
        wb_write(16'h0000, 32'h0000_0003);

        wait_done(got_status, got_cyc);
        wb_read(16'h0010, got_acc);
        if (got_acc !== 32'd16) begin
            $display("FAIL Case 127 tile1+busy_guard got=%0d exp=16", $signed(got_acc));
            $fatal(1);
        end
        // Verify Act[0] was NOT overwritten by busy write
        wb_read(16'h1000, got_sram_rb);
        if (got_sram_rb !== 32'hFDFD_FDFD) begin
            $display("FAIL Case 127 busy write corrupted Act[0]=%h", got_sram_rb);
            $fatal(1);
        end
        total_passed = total_passed + 1;

        // -----------------------------------------------------------------
        // Part C (Case 128): Signed INT32_MAX & INT32_MIN Saturation Boundaries
        // -----------------------------------------------------------------
        wb_write(16'h0014, 32'd0);
        wb_write(16'h0018, 32'd1);
        wb_write(16'h000C, 32'h0000_0000);
        // Positive saturation: 65 passes of unsigned 255*255*512 = 33,292,800 -> > 2,147,483,647
        for (w = 0; w < 128; w = w + 1) begin
            wb_write(16'h1000 + (w << 2), 32'hFFFF_FFFF);
            wb_write(16'h2000 + (w << 2), 32'hFFFF_FFFF);
        end
        wb_write(16'h0008, 32'h0401_0080); // K_WORDS=128 (512 elems)
        wb_write(16'h0004, 32'h0000_0006);
        for (rep = 0; rep < 65; rep = rep + 1) begin
            wb_write(16'h0000, (rep == 0) ? 32'h0000_0013 : 32'h0000_0011);
            wait_done(got_status, got_cyc);
        end
        wb_read(16'h0010, got_acc);
        if (got_acc !== 32'h7FFF_FFFF || got_status[2] !== 1'b1) begin
            $display("FAIL Case 128 pos sat acc=%h sat=%b", got_acc, got_status[2]);
            $fatal(1);
        end

        // Negative saturation: 260 passes of signed (-128)*(+127)*512 = -8,323,072 -> < -2,147,483,648
        for (w = 0; w < 128; w = w + 1) begin
            wb_write(16'h1000 + (w << 2), 32'h8080_8080);
            wb_write(16'h2000 + (w << 2), 32'h7F7F_7F7F);
        end
        wb_write(16'h0008, 32'h0401_0080);
        wb_write(16'h0004, 32'h0000_0006);
        for (rep = 0; rep < 260; rep = rep + 1) begin
            wb_write(16'h0000, (rep == 0) ? 32'h0000_0003 : 32'h0000_0001);
            wait_done(got_status, got_cyc);
        end
        wb_read(16'h0010, got_acc);
        if (got_acc !== 32'h8000_0000 || got_status[2] !== 1'b1) begin
            $display("FAIL Case 128 neg sat acc=%h sat=%b", got_acc, got_status[2]);
            $fatal(1);
        end
        total_passed = total_passed + 1;

        $display("TB_P2_SIMD4_PASS total_cases=%0d ppu_mode=%0d mem_type=%0s",
                 total_passed, PPU_MODE, MEM_TYPE);
        $finish;
    end
endmodule
