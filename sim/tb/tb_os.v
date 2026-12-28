`timescale 1ns/1ps

// 整台機器（nyancat_top）跑 OS 的測試程式，停機後印出結果，由 sw/tests/os_multitask/check.py 判斷。
//   +HEX=檔名     要跑的程式
//   +VBLANK=n     每 n 個時脈一次 vblank；0 是真的 VGA 時序（420,000 個時脈）
//   +SW_STEP      每次 vblank 換一次開關，檢查 OS 有沒有把 SW1、SW0 選的 task 放上螢幕
//   +SDRAM=檔名   SDRAM 一開始的內容（二進位檔，小端）；+SDRAM_AT=n 從第 n 個 byte 開始放（預設 0）
//   +FB=檔名      停機後把 8 張 frame buffer 存成文字
module tb_os;
    reg CLOCK_50 = 0;
    always #10 CLOCK_50 = ~CLOCK_50;

    wire [7:0] hex0, hex1, hex2, hex3, hex4, hex5;
    wire [9:0] ledr;
    reg [8*256-1:0] hex_file, fb_file;
    integer period, max_clocks, clocks, fd;
    reg [9:0] sw = 10'd0;
    integer sw_checked = -1;    // 第一次 vblank 之前還沒有東西可以比
    integer sw_wrong = 0;

    wire        d_clk, d_cke, d_cs, d_ras, d_cas, d_we;
    wire [1:0]  d_dqm, d_ba;
    wire [12:0] d_addr;
    wire [15:0] d_dq;

    nyancat_top dut (
        .CLOCK_50(CLOCK_50), .KEY(2'b11), .SW(sw),
        .HEX0(hex0), .HEX1(hex1), .HEX2(hex2), .HEX3(hex3), .HEX4(hex4), .HEX5(hex5),
        .LEDR(ledr), .VGA_R(), .VGA_G(), .VGA_B(), .VGA_HS(), .VGA_VS(),
        .DRAM_CLK(d_clk), .DRAM_CKE(d_cke), .DRAM_CS_N(d_cs), .DRAM_RAS_N(d_ras),
        .DRAM_CAS_N(d_cas), .DRAM_WE_N(d_we), .DRAM_LDQM(d_dqm[0]), .DRAM_UDQM(d_dqm[1]),
        .DRAM_BA(d_ba), .DRAM_ADDR(d_addr), .DRAM_DQ(d_dq)
    );

    sdram_chip chip (
        .clk(d_clk), .cke(d_cke), .cs_n(d_cs), .ras_n(d_ras), .cas_n(d_cas), .we_n(d_we),
        .dqm(d_dqm), .ba(d_ba), .addr(d_addr), .dq(d_dq)
    );
    reg [8*256-1:0] sdram_file;
    reg [31:0] word;
    integer k;

    initial begin
        if (!$value$plusargs("HEX=%s", hex_file)) hex_file = "build/hex/tests/os_multitask/vblank.hex";
        if (!$value$plusargs("VBLANK=%d", period)) period = 30011;
        if (!$value$plusargs("MAX_CLOCKS=%d", max_clocks)) max_clocks = 8000000;
        fd = $fopen(hex_file, "r");
        if (fd == 0) begin
            $display("ERROR: cannot open %0s (run `just os-multitask` first)", hex_file);
            $fatal;
        end
        $fclose(fd);
        #1 $readmemh(hex_file, dut.u_main_ram.mem);     // 蓋掉 main_ram 自己讀的 main.hex

        if ($value$plusargs("SDRAM=%s", sdram_file)) begin
            fd = $fopen(sdram_file, "rb");
            if (fd == 0) begin
                $display("ERROR: cannot open %0s", sdram_file);
                $fatal;
            end
            if (!$value$plusargs("SDRAM_AT=%d", k)) k = 0;
            k = k / 4;
            while ($fread(word, fd) == 4) begin     // $fread 把第一個位元組放在最高位
                chip.poke(k, {word[7:0], word[15:8], word[23:16], word[31:24]});
                k = k + 1;
            end
            $fclose(fd);
        end

        clocks = 0;
        while (dut.halted !== 1'b1 && clocks < max_clocks) begin
            @(negedge dut.clk);
            clocks = clocks + 1;
            // 直接跳到第 479 行的最後一點，下一拍 vga_timing 自己送出 vblank
            if (period != 0 && clocks % period == 0) begin
                if ($test$plusargs("SW_STEP")) begin
                    // 上一次 vblank 之後設的開關，這時候應該已經生效
                    if (sw_checked >= 0 && dut.display_task !== sw[1:0]) sw_wrong = sw_wrong + 1;
                    sw_checked = sw_checked + 1;
                    sw = sw + 10'h155;      // 其他開關也一起變，確認只看 SW1、SW0
                end
                dut.u_vga_display.u_vga_timing.x = 10'd799;
                dut.u_vga_display.u_vga_timing.y = 10'd479;
            end
        end

        if (dut.halted !== 1'b1)
            $display("TIMEOUT after %0d clocks, pc=%h", clocks, dut.u_cpu.pc);
        else begin
            repeat (4) @(negedge dut.clk);
            $display("halted cause=%h epc=%h top=%h hex=%h front=%h clocks=%0d",
                     dut.u_cpu.u_trap_unit.cause, dut.u_cpu.u_trap_unit.epc,
                     dut.u_cpu.u_stack_unit.tos, {hex5, hex4, hex3, hex2, hex1, hex0},
                     dut.u_vga_display.u_frame_buffer.front, clocks);
            $display("switches checked=%0d wrong=%0d", sw_checked, sw_wrong);
            $display("sdram errors=%0d reads=%0d", chip.errors, chip.reads);
            if ($value$plusargs("FB=%s", fb_file))
                $writememh(fb_file, dut.u_vga_display.u_frame_buffer.mem);
        end
        $finish;
    end
endmodule
