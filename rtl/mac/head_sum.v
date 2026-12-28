// attention 一個 head 的乘加：8 個值一組，資料在主記憶體，由 CPU 一個字一個字丟進來。
// 一個字 4 個 byte，低位元組在前，存的是值 + 128（sw/tinylm/model.lisp 的 to-byte）。
//
//   分數：先寫 8 格 q。丟一個 key 的第 0 個字、第 1 個字，dot = Σ q × key
//   加權：先清除。每個 value 先寫比例，再丟兩個字，第 j 格總和 += 比例 × value 的第 j 個
//
// 寫進來後 3 拍就算好，比 CPU 的下一條指令快，所以讀的時候不用等。
module head_sum (
    input  wire        clk,

    input  wire        q_we,
    input  wire [2:0]  index,           // 第幾格 q；讀的時候是第幾格總和
    input  wire        scale_we,
    input  wire        clear,
    input  wire        key_we,
    input  wire        value_we,
    input  wire        half,            // 這個字是第 0 個還是第 1 個
    input  wire [31:0] write_data,

    output wire [31:0] dot,
    output wire [31:0] sum_out
);

    reg signed [17:0] q [0:7];
    reg signed [17:0] scale;

    // 第 1 拍：4 個 byte 和各自的乘數
    reg        s1_key, s1_value, s1_half;
    reg [31:0] bytes;
    // 第 2 拍：乘積
    reg        s2_key, s2_value, s2_half;
    wire [103:0] products;
    // 第 3 拍：總和
    reg signed [31:0] dot_sum;
    reg signed [31:0] sum [0:7];

    assign dot     = dot_sum;
    assign sum_out = sum[index];

    genvar j;
    generate
        for (j = 0; j < 4; j = j + 1) begin : lane
            wire signed [7:0]  value  = {~bytes[8*j+7], bytes[8*j +: 7]};       // 減 128
            wire signed [17:0] factor = s1_value ? scale : q[{s1_half, j[1:0]}];
            reg  signed [25:0] product;
            always @(posedge clk) product <= factor * value;
            assign products[26*j +: 26] = product;

            always @(posedge clk) begin
                if (clear) begin
                    sum[j]     <= 32'd0;
                    sum[j + 4] <= 32'd0;
                end else if (s2_value) begin
                    if (s2_half) sum[j + 4] <= sum[j + 4] + product;
                    else         sum[j]     <= sum[j] + product;
                end
            end
        end
    endgenerate

    wire signed [27:0] total = $signed(products[25:0])  + $signed(products[51:26])
                             + $signed(products[77:52]) + $signed(products[103:78]);

    always @(posedge clk) begin
        if (q_we)     q[index] <= write_data[20:3];
        if (scale_we) scale    <= write_data[20:3];

        s1_key   <= key_we;
        s1_value <= value_we;
        s1_half  <= half;
        bytes    <= write_data;
        s2_key   <= s1_key;
        s2_value <= s1_value;
        s2_half  <= s1_half;
        if (s2_key) dot_sum <= s2_half ? dot_sum + total : total;
    end

endmodule
