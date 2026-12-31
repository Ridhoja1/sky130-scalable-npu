`timescale 1ns / 1ps

module tb_wb_csr_p2;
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

    wire        start_pulse_o;
    wire        clear_acc_o;
    wire        soft_rst_o;
    wire        unsigned_mode_o;
    wire [15:0] k_len_o;
    wire [7:0]  tile_m_o;
    wire [7:0]  tile_n_o;
    wire        relu_en_o;
    wire        quant_en_o;
    wire [5:0]  shift_amt_o;
    wire [7:0]  zero_point_o;
    wire        per_ch_bias_en_o;
    wire [3:0]  ch_idx_o;
    wire [31:0] bias_val_o;
    wire [15:0] quant_mult_m0_o;

    reg         core_busy_i;
    reg         core_done_pulse_i;
    reg         core_sat_flag_i;
    reg  [31:0] core_acc_out_i;
    reg  [7:0]  core_ppu_int8_i;
    reg  [31:0] core_ppu_raw32_i;

    wire        mem_en_o;
    wire        mem_we_o;
    wire [3:0]  mem_wmask_o;
    wire [1:0]  mem_bank_o;
    wire [9:0]  mem_word_addr_o;
    wire [31:0] mem_din_o;
    reg  [31:0] mem_dout_i;

    wb_csr_p2 #(
        .PHASE_ID     (8'h02),
        .ARRAY_N      (8'h04),
        .PPU_MODE_CAP (1'b1)
    ) dut (
        .clk               (clk),
        .rst_n             (rst_n),
        .wb_cyc_i          (wb_cyc_i),
        .wb_stb_i          (wb_stb_i),
        .wb_we_i           (wb_we_i),
        .wb_sel_i          (wb_sel_i),
        .wb_adr_i          (wb_adr_i),
        .wb_dat_i          (wb_dat_i),
        .wb_dat_o          (wb_dat_o),
        .wb_ack_o          (wb_ack_o),
        .irq_o             (irq_o),
        .start_pulse_o     (start_pulse_o),
        .clear_acc_o       (clear_acc_o),
        .soft_rst_o        (soft_rst_o),
        .unsigned_mode_o   (unsigned_mode_o),
        .k_len_o           (k_len_o),
        .tile_m_o          (tile_m_o),
        .tile_n_o          (tile_n_o),
        .relu_en_o         (relu_en_o),
        .quant_en_o        (quant_en_o),
        .shift_amt_o       (shift_amt_o),
        .zero_point_o      (zero_point_o),
        .per_ch_bias_en_o  (per_ch_bias_en_o),
        .ch_idx_o          (ch_idx_o),
        .bias_val_o        (bias_val_o),
        .quant_mult_m0_o   (quant_mult_m0_o),
        .core_busy_i       (core_busy_i),
        .core_done_pulse_i (core_done_pulse_i),
        .core_sat_flag_i   (core_sat_flag_i),
        .core_acc_out_i    (core_acc_out_i),
        .core_ppu_int8_i   (core_ppu_int8_i),
        .core_ppu_raw32_i  (core_ppu_raw32_i),
        .mem_en_o          (mem_en_o),
        .mem_we_o          (mem_we_o),
        .mem_wmask_o       (mem_wmask_o),
        .mem_bank_o        (mem_bank_o),
        .mem_word_addr_o   (mem_word_addr_o),
        .mem_din_o         (mem_din_o),
        .mem_dout_i        (mem_dout_i)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    task wb_write(input [15:0] addr, input [31:0] data, input [3:0] sel);
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1; wb_stb_i = 1'b1; wb_we_i = 1'b1;
            wb_sel_i = sel; wb_adr_i = addr; wb_dat_i = data;
            @(posedge clk); #1;
            if (!wb_ack_o) begin
                $display("FAIL wb_write no single-cycle ack at %h", addr);
                $fatal(1);
            end
            @(negedge clk);
            wb_cyc_i = 1'b0; wb_stb_i = 1'b0; wb_we_i = 1'b0;
            @(posedge clk); #1;
        end
    endtask

    task wb_read(input [15:0] addr, output [31:0] data);
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1; wb_stb_i = 1'b1; wb_we_i = 1'b0;
            wb_sel_i = 4'b1111; wb_adr_i = addr; wb_dat_i = 32'd0;
            @(posedge clk); #1;
            if (!wb_ack_o) begin
                $display("FAIL wb_read no single-cycle ack at %h", addr);
                $fatal(1);
            end
            data = wb_dat_o;
            @(negedge clk);
            wb_cyc_i = 1'b0; wb_stb_i = 1'b0;
            @(posedge clk); #1;
        end
    endtask

    task check_mem_bank(input [15:0] addr, input [1:0] exp_bank, input [9:0] exp_waddr, input [3:0] sel);
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1; wb_stb_i = 1'b1; wb_we_i = 1'b1;
            wb_sel_i = sel; wb_adr_i = addr; wb_dat_i = 32'h5A5A_1234;
            #1;
            if (!mem_en_o || !mem_we_o || mem_bank_o !== exp_bank ||
                mem_word_addr_o !== exp_waddr || mem_wmask_o !== sel || mem_din_o !== 32'h5A5A_1234) begin
                $display("FAIL bank decode addr=%h en=%b we=%b bank=%0d(exp %0d) waddr=%0d",
                         addr, mem_en_o, mem_we_o, mem_bank_o, exp_bank, mem_word_addr_o);
                $fatal(1);
            end
            @(posedge clk); #1;
            if (!wb_ack_o) begin
                $display("FAIL mem write no ack at %h", addr);
                $fatal(1);
            end
            @(negedge clk);
            wb_cyc_i = 1'b0; wb_stb_i = 1'b0; wb_we_i = 1'b0;
            @(posedge clk); #1;
        end
    endtask

    task check_busy_mem_blocked(input [15:0] addr);
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1; wb_stb_i = 1'b1; wb_we_i = 1'b1;
            wb_sel_i = 4'b1111; wb_adr_i = addr; wb_dat_i = 32'hDEAD_C0DE;
            #1;
            if (mem_en_o !== 1'b0 || mem_we_o !== 1'b0) begin
                $display("FAIL busy guard did not block addr=%h en=%b we=%b", addr, mem_en_o, mem_we_o);
                $fatal(1);
            end
            @(posedge clk); #1;
            if (!wb_ack_o) begin
                $display("FAIL bus hung during busy mem write addr=%h", addr);
                $fatal(1);
            end
            @(negedge clk);
            wb_cyc_i = 1'b0; wb_stb_i = 1'b0; wb_we_i = 1'b0;
            @(posedge clk); #1;
        end
    endtask

    reg [31:0] rdata;

    initial begin
        rst_n = 0; wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        wb_sel_i = 4'b1111; wb_adr_i = 0; wb_dat_i = 0;
        core_busy_i = 0; core_done_pulse_i = 0; core_sat_flag_i = 0;
        core_acc_out_i = 32'h1234_5678;
        core_ppu_int8_i = 8'hF3;
        core_ppu_raw32_i = 32'hFFFF_FF01;
        mem_dout_i = 32'hCAFE_BABE;

        repeat (2) @(posedge clk);
        @(negedge clk); rst_n = 1;

        // 1. Reset defaults: STATUS=0x02040008, QUANT_MULT_M0=1
        wb_read(16'h0004, rdata);
        if (rdata !== 32'h0204_0008) begin
            $display("FAIL STATUS reset got %h exp 02040008", rdata);
            $fatal(1);
        end
        wb_read(16'h0018, rdata);
        if (rdata !== 32'h0000_0001 || quant_mult_m0_o !== 16'd1) begin
            $display("FAIL QUANT_MULT_M0 reset got %h m0=%h", rdata, quant_mult_m0_o);
            $fatal(1);
        end

        // 2. Write & read back CFG_DIM (0x0008), CFG_PPU (0x000C), BIAS_VAL (0x0014), QUANT_MULT_M0 (0x0018)
        wb_write(16'h0008, 32'h0404_0040, 4'b1111);
        wb_read(16'h0008, rdata);
        if (rdata !== 32'h0404_0040 || k_len_o !== 16'h0040 || tile_m_o !== 8'd4 || tile_n_o !== 8'd4) begin
            $display("FAIL CFG_DIM got %h", rdata);
            $fatal(1);
        end

        // CFG_PPU: CH_IDX=4'hA [20:17], PER_CH_BIAS_EN=1 [16], ZP=8'hED [15:8], SHIFT=6'd19 [7:2], QUANT=1 [1], RELU=1 [0]
        wb_write(16'h000C, 32'h0015_ED4F, 4'b1111);
        wb_read(16'h000C, rdata);
        if (rdata !== 32'h0015_ED4F || !relu_en_o || !quant_en_o || shift_amt_o !== 6'd19 ||
            zero_point_o !== 8'hED || !per_ch_bias_en_o || ch_idx_o !== 4'hA) begin
            $display("FAIL CFG_PPU got %h ch=%h pcb=%b zp=%h sh=%d q=%b r=%b",
                     rdata, ch_idx_o, per_ch_bias_en_o, zero_point_o, shift_amt_o, quant_en_o, relu_en_o);
            $fatal(1);
        end

        wb_write(16'h0014, 32'hABCD_1234, 4'b1111);
        wb_read(16'h0014, rdata);
        if (rdata !== 32'hABCD_1234 || bias_val_o !== 32'hABCD_1234) begin
            $display("FAIL BIAS_VAL got %h", rdata);
            $fatal(1);
        end

        wb_write(16'h0018, 32'hFFFF_7F55, 4'b1111);
        wb_read(16'h0018, rdata);
        if (rdata !== 32'h0000_7F55 || quant_mult_m0_o !== 16'h7F55) begin
            $display("FAIL QUANT_MULT_M0 got %h", rdata);
            $fatal(1);
        end

        // 3. RO registers: ACC_OUT (0x0010), PPU_OUT (0x0020), PPU_RAW32 (0x0024)
        wb_read(16'h0010, rdata);
        if (rdata !== 32'h1234_5678) begin
            $display("FAIL ACC_OUT got %h", rdata);
            $fatal(1);
        end
        wb_read(16'h0020, rdata);
        if (rdata !== 32'h0000_00F3) begin
            $display("FAIL PPU_OUT got %h exp 000000F3", rdata);
            $fatal(1);
        end
        wb_read(16'h0024, rdata);
        if (rdata !== 32'hFFFF_FF01) begin
            $display("FAIL PPU_RAW32 got %h exp FFFFFF01", rdata);
            $fatal(1);
        end

        // 4. Memory bank decode for banks 0..3 (0x1000..0x4000)
        check_mem_bank(16'h1008, 2'd0, 10'd2,  4'b1111);
        check_mem_bank(16'h201C, 2'd1, 10'd7,  4'b0110);
        check_mem_bank(16'h303C, 2'd2, 10'd15, 4'b0001);
        check_mem_bank(16'h403C, 2'd3, 10'd15, 4'b1111);

        wb_read(16'h4004, rdata);
        if (rdata !== 32'hCAFE_BABE) begin
            $display("FAIL Bias bank read got %h", rdata);
            $fatal(1);
        end

        // 5. CTRL START=1, CLEAR_ACC=1, IRQ_EN=1, UNSIGNED_MODE=1 (0x1B)
        @(negedge clk);
        wb_cyc_i = 1; wb_stb_i = 1; wb_we_i = 1; wb_sel_i = 4'b1111;
        wb_adr_i = 16'h0000; wb_dat_i = 32'h0000_001B;
        @(posedge clk); #1;
        if (!wb_ack_o || !start_pulse_o || !clear_acc_o || !unsigned_mode_o) begin
            $display("FAIL CTRL start=%b clear=%b uns=%b", start_pulse_o, clear_acc_o, unsigned_mode_o);
            $fatal(1);
        end
        @(negedge clk);
        wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        core_busy_i = 1'b1;

        @(posedge clk); #1;
        if (start_pulse_o !== 1'b0) begin
            $display("FAIL start_pulse did not self-clear");
            $fatal(1);
        end

        // 6. Busy-write guard on CSRs (CTRL, CFG_DIM, CFG_PPU, BIAS_VAL, QUANT_MULT_M0) & banks 0..3
        wb_write(16'h0000, 32'h0000_0005, 4'b1111); // try START+SOFT_RST+CLEAR_ACC=0
        if (clear_acc_o !== 1'b1 || unsigned_mode_o !== 1'b1 || soft_rst_o !== 1'b0 || start_pulse_o !== 1'b0) begin
            $display("FAIL CTRL busy guard breached");
            $fatal(1);
        end
        wb_write(16'h0008, 32'hFFFF_FFFF, 4'b1111);
        wb_write(16'h000C, 32'h0000_0000, 4'b1111);
        wb_write(16'h0014, 32'h0000_0000, 4'b1111);
        wb_write(16'h0018, 32'h0000_9999, 4'b1111);
        if (k_len_o !== 16'h0040 || shift_amt_o !== 6'd19 || bias_val_o !== 32'hABCD_1234 || quant_mult_m0_o !== 16'h7F55) begin
            $display("FAIL CSR busy guard breached");
            $fatal(1);
        end

        check_busy_mem_blocked(16'h1000);
        check_busy_mem_blocked(16'h2000);
        check_busy_mem_blocked(16'h3000);
        check_busy_mem_blocked(16'h4000);

        // Busy read from mem bank returns 0
        wb_read(16'h1000, rdata);
        if (rdata !== 32'd0) begin
            $display("FAIL busy mem read got %h exp 0", rdata);
            $fatal(1);
        end

        // 7. SAT_FLAG sticky + W1C ALLOWED even during BUSY
        core_sat_flag_i = 1'b1;
        @(posedge clk); #1;
        core_sat_flag_i = 1'b0;
        wb_read(16'h0004, rdata);
        if (rdata[2] !== 1'b1 || rdata[0] !== 1'b1) begin
            $display("FAIL STATUS busy+sat got %h", rdata);
            $fatal(1);
        end
        wb_write(16'h0004, 32'h0000_0004, 4'b1111); // W1C SAT_FLAG while busy
        wb_read(16'h0004, rdata);
        if (rdata[2] !== 1'b0 || rdata[0] !== 1'b1) begin
            $display("FAIL W1C SAT_FLAG during busy failed: %h", rdata);
            $fatal(1);
        end

        // 8. Finish busy with done_pulse + sat_flag -> irq_o asserts, CYCLE_CNT > 0
        core_busy_i = 1'b0;
        core_done_pulse_i = 1'b1;
        core_sat_flag_i = 1'b1;
        @(posedge clk); #1;
        core_done_pulse_i = 1'b0;
        core_sat_flag_i = 1'b0;

        if (!irq_o) begin
            $display("FAIL irq_o not asserted with DONE & IRQ_EN");
            $fatal(1);
        end

        wb_read(16'h001C, rdata);
        if (rdata == 32'd0) begin
            $display("FAIL CYCLE_CNT stayed 0");
            $fatal(1);
        end

        // W1C DONE clears irq_o while preserving SAT_FLAG
        wb_write(16'h0004, 32'h0000_0002, 4'b1111);
        wb_read(16'h0004, rdata);
        if (rdata[1] !== 1'b0 || rdata[2] !== 1'b1 || irq_o !== 1'b0) begin
            $display("FAIL W1C DONE status=%h irq=%b", rdata, irq_o);
            $fatal(1);
        end

        // 9. SOFT_RST pulses 1 cycle and clears sticky SAT_FLAG + CYCLE_CNT
        @(negedge clk);
        wb_cyc_i = 1; wb_stb_i = 1; wb_we_i = 1; wb_sel_i = 4'b1111;
        wb_adr_i = 16'h0000; wb_dat_i = 32'h0000_0004;
        @(posedge clk); #1;
        if (!soft_rst_o) begin
            $display("FAIL soft_rst_o did not pulse");
            $fatal(1);
        end
        @(negedge clk);
        wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        @(posedge clk); #1;
        if (soft_rst_o !== 1'b0) begin
            $display("FAIL soft_rst_o did not self-clear");
            $fatal(1);
        end
        wb_read(16'h0004, rdata);
        if (rdata[2:1] !== 2'b00) begin
            $display("FAIL SOFT_RST did not clear sticky flags: %h", rdata);
            $fatal(1);
        end
        wb_read(16'h001C, rdata);
        if (rdata !== 32'd0) begin
            $display("FAIL SOFT_RST did not clear CYCLE_CNT: %d", rdata);
            $fatal(1);
        end

        $display("TB_WB_CSR_P2_PASS");
        $finish;
    end
endmodule
