`timescale 1ns / 1ps

module tb_sram_wrap;
    localparam ADDR_W = 7;
    localparam DATA_W = 32;

    reg                 clk;
    reg                 p0_en;
    reg                 p0_we;
    reg  [3:0]          p0_wmask;
    reg  [ADDR_W-1:0]   p0_addr;
    reg  [DATA_W-1:0]   p0_din;
    wire [DATA_W-1:0]   p0_dout;

    reg                 p1_en;
    reg  [ADDR_W-1:0]   p1_addr;
    wire [DATA_W-1:0]   p1_dout;

    npu_sram_wrap #(
        .ADDR_W(ADDR_W),
        .DATA_W(DATA_W),
        .MEM_TYPE("DFF")
    ) dut (
        .clk      (clk),
        .p0_en    (p0_en),
        .p0_we    (p0_we),
        .p0_wmask (p0_wmask),
        .p0_addr  (p0_addr),
        .p0_din   (p0_din),
        .p0_dout  (p0_dout),
        .p1_en    (p1_en),
        .p1_addr  (p1_addr),
        .p1_dout  (p1_dout)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    initial begin
        p0_en = 0; p0_we = 0; p0_wmask = 4'b0; p0_addr = 0; p0_din = 0;
        p1_en = 0; p1_addr = 0;
        @(negedge clk);

        // 1. Full 32-bit write to addr 0 and addr 64
        p0_en = 1; p0_we = 1; p0_wmask = 4'b1111; p0_addr = 7'd0; p0_din = 32'hA1B2_C3D4;
        @(posedge clk); #1;
        p0_addr = 7'd64; p0_din = 32'h1122_3344;
        @(posedge clk); #1;

        // Simultaneous Port 0 and Port 1 read (0-stall 1RW1R)
        p0_we = 0; p0_wmask = 4'b0000; p0_addr = 7'd0;
        p1_en = 1; p1_addr = 7'd64;
        @(posedge clk); #1;
        if (p0_dout !== 32'hA1B2_C3D4) begin
            $display("FAIL p0_dout got %h exp A1B2C3D4", p0_dout);
            $fatal(1);
        end
        if (p1_dout !== 32'h1122_3344) begin
            $display("FAIL p1_dout got %h exp 11223344", p1_dout);
            $fatal(1);
        end

        // 2. Byte-masked write (lane 2 only) to addr 0
        p0_we = 1; p0_wmask = 4'b0100; p0_addr = 7'd0; p0_din = 32'h00FF_0000;
        p1_en = 0;
        @(posedge clk); #1;

        p0_we = 0; p0_addr = 7'd0;
        @(posedge clk); #1;
        if (p0_dout !== 32'hA1FF_C3D4) begin
            $display("FAIL byte mask got %h exp A1FFC3D4", p0_dout);
            $fatal(1);
        end

        // 3. Boundary addr 127
        p0_we = 1; p0_wmask = 4'b1111; p0_addr = 7'd127; p0_din = 32'hDEAD_BEEF;
        @(posedge clk); #1;
        p0_we = 0; p1_en = 1; p1_addr = 7'd127;
        @(posedge clk); #1;
        if (p1_dout !== 32'hDEAD_BEEF) begin
            $display("FAIL boundary addr 127 got %h exp DEADBEEF", p1_dout);
            $fatal(1);
        end

        $display("TB_SRAM_WRAP_PASS");
        $finish;
    end
endmodule
