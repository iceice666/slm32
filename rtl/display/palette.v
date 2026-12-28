// 固定的 16 色，和模擬器（tools/emu/src/output.rs）、docs/emulator.md 的色表一樣。
// 非 active 區域輸出黑色。
module palette (
    input  wire [3:0]  idx,
    input  wire        active,
    output reg  [11:0] rgb
);

    always @(*) begin
        if (!active) begin
            rgb = 12'h000;
        end
        else begin
            case (idx)
                4'd0:  rgb = 12'h000; // 黑
                4'd1:  rgb = 12'h00A; // 深藍
                4'd2:  rgb = 12'h0A0; // 深綠
                4'd3:  rgb = 12'h0AA; // 深青
                4'd4:  rgb = 12'hA00; // 深紅
                4'd5:  rgb = 12'hA0A; // 深紫
                4'd6:  rgb = 12'hA50; // 棕
                4'd7:  rgb = 12'hAAA; // 淺灰
                4'd8:  rgb = 12'h555; // 深灰
                4'd9:  rgb = 12'h55F; // 藍
                4'd10: rgb = 12'h5F5; // 綠
                4'd11: rgb = 12'h5FF; // 青
                4'd12: rgb = 12'hF55; // 紅
                4'd13: rgb = 12'hF5F; // 洋紅
                4'd14: rgb = 12'hFF5; // 黃
                4'd15: rgb = 12'hFFF; // 白
            endcase
        end
    end

endmodule
