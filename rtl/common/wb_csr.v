`timescale 1ns / 1ps

module wb_csr #(
    parameter [7:0] PHASE_ID     = 8'h01,
    parameter [7:0] ARRAY_N      = 8'h01,
    parameter       PPU_MODE_CAP = 1'b0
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
    // Control/Config outputs to Compute Engine
    output reg         start_pulse_o,
    output reg         clear_acc_o,
    output reg         soft_rst_o,
    output reg         unsigned_mode_o,
    output reg  [15:0] k_len_o,
    output reg  [7:0]  tile_m_o,
    output reg  [7:0]  tile_n_o,
    // Status inputs from Compute Engine
    input  wire        core_busy_i,
    input  wire        core_done_pulse_i,
    input  wire        core_sat_flag_i,
    input  wire [31:0] core_acc_out_i,
    // Host-side Memory Window Port (gated when core_busy_i == 1)
    output wire        mem_en_o,
    output wire        mem_we_o,
    output wire [3:0]  mem_wmask_o,
    output wire [1:0]  mem_bank_o,   // 0=Act(0x1000), 1=Wt(0x2000), 2=Out(0x3000)
    output wire [9:0]  mem_word_addr_o,
    output wire [31:0] mem_din_o,
    input  wire [31:0] mem_dout_i
);
    wire wb_req    = wb_cyc_i && wb_stb_i && !wb_ack_o;
    wire is_csr    = (wb_adr_i[15:12] == 4'h0);
    wire is_act    = (wb_adr_i[15:12] == 4'h1);
    wire is_wt     = (wb_adr_i[15:12] == 4'h2);
    wire is_out    = (wb_adr_i[15:12] == 4'h3);
    wire is_mem    = is_act || is_wt || is_out;

    assign mem_en_o        = wb_req && is_mem && !core_busy_i;
    assign mem_we_o        = wb_req && is_mem && wb_we_i && !core_busy_i;
    assign mem_wmask_o     = wb_sel_i;
    assign mem_bank_o      = is_act ? 2'd0 : (is_wt ? 2'd1 : 2'd2);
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
            wb_ack_o        <= 1'b0;
            start_pulse_o   <= 1'b0;
            clear_acc_o     <= 1'b1;
            soft_rst_o      <= 1'b0;
            unsigned_mode_o <= 1'b0;
            irq_en_q        <= 1'b0;
            k_len_o         <= 16'd0;
            tile_m_o        <= 8'd1;
            tile_n_o        <= 8'd1;
            done_sticky_q   <= 1'b0;
            sat_sticky_q    <= 1'b0;
            cycle_cnt_q     <= 32'd0;
            csr_rdata_q     <= 32'd0;
            mem_rd_q        <= 1'b0;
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
                    case (wb_adr_i[7:2])
                        6'h00: begin // 0x0000 CTRL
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
                        6'h01: begin // 0x0004 STATUS (W1C for DONE[1] & SAT[2])
                            if (wb_dat_i[1]) done_sticky_q <= 1'b0;
                            if (wb_dat_i[2]) sat_sticky_q  <= 1'b0;
                        end
                        6'h02: begin // 0x0008 CFG_DIM
                            if (!core_busy_i) begin
                                k_len_o  <= wb_dat_i[15:0];
                                tile_m_o <= wb_dat_i[23:16];
                                tile_n_o <= wb_dat_i[31:24];
                            end
                        end
                        default: ;
                    endcase
                end else begin
                    case (wb_adr_i[7:2])
                        6'h00: csr_rdata_q <= {27'd0, unsigned_mode_o, irq_en_q, 1'b0, clear_acc_o, 1'b0};
                        6'h01: csr_rdata_q <= {PHASE_ID, ARRAY_N, 12'd0, PPU_MODE_CAP, sat_sticky_q, done_sticky_q, core_busy_i};
                        6'h02: csr_rdata_q <= {tile_n_o, tile_m_o, k_len_o};
                        6'h04: csr_rdata_q <= core_acc_out_i;
                        6'h07: csr_rdata_q <= cycle_cnt_q;
                        default: csr_rdata_q <= 32'd0;
                    endcase
                end
            end else if (wb_req && is_mem && !wb_we_i && core_busy_i) begin
                csr_rdata_q <= 32'd0;
            end
        end
    end

endmodule
