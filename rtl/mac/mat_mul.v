// 矩陣乘法：自己從 SDRAM 讀 int8 的權重，和輸入向量逐項相乘、加起來。
// 輸入向量 256 格，每格 18 位元有號數。只有一個乘法器，因為 SDRAM 給得沒有更快。
//
// 矩陣的一列：一個字的位移，然後每個字 4 個 int8，低位元組在前。結果 = (Σ weight × 輸入) >> 位移。
// 算完一列就放著等人讀，同時先算下一列。全部讀完之後再讀，不會等，資料沒有意義。
module mat_mul (
    input  wire        clk,
    input  wire        reset,

    input  wire        x_we,
    input  wire [7:0]  x_addr,
    input  wire        start_we,        // 寫了就開始；算到一半再寫，就丟掉舊的重來
    input  wire        quads_we,        // 一列幾個 weight ÷ 4，1 到 63
    input  wire        rows_we,         // 幾列，1 到 1023
    input  wire [31:0] write_data,

    input  wire        result_re,       // 只有一拍
    output wire [31:0] readback,
    output wire        wait_request,

    // sdram_ctrl
    output reg         req,
    output reg  [23:0] req_addr,
    input  wire        done,
    input  wire [31:0] rdata
);

    localparam [1:0]
        S_IDLE  = 2'd0,
        S_START = 2'd1,     // 開始一列。上一個矩陣留下的請求要先等它結束
        S_FETCH = 2'd2,
        S_SUM   = 2'd3;     // 字都到了，等最後幾個乘完，再等 CPU 拿走上一列

    reg [1:0]  state;
    reg [5:0]  quads;           // 一列幾個 weight ÷ 4
    reg [9:0]  rows;
    reg [9:0]  rows_left;
    reg [5:0]  words_left;      // 這一列還有幾個字的 weight 沒讀完
    reg        want_shift;      // 下一個字是位移
    reg [4:0]  shift;

    // ===== 乘加：x 和 weight → 乘積 → 總和，一拍一個 =====
    // sdram_ctrl 兩個字至少隔 7 拍，4 個 weight 只要 4 拍，不會來不及
    // 要指定放 M9K：讓 Quartus 自己選，它會用掉 4,608 個暫存器
    (* ramstyle = "M9K, no_rw_check" *) reg signed [17:0] x [0:255];
    reg [7:0]         x_index;
    reg [31:0]        lanes;            // 最低的位元組是下一個 weight
    reg [2:0]         lanes_left;
    reg signed [17:0] x_now;
    reg signed [7:0]  weight;
    reg signed [25:0] product;
    reg signed [31:0] sum;
    reg               operands_valid, product_valid;

    always @(posedge clk) begin
        if (x_we) x[x_addr] <= write_data[20:3];
        x_now <= x[x_index];
    end

    // ===== 結果：放一列，CPU 還沒來拿時先算下一列 =====
    reg [28:0] result;
    reg        result_valid;
    reg        reading;

    assign readback     = {result, 3'b000};
    assign wait_request = reading & ~result_valid & (state != S_IDLE);

    wire        summed  = (lanes_left == 3'd0) & ~operands_valid & ~product_valid;
    wire [31:0] shifted = sum >>> shift;

    always @(posedge clk) begin
        if (reset) begin
            state          <= S_IDLE;
            req            <= 1'b0;
            lanes_left     <= 3'd0;
            operands_valid <= 1'b0;
            product_valid  <= 1'b0;
            result_valid   <= 1'b0;
            reading        <= 1'b0;
        end else begin
            weight         <= lanes[7:0];
            operands_valid <= (lanes_left != 3'd0);
            product        <= x_now * weight;
            product_valid  <= operands_valid;
            if (product_valid) sum <= sum + product;
            if (lanes_left != 3'd0) begin
                lanes      <= lanes >> 8;
                lanes_left <= lanes_left - 3'd1;
                x_index    <= x_index + 8'd1;
            end

            if (result_re)
                reading <= 1'b1;
            else if (~wait_request) begin
                reading <= 1'b0;
                if (reading) result_valid <= 1'b0;
            end

            case (state)
                S_START: begin
                    sum        <= 32'd0;
                    x_index    <= 8'd0;
                    words_left <= quads;
                    want_shift <= 1'b1;
                    if (~req) begin
                        req   <= 1'b1;
                        state <= S_FETCH;
                    end else if (done)
                        req <= 1'b0;
                end

                S_FETCH: if (done) begin
                    req_addr   <= req_addr + 24'd1;     // req 不放，直接要下一個字
                    want_shift <= 1'b0;
                    if (want_shift)
                        shift <= rdata[4:0];
                    else begin
                        lanes      <= rdata;
                        lanes_left <= 3'd4;
                        words_left <= words_left - 6'd1;
                        if (words_left == 6'd1) begin
                            req   <= 1'b0;
                            state <= S_SUM;
                        end
                    end
                end

                S_SUM: if (summed & ~result_valid) begin
                    result       <= shifted[28:0];
                    result_valid <= 1'b1;
                    rows_left    <= rows_left - 10'd1;
                    state        <= (rows_left == 10'd1) ? S_IDLE : S_START;
                end

                default: ;
            endcase

            if (quads_we) quads <= write_data[5:0];
            if (rows_we)  rows  <= write_data[9:0];
            if (start_we) begin
                req_addr       <= write_data[25:2];
                rows_left      <= rows;
                state          <= S_START;
                lanes_left     <= 3'd0;
                operands_valid <= 1'b0;
                product_valid  <= 1'b0;
                result_valid   <= 1'b0;
            end
        end
    end

endmodule
