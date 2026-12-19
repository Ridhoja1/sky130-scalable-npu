`timescale 1ns / 1ps

module tb_wb_csr;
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

    reg         core_busy_i;
    reg         core_done_pulse_i;
    reg         core_sat_flag_i;
    reg  [31:0] core_acc_out_i;

    wire        mem_en_o;
    wire        mem_we_o;
    wire [3:0]  mem_wmask_o;
    wire [1:0]  mem_bank_o;
    wire [9:0]  mem_word_addr_o;
    wire [31:0] mem_din_o;
    reg  [31:0] mem_dout_i;

    wb_csr #(
        .PHASE_ID     (8'h01),
        .ARRAY_N      (8'h01),
        .PPU_MODE_CAP (1'b0)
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
        .core_busy_i       (core_busy_i),
        .core_done_pulse_i (core_done_pulse_i),
        .core_sat_flag_i   (core_sat_flag_i),
        .core_acc_out_i    (core_acc_out_i),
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
            wb_cyc_i = 1'b1;
            wb_stb_i = 1'b1;
            wb_we_i  = 1'b1;
            wb_sel_i = sel;
            wb_adr_i = addr;
            wb_dat_i = data;
            @(posedge clk); #1;
            if (!wb_ack_o) begin
                $display("FAIL wb_write no single-cycle ack at %h", addr);
                $fatal(1);
            end
            @(negedge clk);
            wb_cyc_i = 1'b0;
            wb_stb_i = 1'b0;
            wb_we_i  = 1'b0;
        end
    endtask

    task wb_read(input [15:0] addr, output [31:0] data);
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1;
            wb_stb_i = 1'b1;
            wb_we_i  = 1'b0;
            wb_sel_i = 4'b1111;
            wb_adr_i = addr;
            wb_dat_i = 32'd0;
            @(posedge clk); #1;
            if (!wb_ack_o) begin
                $display("FAIL wb_read no single-cycle ack at %h", addr);
                $fatal(1);
            end
            data = wb_dat_o;
            @(negedge clk);
            wb_cyc_i = 1'b0;
            wb_stb_i = 1'b0;
        end
    endtask

    reg [31:0] rdata;

    initial begin
        rst_n = 0; wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        wb_sel_i = 4'b1111; wb_adr_i = 0; wb_dat_i = 0;
        core_busy_i = 0; core_done_pulse_i = 0; core_sat_flag_i = 0;
        core_acc_out_i = 32'h1234_5678; mem_dout_i = 32'hCAFE_BABE;

        repeat (2) @(posedge clk);
        @(negedge clk); rst_n = 1;

        // 1. Read STATUS (0x0004): PHASE_ID=01, ARRAY_N=01, PPU_CAP=0, BUSY=0, DONE=0
        wb_read(16'h0004, rdata);
        if (rdata !== 32'h0101_0000) begin
            $display("FAIL STATUS reset got %h exp 01010000", rdata);
            $fatal(1);
        end

        // 2. Write & read back CFG_DIM (0x0008)
        wb_write(16'h0008, 32'h0101_0010, 4'b1111);
        wb_read(16'h0008, rdata);
        if (rdata !== 32'h0101_0010 || k_len_o !== 16'h0010) begin
            $display("FAIL CFG_DIM got %h k_len=%h", rdata, k_len_o);
            $fatal(1);
        end

        // 3. Issue CTRL START=1, CLEAR_ACC=1, IRQ_EN=1, UNSIGNED_MODE=1 (0x1B)
        @(negedge clk);
        wb_cyc_i = 1; wb_stb_i = 1; wb_we_i = 1; wb_sel_i = 4'b1111;
        wb_adr_i = 16'h0000; wb_dat_i = 32'h0000_001B;
        @(posedge clk); #1;
        if (!wb_ack_o || !start_pulse_o || !clear_acc_o || !unsigned_mode_o) begin
            $display("FAIL CTRL start_pulse=%b clear=%b uns=%b", start_pulse_o, clear_acc_o, unsigned_mode_o);
            $fatal(1);
        end
        @(negedge clk);
        wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        core_busy_i = 1;

        // Next cycle start_pulse must self-clear; run 4 busy cycles
        @(posedge clk); #1;
        if (start_pulse_o !== 1'b0) begin
            $display("FAIL start_pulse did not self-clear");
            $fatal(1);
        end

        // 4. Review Focus #3: Busy-Write Guard on Act RAM (0x1000) & duplicate START
        @(negedge clk);
        wb_cyc_i = 1; wb_stb_i = 1; wb_we_i = 1; wb_sel_i = 4'b1111;
        wb_adr_i = 16'h1000; wb_dat_i = 32'hBAD0_BAD0;
        #1;
        if (mem_we_o !== 1'b0) begin
            $display("FAIL mem_we_o was NOT gated during BUSY!");
            $fatal(1);
        end
        @(posedge clk); #1;
        if (!wb_ack_o) begin
            $display("FAIL bus hung during busy RAM write");
            $fatal(1);
        end
        @(negedge clk);
        wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        @(posedge clk); #1; // Wait for classic Wishbone ack deassert

        @(negedge clk);
        wb_cyc_i = 1; wb_stb_i = 1; wb_we_i = 1; wb_adr_i = 16'h0000; wb_dat_i = 32'h0000_0001;
        @(posedge clk); #1;
        if (!wb_ack_o || start_pulse_o !== 1'b0) begin
            $display("FAIL duplicate START allowed during BUSY: ack=%b start=%b", wb_ack_o, start_pulse_o);
            $fatal(1);
        end
        @(negedge clk);
        wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        // Finish busy with done_pulse (4 busy cycles elapsed)
        core_busy_i = 0;
        core_done_pulse_i = 1;
        @(posedge clk); #1;
        core_done_pulse_i = 0;

        if (!irq_o) begin
            $display("FAIL irq_o not asserted when DONE & IRQ_EN");
            $fatal(1);
        end

        wb_read(16'h001C, rdata);
        if (rdata !== 32'd4) begin
            $display("FAIL CYCLE_CNT got %d exp 4", rdata);
            $fatal(1);
        end

        // Read STATUS -> DONE sticky bit [1] set; W1C clears DONE and irq_o
        wb_read(16'h0004, rdata);
        if (rdata[1] !== 1'b1) begin
            $display("FAIL STATUS DONE not sticky: %h", rdata);
            $fatal(1);
        end
        wb_write(16'h0004, 32'h0000_0002, 4'b1111);
        wb_read(16'h0004, rdata);
        if (rdata[1] !== 1'b0 || irq_o !== 1'b0) begin
            $display("FAIL W1C DONE did not clear: %h irq=%b", rdata, irq_o);
            $fatal(1);
        end

        // Read ACC_OUT (0x0010) and memory window read (0x1004)
        wb_read(16'h0010, rdata);
        if (rdata !== 32'h1234_5678) begin
            $display("FAIL ACC_OUT got %h", rdata);
            $fatal(1);
        end
        wb_read(16'h1004, rdata);
        if (rdata !== 32'hCAFE_BABE) begin
            $display("FAIL mem window read got %h", rdata);
            $fatal(1);
        end

        $display("TB_WB_CSR_PASS");
        $finish;
    end
endmodule
