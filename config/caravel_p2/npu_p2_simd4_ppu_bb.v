(* blackbox *)
module npu_p2_simd4_ppu(
`ifdef USE_POWER_PINS
  inout vccd1,
  inout vssd1,
`endif
  input clk,
  input rst_n,
  input wb_cyc_i,
  input wb_stb_i,
  input wb_we_i,
  input [3:0] wb_sel_i,
  input [15:0] wb_adr_i,
  input [31:0] wb_dat_i,
  output [31:0] wb_dat_o,
  output wb_ack_o,
  output irq_o
);
endmodule
