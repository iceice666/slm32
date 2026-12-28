// 只看 VGA 腳位的「螢幕」：用 vs 的下降緣找到位置，之後自己數，
// 把整張 640×480 收進 pixel，並檢查 sync 的位置和遮沒區是黑的。
module vga_monitor (
    input wire        clock,
    input wire [11:0] rgb,
    input wire        hs,
    input wire        vs
);
    reg [11:0] pixel [0:640*480-1];
    integer    frames = 0;      // 收完幾張完整的畫面
    integer    errors = 0;

    integer h = 0;
    integer v = 0;
    reg     locked  = 0;
    reg     started = 0;        // 已經從 (0, 0) 開始收
    reg     prev_vs = 1;

    task fail;
        begin
            errors = errors + 1;
            if (errors <= 10)
                $display("FAIL at (%0d, %0d): hs=%b vs=%b rgb=%h", h, v, hs, vs, rgb);
        end
    endtask

    // 在下降緣取樣，這時候輸出已經穩定
    always @(negedge clock) begin
        if (!locked) begin
            if (prev_vs === 1'b1 && vs === 1'b0) begin
                locked = 1;
                h = 0;
                v = 490;
            end
        end
        else if (h == 799) begin
            h = 0;
            v = (v == 524) ? 0 : v + 1;
        end
        else begin
            h = h + 1;
        end
        prev_vs = vs;

        if (locked) begin
            if (h == 0 && v == 0) started = 1;
            if (hs !== !(h >= 656 && h < 752)) fail;
            if (vs !== !(v >= 490 && v < 492)) fail;
            if (h < 640 && v < 480) pixel[v * 640 + h] = rgb;
            else if (rgb !== 12'h000) fail;
            if (started && h == 0 && v == 480) frames = frames + 1;
        end
    end

    // docs/emulator.md 的色表
    function [11:0] color;
        input [3:0] idx;
        reg [191:0] colors;
        begin
            colors = 192'h000_00A_0A0_0AA_A00_A0A_A50_AAA_555_55F_5F5_5FF_F55_F5F_FF5_FFF;
            color  = colors[(15 - idx) * 12 +: 12];
        end
    endfunction

    // 存成 160×120 的 P6，和模擬器的圖檔可以直接用 cmp 比
    task write_ppm;
        input [8*128-1:0] filename;
        integer fd, px, py;
        reg [11:0] c;
        begin
            fd = $fopen(filename, "wb");
            $fwrite(fd, "P6\n160 120\n255\n");
            for (py = 0; py < 120; py = py + 1)
                for (px = 0; px < 160; px = px + 1) begin
                    c = pixel[py * 4 * 640 + px * 4];
                    $fwrite(fd, "%c%c%c", {2{c[11:8]}}, {2{c[7:4]}}, {2{c[3:0]}});
                end
            $fclose(fd);
        end
    endtask
endmodule
