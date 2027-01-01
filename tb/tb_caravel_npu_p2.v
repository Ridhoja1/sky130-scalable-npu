`timescale 1ns / 1ps

// Caravel user_project_wrapper Integration Testbench (0x3000_0000 Wishbone Slave)
// Verifies:
//   1. Base 0x3000_0000 decode + STATUS ID + GPIO high-Z safety (io_oeb = all 1s)
//   2. Out-of-range guard (0x3001_0000 must NOT assert wbs_ack_o or corrupt NPU)
//   3. user_irq[0] & la_data_out[33:0] live telemetry
//   4. Full Real PyTorch QAT UCI Handwritten Digits (64 -> 16 -> 10) bit-exact (PPU_MODE=1)!
module tb_caravel_npu_p2;
    reg          wb_clk_i = 1'b0;
    reg          wb_rst_i = 1'b1;
    reg          wbs_stb_i = 1'b0;
    reg          wbs_cyc_i = 1'b0;
    reg          wbs_we_i = 1'b0;
    reg  [3:0]   wbs_sel_i = 4'b1111;
    reg  [31:0]  wbs_dat_i = 32'd0;
    reg  [31:0]  wbs_adr_i = 32'd0;
    wire         wbs_ack_o;
    wire [31:0]  wbs_dat_o;
    reg  [127:0] la_data_in = 128'd0;
    wire [127:0] la_data_out;
    reg  [127:0] la_oenb = {128{1'b1}};
    reg  [37:0]  io_in = 38'd0;
    wire [37:0]  io_out;
    wire [37:0]  io_oeb;
    reg          user_clock2 = 1'b0;
    wire [2:0]   user_irq;

    user_project_wrapper dut (
        .wb_clk_i    (wb_clk_i),
        .wb_rst_i    (wb_rst_i),
        .wbs_stb_i   (wbs_stb_i),
        .wbs_cyc_i   (wbs_cyc_i),
        .wbs_we_i    (wbs_we_i),
        .wbs_sel_i   (wbs_sel_i),
        .wbs_dat_i   (wbs_dat_i),
        .wbs_adr_i   (wbs_adr_i),
        .wbs_ack_o   (wbs_ack_o),
        .wbs_dat_o   (wbs_dat_o),
        .la_data_in  (la_data_in),
        .la_data_out (la_data_out),
        .la_oenb     (la_oenb),
        .io_in       (io_in),
        .io_out      (io_out),
        .io_oeb      (io_oeb),
        .user_clock2 (user_clock2),
        .user_irq    (user_irq)
    );
`ifdef SIM_DFF_MEM
    defparam dut.u_npu_p2.MEM_TYPE = "DFF";
