`timescale 1ns / 1ps

// Sipeed Tang Nano 4K (GW1NSR-LV4CQN48PC6/I5) Heterogeneous Edge-AI SoC Top-Level
// Combines:
//   - Hard ARM Cortex-M3 (EMCU, 27 MHz FCLK) + FLASH256K (32 KB ROM) + 4x SDPB (8 KB CPU SRAM)
//   - Hard UART0 TX telemetry routed to Pin 44 (optional 3.3V USB-TTL, 0 LUT4 cost)
//   - APB2-to-Wishbone-Lite Bridge (0x4000_2400..0x4000_2BFF)
//   - Phase 2 NPU Core: npu_p2_simd4_ppu (MEM_TYPE="FPGA_BSRAM" -> 4x DPX9B, PPU_MODE=0 2-stage)
// Total BSRAM: 4 (EMCU SRAM) + 4 (NPU 1RW1R) = 8 / 10 BSRAM; DSP: 4 / 32 MULT9X9.
module npu_p2_emcu_top (
    input  wire       clk,
    input  wire [1:0] key,
    output wire       led,
    output wire       uart_tx
);
    wire rst_n = key[0]; // Pin 14 active-low reset button (LVCMOS18 PULL_MODE=UP)
    wire GND   = 1'b0;
    wire VCC   = 1'b1;

    GSR gsr (
        .GSRI(rst_n)
    );

    // Unused EMCU outputs (explicit dummy sinks for clean Yosys/Apicula synthesis)
    wire [15:0] dummy_gpio_out;
    wire [15:0] dummy_gpio_oen;
    wire        dummy_uart1_txd;
    wire        dummy_uart0_baudtick;
    wire        dummy_uart1_baudtick;
    wire        dummy_intmonitor;
    wire        dummy_targexp0_hsel;
    wire [31:0] dummy_targexp0_haddr;
    wire [1:0]  dummy_targexp0_htrans;
    wire        dummy_targexp0_hwrite;
    wire [2:0]  dummy_targexp0_hsize;
    wire [2:0]  dummy_targexp0_hburst;
    wire [3:0]  dummy_targexp0_hprot;
    wire [1:0]  dummy_targexp0_memattr;
    wire        dummy_targexp0_exreq;
    wire [3:0]  dummy_targexp0_hmaster;
    wire [31:0] dummy_targexp0_hwdata;
    wire        dummy_targexp0_hmastlock;
    wire        dummy_targexp0_hreadymux;
    wire        dummy_targexp0_hauser;
    wire [3:0]  dummy_targexp0_hwuser;
    wire [31:0] dummy_initexp0_hrdata;
    wire        dummy_initexp0_hready;
    wire        dummy_initexp0_hresp;
    wire        dummy_initexp0_exresp;
    wire [2:0]  dummy_initexp0_hruser;
    wire [2:0]  dummy_apbtargexp2_pprot;
    wire        dummy_daptdo;
    wire        dummy_dapjtagnsw;
    wire        dummy_dapntdoen;
    wire [3:0]  dummy_tpiutracedata;

    // 32 KB Embedded Flash (FLASH256K) AHB interface
    wire [12:0] rom_addr;
    wire [15:0] dummy_rom_addr;
    wire        targflash0_hsel;
    wire [1:0]  targflash0_htrans;
    wire [2:0]  dummy_targflash0_hsize;
    wire [2:0]  dummy_targflash0_hburst;
    wire        dummy_targflash0_hreadymux;
    wire [31:0] rom_out;
    wire        targflash0_readyout;

    // 8 KB CPU SRAM (4 x 2 KB SDPB BSRAM)
    wire [10:0] sram0_addr;
    wire [1:0]  dummy_sram0_addr;
    wire        sram0_cs;
    wire [3:0]  sram0_wren;
    wire [31:0] sram0_wdata;
    wire [31:0] sram0_rdata;

    // APB2 Expansion Bus (Cortex-M3 <-> APB2-to-Wishbone Bridge)
    wire        apb_psel;
    wire        apb_penable;
    wire [11:0] apb_paddr;
    wire        apb_pwrite;
    wire [31:0] apb_pwdata;
    wire [3:0]  apb_pstrb;
    wire [31:0] apb_prdata;
    wire        apb_pready;

    wire        mtx_hreset_n;
    wire        led_ctrl;

    // Wishbone-Lite 32-bit Bus (Bridge <-> NPU Core)
    wire        wb_cyc;
    wire        wb_stb;
    wire        wb_we;
    wire [3:0]  wb_sel;
    wire [15:0] wb_adr;
    wire [31:0] wb_dat_m2s;
    wire [31:0] wb_dat_s2m;
    wire        wb_ack;
    wire        npu_irq_unused;

    EMCU cpu (
        .FCLK(clk),
        .PORESETN(GND),
        .SYSRESETN(GND),
        .RTCSRCCLK(GND),
        .MTXHRESETN(mtx_hreset_n),

        .IOEXPOUTPUTO(dummy_gpio_out),
        .IOEXPOUTPUTENO(dummy_gpio_oen),
        .IOEXPINPUTI(16'd0),

        .UART0RXDI(VCC),
        .UART1RXDI(VCC),
        .UART0TXDO(uart_tx),
        .UART1TXDO(dummy_uart1_txd),
        .UART0BAUDTICK(dummy_uart0_baudtick),
        .UART1BAUDTICK(dummy_uart1_baudtick),

        .INTMONITOR(dummy_intmonitor),

        .SRAM0ADDR({dummy_sram0_addr, sram0_addr}),
        .SRAM0CS(sram0_cs),
        .SRAM0WREN(sram0_wren),
        .SRAM0WDATA(sram0_wdata),
        .SRAM0RDATA(sram0_rdata),

        .TARGFLASH0HSEL(targflash0_hsel),
        .TARGFLASH0HADDR({dummy_rom_addr[15:2], rom_addr, dummy_rom_addr[1:0]}),
        .TARGFLASH0HTRANS(targflash0_htrans),
        .TARGFLASH0HSIZE(dummy_targflash0_hsize),
        .TARGFLASH0HBURST(dummy_targflash0_hburst),
        .TARGFLASH0HREADYMUX(dummy_targflash0_hreadymux),
        .TARGFLASH0HRDATA(rom_out),
        .TARGFLASH0HRUSER({GND, GND, GND}),
        .TARGFLASH0HRESP(GND),
        .TARGFLASH0EXRESP(GND),
        .TARGFLASH0HREADYOUT(targflash0_readyout),

        .TARGEXP0HSEL(dummy_targexp0_hsel),
        .TARGEXP0HADDR(dummy_targexp0_haddr),
        .TARGEXP0HTRANS(dummy_targexp0_htrans),
        .TARGEXP0HWRITE(dummy_targexp0_hwrite),
        .TARGEXP0HSIZE(dummy_targexp0_hsize),
        .TARGEXP0HBURST(dummy_targexp0_hburst),
        .TARGEXP0HPROT(dummy_targexp0_hprot),
        .TARGEXP0MEMATTR(dummy_targexp0_memattr),
        .TARGEXP0EXREQ(dummy_targexp0_exreq),
        .TARGEXP0HMASTER(dummy_targexp0_hmaster),
        .TARGEXP0HWDATA(dummy_targexp0_hwdata),
        .TARGEXP0HMASTLOCK(dummy_targexp0_hmastlock),
        .TARGEXP0HREADYMUX(dummy_targexp0_hreadymux),
        .TARGEXP0HAUSER(dummy_targexp0_hauser),
        .TARGEXP0HWUSER(dummy_targexp0_hwuser),
        .TARGEXP0HRDATA({32{GND}}),
        .TARGEXP0HREADYOUT(GND),
        .TARGEXP0HRESP(VCC),
        .TARGEXP0EXRESP(GND),
        .TARGEXP0HRUSER({GND, GND, GND}),

        .INITEXP0HRDATA(dummy_initexp0_hrdata),
        .INITEXP0HREADY(dummy_initexp0_hready),
        .INITEXP0HRESP(dummy_initexp0_hresp),
        .INITEXP0EXRESP(dummy_initexp0_exresp),
        .INITEXP0HRUSER(dummy_initexp0_hruser),
        .INITEXP0HSEL(GND),
        .INITEXP0HADDR({32{GND}}),
        .INITEXP0HTRANS({GND, GND}),
        .INITEXP0HWRITE(GND),
        .INITEXP0HSIZE({GND, GND, GND}),
        .INITEXP0HBURST({GND, GND, GND}),
        .INITEXP0HPROT({4{GND}}),
        .INITEXP0MEMATTR({GND, GND}),
        .INITEXP0EXREQ(GND),
        .INITEXP0HMASTER({4{GND}}),
        .INITEXP0HWDATA({32{GND}}),
        .INITEXP0HMASTLOCK(GND),
        .INITEXP0HAUSER(GND),
        .INITEXP0HWUSER({4{GND}}),

        .APBTARGEXP2PSTRB(apb_pstrb),
        .APBTARGEXP2PPROT(dummy_apbtargexp2_pprot),
        .APBTARGEXP2PSEL(apb_psel),
        .APBTARGEXP2PENABLE(apb_penable),
        .APBTARGEXP2PADDR(apb_paddr),
        .APBTARGEXP2PWRITE(apb_pwrite),
        .APBTARGEXP2PWDATA(apb_pwdata),
        .APBTARGEXP2PRDATA(apb_prdata),
        .APBTARGEXP2PREADY(apb_pready),
        .APBTARGEXP2PSLVERR(GND),

        .DAPTDO(dummy_daptdo),
        .DAPJTAGNSW(dummy_dapjtagnsw),
        .DAPNTDOEN(dummy_dapntdoen),
        .TPIUTRACEDATA(dummy_tpiutracedata),
        .DAPSWDITMS(GND),
        .FLASHERR(GND),
        .FLASHINT(GND)
    );

    // -------------------------------------------------------------------------
    // AHB-Lite Slave Controller for FLASH256K (32 KB Code & Weight ROM @ 0x0000_0000)
    // -------------------------------------------------------------------------
    localparam [1:0] ROM_IDLE = 2'b00, ROM_READ = 2'b01, ROM_OKEY = 2'b10;
    reg [1:0]  rom_state;
    reg        rom_sel;
    reg [12:0] flash_in_addr;

    always @(posedge clk) begin
        if (!(rst_n & mtx_hreset_n)) begin
            rom_state     <= ROM_IDLE;
            rom_sel       <= 1'b0;
            flash_in_addr <= 13'd0;
        end else begin
            case (rom_state)
                ROM_IDLE: begin
                    if (targflash0_hsel & targflash0_htrans[1]) begin
                        rom_state     <= ROM_READ;
                        flash_in_addr <= rom_addr;
                        rom_sel       <= 1'b1;
                    end
                end
                ROM_READ: begin
                    if (targflash0_hsel & targflash0_htrans[1]) begin
                        rom_state <= ROM_OKEY;
                        rom_sel   <= 1'b0;
                    end else begin
                        rom_state <= ROM_IDLE;
                        rom_sel   <= 1'b0;
                    end
                end
                ROM_OKEY: begin
                    if (targflash0_hsel & targflash0_htrans[1]) begin
                        rom_state <= ROM_IDLE;
                        rom_sel   <= 1'b0;
                    end
                end
                default: begin
                    rom_state <= ROM_IDLE;
                    rom_sel   <= 1'b0;
                end
            endcase
        end
    end

    assign targflash0_readyout = (rom_state == ROM_IDLE);

    FLASH256K rom (
        .DOUT(rom_out[31:0]),
        .XADR(flash_in_addr[12:6]),
        .YADR(flash_in_addr[5:0]),
        .XE(rst_n),
        .YE(rst_n),
        .SE(rom_sel),
        .ERASE(GND),
        .PROG(GND),
        .NVSTR(GND),
        .DIN({32{GND}})
    );

    // -------------------------------------------------------------------------
    // APB2-to-Wishbone-Lite Bridge + Phase 2 4-Lane SIMD NPU Core
    // -------------------------------------------------------------------------
    wire fabric_rst_n = rst_n & mtx_hreset_n;

    // 2-FF synchronizer on asynchronous mechanical pushbutton key[1] (Pin 15)
    reg [1:0] key1_sync_q;
    always @(posedge clk or negedge fabric_rst_n) begin
        if (!fabric_rst_n) begin
            key1_sync_q <= 2'b11;
        end else begin
            key1_sync_q <= {key1_sync_q[0], key[1]};
        end
    end

    apb2_to_wishbone_lite u_apb2_wb (
        .clk           (clk),
        .rst_n         (fabric_rst_n),
        .apb_psel_i    (apb_psel),
        .apb_penable_i (apb_penable),
        .apb_paddr_i   (apb_paddr),
        .apb_pwrite_i  (apb_pwrite),
        .apb_pwdata_i  (apb_pwdata),
        .apb_pstrb_i   (apb_pstrb),
        .apb_prdata_o  (apb_prdata),
        .apb_pready_o  (apb_pready),
        .key_i         ({key1_sync_q[1], rst_n}),
        .led_ctrl_o    (led_ctrl),
        .wb_cyc_o      (wb_cyc),
        .wb_stb_o      (wb_stb),
        .wb_we_o       (wb_we),
        .wb_sel_o      (wb_sel),
        .wb_adr_o      (wb_adr),
        .wb_dat_o      (wb_dat_m2s),
        .wb_dat_i      (wb_dat_s2m),
        .wb_ack_i      (wb_ack)
    );

    npu_p2_simd4_ppu #(
        .MEM_TYPE ("FPGA_BSRAM"),
        .PPU_MODE (0)
    ) u_npu (
        .clk      (clk),
        .rst_n    (fabric_rst_n),
        .wb_cyc_i (wb_cyc),
        .wb_stb_i (wb_stb),
        .wb_we_i  (wb_we),
        .wb_sel_i (wb_sel),
        .wb_adr_i (wb_adr),
        .wb_dat_i (wb_dat_m2s),
        .wb_dat_o (wb_dat_s2m),
        .wb_ack_o (wb_ack),
        .irq_o    (npu_irq_unused)
    );

    // Pin 10 User LED (active-high on Tang Nano 4K, near HDMI): led_ctrl=1 drives LED ON (1)
    assign led = led_ctrl;

    // -------------------------------------------------------------------------
    // 8 KB Internal CPU SRAM (4 x 2 KB SDPB Byte-Enable Blocks @ 0x2000_0000)
    // -------------------------------------------------------------------------
    genvar gi;
    generate
        for (gi = 0; gi < 4; gi = gi + 1) begin : gen_sram0
            wire [23:0] dummy_do;
            SDPB #(
                .BIT_WIDTH_0 (8),
                .BIT_WIDTH_1 (8),
                .BLK_SEL_0   (3'b001),
                .BLK_SEL_1   (3'b001),
                .READ_MODE   (1'b0),
                .RESET_MODE  ("SYNC")
            ) u_ram (
                .DO      ({dummy_do, sram0_rdata[8*gi +: 8]}),
                .DI      ({{24{GND}}, sram0_wdata[8*gi +: 8]}),
                .BLKSELA ({GND, GND, sram0_cs}),
                .BLKSELB ({GND, GND, sram0_cs}),
                .ADA     ({sram0_addr, GND, GND, GND}),
                .ADB     ({sram0_addr, GND, GND, GND}),
                .CLKA    (clk),
                .CLKB    (clk),
                .CEA     (sram0_wren[gi]),
                .CEB     (!sram0_wren[gi]),
                .OCE     (VCC),
                .RESETA  (GND),
                .RESETB  (!rst_n)
            );
        end
    endgenerate

endmodule
