`timescale 1ns/1ps

// mac_unit 接真的 bus_decoder、sdram_bridge、sdram_ctrl 和晶片模型。
// 矩陣和輸入是亂數，答案由 testbench 自己乘；CPU 的讀寫節奏和 tb_sdram 一樣。
module tb_mac_unit;
    reg clk = 0;
    always #20 clk = ~clk;
    reg reset = 1, cpu_reset = 1;

    reg  [31:0] address = 0, write_data = 0;
    reg         read_enable = 0, write_enable = 0;
    wire [31:0] readback, sdram_readback, mac_readback, rdata;
    wire        wait_request, sdram_re, sdram_wait, mac_re, mac_we, mac_wait;
    wire        cpu_req, cpu_done, mac_req, mac_done;
    wire [23:0] cpu_addr, mac_addr;
    wire        ram_we, io_we, fb_we;

    bus_decoder u_bus (
        .clk(clk), .reset(cpu_reset), .address(address),
        .ram_readback(32'h1111_1111), .io_readback(32'h2222_2222),
        .sdram_readback(sdram_readback), .sdram_wait(sdram_wait),
        .mac_readback(mac_readback), .mac_wait(mac_wait),
        .read_enable(read_enable), .write_enable(write_enable),
        .sel_ram(), .sel_io(), .sel_fb(), .sel_sdram(), .sel_mac(),
        .ram_we(ram_we), .io_re(), .io_we(io_we), .fb_we(fb_we), .sdram_re(sdram_re),
        .mac_re(mac_re), .mac_we(mac_we),
        .readback(readback), .wait_request(wait_request)
    );
    sdram_bridge u_bridge (
        .clk(clk), .reset(cpu_reset), .sdram_re(sdram_re), .address(address),
        .readback(sdram_readback), .wait_request(sdram_wait),
        .req(cpu_req), .req_addr(cpu_addr), .done(cpu_done), .rdata(rdata)
    );
    mac_unit dut (
        .clk(clk), .reset(cpu_reset), .mac_we(mac_we), .mac_re(mac_re),
        .address(address), .write_data(write_data),
        .readback(mac_readback), .wait_request(mac_wait),
        .req(mac_req), .req_addr(mac_addr), .done(mac_done), .rdata(rdata)
    );

    wire        d_clk, d_cke, d_cs, d_ras, d_cas, d_we;
    wire [1:0]  d_dqm, d_ba;
    wire [12:0] d_addr;
    wire [15:0] d_dq;
    sdram_ctrl u_ctrl (
        .clk(clk), .reset(reset),
        .cpu_req(cpu_req), .cpu_addr(cpu_addr), .cpu_done(cpu_done),
        .mac_req(mac_req), .mac_addr(mac_addr), .mac_done(mac_done),
        .ldr_req(1'b0), .ldr_we(1'b0), .ldr_addr(24'd0), .ldr_wdata(32'd0), .ldr_done(),
        .rdata(rdata),
        .dram_clk(d_clk), .dram_cke(d_cke), .dram_cs_n(d_cs), .dram_ras_n(d_ras),
        .dram_cas_n(d_cas), .dram_we_n(d_we), .dram_dqm(d_dqm), .dram_ba(d_ba),
        .dram_addr(d_addr), .dram_dq(d_dq)
    );
    sdram_chip chip (
        .clk(d_clk), .cke(d_cke), .cs_n(d_cs), .ras_n(d_ras), .cas_n(d_cas), .we_n(d_we),
        .dqm(d_dqm), .ba(d_ba), .addr(d_addr), .dq(d_dq)
    );

    localparam [31:0] MAC = 32'h0020_0000, START = 32'hFF80, QUADS = 32'hFF84, ROWS = 32'hFF88,
                      HEAD = 32'hFFC0, KEY = 32'hFFE0, SCALE = 32'hFFE8, CLEAR = 32'hFFEC, VALUE = 32'hFFF0;

    integer errors = 0, checked = 0, seed = 1;
    integer waited, i, j, r, k, t0;
    integer clocks = 0;
    always @(posedge clk) clocks <= clocks + 1;

    task cpu_write;
        input [31:0] a, d;
        begin
            @(negedge clk) address = a; write_data = d; write_enable = 1;
            #1 if (ram_we | io_we | fb_we) begin errors = errors + 1; $display("write to %h went elsewhere", a); end
            @(negedge clk) write_enable = 0; address = 32'h40; write_data = 32'hDEAD_BEE8;
        end
    endtask
    task cpu_read;
        input  [31:0] a;
        output [31:0] value;
        begin
            @(negedge clk) address = a; read_enable = 1;
            @(negedge clk) read_enable = 0; address = 32'h40;
            waited = 0;
            while (wait_request === 1'b1 && waited < 10000) @(negedge clk) waited = waited + 1;
            if (wait_request !== 1'b0) begin errors = errors + 1; $display("bus stuck reading %h", a); end
            value = readback;
        end
    endtask

    integer x [0:255];
    reg [31:0] want [0:1023];
    reg [31:0] v, bytes, first;
    integer acc, w, s;

    // 在 at 放一個亂數矩陣，算好答案。extreme：全部用最大的數
    task make;
        input [23:0] at;
        input integer quads, rows;
        input extreme;
        begin
            for (i = 0; i < 4 * quads; i = i + 1) begin
                x[i] = extreme ? (i[0] ? 131071 : -131072) : $signed($random(seed)) >>> 14;
                cpu_write(MAC + 4 * i, x[i] * 8);
            end
            k = at;
            for (r = 0; r < rows; r = r + 1) begin
                s = extreme ? 3 : $unsigned($random(seed)) % 15;
                chip.poke(k, s); k = k + 1;
                if (r == 0) first = s;
                acc = 0;
                for (i = 0; i < quads; i = i + 1) begin
                    bytes = $random(seed);
                    if (extreme) bytes = r[0] ? 32'h7F81_7F81 : 32'h817F_817F;
                    chip.poke(k, bytes); k = k + 1;
                    for (j = 0; j < 4; j = j + 1) begin
                        w = $signed(bytes[8*j +: 8]);
                        acc = acc + w * x[4 * i + j];
                    end
                end
                want[r] = (acc >>> s) * 8;
            end
            cpu_write(QUADS, quads);
            cpu_write(ROWS, rows);
        end
    endtask
    task check;
        input integer row;
        begin
            cpu_read(START, v);
            checked = checked + 1;
            if (v !== want[row]) begin
                errors = errors + 1;
                if (errors <= 10) $display("row %0d: got %h, expected %h", row, v, want[row]);
            end
        end
    endtask

    // head_sum：n 個 key 或 value，每 8 個 byte 一組，存的是值 + 128
    integer q8 [0:7], total [0:7];
    integer dot, scale;
    reg [63:0] eight;
    task check_head;
        input integer n;
        input extreme;
        begin
            for (j = 0; j < 8; j = j + 1) begin
                q8[j] = extreme ? (j[0] ? 131071 : -131072) : $signed($random(seed)) >>> 14;
                total[j] = 0;
                cpu_write(HEAD + 4 * j, q8[j] * 8);
            end
            cpu_write(CLEAR, 32'd0);
            for (i = 0; i < n; i = i + 1) begin
                eight = extreme ? {8{i[0] ? 8'hFF : 8'h00}} : {$random(seed), $random(seed)};
                scale = extreme ? 131071 : $signed($random(seed)) >>> 14;
                dot = 0;
                for (j = 0; j < 8; j = j + 1) begin
                    dot = dot + q8[j] * (eight[8*j +: 8] - 128);
                    total[j] = total[j] + scale * (eight[8*j +: 8] - 128);
                end
                cpu_write(KEY, eight[31:0]);
                cpu_write(KEY + 4, eight[63:32]);
                cpu_write(SCALE, scale * 8);
                cpu_write(VALUE, eight[31:0]);
                cpu_write(VALUE + 4, eight[63:32]);
                cpu_read(KEY, v);
                if (v !== dot * 8 || waited != 0) begin
                    errors = errors + 1; $display("dot: got %h, expected %h, waited %0d", v, dot * 8, waited);
                end
            end
            for (j = 0; j < 8; j = j + 1) begin
                cpu_read(HEAD + 4 * j, v);
                if (v !== total[j] * 8) begin
                    errors = errors + 1; $display("sum %0d: got %h, expected %h", j, v, total[j] * 8);
                end
            end
        end
    endtask

    integer n, q, m;
    initial begin
        #200 @(negedge clk) reset = 0; cpu_reset = 0;

        // SDRAM 還在初始化就開始，只是等比較久
        make(24'h000100, 1, 1, 0);
        cpu_write(START, 32'h0400_0400);
        check(0);

        // 真的會用到的大小；讀得比算的快（每一列都要等）
        make(24'h0001F0, 16, 172, 0);       // 跨過很多 bank
        t0 = clocks;
        cpu_write(START, 32'h0400_07C0);
        for (n = 0; n < 172; n = n + 1) check(n);
        $display("64 x 172: %0d clocks per row", (clocks - t0) / 172);
        make(24'h800000, 43, 64, 0);
        cpu_write(START, 32'h0600_0000);
        for (n = 0; n < 64; n = n + 1) check(n);
        make(24'h001000, 63, 9, 1);         // 最大的數
        cpu_write(START, 32'h0400_4000);
        for (n = 0; n < 9; n = n + 1) check(n);

        // head_sum。矩陣算到一半時也不互相影響
        check_head(9, 1);
        make(24'h001800, 16, 30, 0);
        cpu_write(START, 32'h0400_6000);
        for (n = 0; n < 30; n = n + 1) begin
            check_head(1 + n % 4, 0);
            check(n);
        end

        // 讀得比算的慢，中間 CPU 也讀 SDRAM
        for (m = 0; m < 40; m = m + 1) begin
            q = 1 + $unsigned($random(seed)) % 20;
            make(24'h002000, q, 6, 0);
            cpu_write(START, 32'h0400_8000);
            for (n = 0; n < 6; n = n + 1) begin
                if (m[0]) repeat ($unsigned($random(seed)) % 400) @(negedge clk);
                if (m[1]) begin
                    cpu_read(32'h0400_8000, v);
                    if (v !== first) begin errors = errors + 1; $display("cpu read got %h", v); end
                    if (waited > 20) begin errors = errors + 1; $display("cpu read waited %0d", waited); end
                end
                check(n);
            end
        end

        // 算到一半換一個矩陣，或按 KEY0：從每一拍都試
        for (m = 0; m < 160; m = m + 1) begin
            make(24'h003000, 3, 5, 0);
            cpu_write(START, 32'h0400_8000);
            repeat (m / 2) @(negedge clk);
            if (m[0]) begin
                cpu_reset = 1; @(negedge clk) cpu_reset = 0;
                cpu_write(QUADS, 3);
                cpu_write(ROWS, 5);
            end
            cpu_write(START, 32'h0400_C000);
            for (n = 0; n < 5; n = n + 1) check(n);
        end

        // 沒有矩陣時讀，不會卡住；其他區域不受影響
        cpu_read(START, v);
        cpu_read(32'h0000_0100, v);
        if (v !== 32'h1111_1111) begin errors = errors + 1; $display("RAM read got %h", v); end

        if (chip.errors != 0) begin errors = errors + 1; $display("%0d SDRAM timing errors", chip.errors); end
        if (errors == 0) $display("PASS: tb_mac_unit, %0d rows", checked);
        else begin $display("FAIL: tb_mac_unit, %0d errors", errors); $fatal; end
        $finish;
    end
endmodule
