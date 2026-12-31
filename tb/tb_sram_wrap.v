`timescale 1ns / 1ps

module tb_sram_wrap;
    localparam P1_ADDR_W = 7;
    localparam P2_ADDR_W = 8;
    localparam DATA_W    = 32;

    reg                  clk;

    // Phase 1 instance (ADDR_W=7, 128x32b=512B)
    reg                  p1_p0_en;
    reg                  p1_p0_we;
    reg  [3:0]           p1_p0_wmask;
    reg  [P1_ADDR_W-1:0] p1_p0_addr;
    reg  [DATA_W-1:0]    p1_p0_din;
    wire [DATA_W-1:0]    p1_p0_dout;
    reg                  p1_p1_en;
    reg  [P1_ADDR_W-1:0] p1_p1_addr;
    wire [DATA_W-1:0]    p1_p1_dout;

    npu_sram_wrap #(
        .ADDR_W   (P1_ADDR_W),
        .DATA_W   (DATA_W),
        .MEM_TYPE ("DFF")
    ) dut_p1 (
        .clk      (clk),
        .p0_en    (p1_p0_en),
        .p0_we    (p1_p0_we),
        .p0_wmask (p1_p0_wmask),
        .p0_addr  (p1_p0_addr),
        .p0_din   (p1_p0_din),
        .p0_dout  (p1_p0_dout),
        .p1_en    (p1_p1_en),
        .p1_addr  (p1_p1_addr),
        .p1_dout  (p1_p1_dout)
    );

    // Phase 2 instance (ADDR_W=8, 256x32b=1,024B: Act[0..127], Wt[128..255])
    reg                  p2_p0_en;
    reg                  p2_p0_we;
    reg  [3:0]           p2_p0_wmask;
    reg  [P2_ADDR_W-1:0] p2_p0_addr;
    reg  [DATA_W-1:0]    p2_p0_din;
    wire [DATA_W-1:0]    p2_p0_dout;
    reg                  p2_p1_en;
    reg  [P2_ADDR_W-1:0] p2_p1_addr;
    wire [DATA_W-1:0]    p2_p1_dout;

    npu_sram_wrap #(
        .ADDR_W   (P2_ADDR_W),
        .DATA_W   (DATA_W),
        .MEM_TYPE ("DFF")
    ) dut_p2 (
        .clk      (clk),
        .p0_en    (p2_p0_en),
        .p0_we    (p2_p0_we),
        .p0_wmask (p2_p0_wmask),
        .p0_addr  (p2_p0_addr),
        .p0_din   (p2_p0_din),
        .p0_dout  (p2_p0_dout),
        .p1_en    (p2_p1_en),
        .p1_addr  (p2_p1_addr),
        .p1_dout  (p2_p1_dout)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer i;
    reg [31:0] exp_act;
    reg [31:0] exp_wt;

    initial begin
        p1_p0_en = 0; p1_p0_we = 0; p1_p0_wmask = 4'b0; p1_p0_addr = 0; p1_p0_din = 0;
        p1_p1_en = 0; p1_p1_addr = 0;
        p2_p0_en = 0; p2_p0_we = 0; p2_p0_wmask = 4'b0; p2_p0_addr = 0; p2_p0_din = 0;
        p2_p1_en = 0; p2_p1_addr = 0;
        @(negedge clk);

        // -----------------------------------------------------------------
        // Phase 1 checks (ADDR_W=7, 128x32b=512B)
        // -----------------------------------------------------------------
        // 1. Full 32-bit write to addr 0 and addr 64
        p1_p0_en = 1; p1_p0_we = 1; p1_p0_wmask = 4'b1111; p1_p0_addr = 7'd0; p1_p0_din = 32'hA1B2_C3D4;
        @(posedge clk); #1;
        p1_p0_addr = 7'd64; p1_p0_din = 32'h1122_3344;
        @(posedge clk); #1;

        // Simultaneous Port 0 and Port 1 read (0-stall 1RW1R)
        p1_p0_we = 0; p1_p0_wmask = 4'b0000; p1_p0_addr = 7'd0;
        p1_p1_en = 1; p1_p1_addr = 7'd64;
        @(posedge clk); #1;
        if (p1_p0_dout !== 32'hA1B2_C3D4) begin
            $display("FAIL P1 p0_dout got %h exp A1B2C3D4", p1_p0_dout);
            $fatal(1);
        end
        if (p1_p1_dout !== 32'h1122_3344) begin
            $display("FAIL P1 p1_dout got %h exp 11223344", p1_p1_dout);
            $fatal(1);
        end

        // 2. Byte-masked write (lane 2 only) to addr 0
        p1_p0_we = 1; p1_p0_wmask = 4'b0100; p1_p0_addr = 7'd0; p1_p0_din = 32'h00FF_0000;
        p1_p1_en = 0;
        @(posedge clk); #1;

        p1_p0_we = 0; p1_p0_addr = 7'd0;
        @(posedge clk); #1;
        if (p1_p0_dout !== 32'hA1FF_C3D4) begin
            $display("FAIL P1 byte mask got %h exp A1FFC3D4", p1_p0_dout);
            $fatal(1);
        end

        // 3. Boundary addr 127
        p1_p0_we = 1; p1_p0_wmask = 4'b1111; p1_p0_addr = 7'd127; p1_p0_din = 32'hDEAD_BEEF;
        @(posedge clk); #1;
        p1_p0_we = 0; p1_p1_en = 1; p1_p1_addr = 7'd127;
        @(posedge clk); #1;
        if (p1_p1_dout !== 32'hDEAD_BEEF) begin
            $display("FAIL P1 boundary addr 127 got %h exp DEADBEEF", p1_p1_dout);
            $fatal(1);
        end

        // -----------------------------------------------------------------
        // Phase 2 checks (ADDR_W=8, 256x32b=1,024B: Act[0..127] + Wt[128..255])
        // -----------------------------------------------------------------
        @(negedge clk);
        p1_p0_en = 0; p1_p1_en = 0;
        p2_p0_en = 1; p2_p0_we = 1; p2_p0_wmask = 4'b1111;

        for (i = 0; i < 128; i = i + 1) begin
            p2_p0_addr = i[7:0];
            p2_p0_din  = 32'h1000_0000 ^ (i * 32'h0101_0001);
            @(posedge clk); #1;
            @(negedge clk);

            p2_p0_addr = 8'd128 + i[7:0];
            p2_p0_din  = 32'hA500_0000 ^ (i * 32'h0001_0103);
            @(posedge clk); #1;
            @(negedge clk);
        end

        // Byte-masked partial updates on Act[127] and Wt[255]
        p2_p0_addr = 8'd127; p2_p0_wmask = 4'b0101; p2_p0_din = 32'h005A_00C3;
        @(posedge clk); #1; @(negedge clk);
        p2_p0_addr = 8'd255; p2_p0_wmask = 4'b1010; p2_p0_din = 32'h7E00_9100;
        @(posedge clk); #1; @(negedge clk);

        // Simultaneous Act[i] on Port 0 + Wt[128+i] on Port 1 across full 256-word depth
        p2_p0_we = 0; p2_p0_wmask = 4'b0000; p2_p1_en = 1;
        for (i = 0; i < 128; i = i + 1) begin
            p2_p0_addr = i[7:0];
            p2_p1_addr = 8'd128 + i[7:0];
            @(posedge clk); #1;

            exp_act = 32'h1000_0000 ^ (i * 32'h0101_0001);
            exp_wt  = 32'hA500_0000 ^ (i * 32'h0001_0103);
            if (i == 127) begin
                exp_act = {exp_act[31:24], 8'h5A, exp_act[15:8], 8'hC3};
                exp_wt  = {8'h7E, exp_wt[23:16], 8'h91, exp_wt[7:0]};
            end

            if (p2_p0_dout !== exp_act) begin
                $display("FAIL P2 Act[%0d] got %h exp %h", i, p2_p0_dout, exp_act);
                $fatal(1);
            end
            if (p2_p1_dout !== exp_wt) begin
                $display("FAIL P2 Wt[%0d] got %h exp %h", 128 + i, p2_p1_dout, exp_wt);
                $fatal(1);
            end
            @(negedge clk);
        end

        $display("TB_SRAM_WRAP_PASS");
        $finish;
    end
endmodule
