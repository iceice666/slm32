// 整個顯示：時序、frame buffer、調色盤，和 sync 的延遲對齊。
// 顏色比 x、y 晚兩拍：M9K 讀取一拍、輸出暫存器一拍，所以 active 延遲一拍、sync 延遲兩拍。
module vga_display (
    input  wire        clock,
    input  wire        reset,

    input  wire [31:0] address,
    input  wire [31:0] write_data,
    input  wire        write_enable,

    input  wire [1:0]  current_task,
    input  wire [1:0]  display_task,
    input  wire        swap_req,
    output wire [3:0]  swap_pending,
    output wire        vblank,

    output reg  [3:0]  vga_r,
    output reg  [3:0]  vga_g,
    output reg  [3:0]  vga_b,
    output reg         vga_hs,
    output reg         vga_vs
);

    wire [9:0]  x;
    wire [9:0]  y;
    wire        active;
    wire        hsync;
    wire        vsync;
    wire [3:0]  idx;
    wire [11:0] rgb;

    reg active_d;
    reg hsync_d;
    reg vsync_d;

    vga_timing u_vga_timing (
        .clock  (clock),
        .reset  (reset),
        .x      (x),
        .y      (y),
        .active (active),
        .hsync  (hsync),
        .vsync  (vsync),
        .vblank (vblank)
    );

    frame_buffer u_frame_buffer (
        .clock        (clock),
        .reset        (reset),
        .address      (address),
        .write_data   (write_data),
        .write_enable (write_enable),
        .current_task (current_task),
        .swap_req     (swap_req),
        .vblank       (vblank),
        .swap_pending (swap_pending),
        .display_task (display_task),
        .x            (x),
        .y            (y),
        .idx          (idx)
    );

    palette u_palette (
        .idx    (idx),
        .active (active_d),
        .rgb    (rgb)
    );

    always @(posedge clock) begin
        if (reset) begin
            active_d <= 1'b0;
            hsync_d  <= 1'b1;
            vsync_d  <= 1'b1;
            {vga_r, vga_g, vga_b} <= 12'h000;
            vga_hs   <= 1'b1;
            vga_vs   <= 1'b1;
        end
        else begin
            active_d <= active;
            hsync_d  <= hsync;
            vsync_d  <= vsync;
            {vga_r, vga_g, vga_b} <= rgb;
            vga_hs   <= hsync_d;
            vga_vs   <= vsync_d;
        end
    end

endmodule
