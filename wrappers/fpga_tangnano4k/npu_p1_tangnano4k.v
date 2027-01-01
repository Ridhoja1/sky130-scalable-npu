`timescale 1ns / 1ps

// Standalone Sipeed Tang Nano 4K (GW1NSR-LV4CQN48PC6/I5) hardware self-test wrapper
// No external USB-TTL required: preloads 5 vectors (4 YEKVO + 1 Signed INT8) over
// internal Wishbone-Lite master and drives onboard Pin 10 LED near HDMI (active-high: solid ON = PASS, blink = FAIL).
module npu_p1_tangnano4k (
    input  wire clk_27m,
    input  wire btn_rst_n,
    input  wire btn_next_n,
    output wire led_pass
);
    // Two-flop synchronizers for physical buttons
    reg [1:0] rst_sync_q;
    reg [1:0] next_sync_q;
    reg       next_prev_q;
    always @(posedge clk_27m) begin
        rst_sync_q  <= {rst_sync_q[0], btn_rst_n};
        next_sync_q <= {next_sync_q[0], btn_next_n};
        next_prev_q <= next_sync_q[1];
    end
    wire rst_n       = rst_sync_q[1];
    wire rerun_pulse = next_prev_q && !next_sync_q[1];

    // Internal Wishbone-Lite master signals
    reg         wb_cyc_q;
    reg         wb_stb_q;
    reg         wb_we_q;
    reg  [15:0] wb_adr_q;
    reg  [31:0] wb_dat_q;
    wire [31:0] wb_dat_i;
    wire        wb_ack_i;
    wire        irq_unused;

    npu_p1_mac32 #(
        .MEM_TYPE("FPGA_BSRAM")
    ) u_npu (
        .clk      (clk_27m),
        .rst_n    (rst_n),
        .wb_cyc_i (wb_cyc_q),
        .wb_stb_i (wb_stb_q),
        .wb_we_i  (wb_we_q),
        .wb_sel_i (4'b1111),
        .wb_adr_i (wb_adr_q),
        .wb_dat_i (wb_dat_q),
        .wb_dat_o (wb_dat_i),
        .wb_ack_o (wb_ack_i),
        .irq_o    (irq_unused)
    );

    // Built-in 5-vector ROM
    reg [2:0]  test_idx_q;
    reg [31:0] rom_act, rom_wt, rom_exp;
    reg [15:0] rom_k;
    reg        rom_uns;

    always @(*) begin
        case (test_idx_q)
            3'd0: begin // YEKVO W1: [2,3,4].[5,6,7] = 56
                rom_act = 32'h0004_0302;
                rom_wt  = 32'h0007_0605;
                rom_k   = 16'd3;
                rom_uns = 1'b1;
                rom_exp = 32'd56;
            end
            3'd1: begin // YEKVO W2: [200,255].[3,2] = 1110
                rom_act = 32'h0000_FFC8;
                rom_wt  = 32'h0000_0203;
                rom_k   = 16'd2;
                rom_uns = 1'b1;
                rom_exp = 32'd1110;
            end
            3'd2: begin // YEKVO W3: [0].[255] = 0
                rom_act = 32'h0000_0000;
                rom_wt  = 32'h0000_00FF;
                rom_k   = 16'd1;
                rom_uns = 1'b1;
                rom_exp = 32'd0;
            end
            3'd3: begin // YEKVO W4: [127,1,255].[1,1,255] = 65153
                rom_act = 32'h00FF_017F;
                rom_wt  = 32'h00FF_0101;
                rom_k   = 16'd3;
                rom_uns = 1'b1;
                rom_exp = 32'd65153;
            end
            default: begin // Signed INT8: [-10,20,-30,40].[5,-6,7,-8] = -700
                rom_act = 32'h28E2_14F6;
                rom_wt  = 32'hF807_FA05;
                rom_k   = 16'd4;
                rom_uns = 1'b0;
                rom_exp = 32'hFFFF_FD44;
            end
        endcase
    end

    localparam [3:0]
        ST_WR_ACT  = 4'd0,
        ST_WR_WT   = 4'd1,
        ST_WR_DIM  = 4'd2,
        ST_WR_CTRL = 4'd3,
        ST_POLL    = 4'd4,
        ST_RD_ACC  = 4'd5,
        ST_DONE    = 4'd6;

    reg [3:0]  fsm_q;
    reg        wb_busy_q;
    reg        test_done_q;
    reg        all_pass_q;
    reg [23:0] blink_cnt_q;

    always @(posedge clk_27m or negedge rst_n) begin
        if (!rst_n) begin
            fsm_q       <= ST_WR_ACT;
            test_idx_q  <= 3'd0;
            wb_cyc_q    <= 1'b0;
            wb_stb_q    <= 1'b0;
            wb_we_q     <= 1'b0;
            wb_adr_q    <= 16'd0;
            wb_dat_q    <= 32'd0;
            wb_busy_q   <= 1'b0;
            test_done_q <= 1'b0;
            all_pass_q  <= 1'b1;
            blink_cnt_q <= 24'd0;
        end else begin
            blink_cnt_q <= blink_cnt_q + 24'd1;

            if (fsm_q == ST_DONE) begin
                wb_cyc_q  <= 1'b0;
                wb_stb_q  <= 1'b0;
                wb_busy_q <= 1'b0;
                if (rerun_pulse) begin
                    fsm_q       <= ST_WR_ACT;
                    test_idx_q  <= 3'd0;
                    test_done_q <= 1'b0;
                    all_pass_q  <= 1'b1;
                end
            end else if (!wb_busy_q) begin
                // Launch next Wishbone-Lite transaction
                wb_cyc_q  <= 1'b1;
                wb_stb_q  <= 1'b1;
                wb_busy_q <= 1'b1;
                case (fsm_q)
                    ST_WR_ACT: begin
                        wb_we_q  <= 1'b1;
                        wb_adr_q <= 16'h1000;
                        wb_dat_q <= rom_act;
                    end
                    ST_WR_WT: begin
                        wb_we_q  <= 1'b1;
                        wb_adr_q <= 16'h2000;
                        wb_dat_q <= rom_wt;
                    end
                    ST_WR_DIM: begin
                        wb_we_q  <= 1'b1;
                        wb_adr_q <= 16'h0008;
                        wb_dat_q <= {16'h0101, rom_k};
                    end
                    ST_WR_CTRL: begin
                        wb_we_q  <= 1'b1;
                        wb_adr_q <= 16'h0000;
                        wb_dat_q <= {27'd0, rom_uns, 1'b0, 1'b0, 1'b1, 1'b1};
                    end
                    ST_POLL: begin
                        wb_we_q  <= 1'b0;
                        wb_adr_q <= 16'h0004;
                        wb_dat_q <= 32'd0;
                    end
                    ST_RD_ACC: begin
                        wb_we_q  <= 1'b0;
                        wb_adr_q <= 16'h0010;
                        wb_dat_q <= 32'd0;
                    end
                    default: begin
                        wb_cyc_q  <= 1'b0;
                        wb_stb_q  <= 1'b0;
                        wb_busy_q <= 1'b0;
                    end
                endcase
            end else if (wb_ack_i) begin
                // Complete transaction on wb_ack_i
                wb_cyc_q  <= 1'b0;
                wb_stb_q  <= 1'b0;
                wb_busy_q <= 1'b0;
                case (fsm_q)
                    ST_WR_ACT:  fsm_q <= ST_WR_WT;
                    ST_WR_WT:   fsm_q <= ST_WR_DIM;
                    ST_WR_DIM:  fsm_q <= ST_WR_CTRL;
                    ST_WR_CTRL: fsm_q <= ST_POLL;
                    ST_POLL:    if (wb_dat_i[1]) fsm_q <= ST_RD_ACC;
                    ST_RD_ACC: begin
                        if (wb_dat_i !== rom_exp) begin
                            all_pass_q <= 1'b0;
                        end
                        if (test_idx_q == 3'd4) begin
                            test_done_q <= 1'b1;
                            fsm_q       <= ST_DONE;
                        end else begin
                            test_idx_q <= test_idx_q + 3'd1;
                            fsm_q      <= ST_WR_ACT;
                        end
                    end
                    default: fsm_q <= ST_DONE;
                endcase
            end
        end
    end

    // Active-high User LED (Pin 10, near HDMI): solid ON (1) when PASS, OFF on reset, slow blink on FAIL
    assign led_pass = (test_done_q && all_pass_q) ? 1'b1 : blink_cnt_q[23];
endmodule
