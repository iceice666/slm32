// SDRAM 控制器：一次讀或寫一個 32 位元的字（晶片上連續兩格 16 位元，低位址放低 16 位元）。
// Quartus 25.1 拿掉了 Intel 的 SDRAM Controller IP，所以自己寫。
//
// 和 CPU 同一個 25 MHz，一個時脈 40 ns，比晶片的 tRCD、tRP（20 ns）長，大部分命令之間不用多等。
// DRAM_CLK 是 clk 的反相：我們在 clk 上升緣換命令，晶片在半個時脈後取樣；
// 晶片送出的資料也在 clk 上升緣前就穩定了。兩個方向都有約 20 ns，不用調相位。
//
// req 拉到看見 done 為止；done 那一拍 rdata 有效。done 的下一拍 req 還是 1，就是要下一個字。
module sdram_ctrl #(
    parameter BOOT_CLOCKS    = 5000,    // 上電後等 200 us
    parameter REFRESH_CLOCKS = 190      // 每 7.6 us refresh 一次（規定平均 7.8 us 以內）
) (
    input  wire        clk,
    input  wire        reset,

    input  wire        cpu_req,         // 只讀
    input  wire [23:0] cpu_addr,        // 32 位元字的編號
    output reg         cpu_done,

    input  wire        mac_req,         // 只讀。最後才輪到它，CPU 最多多等一個字
    input  wire [23:0] mac_addr,
    output reg         mac_done,

    input  wire        ldr_req,         // 載入器：優先，它一次只要一個字，不會佔住
    input  wire        ldr_we,
    input  wire [23:0] ldr_addr,
    input  wire [31:0] ldr_wdata,
    output reg         ldr_done,

    output reg  [31:0] rdata,

    output wire        dram_clk,
    output wire        dram_cke,
    output wire        dram_cs_n,
    output wire        dram_ras_n,
    output wire        dram_cas_n,
    output wire        dram_we_n,
    output reg  [1:0]  dram_dqm,
    output reg  [1:0]  dram_ba,
    output reg  [12:0] dram_addr,
    inout  wire [15:0] dram_dq
);

    // {cs_n, ras_n, cas_n, we_n}
    localparam [3:0]
        CMD_NOP       = 4'b0111,
        CMD_ACTIVE    = 4'b0011,
        CMD_READ      = 4'b0101,
        CMD_WRITE     = 4'b0100,
        CMD_PRECHARGE = 4'b0010,
        CMD_REFRESH   = 4'b0001,
        CMD_MODE      = 4'b0000;

    // burst 長度 2、循序、CAS latency 2
    localparam [12:0] MODE = 13'b000_0_00_010_0_001;

    localparam [3:0]
        S_BOOT    = 4'd0,
        S_INIT    = 4'd1,
        S_WAIT    = 4'd2,
        S_IDLE    = 4'd3,
        S_COLUMN  = 4'd4,
        S_WRITE_H = 4'd5,
        S_WRITE_E = 4'd6,
        S_READ_1  = 4'd7,
        S_READ_2  = 4'd8,
        S_READ_L  = 4'd9,
        S_READ_H  = 4'd10,
        S_DONE    = 4'd11;

    reg [3:0]  state;
    reg [3:0]  cmd = CMD_NOP;       // PLL 還沒鎖定時也不能送出別的命令
    reg [12:0] boot_count;
    reg [3:0]  init_step;
    reg [1:0]  wait_count;
    reg [7:0]  refresh_count;
    reg        refresh_due;
    reg        init_done;

    reg        for_loader;
    reg        for_mac;
    reg        we;
    reg [23:0] addr;
    reg [31:0] wdata;

    reg [15:0] dq_in;
    reg [15:0] dq_out;
    reg        dq_oe;

    assign dram_clk = ~clk;
    assign dram_cke = 1'b1;
    assign {dram_cs_n, dram_ras_n, dram_cas_n, dram_we_n} = cmd;
    assign dram_dq = dq_oe ? dq_out : 16'bz;

    always @(posedge clk) dq_in <= dram_dq;

    // 字編號 = {row 13, bank 2, column 的高 9 bit}，column 最低 1 bit 是低、高 16 位元。
    // bank 放中間，連續讀的時候每 2 KB 換一個 bank。
    wire [23:0] next_addr = ldr_req ? ldr_addr : cpu_req ? cpu_addr : mac_addr;

    always @(posedge clk) begin
        if (reset) begin
            state         <= S_BOOT;
            cmd           <= CMD_NOP;
            boot_count    <= 13'd0;
            init_step     <= 4'd0;
            wait_count    <= 2'd0;
            refresh_count <= 8'd0;
            refresh_due   <= 1'b0;
            init_done     <= 1'b0;
            cpu_done      <= 1'b0;
            mac_done      <= 1'b0;
            ldr_done      <= 1'b0;
            for_loader    <= 1'b0;
            for_mac       <= 1'b0;
            we            <= 1'b0;
            dq_oe         <= 1'b0;
            dram_dqm      <= 2'b11;
            dram_ba       <= 2'd0;
            dram_addr     <= 13'd0;
        end else begin
            cmd      <= CMD_NOP;
            cpu_done <= 1'b0;
            mac_done <= 1'b0;
            ldr_done <= 1'b0;

            if (refresh_count == REFRESH_CLOCKS - 1) begin
                refresh_count <= 8'd0;
                refresh_due   <= 1'b1;
            end else
                refresh_count <= refresh_count + 8'd1;

            case (state)
                S_BOOT: begin
                    boot_count <= boot_count + 13'd1;
                    if (boot_count == BOOT_CLOCKS - 1) state <= S_INIT;
                end

                // 0：precharge 全部；1–8：refresh 8 次；9：設定 mode；10：好了
                S_INIT: begin
                    init_step  <= init_step + 4'd1;
                    wait_count <= 2'd3;
                    state      <= S_WAIT;
                    if (init_step == 4'd0) begin
                        cmd       <= CMD_PRECHARGE;
                        dram_addr <= 13'h0400;          // A10 = 1：全部的 bank
                    end else if (init_step <= 4'd8)
                        cmd       <= CMD_REFRESH;
                    else if (init_step == 4'd9) begin
                        cmd       <= CMD_MODE;
                        dram_ba   <= 2'd0;
                        dram_addr <= MODE;
                    end else begin
                        init_done <= 1'b1;
                        dram_dqm  <= 2'b00;
                    end
                end

                // refresh 之後要等 tRC（67.5 ns）
                S_WAIT: begin
                    wait_count <= wait_count - 2'd1;
                    if (wait_count == 2'd1) state <= init_done ? S_IDLE : S_INIT;
                end

                S_IDLE: begin
                    if (refresh_due) begin
                        refresh_due <= 1'b0;
                        cmd         <= CMD_REFRESH;     // 每次讀寫都自動 precharge，bank 一定是關的
                        wait_count  <= 2'd3;
                        state       <= S_WAIT;
                    end else if (ldr_req | cpu_req | mac_req) begin
                        for_loader <= ldr_req;
                        for_mac    <= ~ldr_req & ~cpu_req;
                        we         <= ldr_req & ldr_we;
                        addr       <= next_addr;
                        wdata      <= ldr_wdata;
                        cmd        <= CMD_ACTIVE;
                        dram_ba    <= next_addr[10:9];
                        dram_addr  <= next_addr[23:11];
                        state      <= S_COLUMN;
                    end
                end

                S_COLUMN: begin
                    cmd       <= we ? CMD_WRITE : CMD_READ;
                    dram_addr <= {3'b001, addr[8:0], 1'b0};     // A10 = 1：做完自動 precharge
                    dq_out    <= wdata[15:0];
                    dq_oe     <= we;
                    state     <= we ? S_WRITE_H : S_READ_1;
                end

                S_WRITE_H: begin
                    dq_out <= wdata[31:16];
                    state  <= S_WRITE_E;
                end

                S_WRITE_E: begin
                    dq_oe    <= 1'b0;
                    ldr_done <= 1'b1;
                    state    <= S_DONE;
                end

                S_READ_1: state <= S_READ_2;
                S_READ_2: state <= S_READ_L;

                S_READ_L: begin
                    rdata[15:0] <= dq_in;
                    state       <= S_READ_H;
                end

                S_READ_H: begin
                    rdata[31:16] <= dq_in;
                    cpu_done     <= ~for_loader & ~for_mac;
                    mac_done     <= for_mac;
                    ldr_done     <= for_loader;
                    state        <= S_DONE;
                end

                // 多等一拍，讓對方看到 done，放掉 req 或換下一個位址
                S_DONE: state <= S_IDLE;

                default: state <= S_BOOT;
            endcase
        end
    end

endmodule
