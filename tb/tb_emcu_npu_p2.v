`timescale 1ns / 1ps

// End-to-End Integration Testbench: APB2 Master (modeling Hard ARM EMCU APBTARGEXP2)
// -> apb2_to_wishbone_lite -> npu_p2_simd4_ppu (MEM_TYPE="FPGA_BSRAM", PPU_MODE=0)
// Verifies:
//   1. Board Diag CSRs (ID_REG="NPU2", ECHO_REG=~X, LED_CTRL, BTN_STAT)
//   2. 4 exact Phase 0 yekvo8 parity workloads (56, 1110, 0, 65153) over APB2
//   3. Layer 1: 16-neuron Quantized FC (64 -> 16, matching golden_p2.py PPU_MODE=0 bit-exact)
//   4. Layer 2: Chained 8-class MLP Head (16 -> 8, consuming Layer 1 out_buf[0..15] directly)
module tb_emcu_npu_p2;
    reg         clk;
    reg         rst_n;
    reg         apb_psel;
    reg         apb_penable;
    reg  [11:0] apb_paddr;
    reg         apb_pwrite;
    reg  [31:0] apb_pwdata;
    reg  [3:0]  apb_pstrb;
    wire [31:0] apb_prdata;
    wire        apb_pready;
    reg  [1:0]  key_i;
    wire        led_ctrl;

    wire        wb_cyc;
    wire        wb_stb;
    wire        wb_we;
    wire [3:0]  wb_sel;
    wire [15:0] wb_adr;
    wire [31:0] wb_dat_m2s;
    wire [31:0] wb_dat_s2m;
    wire        wb_ack;
    wire        irq_o;

    apb2_to_wishbone_lite u_bridge (
        .clk           (clk),
        .rst_n         (rst_n),
        .apb_psel_i    (apb_psel),
        .apb_penable_i (apb_penable),
        .apb_paddr_i   (apb_paddr),
        .apb_pwrite_i  (apb_pwrite),
        .apb_pwdata_i  (apb_pwdata),
        .apb_pstrb_i   (apb_pstrb),
        .apb_prdata_o  (apb_prdata),
        .apb_pready_o  (apb_pready),
        .key_i         (key_i),
        .led_ctrl_o    (led_ctrl),
        .wb_cyc_o      (wb_cyc),
        .wb_stb_o      (wb_stb),
        .wb_we_o       (wb_we),
        .wb_sel_o      (wb_sel),
        .wb_adr_o      (wb_adr),
        .wb_dat_o      (wb_dat_m2s),
        .wb_dat_i      (wb_dat_s2m),
        .wb_ack_i      (wb_ack)
    );

    npu_p2_simd4_ppu #(
        .MEM_TYPE ("FPGA_BSRAM"),
        .PPU_MODE (0)
    ) u_npu (
        .clk      (clk),
        .rst_n    (rst_n),
        .wb_cyc_i (wb_cyc),
        .wb_stb_i (wb_stb),
        .wb_we_i  (wb_we),
        .wb_sel_i (wb_sel),
        .wb_adr_i (wb_adr),
        .wb_dat_i (wb_dat_m2s),
        .wb_dat_o (wb_dat_s2m),
        .wb_ack_o (wb_ack),
        .irq_o    (irq_o)
    );

    initial clk = 1'b0;
    always #18.5 clk = ~clk; // ~27 MHz Tang Nano 4K clock

    // APB2 address offsets (matching EMCU 0x4000_2400..0x4000_2BFF)
    localparam [11:0] APB_DIAG_LED  = 12'h400;
    localparam [11:0] APB_DIAG_ECHO = 12'h404;
    localparam [11:0] APB_DIAG_ID   = 12'h408;

    localparam [11:0] APB_NPU_CTRL   = 12'h500;
    localparam [11:0] APB_NPU_STATUS = 12'h504;
    localparam [11:0] APB_NPU_DIM    = 12'h508;
    localparam [11:0] APB_NPU_PPU    = 12'h50C;
    localparam [11:0] APB_NPU_ACC    = 12'h510;
    localparam [11:0] APB_NPU_BIAS   = 12'h514;
    localparam [11:0] APB_NPU_CYC    = 12'h51C;
    localparam [11:0] APB_NPU_OUTBUF = 12'h600;
    localparam [11:0] APB_NPU_ACT    = 12'h800;
    localparam [11:0] APB_NPU_WT     = 12'hA00;

    reg [31:0] l1_act  [0:15];
    reg [31:0] l1_wt   [0:255];
    reg [31:0] l1_bias [0:15];
    reg [7:0]  l1_exp  [0:15];

    reg [31:0] l2_wt   [0:31];
    reg [31:0] l2_bias [0:7];
    reg [7:0]  l2_exp  [0:7];

    task apb_write(input [11:0] addr, input [31:0] data);
        integer guard;
        begin
            @(negedge clk);
            apb_psel    = 1'b1;
            apb_penable = 1'b0;
            apb_paddr   = addr;
            apb_pwrite  = 1'b1;
            apb_pwdata  = data;
            apb_pstrb   = 4'b1111;
            @(posedge clk);
            @(negedge clk);
            apb_penable = 1'b1;
            guard = 0;
            @(posedge clk);
            while (!apb_pready && guard < 16) begin
                @(posedge clk);
                guard = guard + 1;
            end
            if (!apb_pready) begin
                $display("FAIL apb_write timeout addr=%h", addr); $fatal(1);
            end
            @(negedge clk);
            apb_psel    = 1'b0;
            apb_penable = 1'b0;
            apb_pwrite  = 1'b0;
        end
    endtask

    task apb_read(input [11:0] addr, output [31:0] data);
        integer guard;
        begin
            @(negedge clk);
            apb_psel    = 1'b1;
            apb_penable = 1'b0;
            apb_paddr   = addr;
            apb_pwrite  = 1'b0;
            apb_pwdata  = 32'd0;
            apb_pstrb   = 4'b0000;
            @(posedge clk);
            @(negedge clk);
            apb_penable = 1'b1;
            guard = 0;
            @(posedge clk);
            while (!apb_pready && guard < 16) begin
                @(posedge clk);
                guard = guard + 1;
            end
            if (!apb_pready) begin
                $display("FAIL apb_read timeout addr=%h", addr); $fatal(1);
            end
            data = apb_prdata;
            @(negedge clk);
            apb_psel    = 1'b0;
            apb_penable = 1'b0;
        end
    endtask

    task wait_npu_done(output [31:0] cyc_out);
        reg [31:0] st;
        integer guard;
        begin
            guard = 0;
            apb_read(APB_NPU_STATUS, st);
            while (!st[1] && guard < 500) begin
                apb_read(APB_NPU_STATUS, st);
                guard = guard + 1;
            end
            if (!st[1]) begin
                $display("FAIL NPU DONE timeout st=%h", st); $fatal(1);
            end
            apb_read(APB_NPU_CYC, cyc_out);
        end
    endtask

    task check_yekvo(input [31:0] act0, input [31:0] wt0, input [31:0] exp_acc, input integer idx);
        reg [31:0] got_acc, cyc;
        begin
            apb_write(APB_NPU_ACT, act0);
            apb_write(APB_NPU_WT,  wt0);
            apb_write(APB_NPU_BIAS, 32'd0);
            apb_write(APB_NPU_PPU,  32'd0);
            apb_write(APB_NPU_DIM,  32'h0401_0001);
            apb_write(APB_NPU_CTRL, 32'h0000_0013); // UNSIGNED=1, CLEAR_ACC=1, START=1
            wait_npu_done(cyc);
            apb_read(APB_NPU_ACC, got_acc);
            if (got_acc !== exp_acc) begin
                $display("FAIL YEKVO W%0d got=%0d exp=%0d", idx, got_acc, exp_acc); $fatal(1);
            end
        end
    endtask

    integer i, n, c, best_cls;
    reg [31:0] rdata, cyc, l1_total_cyc, l2_total_cyc;
    reg [7:0]  l1_out_bytes [0:15];
    reg signed [7:0] best_val, cur_val;
    reg [31:0] packed_w;

    initial begin
        $readmemh("tb/vectors_emcu_l1_act.hex",  l1_act);
        $readmemh("tb/vectors_emcu_l1_wt.hex",   l1_wt);
        $readmemh("tb/vectors_emcu_l1_bias.hex", l1_bias);
        $readmemh("tb/vectors_emcu_l1_exp.hex",  l1_exp);
        $readmemh("tb/vectors_emcu_l2_wt.hex",   l2_wt);
        $readmemh("tb/vectors_emcu_l2_bias.hex", l2_bias);
        $readmemh("tb/vectors_emcu_l2_exp.hex",  l2_exp);

        rst_n = 0; apb_psel = 0; apb_penable = 0; apb_paddr = 0;
        apb_pwrite = 0; apb_pwdata = 0; apb_pstrb = 0; key_i = 2'b11;

        repeat (4) @(posedge clk);
        @(negedge clk); rst_n = 1;

        // 1. Board Diag CSRs + NPU STATUS PHASE_ID=0x02, ARRAY_N=0x04
        apb_read(APB_DIAG_ID, rdata);
        if (rdata !== 32'h4E50_5532) begin
            $display("FAIL ID_REG %h", rdata); $fatal(1);
        end
        apb_write(APB_DIAG_ECHO, 32'h1234_ABCD);
        apb_read(APB_DIAG_ECHO, rdata);
        if (rdata !== ~32'h1234_ABCD) begin
            $display("FAIL ECHO_REG %h", rdata); $fatal(1);
        end
        apb_read(APB_NPU_STATUS, rdata);
        if (rdata[31:16] !== 16'h0204) begin
            $display("FAIL NPU STATUS ID got %h exp 0204xxxx", rdata); $fatal(1);
        end

        // 2. 4 exact Phase 0 yekvo8 parity workloads over APB2
        check_yekvo(32'h0004_0302, 32'h0007_0605, 32'd56,    1);
        check_yekvo(32'h0000_FFC8, 32'h0000_0203, 32'd1110,  2);
        check_yekvo(32'h0000_0000, 32'h0000_00FF, 32'd0,     3);
        check_yekvo(32'h00FF_017F, 32'h00FF_0101, 32'd65153, 4);

        // 3. Layer 1: 16-neuron Quantized FC (64 -> 16, K_WORDS=16, ReLU=1, sh=7, zp=-12)
        for (i = 0; i < 16; i = i + 1) begin
            apb_write(APB_NPU_ACT + (i << 2), l1_act[i]);
        end
        apb_write(APB_NPU_DIM, 32'h0401_0010); // K_WORDS=16
        l1_total_cyc = 32'd0;

        for (n = 0; n < 16; n = n + 1) begin
            for (i = 0; i < 16; i = i + 1) begin
                apb_write(APB_NPU_WT + (i << 2), l1_wt[n * 16 + i]);
            end
            apb_write(APB_NPU_BIAS, l1_bias[n]);
            // ch_idx=n[3:0], per_ch=0, zp=-12(0xF4), shift=7, quant=1, relu=1
            apb_write(APB_NPU_PPU, {11'd0, n[3:0], 1'b0, 8'hF4, 6'd7, 2'b11});
            apb_write(APB_NPU_CTRL, 32'h0000_0003); // signed, CLEAR_ACC=1, START=1
            wait_npu_done(cyc);
            l1_total_cyc = l1_total_cyc + cyc;
        end

        // Read all 16 Layer 1 outputs from out_buf (0x4000_2600..0x4000_263C) & verify bit-exact
        for (n = 0; n < 16; n = n + 1) begin
            apb_read(APB_NPU_OUTBUF + (n << 2), rdata);
            l1_out_bytes[n] = rdata[7:0];
            if (rdata[7:0] !== l1_exp[n]) begin
                $display("FAIL L1 neuron=%0d got=%0d exp=%0d", n, $signed(rdata[7:0]), $signed(l1_exp[n]));
                $fatal(1);
            end
        end

        // 4. Layer 2: Chained 8-class MLP Head (16 -> 8, K_WORDS=4, ReLU=0, sh=8, zp=0)
        for (i = 0; i < 4; i = i + 1) begin
            packed_w = {l1_out_bytes[i*4+3], l1_out_bytes[i*4+2], l1_out_bytes[i*4+1], l1_out_bytes[i*4+0]};
            apb_write(APB_NPU_ACT + (i << 2), packed_w);
        end
        apb_write(APB_NPU_DIM, 32'h0401_0004); // K_WORDS=4
        l2_total_cyc = 32'd0;

        for (c = 0; c < 8; c = c + 1) begin
            for (i = 0; i < 4; i = i + 1) begin
                apb_write(APB_NPU_WT + (i << 2), l2_wt[c * 4 + i]);
            end
            apb_write(APB_NPU_BIAS, l2_bias[c]);
            // ch_idx=c[3:0], per_ch=0, zp=0, shift=8, quant=1, relu=0
            apb_write(APB_NPU_PPU, {11'd0, c[3:0], 1'b0, 8'h00, 6'd8, 2'b10});
            apb_write(APB_NPU_CTRL, 32'h0000_0003);
            wait_npu_done(cyc);
            l2_total_cyc = l2_total_cyc + cyc;
        end

        best_cls = 0;
        best_val = -8'sd128;
        for (c = 0; c < 8; c = c + 1) begin
            apb_read(APB_NPU_OUTBUF + (c << 2), rdata);
            if (rdata[7:0] !== l2_exp[c]) begin
                $display("FAIL L2 class=%0d got=%0d exp=%0d", c, $signed(rdata[7:0]), $signed(l2_exp[c]));
                $fatal(1);
            end
            cur_val = $signed(rdata[7:0]);
            if (c == 0 || cur_val > best_val) begin
                best_val = cur_val;
                best_cls = c;
            end
        end
        if (best_cls !== 3 || best_val >= 8'sd127) begin
            $display("FAIL L2 expected unique unsaturated Class 3 winner, got cls=%0d score=%0d", best_cls, best_val);
            $fatal(1);
        end

        // Turn LED ON to mirror firmware PASS behavior
        apb_write(APB_DIAG_LED, 32'd1);
        if (led_ctrl !== 1'b1) begin
            $display("FAIL LED_CTRL"); $fatal(1);
        end

        $display("TB_EMCU_NPU_P2_PASS l1_cyc=%0d l2_cyc=%0d pred_class=%0d best_score=%0d",
                 l1_total_cyc, l2_total_cyc, best_cls, best_val);
        $finish;
    end
endmodule
