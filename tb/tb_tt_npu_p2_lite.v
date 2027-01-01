`timescale 1ns / 1ps

// Tiny Tapeout 4x2 Tile Testbench for tt_um_ridhoja1_npu_p2_lite
// Exercises real SPI Mode 0 frames (ui_in[2:0] -> uo_out[0]) against the full core
// (MEM_TYPE="DFF", PPU_MODE=0, SRAM_ADDR_W=4 -> 64 B dual-bank multi-tile scratchpad):
//   1. STATUS ID & SRAM Act/Wt 8-word readback over SPI
//   2. Phase 0 yekvo8 unsigned parity workload (exact 32-bit vs mod-256)
//   3. Real PyTorch QAT UCI Handwritten Digits (64 -> 16 -> 10) bit-exact via 2-tile CLEAR_ACC=0 over SPI!
module tb_tt_npu_p2_lite;
    reg        clk = 1'b0;
    reg        rst_n = 1'b0;
    reg        ena = 1'b1;
    reg  [7:0] ui_in = 8'h01;  // ui_in[0]=cs_n=1 (idle), [1]=sck=0, [2]=mosi=0
    wire [7:0] uo_out;
    reg  [7:0] uio_in = 8'd0;
    wire [7:0] uio_out;
    wire [7:0] uio_oe;

    tt_um_ridhoja1_npu_p2_lite dut (
        .ui_in   (ui_in),
        .uo_out  (uo_out),
        .uio_in  (uio_in),
        .uio_out (uio_out),
        .uio_oe  (uio_oe),
        .ena     (ena),
        .clk     (clk),
        .rst_n   (rst_n)
    );

    always #12.5 clk = ~clk; // 40 MHz (25 ns)

    wire spi_miso = uo_out[0];
    wire npu_irq  = uo_out[1];

    // SPI Mode 0 bit-bang helpers (f_sck = f_clk / 8 = 5 MHz -> 4 clk cycles per half-bit)
    task spi_half_tick;
        begin
            repeat (4) @(posedge clk);
        end
    endtask

    task spi_xfer_byte(input [7:0] tx, output [7:0] rx);
        integer b;
        begin
            rx = 8'd0;
            for (b = 7; b >= 0; b = b - 1) begin
                ui_in[2] = tx[b];
                ui_in[1] = 1'b0;
                spi_half_tick;
                ui_in[1] = 1'b1;
                spi_half_tick;
                rx[b] = spi_miso;
            end
            ui_in[1] = 1'b0;
        end
    endtask

    task spi_wb_write(input [15:0] addr, input [31:0] data);
        reg [7:0] dummy;
        begin
            ui_in[0] = 1'b0; // CS_N low
            spi_half_tick;
            spi_xfer_byte(8'h01, dummy);
            spi_xfer_byte(addr[15:8], dummy);
            spi_xfer_byte(addr[7:0], dummy);
            spi_xfer_byte(data[31:24], dummy);
            spi_xfer_byte(data[23:16], dummy);
            spi_xfer_byte(data[15:8], dummy);
            spi_xfer_byte(data[7:0], dummy);
            spi_half_tick;
            ui_in[0] = 1'b1; // CS_N high
            spi_half_tick;
        end
    endtask

    task spi_wb_read(input [15:0] addr, output [31:0] data);
        reg [7:0] dummy, b3, b2, b1, b0;
        begin
            ui_in[0] = 1'b0; // CS_N low
            spi_half_tick;
            spi_xfer_byte(8'h02, dummy);
            spi_xfer_byte(addr[15:8], dummy);
            spi_xfer_byte(addr[7:0], dummy);
            spi_xfer_byte(8'h00, dummy); // Turnaround byte (Wishbone read completes here)
            spi_xfer_byte(8'h00, b3);
            spi_xfer_byte(8'h00, b2);
            spi_xfer_byte(8'h00, b1);
            spi_xfer_byte(8'h00, b0);
            data = {b3, b2, b1, b0};
            spi_half_tick;
            ui_in[0] = 1'b1; // CS_N high
            spi_half_tick;
        end
    endtask

    task spi_wait_done(output [31:0] st);
        integer guard;
        begin
            guard = 0;
            spi_wb_read(16'h0004, st);
            while (st[1] == 1'b0 && guard < 100) begin
                spi_wb_read(16'h0004, st);
                guard = guard + 1;
            end
            if (st[1] !== 1'b1) begin
                $display("FAIL TT SPI wait_done timeout st=%h", st);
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
    reg [7:0]  dig_exp_m0 [0:999];
    reg [7:0]  dig_lbl    [0:99];
    reg [7:0]  hid_buf    [0:15];

    integer w, n, c, best_cls;
    reg signed [7:0] best_val, cur_val;
    reg [31:0] rdata, st, packed_w;
    reg [5:0]  sh_l1, sh_l2;

    initial begin
        $readmemh("tb/vectors_ml_digits_meta.hex",   dig_meta);
        $readmemh("tb/vectors_ml_digits_act.hex",    dig_act);
        $readmemh("tb/vectors_ml_digits_w1.hex",     dig_w1);
        $readmemh("tb/vectors_ml_digits_b1.hex",     dig_b1);
        $readmemh("tb/vectors_ml_digits_w2.hex",     dig_w2);
        $readmemh("tb/vectors_ml_digits_b2.hex",     dig_b2);
        $readmemh("tb/vectors_ml_digits_exp_m0.hex", dig_exp_m0);
        $readmemh("tb/vectors_ml_digits_labels.hex", dig_lbl);

        repeat (6) @(posedge clk);
        rst_n = 1'b1;
        repeat (4) @(posedge clk);

        // Verify safe high-Z bidirectional pin configuration
        if (uio_oe !== 8'd0 || uio_out !== 8'd0) begin
            $display("FAIL TT uio_oe=%h uio_out=%h", uio_oe, uio_out);
            $fatal(1);
        end

        // 1. Verify STATUS ID over SPI (PHASE=0x02, ARRAY_N=0x04, PPU_MODE_CAP=0)
        spi_wb_read(16'h0004, rdata);
        if (rdata[31:16] !== 16'h0204 || rdata[3] !== 1'b0) begin
            $display("FAIL TT STATUS=%h exp 0204xxxx (cap=0)", rdata);
            $fatal(1);
        end

        // 2. Verify YEKVO8 unsigned parity workload 4 (127*1 + 1*1 + 255*255 = 65153)
        spi_wb_write(16'h1000, 32'h00FF_017F);
        spi_wb_write(16'h2000, 32'h00FF_0101);
        spi_wb_write(16'h0014, 32'd0);
        spi_wb_write(16'h000C, 32'h0000_0000);
        spi_wb_write(16'h0008, 32'h0401_0001);
        spi_wb_write(16'h0004, 32'h0000_0006);
        spi_wb_write(16'h0000, 32'h0000_001B); // START=1, CLR=1, IRQ_EN=1, UNSIGNED=1
        spi_wait_done(st);
        if (npu_irq !== 1'b1) begin
            $display("FAIL TT irq_o not asserted on DONE");
            $fatal(1);
        end
        spi_wb_read(16'h0010, rdata);
        if (rdata !== 32'd65153) begin
            $display("FAIL TT YEKVO W4 got=%0d exp=65153", rdata);
            $fatal(1);
        end

        // 3. Full Real PyTorch QAT UCI Digits Sample 0 (64 -> 16 -> 10) bit-exact via 2-tile CLEAR_ACC=0 over SPI!
        sh_l1 = dig_meta[6][5:0];
        sh_l2 = dig_meta[7][5:0];

        // Verify Bank 0 readback on word 7 (top of 32 B Act bank for SRAM_ADDR_W=4)
        spi_wb_write(16'h101C, dig_act[7]);
        spi_wb_read(16'h101C, rdata);
        if (rdata !== dig_act[7]) begin
            $display("FAIL TT Act[7] readback got=%h exp=%h", rdata, dig_act[7]);
            $fatal(1);
        end

        // Layer 1 (64 inputs -> 16 neurons): stream two 8-word (32-elem) tiles per neuron
        // Tile 0: CLEAR_ACC=1 (words 0..7); Tile 1: CLEAR_ACC=0 (words 8..15 + Bias/ReLU/RNE)
        spi_wb_write(16'h0008, 32'h0401_0008); // K_WORDS=8 (32 inputs per tile)
        for (n = 0; n < 16; n = n + 1) begin
            for (w = 0; w < 8; w = w + 1) begin
                spi_wb_write(16'h1000 + (w << 2), dig_act[w]);
                spi_wb_write(16'h2000 + (w << 2), dig_w1[n*16 + w]);
            end
            spi_wb_write(16'h0014, 32'd0);
            spi_wb_write(16'h000C, {11'd0, n[3:0], 1'b0, 8'd0, 6'd0, 1'b0, 1'b0});
            spi_wb_write(16'h0004, 32'h0000_0006);
            spi_wb_write(16'h0000, 32'h0000_0003); // START=1, CLEAR_ACC=1
            spi_wait_done(st);

            for (w = 0; w < 8; w = w + 1) begin
                spi_wb_write(16'h1000 + (w << 2), dig_act[8 + w]);
                spi_wb_write(16'h2000 + (w << 2), dig_w1[n*16 + 8 + w]);
            end
            spi_wb_write(16'h0014, dig_b1[n]);
            spi_wb_write(16'h000C, {11'd0, n[3:0], 1'b0, 8'd0, sh_l1, 1'b1, 1'b1});
            spi_wb_write(16'h0004, 32'h0000_0006);
            spi_wb_write(16'h0000, 32'h0000_0001); // START=1, CLEAR_ACC=0 (multi-tile chain!)
            spi_wait_done(st);
            // Read back quantized neuron output from compact 4-entry out_buf[n[1:0]]
            spi_wb_read(16'h3000 + ({14'd0, n[1:0]} << 2), rdata);
            hid_buf[n] = rdata[7:0];
        end

        for (w = 0; w < 4; w = w + 1) begin
            packed_w = {hid_buf[w*4 + 3], hid_buf[w*4 + 2], hid_buf[w*4 + 1], hid_buf[w*4 + 0]};
            spi_wb_write(16'h1000 + (w << 2), packed_w);
        end

        best_cls = 0;
        best_val = -8'sd128;
        spi_wb_write(16'h0008, 32'h0401_0004); // K_WORDS=4 (16 inputs)
        for (c = 0; c < 10; c = c + 1) begin
            for (w = 0; w < 4; w = w + 1) begin
                spi_wb_write(16'h2000 + (w << 2), dig_w2[c*4 + w]);
            end
            spi_wb_write(16'h0014, dig_b2[c]);
            spi_wb_write(16'h000C, {11'd0, c[3:0], 1'b0, 8'd0, sh_l2, 1'b1, 1'b0});
            spi_wb_write(16'h0004, 32'h0000_0006);
            spi_wb_write(16'h0000, 32'h0000_0003);
            spi_wait_done(st);
            spi_wb_read(16'h0020, rdata); // PPU_OUT CSR
            if (rdata !== {24'd0, dig_exp_m0[c]}) begin
                $display("FAIL TT DIGITS cls=%0d got=%h exp=%h", c, rdata, {24'd0, dig_exp_m0[c]});
                $fatal(1);
            end
            cur_val = rdata[7:0];
            if (c == 0 || cur_val > best_val) begin
                best_val = cur_val;
                best_cls = c;
            end
        end

        if (best_cls !== dig_lbl[0]) begin
            $display("FAIL TT DIGITS pred=%0d exp_lbl=%0d", best_cls, dig_lbl[0]);
            $fatal(1);
        end

        $display("TB_TT_NPU_P2_LITE_PASS yekvo_w4=65153 digits_s0_pred=%0d label=%0d bit_exact=100%%",
                 best_cls, dig_lbl[0]);
        $finish;
    end
endmodule