`endif

    always #12.5 wb_clk_i = ~wb_clk_i; // 40 MHz

    task wb_write(input [31:0] addr, input [31:0] data);
        integer guard;
        begin
            @(negedge wb_clk_i);
            wbs_cyc_i = 1'b1; wbs_stb_i = 1'b1; wbs_we_i = 1'b1;
            wbs_sel_i = 4'b1111; wbs_adr_i = addr; wbs_dat_i = data;
            guard = 0;
            @(posedge wb_clk_i);
            while (!wbs_ack_o && guard < 10) begin
                @(posedge wb_clk_i);
                guard = guard + 1;
            end
            if (!wbs_ack_o) begin
                $display("FAIL Caravel wb_write timeout addr=%h", addr);
                $fatal(1);
            end
            #1;
            @(negedge wb_clk_i);
            wbs_cyc_i = 1'b0; wbs_stb_i = 1'b0; wbs_we_i = 1'b0;
            @(posedge wb_clk_i); #1;
        end
    endtask

    task wb_read(input [31:0] addr, output [31:0] data);
        integer guard;
        begin
            @(negedge wb_clk_i);
            wbs_cyc_i = 1'b1; wbs_stb_i = 1'b1; wbs_we_i = 1'b0;
            wbs_sel_i = 4'b1111; wbs_adr_i = addr; wbs_dat_i = 32'd0;
            guard = 0;
            @(posedge wb_clk_i);
            while (!wbs_ack_o && guard < 10) begin
                @(posedge wb_clk_i);
                guard = guard + 1;
            end
            if (!wbs_ack_o) begin
                $display("FAIL Caravel wb_read timeout addr=%h", addr);
                $fatal(1);
            end
            data = wbs_dat_o;
            #1;
            @(negedge wb_clk_i);
            wbs_cyc_i = 1'b0; wbs_stb_i = 1'b0;
            @(posedge wb_clk_i); #1;
        end
    endtask

    task wait_done(output [31:0] st);
        integer guard;
        begin
            guard = 0;
            wb_read(32'h3000_0004, st);
            while (st[1] == 1'b0 && guard < 500) begin
                wb_read(32'h3000_0004, st);
                guard = guard + 1;
            end
            if (st[1] !== 1'b1) begin
                $display("FAIL Caravel wait_done timeout st=%h", st);
                $fatal(1);
            end
        end
    endtask

    reg [31:0] dig_meta   [0:7];
    reg [31:0] dig_act    [0:1599];
    reg [31:0] dig_w1     [0:255];
    reg [31:0] dig_b1     [0:15];
    reg [31:0] dig_w2     [0:39];
    reg [31:0] dig_b2     [0:9];
    reg [7:0]  dig_exp_m1 [0:999];
    reg [7:0]  dig_lbl    [0:99];
    reg [7:0]  hid_buf    [0:15];

    integer s, w, n, c, best_cls, correct;
    reg signed [7:0] best_val, cur_val;
    reg [31:0] rdata, st, packed_w;
    reg [15:0] m0_l1, m0_l2;
    reg [5:0]  sh_l1, sh_l2;

    initial begin
        $readmemh("tb/vectors_ml_digits_meta.hex",   dig_meta);
        $readmemh("tb/vectors_ml_digits_act.hex",    dig_act);
        $readmemh("tb/vectors_ml_digits_w1.hex",     dig_w1);
        $readmemh("tb/vectors_ml_digits_b1.hex",     dig_b1);
        $readmemh("tb/vectors_ml_digits_w2.hex",     dig_w2);
        $readmemh("tb/vectors_ml_digits_b2.hex",     dig_b2);
        $readmemh("tb/vectors_ml_digits_exp_m1.hex", dig_exp_m1);
        $readmemh("tb/vectors_ml_digits_labels.hex", dig_lbl);

        repeat (4) @(posedge wb_clk_i);
        @(negedge wb_clk_i); wb_rst_i = 1'b0;
        repeat (2) @(posedge wb_clk_i);

        // 1. Check GPIO high-Z safety & STATUS ID at 0x3000_0004
        if (io_oeb !== {38{1'b1}} || io_out !== 38'd0) begin
            $display("FAIL Caravel GPIO not high-Z safe io_oeb=%h", io_oeb);
            $fatal(1);
        end
        wb_read(32'h3000_0004, rdata);
        if (rdata[31:16] !== 16'h0204 || rdata[3] !== 1'b1) begin
            $display("FAIL Caravel STATUS=%h exp 0204xxxx (cap=1)", rdata);
            $fatal(1);
        end

        // 2. Out-of-range Wishbone address guard (0x3001_0014 must NOT ACK or modify BIAS_VAL)
        wb_write(32'h3000_0014, 32'h1234_5678);
        @(negedge wb_clk_i);
        wbs_cyc_i = 1'b1; wbs_stb_i = 1'b1; wbs_we_i = 1'b1;
        wbs_adr_i = 32'h3001_0014; wbs_dat_i = 32'hDEAD_BEEF;
        repeat (3) begin
            @(posedge wb_clk_i); #1;
            if (wbs_ack_o !== 1'b0) begin
                $display("FAIL Caravel out-of-range address asserted ACK");
                $fatal(1);
            end
        end
        @(negedge wb_clk_i);
        wbs_cyc_i = 1'b0; wbs_stb_i = 1'b0; wbs_we_i = 1'b0;
        wb_read(32'h3000_0014, rdata);
        if (rdata !== 32'h1234_5678) begin
            $display("FAIL Caravel out-of-range write corrupted BIAS_VAL=%h", rdata);
            $fatal(1);
        end

        // 3. Full Real PyTorch QAT UCI Digits (4 samples, 64 -> 16 -> 10) + IRQ & LA telemetry
        m0_l1 = dig_meta[2][15:0];
        sh_l1 = dig_meta[3][5:0];
        m0_l2 = dig_meta[4][15:0];
        sh_l2 = dig_meta[5][5:0];
        correct = 0;

        for (s = 0; s < 4; s = s + 1) begin
            for (w = 0; w < 16; w = w + 1) wb_write(32'h3000_1000 + (w << 2), dig_act[s*16 + w]);
            for (n = 0; n < 16; n = n + 1) wb_write(32'h3000_4000 + (n << 2), dig_b1[n]);
            wb_write(32'h3000_0018, {16'd0, m0_l1});
            wb_write(32'h3000_0008, 32'h0401_0010);
            for (n = 0; n < 16; n = n + 1) begin
                for (w = 0; w < 16; w = w + 1) wb_write(32'h3000_2000 + (w << 2), dig_w1[n*16 + w]);
                wb_write(32'h3000_000C, {11'd0, n[3:0], 1'b1, 8'd0, sh_l1, 1'b1, 1'b1});
                wb_write(32'h3000_0004, 32'h0000_0006);
                wb_write(32'h3000_0000, 32'h0000_000B); // IRQ_EN=1
                wait_done(st);
                if (user_irq !== 3'b001 || la_data_out[33] !== 1'b1) begin
                    $display("FAIL Caravel user_irq=%b la_irq=%b", user_irq, la_data_out[33]);
                    $fatal(1);
                end
            end

            for (n = 0; n < 16; n = n + 1) begin
                wb_read(32'h3000_3000 + (n << 2), rdata);
                hid_buf[n] = rdata[7:0];
            end
            for (w = 0; w < 4; w = w + 1) begin
                packed_w = {hid_buf[w*4 + 3], hid_buf[w*4 + 2], hid_buf[w*4 + 1], hid_buf[w*4 + 0]};
                wb_write(32'h3000_1000 + (w << 2), packed_w);
            end

            for (c = 0; c < 10; c = c + 1) wb_write(32'h3000_4000 + (c << 2), dig_b2[c]);
            wb_write(32'h3000_0018, {16'd0, m0_l2});
            wb_write(32'h3000_0008, 32'h0401_0004);
            for (c = 0; c < 10; c = c + 1) begin
                for (w = 0; w < 4; w = w + 1) wb_write(32'h3000_2000 + (w << 2), dig_w2[c*4 + w]);
                wb_write(32'h3000_000C, {11'd0, c[3:0], 1'b1, 8'd0, sh_l2, 1'b1, 1'b0});
                wb_write(32'h3000_0004, 32'h0000_0006);
                wb_write(32'h3000_0000, 32'h0000_000B);
                wait_done(st);
            end

            best_cls = 0;
            best_val = -8'sd128;
            for (c = 0; c < 10; c = c + 1) begin
                wb_read(32'h3000_3000 + (c << 2), rdata);
                if (rdata !== {24'd0, dig_exp_m1[s*10 + c]}) begin
                    $display("FAIL Caravel DIGITS s=%0d cls=%0d got=%h exp=%h",
                             s, c, rdata, {24'd0, dig_exp_m1[s*10 + c]});
                    $fatal(1);
                end
                cur_val = rdata[7:0];
                if (c == 0 || cur_val > best_val) begin
                    best_val = cur_val;
                    best_cls = c;
                end
            end
            if (best_cls == dig_lbl[s]) correct = correct + 1;
        end

        $display("TB_CARAVEL_NPU_P2_PASS base=0x30000000 oob_guard=OK irq=OK digits=%0d/4 bit_exact=100%%",
                 correct);
        $finish;
    end
endmodule
