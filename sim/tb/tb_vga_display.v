`timescale 1ns/1ps

// 寫一張用到全部 16 色的圖，從 VGA 腳位收回來，逐點比對 640×480。
module tb_vga_display;
    reg clock = 0;
    always #5 clock = ~clock;

    reg         reset = 1;
    reg  [31:0] address = 0;
    reg  [31:0] write_data = 0;
    reg         write_enable = 0;
    reg         swap_req = 0;
    wire [3:0]  swap_pending;
    wire        vblank;
    wire [3:0]  r, g, b;
    wire        hs, vs;

    integer errors = 0;
    integer w, p, sx, sy;

    vga_display dut (
        .clock(clock), .reset(reset),
        .address(address), .write_data(write_data), .write_enable(write_enable),
        .current_task(2'd2), .display_task(2'd2),
        .swap_req(swap_req), .swap_pending(swap_pending), .vblank(vblank),
        .vga_r(r), .vga_g(g), .vga_b(b), .vga_hs(hs), .vga_vs(vs)
    );

    vga_monitor monitor (.clock(clock), .rgb({r, g, b}), .hs(hs), .vs(vs));

    // 四個角落和相鄰的點都不同色，偏一點就看得出來
    function [3:0] image;
        input integer px, py;
        image = px + 3 * py + px / 16 + 1;
    endfunction

    initial begin
        repeat (3) @(negedge clock);
        reset = 0;
        for (w = 0; w < 2400; w = w + 1) begin
            @(negedge clock);
            address = 32'h0010_0000 + 4 * w;
            for (p = 0; p < 8; p = p + 1)
                write_data[31 - 4 * p -: 4] = image((w % 20) * 8 + p, w / 20);
            write_enable = 1;
        end
        @(negedge clock);
        write_enable = 0;
        swap_req = 1;
        @(negedge clock);
        swap_req = 0;

        wait (monitor.frames == 1);
        #1;
        for (sy = 0; sy < 480; sy = sy + 1)
            for (sx = 0; sx < 640; sx = sx + 1)
                if (monitor.pixel[sy * 640 + sx] !== monitor.color(image(sx / 4, sy / 4))) begin
                    if (errors < 10)
                        $display("FAIL at (%0d, %0d): rgb = %h, expected %h", sx, sy,
                                 monitor.pixel[sy * 640 + sx], monitor.color(image(sx / 4, sy / 4)));
                    errors = errors + 1;
                end
        monitor.write_ppm("sim/out/tb_vga_display/frame.ppm");

        errors = errors + monitor.errors;
        if (errors == 0) $display("PASS");
        else $display("FAIL: %0d total errors.", errors);
        $finish;
    end
endmodule
