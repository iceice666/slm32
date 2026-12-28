// CPU 讀 SDRAM：收到讀取請求就拉著「等一下」，直到資料準備好（docs/interfaces.md S1、S2）。
module sdram_bridge (
    input  wire        clk,
    input  wire        reset,

    // CPU 匯流排
    input  wire        sdram_re,        // 只有一拍
    input  wire [31:0] address,
    output reg  [31:0] readback,
    output wire        wait_request,

    // sdram_ctrl
    output wire        req,
    output reg  [23:0] req_addr,
    input  wire        done,
    input  wire [31:0] rdata
);

    reg busy;

    assign req          = busy;
    assign wait_request = busy;

    always @(posedge clk) begin
        if (reset)
            busy <= 1'b0;
        else if (sdram_re) begin
            busy     <= 1'b1;
            req_addr <= address[25:2];
        end else if (done)
            busy <= 1'b0;

        // 記一份：載入器之後的讀取會蓋掉 rdata
        if (busy & done) readback <= rdata;
    end

endmodule
