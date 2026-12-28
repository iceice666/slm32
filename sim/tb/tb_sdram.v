`timescale 1ns/1ps

// SDRAM 的整條路：電腦（JTAG）→ sdram_loader → sdram_ctrl → 晶片模型，
// 和 CPU 匯流排 → bus_decoder → sdram_bridge → sdram_ctrl。晶片模型同時檢查時序。
module tb_sdram;
    localparam N = 200;         // 一段幾個字

    reg clk = 0;
    always #20 clk = ~clk;
    reg reset = 1, cpu_reset = 1;

    // ===== CPU 匯流排 =====
    reg  [31:0] address = 0;
    reg         read_enable = 0;
    wire [31:0] readback, sdram_readback, sdram_rdata;
    wire        wait_request, sdram_re, sdram_wait;
    wire        cpu_req, cpu_done, ldr_req, ldr_we, ldr_done;
    wire [23:0] cpu_addr, ldr_addr;
    wire [31:0] ldr_wdata;

    bus_decoder u_bus (
        .clk(clk), .reset(cpu_reset), .address(address),
        .ram_readback(32'h1111_1111), .io_readback(32'h2222_2222),
        .sdram_readback(sdram_readback), .sdram_wait(sdram_wait),
        .mac_readback(32'h3333_3333), .mac_wait(1'b0),
        .read_enable(read_enable), .write_enable(1'b0),
        .sel_ram(), .sel_io(), .sel_fb(), .sel_sdram(), .sel_mac(),
        .ram_we(), .io_re(), .io_we(), .fb_we(), .sdram_re(sdram_re), .mac_re(), .mac_we(),
        .readback(readback), .wait_request(wait_request)
    );
    sdram_bridge u_bridge (
        .clk(clk), .reset(cpu_reset), .sdram_re(sdram_re), .address(address),
        .readback(sdram_readback), .wait_request(sdram_wait),
        .req(cpu_req), .req_addr(cpu_addr), .done(cpu_done), .rdata(sdram_rdata)
    );
    sdram_loader u_loader (
        .clk(clk), .reset(reset), .req(ldr_req), .we(ldr_we), .addr(ldr_addr),
        .wdata(ldr_wdata), .done(ldr_done), .rdata(sdram_rdata)
    );

    // ===== 晶片 =====
    wire        d_clk, d_cke, d_cs, d_ras, d_cas, d_we;
    wire [1:0]  d_dqm, d_ba;
    wire [12:0] d_addr;
    wire [15:0] d_dq;
    sdram_ctrl u_ctrl (
        .clk(clk), .reset(reset),
        .cpu_req(cpu_req), .cpu_addr(cpu_addr), .cpu_done(cpu_done),
        .mac_req(1'b0), .mac_addr(24'd0), .mac_done(),
        .ldr_req(ldr_req), .ldr_we(ldr_we), .ldr_addr(ldr_addr), .ldr_wdata(ldr_wdata),
        .ldr_done(ldr_done), .rdata(sdram_rdata),
        .dram_clk(d_clk), .dram_cke(d_cke), .dram_cs_n(d_cs), .dram_ras_n(d_ras),
        .dram_cas_n(d_cas), .dram_we_n(d_we), .dram_dqm(d_dqm), .dram_ba(d_ba),
        .dram_addr(d_addr), .dram_dq(d_dq)
    );
    sdram_chip chip (
        .clk(d_clk), .cke(d_cke), .cs_n(d_cs), .ras_n(d_ras), .cas_n(d_cas), .we_n(d_we),
        .dqm(d_dqm), .ba(d_ba), .addr(d_addr), .dq(d_dq)
    );

    integer errors = 0;
    integer waited, max_waited = 0;

    task expect;
        input [31:0] got, want;
        input [23:0] k;
        begin
            if (got !== want) begin
                errors = errors + 1;
                if (errors <= 10) $display("word %h: got %h, expected %h", k, got, want);
            end
        end
    endtask

    // 照 CPU 的節奏讀：請求一拍，之後每拍看「等一下」，是 0 就拿資料
    task cpu_read;
        input  [31:0] a;
        output [31:0] value;
        begin
            @(negedge clk) address = a; read_enable = 1;
            @(negedge clk) read_enable = 0; address = 32'h0000_0040;
            waited = 0;
            while (wait_request === 1'b1 && waited < 1000) begin
                @(negedge clk) waited = waited + 1;
            end
            if (wait_request !== 1'b0) begin
                errors = errors + 1;
                $display("bus stuck reading %h", a);
            end
            if (waited > max_waited) max_waited = waited;
            value = readback;
        end
    endtask

    function [31:0] pattern;
        input [23:0] k;
        pattern = {k[15:0], 16'h0} ^ {8'h5A, k} ^ 32'h0000_A5F0;
    endfunction

    reg [8191:0] send, recv;
    task host_write;
        input [23:0] k;
        input integer n;
        integer j;
        begin
            send = 0;
            for (j = 0; j < n; j = j + 1) send[j*32 +: 32] = pattern(k + j);
            u_loader.u_vjtag.set_ir(1);
            u_loader.u_vjtag.scan(32, {8'd0, k}, recv);
            u_loader.u_vjtag.set_ir(2);
            u_loader.u_vjtag.scan(32 * n + 7, send, recv);      // 多 7 個，理由見 load_sdram.tcl
        end
    endtask
    task host_check;
        input [23:0] k;
        input integer n;
        integer j;
        begin
            u_loader.u_vjtag.set_ir(1);
            u_loader.u_vjtag.scan(32, {8'd0, k}, recv);
            u_loader.u_vjtag.set_ir(3);
            u_loader.u_vjtag.scan(32 * n, 0, recv);
            for (j = 0; j < n; j = j + 1) expect(recv[j*32 +: 32], pattern(k + j), k + j);
        end
    endtask

    integer i, before;
    reg [31:0] v;
    reg        loading;
    realtime   t0;

    initial begin
        #200 @(negedge clk) reset = 0;
        cpu_reset = 0;

        // 初始化還沒完就讀，CPU 只會等比較久。這一格先放好資料
        chip.poke(24'd7, 32'h1234_5678);
        waited = 0;
        @(negedge clk) address = 32'h0400_001C; read_enable = 1;
        @(negedge clk) read_enable = 0;
        while (wait_request && waited < 10000) @(negedge clk) waited = waited + 1;
        expect(readback, 32'h1234_5678, 24'd7);
        if (waited < 5000) begin errors = errors + 1; $display("did not wait for init"); end

        // 位元組順序：低位址是低 16 位元
        if (chip.mem[chip.slot(2'd0, 13'd0, 10'd14)] !== 16'h5678) begin
            errors = errors + 1; $display("half words are swapped");
        end

        // 一段連續的，跨過 bank 的邊界
        host_write(24'h0001F0, N);
        host_check(24'h0001F0, N);
        for (i = 0; i < N; i = i + 1) begin
            cpu_read(32'h0400_0000 + (24'h0001F0 + i) * 4, v);
            expect(v, pattern(24'h0001F0 + i), 24'h0001F0 + i);
        end

        // 每一條位址線：1 << k 各寫不同的值，全部寫完才讀
        host_write(24'd0, 1);       // 少接一條線的話，後面會寫到這一格
        for (i = 12; i < 24; i = i + 1) host_write(24'd1 << i, 1);
        host_write(24'hFFFFFF, 1);
        for (i = 12; i < 24; i = i + 1) begin
            cpu_read(32'h0400_0000 + (32'd4 << i), v);
            expect(v, pattern(24'd1 << i), 24'd1 << i);
        end
        cpu_read(32'h0400_0000, v);
        expect(v, pattern(24'd0), 24'd0);
        cpu_read(32'h07FF_FFFC, v);
        expect(v, pattern(24'hFFFFFF), 24'hFFFFFF);

        // 電腦在寫的時候 CPU 一直讀，兩邊都不能錯
        loading = 1;
        fork
            begin
                host_write(24'h003000, N);
                host_check(24'h003000, N);
                loading = 0;
            end
            begin
                i = 0;
                while (loading) begin
                    cpu_read(32'h0400_0000 + (24'h0001F0 + i % N) * 4, v);
                    expect(v, pattern(24'h0001F0 + i % N), 24'h0001F0 + i % N);
                    i = i + 1;
                end
                $display("cpu read %0d words during the transfer", i);
            end
        join

        // CPU 讀到一半按 KEY0，之後還是正常
        for (i = 0; i < 12; i = i + 1) begin
            @(negedge clk) address = 32'h0400_07C0; read_enable = 1;
            @(negedge clk) read_enable = 0;
            repeat (i) @(negedge clk);
            cpu_reset = 1;
            repeat (10) @(negedge clk);
            cpu_reset = 0;
            cpu_read(32'h0400_07C4, v);
            expect(v, pattern(24'h0001F1), 24'h0001F1);
        end

        // 其他區域不受影響，也不用等
        cpu_read(32'h0000_0100, v);
        expect(v, 32'h1111_1111, 24'd0);
        if (waited != 0) begin errors = errors + 1; $display("RAM read waited"); end

        // refresh：平均要在 7.8 us 以內
        t0 = $realtime; before = chip.refreshes;
        #1_000_000;
        if ((chip.refreshes - before) * 7812.5 < 1_000_000 - 7812.5) begin
            errors = errors + 1; $display("only %0d refreshes in 1 ms", chip.refreshes - before);
        end

        $display("longest CPU wait %0d clocks, %0d refreshes in 1 ms", max_waited, chip.refreshes - before);
        if (errors == 0 && chip.errors == 0) $display("PASS");
        else $display("FAIL: %0d data errors, %0d chip errors", errors, chip.errors);
        $finish;
    end
endmodule
