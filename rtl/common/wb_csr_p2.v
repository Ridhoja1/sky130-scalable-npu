`timescale 1ns / 1ps

module wb_csr_p2 #(
    parameter [7:0] PHASE_ID     = 8'h02,
    parameter [7:0] ARRAY_N      = 8'h04,
    parameter       PPU_MODE_CAP = 1'b1
) (
    input  wire        clk,
    input  wire        rst_n,
    // Wishbone-Lite 32-bit Slave
    input  wire        wb_cyc_i,
    input  wire        wb_stb_i,
    input  wire        wb_we_i,
    input  wire [3:0]  wb_sel_i,
    input  wire [15:0] wb_adr_i,
    input  wire [31:0] wb_dat_i,
    output reg  [31:0] wb_dat_o,
    output reg         wb_ack_o,
    output wire        irq_o,
    // Control/Config outputs to Compute Engine & PPU
    output reg         start_pulse_o,
    output reg         clear_acc_o,
    output reg         soft_rst_o,
    output reg         unsigned_mode_o,
    output reg  [15:0] k_len_o,
    output reg  [7:0]  tile_m_o,
    output reg  [7:0]  tile_n_o,
    output reg         relu_en_o,
    output reg         quant_en_o,
    output reg  [5:0]  shift_amt_o,
    output reg  [7:0]  zero_point_o,
    output reg         per_ch_bias_en_o,
    output reg  [3:0]  ch_idx_o,
    output reg  [31:0] bias_val_o,
    output reg  [15:0] quant_mult_m0_o,
    // Status inputs from Compute Engine & PPU
    input  wire        core_busy_i,
    input  wire        core_done_pulse_i,
    input  wire        core_sat_flag_i,
    input  wire [31:0] core_acc_out_i,
    input  wire [7:0]  core_ppu_int8_i,
    input  wire [31:0] core_ppu_raw32_i,
    // Host-side Memory Window Port (gated when core_busy_i == 1)
    output wire        mem_en_o,
    output wire        mem_we_o,
    output wire [3:0]  mem_wmask_o,
    output wire [1:0]  mem_bank_o,       // 0=Act(0x1000), 1=Wt(0x2000), 2=Out(0x3000), 3=Bias(0x4000)
    output wire [9:0]  mem_word_addr_o,
    output wire [31:0] mem_din_o,
    input  wire [31:0] mem_dout_i
);
    wire wb_req  = wb_cyc_i && wb_stb_i && !wb_ack_o;
    wire is_csr  = (wb_adr_i[15:12] == 4'h0);
    wire is_act  = (wb_adr_i[15:12] == 4'h1);
    wire is_wt   = (wb_adr_i[15:12] == 4'h2);
    wire is_out  = (wb_adr_i[15:12] == 4'h3);
    wire is_bias = (wb_adr_i[15:12] == 4'h4);
    wire is_mem  = is_act || is_wt || is_out || is_bias;

    assign mem_en_o        = wb_req && is_mem && !core_busy_i;
    assign mem_we_o        = wb_req && is_mem && wb_we_i && !core_busy_i;
    assign mem_wmask_o     = wb_sel_i;
    assign mem_bank_o      = is_act ? 2'd0 : (is_wt ? 2'd1 : (is_out ? 2'd2 : 2'd3));
    assign mem_word_addr_o = wb_adr_i[11:2];
    assign mem_din_o       = wb_dat_i;

    reg        irq_en_q;
    reg        done_sticky_q;
    reg        sat_sticky_q;
    reg [31:0] cycle_cnt_q;
    reg [31:0] csr_rdata_q;
    reg        mem_rd_q;

    assign irq_o = done_sticky_q && irq_en_q;

    always @(*) begin
        wb_dat_o = mem_rd_q ? mem_dout_i : csr_rdata_q;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wb_ack_o         <= 1'b0;
            start_pulse_o    <= 1'b0;
            clear_acc_o      <= 1'b1;
            soft_rst_o       <= 1'b0;
            unsigned_mode_o  <= 1'b0;
            irq_en_q         <= 1'b0;
            k_len_o          <= 16'd0;
            tile_m_o         <= 8'd1;
            tile_n_o         <= 8'd1;
            relu_en_o        <= 1'b0;
            quant_en_o       <= 1'b0;
            shift_amt_o      <= 6'd0;
            zero_point_o     <= 8'd0;
            per_ch_bias_en_o <= 1'b0;
            ch_idx_o         <= 4'd0;
            bias_val_o       <= 32'd0;
            quant_mult_m0_o  <= 16'd1;
            done_sticky_q    <= 1'b0;
            sat_sticky_q     <= 1'b0;
            cycle_cnt_q      <= 32'd0;
            csr_rdata_q      <= 32'd0;
            mem_rd_q         <= 1'b0;
        end else begin
            // Default self-clearing pulses
            wb_ack_o      <= wb_req;
            start_pulse_o <= 1'b0;
            soft_rst_o    <= 1'b0;
            mem_rd_q      <= wb_req && is_mem && !wb_we_i && !core_busy_i;

            // Core status tracking
            if (core_done_pulse_i) begin
                done_sticky_q <= 1'b1;
            end
            if (core_sat_flag_i) begin
                sat_sticky_q <= 1'b1;
            end
            if (core_busy_i) begin
                cycle_cnt_q <= cycle_cnt_q + 32'd1;
            end

            // CSR Read / Write
            if (wb_req && is_csr) begin
                if (wb_we_i) begin
                    case (wb_adr_i[11:2])
                        10'h000: begin // 0x0000 CTRL
                            if (!core_busy_i) begin
                                clear_acc_o     <= wb_dat_i[1];
                                irq_en_q        <= wb_dat_i[3];
                                unsigned_mode_o <= wb_dat_i[4];
                                if (wb_dat_i[2]) begin
                                    soft_rst_o    <= 1'b1;
                                    done_sticky_q <= 1'b0;
                                    sat_sticky_q  <= 1'b0;
                                    cycle_cnt_q   <= 32'd0;
                                end else if (wb_dat_i[0]) begin
                                    start_pulse_o <= 1'b1;
                                    done_sticky_q <= 1'b0;
                                    if (wb_dat_i[1]) begin
                                        sat_sticky_q <= 1'b0;
                                    end
                                    cycle_cnt_q   <= 32'd0;
                                end
                            end
                        end
                        10'h001: begin // 0x0004 STATUS (W1C for DONE[1] & SAT_FLAG[2], always allowed)
                            if (wb_dat_i[1]) done_sticky_q <= 1'b0;
                            if (wb_dat_i[2]) sat_sticky_q  <= 1'b0;
                        end
                        10'h002: begin // 0x0008 CFG_DIM
                            if (!core_busy_i) begin
                                k_len_o  <= wb_dat_i[15:0];
                                tile_m_o <= wb_dat_i[23:16];
                                tile_n_o <= wb_dat_i[31:24];
                            end
                        end
                        10'h003: begin // 0x000C CFG_PPU
                            if (!core_busy_i) begin
                                relu_en_o        <= wb_dat_i[0];
                                quant_en_o       <= wb_dat_i[1];
                                shift_amt_o      <= wb_dat_i[7:2];
                                zero_point_o     <= wb_dat_i[15:8];
                                per_ch_bias_en_o <= wb_dat_i[16];
                                ch_idx_o         <= wb_dat_i[20:17];
                            end
                        end
                        10'h005: begin // 0x0014 BIAS_VAL
                            if (!core_busy_i) begin
                                bias_val_o <= wb_dat_i;
                            end
                        end
                        10'h006: begin // 0x0018 QUANT_MULT_M0
                            if (!core_busy_i) begin
                                quant_mult_m0_o <= wb_dat_i[15:0];
                            end
                        end
                        default: ;
                    endcase
                end else begin
                    case (wb_adr_i[11:2])
                        10'h000: csr_rdata_q <= {27'd0, unsigned_mode_o, irq_en_q, 1'b0, clear_acc_o, 1'b0};
                        10'h001: csr_rdata_q <= {PHASE_ID, ARRAY_N, 12'd0, PPU_MODE_CAP, sat_sticky_q, done_sticky_q, core_busy_i};
                        10'h002: csr_rdata_q <= {tile_n_o, tile_m_o, k_len_o};
                        10'h003: csr_rdata_q <= {11'd0, ch_idx_o, per_ch_bias_en_o, zero_point_o, shift_amt_o, quant_en_o, relu_en_o};
                        10'h004: csr_rdata_q <= core_acc_out_i;
                        10'h005: csr_rdata_q <= bias_val_o;
                        10'h006: csr_rdata_q <= {16'd0, quant_mult_m0_o};
                        10'h007: csr_rdata_q <= cycle_cnt_q;
                        10'h008: csr_rdata_q <= {24'd0, core_ppu_int8_i};
                        10'h009: csr_rdata_q <= core_ppu_raw32_i;
                        default: csr_rdata_q <= 32'd0;
                    endcase
                end
            end else if (wb_req && is_mem && !wb_we_i && core_busy_i) begin
                csr_rdata_q <= 32'd0;
            end
        end
    end

endmodule
