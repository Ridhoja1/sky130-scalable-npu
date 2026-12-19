`timescale 1ns / 1ps

module npu_p1_mac32 #(
    parameter MEM_TYPE = "DFF"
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
    // CSR <-> Core wires
    wire        start_pulse;
    wire        clear_acc;
    wire        soft_rst;
    wire        unsigned_mode;
    wire [15:0] k_len;
    wire [7:0]  tile_m_unused;
    wire [7:0]  tile_n_unused;

    // Host memory window wires
    wire        host_mem_en;
    wire        host_mem_we;
    wire [3:0]  host_mem_wmask;
    wire [1:0]  host_mem_bank;
    wire [9:0]  host_mem_word_addr;
    wire [31:0] host_mem_din;

    // Compute FSM state
    localparam [1:0] S_IDLE     = 2'd0;
    localparam [1:0] S_PREFETCH = 2'd1;
    localparam [1:0] S_MAC      = 2'd2;

    reg [1:0]  state_q;
    reg [8:0]  k_target_q;
    reg [8:0]  mac_idx_q;
    reg [31:0] acc_q;
    reg        done_pulse_q;
    reg        sat_pulse_q;

    // Registered-only busy signal (zero combinational loop, zero 1-cycle hazard)
    wire core_busy = (state_q != S_IDLE) || start_pulse;

    // SRAM 1RW1R signals (words 0..63 = 256B Act, words 64..127 = 256B Wt)
    wire [8:0]  next_idx      = mac_idx_q + 9'd1;
    wire [5:0]  core_word_idx = (state_q == S_PREFETCH) ? 6'd0 : next_idx[7:2];
    wire        core_rd_en    = (state_q == S_PREFETCH) || (state_q == S_MAC);

    wire        host_valid_bank = (host_mem_bank == 2'd0) || (host_mem_bank == 2'd1);
    wire [6:0]  host_sram_addr  = {host_mem_bank[0], host_mem_word_addr[5:0]};

    wire        sram_p0_en    = core_rd_en ? 1'b1 : (host_mem_en && host_valid_bank);
    wire        sram_p0_we    = core_rd_en ? 1'b0 : (host_mem_we && host_valid_bank);
    wire [3:0]  sram_p0_wmask = core_rd_en ? 4'b0000 : host_mem_wmask;
    wire [6:0]  sram_p0_addr  = core_rd_en ? {1'b0, core_word_idx} : host_sram_addr;
    wire [31:0] sram_p0_din   = host_mem_din;
    wire [31:0] sram_p0_dout;

    wire        sram_p1_en    = core_rd_en;
    wire [6:0]  sram_p1_addr  = {1'b1, core_word_idx};
    wire [31:0] sram_p1_dout;

    wb_csr #(
        .PHASE_ID     (8'h01),
        .ARRAY_N      (8'h01),
        .PPU_MODE_CAP (1'b0)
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
        .core_busy_i       (core_busy),
        .core_done_pulse_i (done_pulse_q),
        .core_sat_flag_i   (sat_pulse_q),
        .core_acc_out_i    (acc_q),
        .mem_en_o          (host_mem_en),
        .mem_we_o          (host_mem_we),
        .mem_wmask_o       (host_mem_wmask),
        .mem_bank_o        (host_mem_bank),
        .mem_word_addr_o   (host_mem_word_addr),
        .mem_din_o         (host_mem_din),
        .mem_dout_i        (sram_p0_dout)
    );

    npu_sram_wrap #(
        .ADDR_W   (7),
        .DATA_W   (32),
        .MEM_TYPE (MEM_TYPE)
    ) u_sram (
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

    // Byte extraction from little-endian 32-bit packed SRAM words
    reg [7:0] a_byte;
    reg [7:0] w_byte;
    always @(*) begin
        case (mac_idx_q[1:0])
            2'd0: begin a_byte = sram_p0_dout[7:0];   w_byte = sram_p1_dout[7:0];   end
            2'd1: begin a_byte = sram_p0_dout[15:8];  w_byte = sram_p1_dout[15:8];  end
            2'd2: begin a_byte = sram_p0_dout[23:16]; w_byte = sram_p1_dout[23:16]; end
            default: begin a_byte = sram_p0_dout[31:24]; w_byte = sram_p1_dout[31:24]; end
        endcase
    end

    // Unified signed/unsigned 9x9 -> 18-bit signed product + 33-bit saturating accumulate
    wire signed [8:0]  a_s9     = {unsigned_mode ? 1'b0 : a_byte[7], a_byte};
    wire signed [8:0]  w_s9     = {unsigned_mode ? 1'b0 : w_byte[7], w_byte};
    wire signed [17:0] prod_s18 = a_s9 * w_s9;
    wire signed [32:0] sum_s33  = $signed({acc_q[31], acc_q}) + $signed({{15{prod_s18[17]}}, prod_s18});

    wire        sat_pos  = (sum_s33[32:31] == 2'b01);
    wire        sat_neg  = (sum_s33[32:31] == 2'b10);
    wire [31:0] acc_next = sat_pos ? 32'h7FFF_FFFF : (sat_neg ? 32'h8000_0000 : sum_s33[31:0]);
    wire        sat_hit  = sat_pos || sat_neg;

    wire [8:0] eff_k_len = (k_len > 16'd256) ? 9'd256 : k_len[8:0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state_q      <= S_IDLE;
            k_target_q   <= 9'd0;
            mac_idx_q    <= 9'd0;
            acc_q        <= 32'd0;
            done_pulse_q <= 1'b0;
            sat_pulse_q  <= 1'b0;
        end else if (soft_rst) begin
            state_q      <= S_IDLE;
            k_target_q   <= 9'd0;
            mac_idx_q    <= 9'd0;
            acc_q        <= 32'd0;
            done_pulse_q <= 1'b0;
            sat_pulse_q  <= 1'b0;
        end else begin
            done_pulse_q <= 1'b0;
            sat_pulse_q  <= 1'b0;

            case (state_q)
                S_IDLE: begin
                    if (start_pulse) begin
                        if (clear_acc) begin
                            acc_q <= 32'd0;
                        end
                        if (eff_k_len == 9'd0) begin
                            done_pulse_q <= 1'b1;
                        end else begin
                            k_target_q <= eff_k_len;
                            mac_idx_q  <= 9'd0;
                            state_q    <= S_PREFETCH;
                        end
                    end
                end

                S_PREFETCH: begin
                    // SRAM word 0 fetched on this edge; ready at S_MAC entry
                    mac_idx_q <= 9'd0;
                    state_q   <= S_MAC;
                end

                S_MAC: begin
                    acc_q       <= acc_next;
                    sat_pulse_q <= sat_hit;
                    if (next_idx >= k_target_q) begin
                        done_pulse_q <= 1'b1;
                        state_q      <= S_IDLE;
                    end else begin
                        mac_idx_q <= next_idx;
                    end
                end

                default: state_q <= S_IDLE;
            endcase
        end
    end

endmodule
