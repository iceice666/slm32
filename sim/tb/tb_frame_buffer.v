`timescale 1ns/1ps

module tb_frame_buffer;
    reg clock = 0;
    always #5 clock = ~clock;

    reg         reset = 1;
    reg  [31:0] address = 0;
    reg  [31:0] write_data = 0;
    reg         write_enable = 0;
    reg  [1:0]  current_task = 0;
    reg         swap_req = 0;
    reg         vblank = 0;
    reg  [1:0]  display_task = 0;
    reg  [9:0]  x = 0;
    reg  [9:0]  y = 0;
    wire [3:0]  swap_pending;
    wire [3:0]  idx;

    integer errors = 0;
    integer t;

    frame_buffer dut (
        .clock(clock), .reset(reset),
        .address(address), .write_data(write_data), .write_enable(write_enable),
        .current_task(current_task), .swap_req(swap_req), .vblank(vblank),
        .swap_pending(swap_pending), .display_task(display_task),
        .x(x), .y(y), .idx(idx)
    );

    // 每張圖（seed）每個字都不一樣；seed 0 是全黑
    function [31:0] pattern;
        input integer seed, word;
        pattern = (seed == 0) ? 32'd0 : (word + 1) * 32'h9E3779B1 ^ seed * 32'h85EBCA6B;
    endfunction

    task write_word;
        input [1:0]  task_id;
        input [31:0] addr;
        input [31:0] data;
        begin
            @(negedge clock);
            current_task = task_id; address = addr; write_data = data; write_enable = 1;
            @(negedge clock);
            write_enable = 0;
        end
    endtask

    task write_image;
        input [1:0] task_id;
        input integer seed;
        integer w;
        for (w = 0; w < 2400; w = w + 1)
            write_word(task_id, 32'h0010_0000 + 4 * w, pattern(seed, w));
    endtask

    // 讀出 160×120 的每一點
    task check_image;
        input [1:0] task_id;
        input integer seed;
        integer px, py, bad;
        reg [31:0] word;
        reg [3:0]  want;
        begin
            bad = 0;
            display_task = task_id;
            for (py = 0; py < 120; py = py + 1)
                for (px = 0; px < 160; px = px + 1) begin
                    @(negedge clock);
                    x = px * 4 + (py & 3);
                    y = py * 4 + (px & 3);
                    @(posedge clock); #1;
                    word = pattern(seed, py * 20 + px / 8);
                    want = word >> (28 - 4 * (px & 7));
                    if (idx !== want) begin
                        if (bad == 0)
                            $display("FAIL: task %0d seed %0d (%0d, %0d): idx = %h, expected %h",
                                     task_id, seed, px, py, idx, want);
                        bad = bad + 1;
                    end
                end
            errors = errors + bad;
        end
    endtask

    task pulse;
        input       req;
        input       vb;
        input [1:0] task_id;
        begin
            @(negedge clock);
            swap_req = req; vblank = vb; current_task = task_id;
            @(negedge clock);
            swap_req = 0; vblank = 0;
        end
    endtask

    task check_pending;
        input [3:0] want;
        if (swap_pending !== want) begin
            $display("FAIL: swap_pending = %b, expected %b", swap_pending, want);
            errors = errors + 1;
        end
    endtask

    initial begin
        repeat (3) @(negedge clock);
        reset = 0;

        // 寫入只進背面，正面還是黑的
        for (t = 0; t < 4; t = t + 1) write_image(t, t + 1);
        for (t = 0; t < 4; t = t + 1) check_image(t, 0);

        // 沒有請求時，vblank 不交換
        pulse(0, 1, 0);
        check_image(0, 0);

        // 請求之後，vblank 來之前不變；只有 task 1、3 交換
        pulse(1, 0, 1); check_pending(4'b0010);
        pulse(1, 0, 3); check_pending(4'b1010);
        check_image(1, 0);
        pulse(0, 1, 0); check_pending(4'b0000);
        check_image(0, 0);
        check_image(1, 2);
        check_image(2, 0);
        check_image(3, 4);

        // 交換後寫入的是另一張，正面不受影響
        write_image(1, 5);
        check_image(1, 2);

        // 和 vblank 同一拍的請求留到下一張
        pulse(1, 1, 1); check_pending(4'b0010);
        check_image(1, 2);
        pulse(0, 1, 0); check_pending(4'b0000);
        check_image(1, 5);

        // 視窗以外的寫入不會蓋到任何一張（task 0 的背面後面是 task 1）
        write_word(2'd0, 32'h0010_2580, 32'hFFFF_FFFF);
        write_word(2'd0, 32'h0011_0000, 32'hFFFF_FFFF);
        check_image(1, 5);
        pulse(1, 0, 0); pulse(0, 1, 0);
        check_image(0, 1);
        pulse(1, 0, 1); pulse(0, 1, 0);
        check_image(1, 2);

        if (errors == 0) $display("PASS");
        else $display("FAIL: %0d total errors.", errors);
        $finish;
    end
endmodule
