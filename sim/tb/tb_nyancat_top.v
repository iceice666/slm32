`timescale 1ns/1ps

// 整台機器跑 tools/emu/demo/stripes.hex，從 VGA 腳位收畫面。
// 第 k 張圖裡，第 Y 列第 X 個字的顏色是 (X + (Y >> 3) + k) & 15。
module tb_nyancat_top;
    parameter MEM_FILE = "tools/emu/demo/stripes.hex";
    localparam MAX_FRAMES = 10;

    reg CLOCK_50 = 0;
    always #10 CLOCK_50 = ~CLOCK_50;

    wire [3:0] r, g, b;
    wire       hs, vs;
    wire [9:0] ledr;
    integer errors = 0;
    integer images = 0;     // 已經看到第幾張圖
    integer n;

    nyancat_top dut (
        .CLOCK_50(CLOCK_50), .KEY(2'b11), .SW(10'd0),
        .HEX0(), .HEX1(), .HEX2(), .HEX3(), .HEX4(), .HEX5(), .LEDR(ledr),
        .VGA_R(r), .VGA_G(g), .VGA_B(b), .VGA_HS(hs), .VGA_VS(vs)
    );
    defparam dut.u_main_ram.MEM_FILE = MEM_FILE;

    vga_monitor monitor (.clock(dut.clk), .rgb({r, g, b}), .hs(hs), .vs(vs));

    // 整張畫面都是第 k 張圖就回 1；k = -1 是全黑
    function is_image;
        input integer k;
        integer sx, sy;
        reg [3:0] c;
        begin
            is_image = 1;
            for (sy = 0; sy < 480; sy = sy + 1)
                for (sx = 0; sx < 640; sx = sx + 1) begin
                    c = (k < 0) ? 0 : sx / 32 + sy / 32 + k;
                    if (monitor.pixel[sy * 640 + sx] !== monitor.color(c)) is_image = 0;
                end
        end
    endfunction

    initial begin
        // 每張畫面一定是「同一張圖」或「下一張圖」，不能是兩張混在一起
        for (n = 1; n <= MAX_FRAMES && images < 2; n = n + 1) begin
            wait (monitor.frames == n);
            #1;
            if (is_image(images)) begin
                $display("frame %0d: image %0d", n, images);
                images = images + 1;
            end
            else if (!is_image(images - 1)) begin
                $display("FAIL: frame %0d is neither image %0d nor image %0d", n, images - 1, images);
                errors = errors + 1;
            end
        end
        monitor.write_ppm("sim/out/tb_nyancat_top/frame.ppm");

        if (images < 2) begin
            $display("FAIL: only %0d images in %0d frames", images, MAX_FRAMES);
            errors = errors + 1;
        end
        if (dut.halted !== 1'b0) begin
            $display("FAIL: halted = %b", dut.halted);
            errors = errors + 1;
        end
        errors = errors + monitor.errors;
        if (errors == 0) $display("PASS");
        else $display("FAIL: %0d total errors.", errors);
        $finish;
    end
endmodule
