`timescale 1ns / 1ps

module npu_sram_wrap #(
    parameter ADDR_W   = 7,        // 128 x 32-bit words = 512 B
    parameter DATA_W   = 32,
    parameter MEM_TYPE = "DFF"     // "DFF" | "FPGA_BSRAM" (Phase 2 adds "OPENRAM")
) (
    input  wire                  clk,
    // Port 0: Synchronous Read/Write (matches sky130_sram_1kbyte_1rw1r Port 0)
    input  wire                  p0_en,
    input  wire                  p0_we,
    input  wire [3:0]            p0_wmask,
    input  wire [ADDR_W-1:0]     p0_addr,
    input  wire [DATA_W-1:0]     p0_din,
    output reg  [DATA_W-1:0]     p0_dout,
    // Port 1: Synchronous Read-Only (simultaneous 0-stall read)
    input  wire                  p1_en,
    input  wire [ADDR_W-1:0]     p1_addr,
    output reg  [DATA_W-1:0]     p1_dout
);
    localparam DEPTH = (1 << ADDR_W);

    // Separate byte-lane arrays allow clean byte-masked BSRAM/DFF synthesis
    // in Yosys (both sky130A and synth_gowin) without read-modify-write hazards.
    reg [7:0] mem_b0 [0:DEPTH-1];
    reg [7:0] mem_b1 [0:DEPTH-1];
    reg [7:0] mem_b2 [0:DEPTH-1];
    reg [7:0] mem_b3 [0:DEPTH-1];

    always @(posedge clk) begin
        if (p0_en) begin
            if (p0_we) begin
                if (p0_wmask[0]) mem_b0[p0_addr] <= p0_din[7:0];
                if (p0_wmask[1]) mem_b1[p0_addr] <= p0_din[15:8];
                if (p0_wmask[2]) mem_b2[p0_addr] <= p0_din[23:16];
                if (p0_wmask[3]) mem_b3[p0_addr] <= p0_din[31:24];
            end else begin
                p0_dout <= {mem_b3[p0_addr], mem_b2[p0_addr], mem_b1[p0_addr], mem_b0[p0_addr]};
            end
        end
    end

    always @(posedge clk) begin
        if (p1_en) begin
            p1_dout <= {mem_b3[p1_addr], mem_b2[p1_addr], mem_b1[p1_addr], mem_b0[p1_addr]};
        end
    end

endmodule
