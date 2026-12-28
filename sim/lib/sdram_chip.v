`timescale 1ns/1ps

// DE10-Lite 上的 SDRAM 晶片（IS42S16320，-7，64 MB）的行為模型，會檢查時序；違反就印 SDRAM ERROR。
// 只做控制器用到的：burst 長度 2、CAS latency 2、自動 precharge。
//
// 完整的 32M 格太大，所以只留 1M 格，另外記每一格現在是哪個 row。
// 兩個不同的 row 撞到同一格時報錯，不會悄悄讀到別人的資料。
module sdram_chip (
    input  wire        clk,
    input  wire        cke,
    input  wire        cs_n,
    input  wire        ras_n,
    input  wire        cas_n,
    input  wire        we_n,
    input  wire [1:0]  dqm,
    input  wire [1:0]  ba,
    input  wire [12:0] addr,
    inout  wire [15:0] dq
);

    localparam T_RCD = 20.0, T_RP = 20.0, T_RAS = 45.0, T_RC = 67.5, T_WR = 15.0;
    localparam T_AC = 6.0, T_OH = 2.5, T_BOOT = 100_000.0;
    localparam T_REFRESH = 7812.5 + 1000.0;     // 平均 7.8 us，允許被一次讀寫延後

    integer errors    = 0;
    integer refreshes = 0;
    integer reads     = 0;
    integer writes    = 0;

    reg [15:0] mem [0:1048575];
    reg [4:0]  tag [0:1048575];
    reg        used [0:1048575];

    reg        open [0:3];
    reg [12:0] row  [0:3];
    realtime   active_at [0:3];
    realtime   ready_at  [0:3];     // precharge 完成的時間
    realtime   refresh_at;          // 上一次 refresh
    integer    init_refreshes = 0;
    reg        precharged = 0;
    reg        mode_set   = 0;

    // burst
    reg        rd_1 = 0, rd_2 = 0, wr_2 = 0;    // 還有哪幾格要送、要收
    reg [1:0]  b_ba;
    reg [12:0] b_row;
    reg [9:0]  b_col;
    reg [15:0] out;
    reg        out_en = 0;
    assign dq = out_en ? out : 16'bz;

    integer i;
    initial begin
        refresh_at = 0;
        for (i = 0; i < 4; i = i + 1) begin
            open[i] = 0; active_at[i] = 0; ready_at[i] = 0;
        end
        for (i = 0; i < 1048576; i = i + 1) used[i] = 0;
    end

    task fail;
        input [8*40-1:0] what;
        begin
            errors = errors + 1;
            if (errors <= 10) $display("SDRAM ERROR at %0t: %0s", $realtime, what);
        end
    endtask

    function [19:0] slot;
        input [1:0]  c_ba;
        input [12:0] c_row;
        input [9:0]  c_col;
        reg   [7:0]  r;
        begin
            r    = c_row[7:0] ^ (c_row[12:8] * 8'd37);
            slot = {c_ba, r, c_col};
        end
    endfunction

    task put;
        input [1:0]  c_ba;
        input [12:0] c_row;
        input [9:0]  c_col;
        input [15:0] value;
        reg   [19:0] a;
        begin
            a = slot(c_ba, c_row, c_col);
            if (used[a] && tag[a] !== c_row[12:8]) fail("two rows share one model cell");
            used[a] = 1; tag[a] = c_row[12:8]; mem[a] = value;
        end
    endtask

    // testbench 直接放資料：第 k 個 32 位元字
    task poke;
        input [23:0] k;
        input [31:0] value;
        begin
            put(k[10:9], k[23:11], {k[8:0], 1'b0}, value[15:0]);
            put(k[10:9], k[23:11], {k[8:0], 1'b1}, value[31:16]);
        end
    endtask

    task drive;
        input [9:0] col;
        reg [19:0] a;
        begin
            a = slot(b_ba, b_row, col);
            out_en <= #(T_AC) 1'b1;
            out    <= #(T_AC) (used[a] && tag[a] === b_row[12:8]) ? mem[a] : 16'hxxxx;
        end
    endtask

    always @(posedge clk) begin
        if (cke !== 1'b1) fail("CKE is not 1");

        // 資料在下一個時脈邊緣後 T_OH 就不保證了
        if (out_en) out <= #(T_OH) 16'hxxxx;
        if (rd_2) begin rd_2 = 0; drive(b_col ^ 10'd1); end
        else if (out_en) out_en <= #(T_OH) 1'b0;
        if (rd_1) begin rd_1 = 0; rd_2 = 1; drive(b_col); end

        if (wr_2) begin
            wr_2 = 0;
            if (dqm !== 2'b00) fail("DQM masks a write");
            if (^dq === 1'bx) fail("DQ is not driven in a write");
            put(b_ba, b_row, b_col ^ 10'd1, dq);
        end

        if (mode_set && $realtime - refresh_at > T_REFRESH) begin
            fail("refresh is late");
            refresh_at = $realtime;
        end

        casez ({cs_n, ras_n, cas_n, we_n})
            4'b1???, 4'b0111: ;     // 沒有命令
            4'b0011: begin          // ACTIVE
                if (!mode_set) fail("ACTIVE before the mode is set");
                if (open[ba]) fail("ACTIVE on an open bank");
                if ($realtime < ready_at[ba]) fail("tRP");
                if ($realtime - refresh_at < T_RC) fail("tRC after refresh");
                if ($realtime - active_at[ba] < T_RC) fail("tRC");
                open[ba] = 1; row[ba] = addr; active_at[ba] = $realtime;
            end
            4'b0101, 4'b0100: begin // READ、WRITE
                if (!open[ba]) fail("READ or WRITE on a closed bank");
                if ($realtime - active_at[ba] < T_RCD) fail("tRCD");
                if (addr[10] !== 1'b1) fail("only auto precharge is modelled");
                if (dqm !== 2'b00) fail("DQM is not 0");
                b_ba = ba; b_row = row[ba]; b_col = addr[9:0];
                open[ba] = 0;
                if (we_n) begin
                    reads = reads + 1; rd_1 = 1;
                    ready_at[ba] = $realtime + 80.0 + T_RP;
                end else begin
                    writes = writes + 1; wr_2 = 1;
                    if (^dq === 1'bx) fail("DQ is not driven in a write");
                    put(ba, row[ba], addr[9:0], dq);
                    ready_at[ba] = $realtime + 40.0 + T_WR + T_RP;
                end
            end
            4'b0010: begin          // PRECHARGE
                if ($realtime < T_BOOT) fail("command before the boot wait is over");
                if (addr[10] !== 1'b1) fail("only precharge all is modelled");
                for (i = 0; i < 4; i = i + 1) begin
                    if (open[i] && $realtime - active_at[i] < T_RAS) fail("tRAS");
                    open[i] = 0; ready_at[i] = $realtime + T_RP;
                end
                precharged = 1;
            end
            4'b0001: begin          // REFRESH
                if (!precharged) fail("REFRESH before precharge");
                for (i = 0; i < 4; i = i + 1) begin
                    if (open[i]) fail("REFRESH with an open bank");
                    if ($realtime < ready_at[i]) fail("tRP before refresh");
                end
                if (refreshes > 0 && $realtime - refresh_at < T_RC) fail("tRC between refreshes");
                refreshes = refreshes + 1; init_refreshes = init_refreshes + 1; refresh_at = $realtime;
            end
            4'b0000: begin          // MODE
                if (init_refreshes < 2) fail("mode set before two refreshes");
                if ($realtime - refresh_at < T_RC) fail("tRC before mode set");
                if ({ba, addr} !== 15'b00_000_0_00_010_0_001) fail("mode is not CL 2, burst 2");
                mode_set = 1;
            end
            default: fail("unknown command");
        endcase
    end
endmodule
