`timescale 1ns / 1ps

// Phase 2 Scalable Host-Agnostic INT8 NPU Core (4-Lane SIMD + Dual-Mode PPU)
// Pure Verilog-2005 for LibreLane 3.0.16 SKY130A (met4) and Gowin FPGA synthesis.
module npu_p2_simd4_ppu #(
    parameter MEM_TYPE    = "OPENRAM", // "DFF" | "FPGA_BSRAM" | "OPENRAM"
    parameter PPU_MODE    = 1,         // 0 = Lite (2-cyc), 1 = Full TFLite M0 + per-ch bias (4-cyc)
    parameter SRAM_ADDR_W = 8,         // 8 = 256x32b (1 KB OpenRAM/FPGA); 4 = 16x32b (64 B Tiny Tapeout 4x2)
    parameter OUT_BUF_AW  = 4          // 4 = 16x32b (OpenRAM/FPGA); 2 = 4x32b (Tiny Tapeout 4x2)
) (
`ifdef USE_POWER_PINS
    inout wire vccd1,
    inout wire vssd1,
`endif
    input  wire        clk,
    input  wire        rst_n,
    // Wishbone-Lite 32-bit Slave
    input  wire        wb_cyc_i,
    input  wire        wb_stb_i,
    input  wire        wb_we_i,
    input  wire [3:0]  wb_sel_i,
    input  wire [15:0] wb_adr_i,
    input  wire [31:0] wb_dat_i,
    output wire [31:0] wb_dat_o,
    output wire        wb_ack_o,
    output wire        irq_o
);
    localparam PPU_MODE_CAP_BIT = (PPU_MODE != 0) ? 1'b1 : 1'b0;

    // CSR <-> Core control & config wires
    wire        start_pulse;
    wire        clear_acc;
    wire        soft_rst;
    wire        unsigned_mode;
    wire [15:0] k_len;
    wire [7:0]  tile_m_unused;
    wire [7:0]  tile_n_unused;
    wire        relu_en;
    wire        quant_en;
    wire [5:0]  shift_amt;
    wire [7:0]  zero_point;
    wire        per_ch_bias_en;
    wire [3:0]  ch_idx;
    wire [31:0] bias_val;
    wire [15:0] quant_mult_m0;

    // Host memory window wires (gated by wb_csr_p2 when core_busy == 1)
    wire        host_mem_en;
    wire        host_mem_we;
    wire [3:0]  host_mem_wmask;
    wire [1:0]  host_mem_bank;      // 0=Act, 1=Wt, 2=Out, 3=Bias
    wire [9:0]  host_mem_word_addr;
    wire [31:0] host_mem_din;
    wire [31:0] host_mem_dout;

    // Compute FSM states
    localparam [2:0] S_IDLE       = 3'd0;
    localparam [2:0] S_PREFETCH   = 3'd1;
    localparam [2:0] S_MAC        = 3'd2;
    localparam [2:0] S_PPU_LAUNCH = 3'd3;
    localparam [2:0] S_PPU_WAIT   = 3'd4;
    localparam [2:0] S_PIPE       = 3'd5;

    reg [2:0]  state_q;
    reg [7:0]  k_target_q;      // 0..128 words (up to 512 INT8 elements)
    reg [7:0]  word_idx_q;      // 0..127 current word index in S_MAC
    reg [31:0] act_pipe_q;      // 1-stage SRAM output pipeline reg (closes OpenRAM half-cycle STA)
    reg [31:0] wt_pipe_q;
    reg [31:0] acc_q;
    reg        done_pulse_q;
    reg        sat_pulse_q;

    // Registered-only busy signal (matches Phase 1 discipline)
    wire core_busy = (state_q != S_IDLE) || start_pulse;

    // Internal Output Buffer (bank 2, 0x3000..; default 16x32b, compact 4x32b for Tiny Tapeout)
    localparam OUT_BUF_DEPTH = (1 << OUT_BUF_AW);
    reg [31:0] out_buf [0:OUT_BUF_DEPTH-1];

    // Optional 16 x 32-bit Per-Channel Bias Table (bank 3, 0x4000..0x403C, PPU_MODE != 0)
    wire [31:0] bias_tbl_host_rdata;
    wire signed [31:0] bias_tbl_core_val;

    generate
        if (PPU_MODE != 0) begin : gen_bias_tbl
            reg [31:0] bias_tbl [0:15];
            integer bi;
            always @(posedge clk or negedge rst_n) begin
                if (!rst_n) begin
                    for (bi = 0; bi < 16; bi = bi + 1) begin
                        bias_tbl[bi] <= 32'd0;
                    end
                end else if (host_mem_en && host_mem_we && (host_mem_bank == 2'd3)) begin
                    if (host_mem_wmask[0]) bias_tbl[host_mem_word_addr[3:0]][7:0]   <= host_mem_din[7:0];
                    if (host_mem_wmask[1]) bias_tbl[host_mem_word_addr[3:0]][15:8]  <= host_mem_din[15:8];
                    if (host_mem_wmask[2]) bias_tbl[host_mem_word_addr[3:0]][23:16] <= host_mem_din[23:16];
                    if (host_mem_wmask[3]) bias_tbl[host_mem_word_addr[3:0]][31:24] <= host_mem_din[31:24];
                end
            end
            assign bias_tbl_host_rdata = bias_tbl[host_mem_word_addr[3:0]];
            assign bias_tbl_core_val   = $signed(bias_tbl[ch_idx]);
        end else begin : gen_no_bias_tbl
            assign bias_tbl_host_rdata = 32'd0;
            assign bias_tbl_core_val   = $signed(bias_val);
        end
    endgenerate

    // PPU wiring (explicit signed/unsigned bridge wires avoid Yosys AST signedness assert)
    wire               ppu_valid_i = (state_q == S_PPU_LAUNCH);
    wire signed [31:0] acc_s32 = $signed(acc_q);
    wire signed [7:0]  zero_point_s8 = $signed(zero_point);
    wire signed [31:0] ppu_bias_sel = (PPU_MODE != 0 && per_ch_bias_en) ? bias_tbl_core_val : $signed(bias_val);
    wire               ppu_valid_o;
    wire signed [7:0]  ppu_out_int8;
    wire signed [31:0] ppu_out_raw32;
    wire [7:0]         ppu_out_int8_u  = ppu_out_int8;
    wire [31:0]        ppu_out_raw32_u = ppu_out_raw32;
    wire               ppu_sat_flag;

    // Host read mux latches bank so banks 0/1 return sram_p0_dout and banks 2/3 return aux_dout_q
    reg        host_rd_aux_q;
    reg [31:0] aux_dout_q;

    localparam BANK_ADDR_W       = SRAM_ADDR_W - 1;
    localparam [15:0] MAX_K_WORDS = (16'd1 << BANK_ADDR_W);

    // SRAM 1RW1R addressing: lower half = Act (Port 0 RW), upper half = Wt (Port 1 R)
    // Pipelined schedule: S_PREFETCH fetches word 0; S_PIPE latches word 0 & fetches word 1;
    // S_MAC accumulates act_pipe_q/wt_pipe_q (word_idx_q), latches word_idx_q+1 & fetches word_idx_q+2.
    wire [7:0]             eff_k_words   = (k_len > MAX_K_WORDS) ? MAX_K_WORDS[7:0] : k_len[7:0];
    wire [7:0]             next_word     = word_idx_q + 8'd1;
    wire [7:0]             fetch_word    = word_idx_q + 8'd2;
    wire                   core_rd_en    = (state_q == S_PREFETCH) ||
                                           ((state_q == S_PIPE) && (k_target_q > 8'd1)) ||
                                           ((state_q == S_MAC)  && (fetch_word < k_target_q));
    wire [BANK_ADDR_W-1:0] core_word_idx = (state_q == S_PREFETCH) ? {BANK_ADDR_W{1'b0}} :
                                           ((state_q == S_PIPE)    ? {{(BANK_ADDR_W-1){1'b0}}, 1'b1} :
                                                                     fetch_word[BANK_ADDR_W-1:0]);

    wire                   host_is_sram   = (host_mem_bank == 2'd0) || (host_mem_bank == 2'd1);
    wire                   host_is_aux    = (host_mem_bank == 2'd2) || (host_mem_bank == 2'd3);
    wire [SRAM_ADDR_W-1:0] host_sram_addr = {host_mem_bank[0], host_mem_word_addr[BANK_ADDR_W-1:0]};

    wire                   sram_p0_en    = core_rd_en ? 1'b1 : (host_mem_en && host_is_sram);
    wire                   sram_p0_we    = core_rd_en ? 1'b0 : (host_mem_we && host_is_sram);
    wire [3:0]             sram_p0_wmask = core_rd_en ? 4'b0000 : host_mem_wmask;
    wire [SRAM_ADDR_W-1:0] sram_p0_addr  = core_rd_en ? {1'b0, core_word_idx} : host_sram_addr;
    wire [31:0]            sram_p0_din   = host_mem_din;
    wire [31:0]            sram_p0_dout;

    assign host_mem_dout = host_rd_aux_q ? aux_dout_q : sram_p0_dout;

    wire                   sram_p1_en    = core_rd_en;
    wire [SRAM_ADDR_W-1:0] sram_p1_addr  = {1'b1, core_word_idx};
    wire [31:0]            sram_p1_dout;

    // Wishbone-Lite CSR slave (locked instance name: u_wb_csr)
    wb_csr_p2 #(
        .PHASE_ID     (8'h02),
        .ARRAY_N      (8'h04),
        .PPU_MODE_CAP (PPU_MODE_CAP_BIT)
    ) u_wb_csr (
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
        .start_pulse_o     (start_pulse),
        .clear_acc_o       (clear_acc),
        .soft_rst_o        (soft_rst),
        .unsigned_mode_o   (unsigned_mode),
        .k_len_o           (k_len),
        .tile_m_o          (tile_m_unused),
        .tile_n_o          (tile_n_unused),
        .relu_en_o         (relu_en),
        .quant_en_o        (quant_en),
        .shift_amt_o       (shift_amt),
        .zero_point_o      (zero_point),
        .per_ch_bias_en_o  (per_ch_bias_en),
        .ch_idx_o          (ch_idx),
        .bias_val_o        (bias_val),
        .quant_mult_m0_o   (quant_mult_m0),
        .core_busy_i       (core_busy),
        .core_done_pulse_i (done_pulse_q),
        .core_sat_flag_i   (sat_pulse_q),
        .core_acc_out_i    (acc_q),
        .core_ppu_int8_i   (ppu_out_int8_u),
        .core_ppu_raw32_i  (ppu_out_raw32_u),
        .mem_en_o          (host_mem_en),
        .mem_we_o          (host_mem_we),
        .mem_wmask_o       (host_mem_wmask),
        .mem_bank_o        (host_mem_bank),
        .mem_word_addr_o   (host_mem_word_addr),
        .mem_din_o         (host_mem_din),
        .mem_dout_i        (host_mem_dout)
    );

    // 1RW1R parameterizable SRAM macro wrapper (locked instance name: u_sram)
    npu_sram_wrap #(
        .ADDR_W   (SRAM_ADDR_W),
        .DATA_W   (32),
        .MEM_TYPE (MEM_TYPE)
    ) u_sram (
`ifdef USE_POWER_PINS
        .vccd1    (vccd1),
        .vssd1    (vssd1),
