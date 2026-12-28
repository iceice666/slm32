// 8 張 frame buffer（4 個 task × 正面、背面），每張 2,400 個字，一個字是橫向相鄰的 8 個像素。
// 寫入一律進「目前 task」的背面，讀出一律讀「顯示中的 task」的正面。
// idx 比 x、y 晚一拍（M9K 是同步讀取）。
module frame_buffer (
    input  wire        clock,
    input  wire        reset,

    // 寫入端（CPU 匯流排）
    input  wire [31:0] address,
    input  wire [31:0] write_data,
    input  wire        write_enable,
    input  wire [1:0]  current_task,

    // 交換
    input  wire        swap_req,
    input  wire        vblank,
    output reg  [3:0]  swap_pending,

    // 讀出端（螢幕座標，0–799、0–524）
    input  wire [1:0]  display_task,
    input  wire [9:0]  x,
    input  wire [9:0]  y,
    output wire [3:0]  idx
);

    localparam WORDS = 2400;

    // 8 張合成一塊記憶體。主記憶體用掉 96 個 M9K，只剩 86 個；
    // max_depth = 1024 讓 Quartus 每 1K 個字切一段（約 76 個 M9K），
    // 不指定的話可能照 8K 深去切，會放不下。
    (* ramstyle = "M9K", max_depth = 1024 *)
    reg [31:0] mem [0:8*WORDS-1];

    // 開機時全黑。分兩層迴圈，因為 Quartus 限制一個迴圈最多 5,000 圈。
    integer i, j;
    initial begin
        for (i = 0; i < 8; i = i + 1)
            for (j = 0; j < WORDS; j = j + 1)
                mem[i * WORDS + j] = 32'd0;
    end

    // 第 n 張 buffer 的開頭：n × 2400
    function [14:0] buffer_base;
        input [2:0] n;
        case (n)
            3'd0: buffer_base = 15'd0;
            3'd1: buffer_base = 15'd2400;
            3'd2: buffer_base = 15'd4800;
            3'd3: buffer_base = 15'd7200;
            3'd4: buffer_base = 15'd9600;
            3'd5: buffer_base = 15'd12000;
            3'd6: buffer_base = 15'd14400;
            3'd7: buffer_base = 15'd16800;
        endcase
    endfunction

    // ===== 正面、背面和交換記號 =====
    reg  [3:0] front;       // 每個 task 的正面是哪一張
    wire [3:0] request = swap_req ? (4'b0001 << current_task) : 4'b0000;

    always @(posedge clock) begin
        if (reset) begin
            front        <= 4'b0000;
            swap_pending <= 4'b0000;
        end
        else if (vblank) begin
            front        <= front ^ swap_pending;
            swap_pending <= request;    // 和 vblank 同一拍來的請求留到下一張
        end
        else begin
            swap_pending <= swap_pending | request;
        end
    end

    // ===== 寫入 =====
    // 視窗以外的位址不寫，不然會蓋到下一張 buffer
    wire [17:0] write_word    = address[19:2];
    wire        write_ok      = write_enable && write_word < WORDS;
    wire [14:0] write_address = buffer_base({current_task, ~front[current_task]})
                              + {3'd0, write_word[11:0]};

    // ===== 讀出 =====
    // 邏輯座標是螢幕座標除以 4；字的編號是 (y / 4) × 20 + (x / 4) / 8
    wire [7:0]  row          = y[9:2];
    wire [14:0] row_start    = {3'd0, row, 4'd0} + {5'd0, row, 2'd0};
    wire [14:0] read_address = buffer_base({display_task, front[display_task]})
                             + row_start + {10'd0, x[9:5]};

    reg [31:0] read_word;
    reg [2:0]  read_pixel;

    always @(posedge clock) begin
        if (write_ok) begin
            mem[write_address] <= write_data;
        end
        read_word  <= mem[read_address];
        read_pixel <= x[4:2];
    end

    // 最左邊的像素在最高 4 bit
    assign idx = read_word[{~read_pixel, 2'b00} +: 4];

endmodule
