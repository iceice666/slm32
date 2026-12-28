module nyancat_top (
    input  wire       CLOCK_50,
    input  wire [1:0] KEY,
    input  wire [9:0] SW,
    output wire [7:0] HEX0,
    output wire [7:0] HEX1,
    output wire [7:0] HEX2,
    output wire [7:0] HEX3,
    output wire [7:0] HEX4,
    output wire [7:0] HEX5,
    output wire [9:0] LEDR,
    output wire [3:0] VGA_R,
    output wire [3:0] VGA_G,
    output wire [3:0] VGA_B,
    output wire       VGA_HS,
    output wire       VGA_VS,
    output wire        DRAM_CLK,
    output wire        DRAM_CKE,
    output wire        DRAM_CS_N,
    output wire        DRAM_RAS_N,
    output wire        DRAM_CAS_N,
    output wire        DRAM_WE_N,
    output wire        DRAM_LDQM,
    output wire        DRAM_UDQM,
    output wire [1:0]  DRAM_BA,
    output wire [12:0] DRAM_ADDR,
    inout  wire [15:0] DRAM_DQ
);

    // ===== 時脈和 reset =====
    wire clk;
    wire locked;
    wire reset;

    // ===== 匯流排 =====
    wire [31:0] address;
    wire [31:0] write_data;
    wire        read_enable;
    wire        write_enable;
    wire        ram_we;
    wire        io_re;
    wire        io_we;
    wire [31:0] ram_readback;
    wire [31:0] io_readback;
    wire [31:0] cpu_readback;
    wire        wait_request;

    // ===== 中斷、停機、板上 I/O =====
    wire vblank_pending;
    wire irq_accepted;
    wire halted;

    // ===== 顯示 =====
    wire       fb_we;
    wire       vblank;
    wire [1:0] current_task;
    wire [1:0] display_task;
    wire       swap_req;
    wire [3:0] swap_pending;

    // ===== SDRAM =====
    wire        sdram_reset;
    wire        sdram_re;
    wire        sdram_wait;
    wire [31:0] sdram_readback;
    wire [31:0] sdram_rdata;
    wire        cpu_req;
    wire [23:0] cpu_addr;
    wire        cpu_done;
    wire        ldr_req;
    wire        ldr_we;
    wire [23:0] ldr_addr;
    wire [31:0] ldr_wdata;
    wire        ldr_done;

    // ===== 矩陣乘法 =====
    wire        mac_re;
    wire        mac_we;
    wire        mac_wait;
    wire [31:0] mac_readback;
    wire        mac_req;
    wire [23:0] mac_addr;
    wire        mac_done;

    // ===== 先留空的輸出 =====
    // 在下面的例化裡以 .port() 留空：
    //   bus_decoder: sel_ram, sel_io, sel_fb, sel_sdram, sel_mac（不用接）

    // ===== 接線 =====
    clk_gen u_clk_gen (
        .CLOCK_50 (CLOCK_50),
        .clk      (clk),
        .locked   (locked)
    );

    reset_gen u_reset_gen (
        .clk     (clk),
        .locked  (locked),
        .rst_btn (KEY[0]),
        .reset   (reset)
    );

    cpu u_cpu (
        .clock        (clk),
        .reset        (reset),
        .address      (address),
        .write_data   (write_data),
        .read_enable  (read_enable),
        .write_enable (write_enable),
        .readback     (cpu_readback),
        .wait_request (wait_request),
        .vblank       (vblank_pending),
        .irq_accepted (irq_accepted),
        .halted       (halted)
    );

    bus_decoder u_bus_decoder (
        .clk            (clk),
        .reset          (reset),
        .address        (address),
        .read_enable    (read_enable),
        .write_enable   (write_enable),
        .ram_readback   (ram_readback),
        .io_readback    (io_readback),
        .sdram_readback (sdram_readback),
        .sdram_wait     (sdram_wait),
        .mac_readback   (mac_readback),
        .mac_wait       (mac_wait),
        .readback       (cpu_readback),
        .wait_request   (wait_request),
        .ram_we         (ram_we),
        .io_re          (io_re),
        .io_we          (io_we),
        .sel_ram        (),
        .sel_io         (),
        .sel_fb         (),
        .sel_sdram      (),
        .sel_mac        (),
        .fb_we          (fb_we),
        .sdram_re       (sdram_re),
        .mac_re         (mac_re),
        .mac_we         (mac_we)
    );

    main_ram u_main_ram (
        .clock        (clk),
        .address      (address),
        .write_data   (write_data),
        .write_enable (ram_we),
        .readback     (ram_readback)
    );

    // 按 KEY0 不 reset 控制器：refresh 停太久，SDRAM 的資料會不見
    reset_gen u_sdram_reset (
        .clk     (clk),
        .locked  (locked),
        .rst_btn (1'b1),
        .reset   (sdram_reset)
    );

    sdram_bridge u_sdram_bridge (
        .clk          (clk),
        .reset        (reset),
        .sdram_re     (sdram_re),
        .address      (address),
        .readback     (sdram_readback),
        .wait_request (sdram_wait),
        .req          (cpu_req),
        .req_addr     (cpu_addr),
        .done         (cpu_done),
        .rdata        (sdram_rdata)
    );

    mac_unit u_mac_unit (
        .clk          (clk),
        .reset        (reset),
        .mac_we       (mac_we),
        .mac_re       (mac_re),
        .address      (address),
        .write_data   (write_data),
        .readback     (mac_readback),
        .wait_request (mac_wait),
        .req          (mac_req),
        .req_addr     (mac_addr),
        .done         (mac_done),
        .rdata        (sdram_rdata)
    );

    sdram_loader u_sdram_loader (
        .clk   (clk),
        .reset (sdram_reset),
        .req   (ldr_req),
        .we    (ldr_we),
        .addr  (ldr_addr),
        .wdata (ldr_wdata),
        .done  (ldr_done),
        .rdata (sdram_rdata)
    );

    sdram_ctrl u_sdram_ctrl (
        .clk        (clk),
        .reset      (sdram_reset),
        .cpu_req    (cpu_req),
        .cpu_addr   (cpu_addr),
        .cpu_done   (cpu_done),
        .mac_req    (mac_req),
        .mac_addr   (mac_addr),
        .mac_done   (mac_done),
        .ldr_req    (ldr_req),
        .ldr_we     (ldr_we),
        .ldr_addr   (ldr_addr),
        .ldr_wdata  (ldr_wdata),
        .ldr_done   (ldr_done),
        .rdata      (sdram_rdata),
        .dram_clk   (DRAM_CLK),
        .dram_cke   (DRAM_CKE),
        .dram_cs_n  (DRAM_CS_N),
        .dram_ras_n (DRAM_RAS_N),
        .dram_cas_n (DRAM_CAS_N),
        .dram_we_n  (DRAM_WE_N),
        .dram_dqm   ({DRAM_UDQM, DRAM_LDQM}),
        .dram_ba    (DRAM_BA),
        .dram_addr  (DRAM_ADDR),
        .dram_dq    (DRAM_DQ)
    );

    io_periph u_io_periph (
        .clk            (clk),
        .reset          (reset),
        .address        (address),
        .write_data     (write_data),
        .io_re          (io_re),
        .io_we          (io_we),
        .io_readback    (io_readback),
        .vblank         (vblank),
        .vblank_pending (vblank_pending),
        .irq_accepted   (irq_accepted),
        .halted         (halted),
        .swap_pending   (swap_pending),
        .sw             (SW),
        .key1           (KEY[1]),
        .ledr           (LEDR),
        .hex0           (HEX0),
        .hex1           (HEX1),
        .hex2           (HEX2),
        .hex3           (HEX3),
        .hex4           (HEX4),
        .hex5           (HEX5),
        .current_task   (current_task),
        .display_task   (display_task),
        .swap_req       (swap_req)
    );

    vga_display u_vga_display (
        .clock        (clk),
        .reset        (reset),
        .address      (address),
        .write_data   (write_data),
        .write_enable (fb_we),
        .current_task (current_task),
        .display_task (display_task),
        .swap_req     (swap_req),
        .swap_pending (swap_pending),
        .vblank       (vblank),
        .vga_r        (VGA_R),
        .vga_g        (VGA_G),
        .vga_b        (VGA_B),
        .vga_hs       (VGA_HS),
        .vga_vs       (VGA_VS)
    );

endmodule
