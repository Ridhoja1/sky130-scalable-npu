`timescale 1ns / 1ps

module tb_fpga_p1_smoke;
    reg  clk_27m;
    reg  btn_rst_n;
    reg  btn_next_n;
    wire led_pass_n;

    npu_p1_tangnano4k dut (
        .clk_27m    (clk_27m),
        .btn_rst_n  (btn_rst_n),
        .btn_next_n (btn_next_n),
        .led_pass_n (led_pass_n)
    );

    initial clk_27m = 1'b0;
    always #18.5 clk_27m = ~clk_27m; // ~27 MHz

    integer cycles;

    initial begin
        btn_rst_n  = 1'b0;
        btn_next_n = 1'b1;
        repeat (5) @(posedge clk_27m);
        btn_rst_n  = 1'b1;

        // Wait up to 2000 cycles for internal Wishbone self-test FSM to finish all 5 tests
        cycles = 0;
        while (dut.test_done_q == 1'b0 && cycles < 2000) begin
            @(posedge clk_27m);
            cycles = cycles + 1;
        end

        if (!dut.test_done_q) begin
            $display("FAIL FPGA self-test timeout after %0d cycles", cycles);
            $fatal(1);
        end
        if (!dut.all_pass_q || led_pass_n !== 1'b0) begin
            $display("FAIL FPGA self-test all_pass=%b led_pass_n=%b", dut.all_pass_q, led_pass_n);
            $fatal(1);
        end

        // Re-trigger via btn_next_n pulse and verify PASS again
        repeat (3) @(posedge clk_27m);
        btn_next_n = 1'b0;
        repeat (3) @(posedge clk_27m);
        btn_next_n = 1'b1;

        repeat (5) @(posedge clk_27m);
        cycles = 0;
        while (dut.test_done_q == 1'b0 && cycles < 2000) begin
            @(posedge clk_27m);
            cycles = cycles + 1;
        end
        if (!dut.all_pass_q || led_pass_n !== 1'b0) begin
            $display("FAIL FPGA re-trigger self-test all_pass=%b", dut.all_pass_q);
            $fatal(1);
        end

        $display("TB_FPGA_P1_SMOKE_PASS tests=5 cycles=%0d", cycles);
        $finish;
    end
endmodule
