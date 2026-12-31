`timescale 1ns / 1ps

module tb_fpga_p2_smoke;
    reg  clk_27m;
    reg  btn_rst_n;
    reg  btn_next_n;
    wire led_pass_n;

    npu_p2_tangnano4k dut (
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

        cycles = 0;
        while (dut.test_done_q == 1'b0 && cycles < 4000) begin
            @(posedge clk_27m);
            cycles = cycles + 1;
        end

        if (!dut.test_done_q) begin
            $display("FAIL FPGA P2 self-test timeout after %0d cycles (idx=%0d fsm=%0d)",
                     cycles, dut.test_idx_q, dut.fsm_q);
            $fatal(1);
        end
        if (!dut.all_pass_q || led_pass_n !== 1'b0) begin
            $display("FAIL FPGA P2 self-test all_pass=%b led_pass_n=%b",
                     dut.all_pass_q, led_pass_n);
            $fatal(1);
        end

        // Re-trigger via active-low btn_next_n pulse and verify PASS again
        repeat (3) @(posedge clk_27m);
        btn_next_n = 1'b0;
        repeat (3) @(posedge clk_27m);
        btn_next_n = 1'b1;

        repeat (5) @(posedge clk_27m);
        cycles = 0;
        while (dut.test_done_q == 1'b0 && cycles < 4000) begin
            @(posedge clk_27m);
            cycles = cycles + 1;
        end
        if (!dut.all_pass_q || led_pass_n !== 1'b0) begin
            $display("FAIL FPGA P2 re-trigger self-test all_pass=%b", dut.all_pass_q);
            $fatal(1);
        end

        $display("TB_FPGA_P2_SMOKE_PASS tests=8 cycles=%0d", cycles);
        $finish;
    end
endmodule