`endif
        .clk      (clk),
        .p0_en    (sram_p0_en),
        .p0_we    (sram_p0_we),
        .p0_wmask (sram_p0_wmask),
        .p0_addr  (sram_p0_addr),
        .p0_din   (sram_p0_din),
        .p0_dout  (sram_p0_dout),
        .p1_en    (sram_p1_en),
        .p1_addr  (sram_p1_addr),
        .p1_dout  (sram_p1_dout)
    );

    // Dual-mode Post-Processing Unit (0=Lite 1-cyc, 1=Full TFLite M0 2-cyc)
    npu_ppu #(
        .PPU_MODE (PPU_MODE)
    ) u_ppu (
        .clk          (clk),
        .rst_n        (rst_n),
        .valid_i      (ppu_valid_i),
        .acc_i        (acc_s32),
        .bias_i       (ppu_bias_sel),
        .relu_en_i    (relu_en),
        .quant_en_i   (quant_en),
        .shift_amt_i  (shift_amt),
        .zero_point_i (zero_point_s8),
        .mult_m0_i    (quant_mult_m0),
        .valid_o      (ppu_valid_o),
        .out_int8_o   (ppu_out_int8),
        .out_raw32_o  (ppu_out_raw32),
        .sat_flag_o   (ppu_sat_flag)
    );

    // 4-lane parallel unified 9x9 signed/unsigned MAC (4.0 MAC/cycle sustained)
    // Driven by registered act_pipe_q / wt_pipe_q so SRAM falling-edge dout never shares the MAC path.
    wire signed [8:0] a0_s9 = {unsigned_mode ? 1'b0 : act_pipe_q[7],  act_pipe_q[7:0]};
    wire signed [8:0] a1_s9 = {unsigned_mode ? 1'b0 : act_pipe_q[15], act_pipe_q[15:8]};
    wire signed [8:0] a2_s9 = {unsigned_mode ? 1'b0 : act_pipe_q[23], act_pipe_q[23:16]};
    wire signed [8:0] a3_s9 = {unsigned_mode ? 1'b0 : act_pipe_q[31], act_pipe_q[31:24]};

    wire signed [8:0] w0_s9 = {unsigned_mode ? 1'b0 : wt_pipe_q[7],  wt_pipe_q[7:0]};
    wire signed [8:0] w1_s9 = {unsigned_mode ? 1'b0 : wt_pipe_q[15], wt_pipe_q[15:8]};
    wire signed [8:0] w2_s9 = {unsigned_mode ? 1'b0 : wt_pipe_q[23], wt_pipe_q[23:16]};
    wire signed [8:0] w3_s9 = {unsigned_mode ? 1'b0 : wt_pipe_q[31], wt_pipe_q[31:24]};

    wire signed [17:0] p0_s18 = a0_s9 * w0_s9;
    wire signed [17:0] p1_s18 = a1_s9 * w1_s9;
    wire signed [17:0] p2_s18 = a2_s9 * w2_s9;
    wire signed [17:0] p3_s18 = a3_s9 * w3_s9;

    // Balanced 2-stage adder tree -> signed 20-bit word dot product
    wire signed [18:0] s01_s19      = $signed({p0_s18[17], p0_s18}) + $signed({p1_s18[17], p1_s18});
    wire signed [18:0] s23_s19      = $signed({p2_s18[17], p2_s18}) + $signed({p3_s18[17], p3_s18});
    wire signed [19:0] lane_sum_s20 = $signed({s01_s19[18], s01_s19}) + $signed({s23_s19[18], s23_s19});

    // 33-bit saturating accumulate into acc_q
    wire signed [32:0] sum_s33  = $signed({acc_q[31], acc_q}) + $signed({{13{lane_sum_s20[19]}}, lane_sum_s20});
    wire               sat_pos  = (sum_s33[32:31] == 2'b01);
    wire               sat_neg  = (sum_s33[32:31] == 2'b10);
    wire [31:0]        acc_next = sat_pos ? 32'h7FFF_FFFF : (sat_neg ? 32'h8000_0000 : sum_s33[31:0]);
    wire               sat_hit  = sat_pos || sat_neg;

    integer oi;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q       <= S_IDLE;
            k_target_q    <= 8'd0;
            word_idx_q    <= 8'd0;
            act_pipe_q    <= 32'd0;
            wt_pipe_q     <= 32'd0;
            acc_q         <= 32'd0;
            done_pulse_q  <= 1'b0;
            sat_pulse_q   <= 1'b0;
            host_rd_aux_q <= 1'b0;
            aux_dout_q    <= 32'd0;
            for (oi = 0; oi < OUT_BUF_DEPTH; oi = oi + 1) begin
                out_buf[oi] <= 32'd0;
            end
        end else if (soft_rst) begin
            state_q       <= S_IDLE;
            k_target_q    <= 8'd0;
            word_idx_q    <= 8'd0;
            act_pipe_q    <= 32'd0;
            wt_pipe_q     <= 32'd0;
            acc_q         <= 32'd0;
            done_pulse_q  <= 1'b0;
            sat_pulse_q   <= 1'b0;
            host_rd_aux_q <= 1'b0;
            aux_dout_q    <= 32'd0;
            for (oi = 0; oi < OUT_BUF_DEPTH; oi = oi + 1) begin
                out_buf[oi] <= 32'd0;
            end
        end else begin
            done_pulse_q <= 1'b0;
            sat_pulse_q  <= 1'b0;

            // Host read bank latch & aux buffer read/write
            if (host_mem_en && !host_mem_we) begin
                host_rd_aux_q <= host_is_aux;
                if (host_mem_bank == 2'd2) begin
                    aux_dout_q <= out_buf[host_mem_word_addr[OUT_BUF_AW-1:0]];
                end else if (host_mem_bank == 2'd3) begin
                    aux_dout_q <= bias_tbl_host_rdata;
                end else begin
                    aux_dout_q <= 32'd0;
                end
            end

            if (host_mem_en && host_mem_we && (host_mem_bank == 2'd2)) begin
                if (host_mem_wmask[0]) out_buf[host_mem_word_addr[OUT_BUF_AW-1:0]][7:0]   <= host_mem_din[7:0];
                if (host_mem_wmask[1]) out_buf[host_mem_word_addr[OUT_BUF_AW-1:0]][15:8]  <= host_mem_din[15:8];
                if (host_mem_wmask[2]) out_buf[host_mem_word_addr[OUT_BUF_AW-1:0]][23:16] <= host_mem_din[23:16];
                if (host_mem_wmask[3]) out_buf[host_mem_word_addr[OUT_BUF_AW-1:0]][31:24] <= host_mem_din[31:24];
            end

            case (state_q)
                S_IDLE: begin
                    if (start_pulse) begin
                        if (clear_acc) begin
                            acc_q <= 32'd0;
                        end
                        if (eff_k_words == 8'd0) begin
                            state_q <= S_PPU_LAUNCH;
                        end else begin
                            k_target_q <= eff_k_words;
                            word_idx_q <= 8'd0;
                            state_q    <= S_PREFETCH;
                        end
                    end
                end

                S_PREFETCH: begin
                    // Word 0 of Act (P0) and Wt (P1) launched on this posedge; arrives before S_PIPE posedge
                    word_idx_q <= 8'd0;
                    state_q    <= S_PIPE;
                end

                S_PIPE: begin
                    // Register word 0 (breaks OpenRAM falling-edge half-cycle path); word 1 launched if k > 1
                    act_pipe_q <= sram_p0_dout;
                    wt_pipe_q  <= sram_p1_dout;
                    word_idx_q <= 8'd0;
                    state_q    <= S_MAC;
                end

                S_MAC: begin
                    acc_q       <= acc_next;
                    sat_pulse_q <= sat_hit;
                    if (next_word >= k_target_q) begin
                        state_q <= S_PPU_LAUNCH;
                    end else begin
                        act_pipe_q <= sram_p0_dout;
                        wt_pipe_q  <= sram_p1_dout;
                        word_idx_q <= next_word;
                    end
                end

                S_PPU_LAUNCH: begin
                    // ppu_valid_i is high during this state; u_ppu captures on this posedge
                    state_q <= S_PPU_WAIT;
                end

                S_PPU_WAIT: begin
                    if (ppu_valid_o) begin
                        out_buf[ch_idx[OUT_BUF_AW-1:0]] <= quant_en ? {24'd0, ppu_out_int8} : ppu_out_raw32;
                        sat_pulse_q     <= ppu_sat_flag;
                        done_pulse_q    <= 1'b1;
                        state_q         <= S_IDLE;
                    end
                end

                default: state_q <= S_IDLE;
            endcase
        end
    end

endmodule
