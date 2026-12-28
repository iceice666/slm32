// 乘加單元，給 sw/tinylm/ 用（docs/interfaces.md「M」）。CPU 的 fxmul 一次乘加要約 50 拍。
// 這裡只解位址；計算在 mat_mul（權重在 SDRAM）和 head_sum（資料由 CPU 丟進來）。
// 裡面的狀態不分 task，所以同時只能有一個 task 用。
//
// 數字除了註明 raw 的都是 FIXNUM，寫進來的值要在 −131072 到 131071 之間。
//   0x0020_0000 + 4i  寫  mat_mul 的輸入向量，i 是 0 到 255。讀完最後一列之前不能改
//   0xFF80            寫  矩陣在 SDRAM 的位址，raw，寫了就開始算
//                     讀  下一列的結果。還沒算完時 CPU 會等
//   0xFF84、0xFF88    寫  一列幾個權重 ÷ 4、幾列，raw
//   0xFFC0 + 4j       寫  head_sum 的 q，j 是 0 到 7      讀  第 j 格總和
//   0xFFE0、0xFFE4    寫  key 的第 0、1 個字，raw          讀 0xFFE0  內積
//   0xFFE8、0xFFEC    寫  比例、清除總和（寫什麼都可以）
//   0xFFF0、0xFFF4    寫  value 的第 0、1 個字，raw
module mac_unit (
    input  wire        clk,
    input  wire        reset,

    // CPU 匯流排
    input  wire        mac_we,
    input  wire        mac_re,          // 只有一拍
    input  wire [31:0] address,
    input  wire [31:0] write_data,
    output wire [31:0] readback,
    output wire        wait_request,

    // sdram_ctrl
    output wire        req,
    output wire [23:0] req_addr,
    input  wire        done,
    input  wire [31:0] rdata
);

    wire       sel_x    = address[21];
    wire       sel_mat  = ~sel_x & ~address[6];
    wire       sel_head = ~sel_x & address[6];
    wire [3:0] word     = address[5:2];

    wire [31:0] mat_readback;
    wire [31:0] dot;
    wire [31:0] sum;
    reg  [31:0] head_readback;
    reg         from_head;

    always @(posedge clk) begin
        if (mac_re) begin
            from_head     <= sel_head;
            head_readback <= word[3] ? dot : sum;
        end
    end

    // head_sum 給的是值，左移 3 位變成 FIXNUM
    assign readback = from_head ? {head_readback[28:0], 3'b000} : mat_readback;

    mat_mul u_mat_mul (
        .clk          (clk),
        .reset        (reset),
        .x_we         (mac_we & sel_x),
        .x_addr       (address[9:2]),
        .start_we     (mac_we & sel_mat & (word == 4'd0)),
        .quads_we     (mac_we & sel_mat & (word == 4'd1)),
        .rows_we      (mac_we & sel_mat & (word == 4'd2)),
        .write_data   (write_data),
        .result_re    (mac_re & sel_mat),
        .readback     (mat_readback),
        .wait_request (wait_request),
        .req          (req),
        .req_addr     (req_addr),
        .done         (done),
        .rdata        (rdata)
    );

    head_sum u_head_sum (
        .clk        (clk),
        .q_we       (mac_we & sel_head & ~word[3]),
        .index      (word[2:0]),
        .key_we     (mac_we & sel_head & (word[3:1] == 3'b100)),
        .scale_we   (mac_we & sel_head & (word == 4'd10)),
        .clear      (mac_we & sel_head & (word == 4'd11)),
        .value_we   (mac_we & sel_head & (word[3:1] == 3'b110)),
        .half       (word[0]),
        .write_data (write_data),
        .dot        (dot),
        .sum_out    (sum)
    );

endmodule
