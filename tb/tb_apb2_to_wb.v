`timescale 1ns / 1ps

module tb_apb2_to_wb;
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
    reg  [31:0] wb_dat_s2m;
    reg         wb_ack;

    apb2_to_wishbone_lite dut (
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

    initial clk = 1'b0;
    always #10 clk = ~clk;

    // Mock single-cycle Wishbone-Lite slave recording last request
    reg [15:0] last_wb_adr;
    reg [31:0] last_wb_wdat;
    reg [3:0]  last_wb_sel;
    reg        last_wb_we;
    integer    wb_txn_cnt;

    wire wb_req = wb_cyc && wb_stb && !wb_ack;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wb_ack       <= 1'b0;
            wb_dat_s2m   <= 32'd0;
            last_wb_adr  <= 16'd0;
            last_wb_wdat <= 32'd0;
            last_wb_sel  <= 4'd0;
            last_wb_we   <= 1'b0;
            wb_txn_cnt   <= 0;
        end else begin
            wb_ack <= wb_req;
            if (wb_req) begin
                last_wb_adr  <= wb_adr;
                last_wb_wdat <= wb_dat_m2s;
                last_wb_sel  <= wb_sel;
                last_wb_we   <= wb_we;
                wb_txn_cnt   <= wb_txn_cnt + 1;
                if (!wb_we) begin
                    wb_dat_s2m <= {16'hBEEF, wb_adr};
                end
            end
        end
    end

    task apb_write(input [11:0] addr, input [31:0] data, input [3:0] strb);
        integer guard;
        begin
            // SETUP phase
            @(negedge clk);
            apb_psel    = 1'b1;
            apb_penable = 1'b0;
            apb_paddr   = addr;
            apb_pwrite  = 1'b1;
            apb_pwdata  = data;
            apb_pstrb   = strb;
            @(posedge clk);
            // ACCESS phase
            @(negedge clk);
            apb_penable = 1'b1;
            guard = 0;
            @(posedge clk);
            while (!apb_pready && guard < 10) begin
                @(posedge clk);
                guard = guard + 1;
            end
            if (!apb_pready) begin
                $display("FAIL apb_write timeout addr=%h", addr);
                $fatal(1);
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
            while (!apb_pready && guard < 10) begin
                @(posedge clk);
                guard = guard + 1;
            end
            if (!apb_pready) begin
                $display("FAIL apb_read timeout addr=%h", addr);
                $fatal(1);
            end
            data = apb_prdata;
            @(negedge clk);
            apb_psel    = 1'b0;
            apb_penable = 1'b0;
        end
    endtask

    reg [31:0] rdata;

    initial begin
        rst_n = 0; apb_psel = 0; apb_penable = 0; apb_paddr = 0;
        apb_pwrite = 0; apb_pwdata = 0; apb_pstrb = 0; key_i = 2'b10;

        repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1;

        // 1. Local Board Diag CSRs (0x400..0x40C) — must NOT trigger WB transactions
        apb_read(12'h408, rdata);
        if (rdata !== 32'h4E50_5532) begin
            $display("FAIL ID_REG got %h exp 4E505532", rdata); $fatal(1);
        end
        apb_write(12'h404, 32'hCAFE_BABE, 4'b1111);
        apb_read(12'h404, rdata);
        if (rdata !== ~32'hCAFE_BABE) begin
            $display("FAIL ECHO_REG got %h", rdata); $fatal(1);
        end
        apb_write(12'h400, 32'd1, 4'b1111);
        apb_read(12'h400, rdata);
        if (rdata !== 32'd1 || led_ctrl !== 1'b1) begin
            $display("FAIL LED_CTRL got %h led=%b", rdata, led_ctrl); $fatal(1);
        end
        apb_read(12'h40C, rdata);
        if (rdata !== 32'd2) begin
            $display("FAIL BTN_STAT got %h exp 2", rdata); $fatal(1);
        end
        if (wb_txn_cnt !== 0) begin
            $display("FAIL diag accesses leaked %0d WB txns", wb_txn_cnt); $fatal(1);
        end

        // 2. NPU CSR window (0x500..0x5FF -> WB 0x0000..0x00FF), legacy pstrb=0 -> wb_sel=4'hF
        apb_write(12'h514, 32'h1234_5678, 4'b0000);
        if (last_wb_adr !== 16'h0014 || last_wb_wdat !== 32'h1234_5678 || last_wb_sel !== 4'b1111 || !last_wb_we) begin
            $display("FAIL CSR write adr=%h dat=%h sel=%b", last_wb_adr, last_wb_wdat, last_wb_sel); $fatal(1);
        end
        apb_read(12'h510, rdata);
        if (rdata !== 32'hBEEF_0010) begin
            $display("FAIL CSR read got %h exp BEEF0010", rdata); $fatal(1);
        end

        // 3. NPU Act SRAM window (0x800..0x9FF -> WB 0x1000..0x11FF) with byte strobe
        apb_write(12'h9FC, 32'hA5A5_00FF, 4'b0011);
        if (last_wb_adr !== 16'h11FC || last_wb_sel !== 4'b0011) begin
            $display("FAIL ACT write adr=%h sel=%b", last_wb_adr, last_wb_sel); $fatal(1);
        end
        apb_read(12'h804, rdata);
        if (rdata !== 32'hBEEF_1004) begin
            $display("FAIL ACT read got %h exp BEEF1004", rdata); $fatal(1);
        end

        // 4. NPU Wt SRAM window (0xA00..0xBFF -> WB 0x2000..0x21FF)
        apb_write(12'hA08, 32'h55AA_33CC, 4'b1111);
        if (last_wb_adr !== 16'h2008) begin
            $display("FAIL WT write adr=%h exp 2008", last_wb_adr); $fatal(1);
        end
        apb_read(12'hBFC, rdata);
        if (rdata !== 32'hBEEF_21FC) begin
            $display("FAIL WT read got %h exp BEEF21FC", rdata); $fatal(1);
        end

        // 5. NPU Out Buffer window (0x600..0x7FF -> WB 0x3000..0x31FF)
        apb_read(12'h63C, rdata);
        if (rdata !== 32'hBEEF_303C) begin
            $display("FAIL OUT read got %h exp BEEF303C", rdata); $fatal(1);
        end

        // 6. Unmapped offset (0xF00) — must complete cleanly with 0, no hang, no WB txn
        apb_read(12'hF00, rdata);
        if (rdata !== 32'd0 || wb_txn_cnt !== 7) begin
            $display("FAIL unmapped got %h wb_cnt=%0d", rdata, wb_txn_cnt); $fatal(1);
        end

        // 7. Zero-idle back-to-back APB2 burst (PSEL stays 1 across diag read -> NPU write -> NPU read)
        // Models real ARM Cortex-M3 CMSDK tight store/load loops with zero idle cycles.
        @(negedge clk);
        apb_psel = 1'b1; apb_penable = 1'b0; apb_paddr = 12'h408; apb_pwrite = 1'b0; apb_pstrb = 4'b0000;
        @(posedge clk);
        @(negedge clk); apb_penable = 1'b1;
        @(posedge clk);
        while (!apb_pready) @(posedge clk);
        if (apb_prdata !== 32'h4E50_5532) begin
            $display("FAIL b2b diag read got %h", apb_prdata); $fatal(1);
        end
        // Immediately enter SETUP of NPU write (PSEL stays HIGH, PENABLE drops 1->0)
        @(negedge clk);
        apb_penable = 1'b0; apb_paddr = 12'h800; apb_pwrite = 1'b1; apb_pwdata = 32'hA1B2_C3D4; apb_pstrb = 4'b1111;
        @(posedge clk);
        @(negedge clk); apb_penable = 1'b1;
        @(posedge clk);
        while (!apb_pready) @(posedge clk);
        if (last_wb_adr !== 16'h1000 || last_wb_wdat !== 32'hA1B2_C3D4) begin
            $display("FAIL b2b NPU write adr=%h dat=%h", last_wb_adr, last_wb_wdat); $fatal(1);
        end
        // Immediately enter SETUP of NPU read (PSEL still HIGH)
        @(negedge clk);
        apb_penable = 1'b0; apb_paddr = 12'h51C; apb_pwrite = 1'b0; apb_pstrb = 4'b0000;
        @(posedge clk);
        @(negedge clk); apb_penable = 1'b1;
        @(posedge clk);
        while (!apb_pready) @(posedge clk);
        if (apb_prdata !== 32'hBEEF_001C || wb_txn_cnt !== 9) begin
            $display("FAIL b2b NPU read got %h wb_cnt=%0d", apb_prdata, wb_txn_cnt); $fatal(1);
        end
        @(negedge clk);
        apb_psel = 1'b0; apb_penable = 1'b0;

        $display("TB_APB2_WB_PASS txns=%0d", wb_txn_cnt);
        $finish;
    end
endmodule
