`timescale 1ns / 1ps

module tb_p1_mac32;
    localparam NUM_VEC_CASES = 108;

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

    npu_p1_mac32 #(
        .MEM_TYPE("DFF")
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

    reg [127:0] meta_mem [0:NUM_VEC_CASES-1];
    reg [31:0]  act_mem  [0:NUM_VEC_CASES*64-1];
    reg [31:0]  wt_mem   [0:NUM_VEC_CASES*64-1];

    task wb_write(input [15:0] addr, input [31:0] data);
        begin
            @(negedge clk);
            wb_cyc_i = 1'b1;
            wb_stb_i = 1'b1;
            wb_we_i  = 1'b1;
            wb_sel_i = 4'b1111;
            wb_adr_i = addr;
            wb_dat_i = data;
            @(posedge clk); #1;
            if (!wb_ack_o) begin
                $display("FAIL wb_write timeout addr=%h", addr);
                $fatal(1);
            end
            @(negedge clk);
            wb_cyc_i = 1'b0;
            wb_stb_i = 1'b0;
            wb_we_i  = 1'b0;
            @(posedge clk); #1;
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
                $display("FAIL wb_read timeout addr=%h", addr);
                $fatal(1);
            end
            data = wb_dat_o;
            @(negedge clk);
            wb_cyc_i = 1'b0;
            wb_stb_i = 1'b0;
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

    integer c, w, rep;
    integer total_passed;
    reg [31:0] flags, k_len, exp_acc, exp_sat;
    reg [31:0] got_acc, got_status, got_cyc;
    reg [31:0] ctrl_word;
    integer words_to_load;

    initial begin
        $dumpfile("results/p1_mac32/sim_p1.vcd");
        $dumpvars(0, tb_p1_mac32);

        $readmemh("tb/vectors_p1_meta.hex", meta_mem);
        $readmemh("tb/vectors_p1_act.hex", act_mem);
        $readmemh("tb/vectors_p1_wt.hex", wt_mem);

        rst_n = 0; wb_cyc_i = 0; wb_stb_i = 0; wb_we_i = 0;
        wb_sel_i = 4'b1111; wb_adr_i = 0; wb_dat_i = 0;
        total_passed = 0;

        repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1;

        // -----------------------------------------------------------------
        // Part A: 108 Golden-Generated Vectorized Cases
        // -----------------------------------------------------------------
        for (c = 0; c < NUM_VEC_CASES; c = c + 1) begin
            flags   = meta_mem[c][127:96];
            k_len   = meta_mem[c][95:64];
            exp_acc = meta_mem[c][63:32];
            exp_sat = meta_mem[c][31:0];

            words_to_load = (k_len == 0) ? 1 : (((k_len > 256 ? 256 : k_len) + 3) >> 2);
            for (w = 0; w < words_to_load; w = w + 1) begin
                wb_write(16'h1000 + (w << 2), act_mem[c*64 + w]);
                wb_write(16'h2000 + (w << 2), wt_mem[c*64 + w]);
            end

            wb_write(16'h0008, {16'h0101, k_len[15:0]});
            ctrl_word = {27'd0, flags[0], 1'b1, 1'b0, flags[1], 1'b1};
            wb_write(16'h0000, ctrl_word);

            wait_done(got_status, got_cyc);
            wb_read(16'h0010, got_acc);

            if (got_acc !== exp_acc || got_status[2] !== exp_sat[0]) begin
                $display("FAIL case=%0d k=%0d flags=%h got_acc=%h exp_acc=%h got_sat=%b exp_sat=%b",
                         c, k_len, flags, got_acc, exp_acc, got_status[2], exp_sat[0]);
                $fatal(1);
            end
            if (c < 4) begin
                $display("YEKVO_PARITY case=%0d k=%0d acc32=%0d mod256=%0d cycles=%0d",
                         c + 1, k_len, got_acc, got_acc[7:0], got_cyc);
            end
            if (c == 7) begin
                // Keep VCD compact (4 YEKVO + 4 signed cases); all 110 cases still run & assert
                $dumpoff;
            end
            total_passed = total_passed + 1;
        end

        // -----------------------------------------------------------------
        // Part B (Case 109): Multi-Tile Accumulate (CLEAR_ACC=0) + Busy-Write Guard
        // -----------------------------------------------------------------
        // Tile 0: 8 bytes of Act=10, Wt=5 -> sum = 400 (CLEAR_ACC=1)
        wb_write(16'h1000, 32'h0A0A_0A0A);
        wb_write(16'h1004, 32'h0A0A_0A0A);
        wb_write(16'h2000, 32'h0505_0505);
        wb_write(16'h2004, 32'h0505_0505);
        wb_write(16'h0008, 32'h0101_0008);
        wb_write(16'h0000, 32'h0000_0003); // START=1, CLEAR_ACC=1, signed
        wait_done(got_status, got_cyc);
        wb_read(16'h0010, got_acc);
        if (got_acc !== 32'd400) begin
            $display("FAIL Case 109 tile0 got %0d exp 400", $signed(got_acc));
            $fatal(1);
        end

        // Tile 1: 64 bytes of Act=-3 (0xFD), Wt=2 -> -384; with CLEAR_ACC=0 -> 400 - 384 = +16
        for (w = 0; w < 16; w = w + 1) begin
            wb_write(16'h1000 + (w << 2), 32'hFDFD_FDFD);
            wb_write(16'h2000 + (w << 2), 32'h0202_0202);
        end
        wb_write(16'h0008, 32'h0101_0040); // K = 64
        wb_write(16'h0000, 32'h0000_0001); // START=1, CLEAR_ACC=0 (accumulate!)

        // Mid-run Busy-Write Guard: attempt corrupting Act[0] and duplicate START while BUSY=1
        wb_write(16'h1000, 32'h7F7F_7F7F);
        wb_write(16'h0000, 32'h0000_0003);

        wait_done(got_status, got_cyc);
        wb_read(16'h0010, got_acc);
        if (got_acc !== 32'd16) begin
            $display("FAIL Case 109 tile1+busy_guard got %0d exp 16", $signed(got_acc));
            $fatal(1);
        end
        total_passed = total_passed + 1;

        // -----------------------------------------------------------------
        // Part C (Case 110): Signed INT32_MAX & INT32_MIN Saturation Boundaries
        // -----------------------------------------------------------------
        // Positive saturation: 130 passes of unsigned 255*255*256 = 16,646,400 -> exceeds 2,147,483,647
        for (w = 0; w < 64; w = w + 1) begin
            wb_write(16'h1000 + (w << 2), 32'hFFFF_FFFF);
            wb_write(16'h2000 + (w << 2), 32'hFFFF_FFFF);
        end
        wb_write(16'h0008, 32'h0101_0100); // K = 256
        for (rep = 0; rep < 130; rep = rep + 1) begin
            wb_write(16'h0000, (rep == 0) ? 32'h0000_0013 : 32'h0000_0011); // UNSIGNED_MODE=1
            wait_done(got_status, got_cyc);
        end
        wb_read(16'h0010, got_acc);
        if (got_acc !== 32'h7FFF_FFFF || got_status[2] !== 1'b1) begin
            $display("FAIL Case 110 pos sat got acc=%h sat=%b", got_acc, got_status[2]);
            $fatal(1);
        end

        // Negative saturation: 520 passes of signed (-128)*(+127)*256 = -4,161,536 -> below -2,147,483,648
        for (w = 0; w < 64; w = w + 1) begin
            wb_write(16'h1000 + (w << 2), 32'h8080_8080); // -128
            wb_write(16'h2000 + (w << 2), 32'h7F7F_7F7F); // +127
        end
        wb_write(16'h0008, 32'h0101_0100);
        for (rep = 0; rep < 520; rep = rep + 1) begin
            wb_write(16'h0000, (rep == 0) ? 32'h0000_0003 : 32'h0000_0001); // signed
            wait_done(got_status, got_cyc);
        end
        wb_read(16'h0010, got_acc);
        if (got_acc !== 32'h8000_0000 || got_status[2] !== 1'b1) begin
            $display("FAIL Case 110 neg sat got acc=%h sat=%b", got_acc, got_status[2]);
            $fatal(1);
        end
        total_passed = total_passed + 1;

        $display("TB_P1_MAC32_PASS total_cases=%0d", total_passed);
        $finish;
    end
endmodule
