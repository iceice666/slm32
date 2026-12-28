// 從電腦經過 USB-Blaster（JTAG）讀寫 SDRAM。電腦那一端是 scripts/load_sdram.tcl。
// 不影響 CPU：CPU 照跑，載入器只在中間插進一個一個字的存取。
//
// 指令（ir）：
//   1 ADDR   移入 32 bit：從第幾個 32 位元字開始
//   2 WRITE  一直移入，每滿 32 bit 寫一個字，位址自動加 1
//   3 READ   一直移出，每 32 bit 一個字，位址自動加 1。換一段之前要重新給 ADDR
// 都是最低位元先走。
//
// 32 bit 在 JTAG 上最快也要 1 us 以上（TCK 最高 24 MHz），SDRAM 一次存取不到 0.7 us，所以不用 FIFO。
module sdram_loader (
    input  wire        clk,
    input  wire        reset,

    output reg         req,
    output reg         we,
    output reg  [23:0] addr,
    output reg  [31:0] wdata,
    input  wire        done,
    input  wire [31:0] rdata
);

    localparam [1:0] IR_ADDR = 2'd1, IR_WRITE = 2'd2, IR_READ = 2'd3;

    // ===== TCK 時脈域 =====
    wire       tck, tdi, cdr, sdr, udr;
    wire [1:0] ir;
    reg [31:0] shift    = 32'd0;
    reg [4:0]  count    = 5'd0;
    reg [23:0] addr_t   = 24'd0;
    reg [31:0] wdata_t  = 32'd0;
    // 每發生一次就反相，讓 clk 那一邊看得到
    reg        addr_tog = 1'b0;
    reg        wr_tog   = 1'b0;
    reg        rd_tog   = 1'b0;

    reg [31:0] rbuf;        // clk 時脈域；READ 取走時已經穩定很久了

    jtag_vjtag u_vjtag (
        .tck (tck), .tdi (tdi), .tdo (shift[0]), .ir (ir),
        .cdr (cdr), .sdr (sdr), .udr (udr)
    );

    wire [31:0] shifted = {tdi, shift[31:1]};

    always @(posedge tck) begin
        if (cdr) begin
            count <= 5'd0;
            if (ir == IR_READ) begin
                shift  <= rbuf;
                rd_tog <= ~rd_tog;
            end
        end else if (sdr) begin
            shift <= shifted;
            count <= count + 5'd1;
            if (count == 5'd31) begin
                if (ir == IR_WRITE) begin
                    wdata_t <= shifted;
                    wr_tog  <= ~wr_tog;
                end
                if (ir == IR_READ) begin
                    shift  <= rbuf;
                    rd_tog <= ~rd_tog;
                end
            end
        end else if (udr && ir == IR_ADDR) begin
            addr_t   <= shift[23:0];
            addr_tog <= ~addr_tog;
        end
    end

    // ===== clk 時脈域 =====
    reg [2:0] addr_sync = 3'd0, wr_sync = 3'd0, rd_sync = 3'd0;
    always @(posedge clk) begin
        addr_sync <= {addr_sync[1:0], addr_tog};
        wr_sync   <= {wr_sync[1:0], wr_tog};
        rd_sync   <= {rd_sync[1:0], rd_tog};
    end
    wire addr_event = addr_sync[2] ^ addr_sync[1];
    wire wr_event   = wr_sync[2] ^ wr_sync[1];
    wire rd_event   = rd_sync[2] ^ rd_sync[1];

    always @(posedge clk) begin
        if (reset) begin
            req <= 1'b0;
            we  <= 1'b0;
        end else if (addr_event) begin      // 先把第一個字讀好，等 READ 來拿
            addr <= addr_t;
            we   <= 1'b0;
            req  <= 1'b1;
        end else if (rd_event) begin
            addr <= addr + 24'd1;
            we   <= 1'b0;
            req  <= 1'b1;
        end else if (wr_event) begin
            wdata <= wdata_t;
            we    <= 1'b1;
            req   <= 1'b1;
        end else if (req & done) begin
            req <= 1'b0;
            if (we) addr <= addr + 24'd1;
            else    rbuf <= rdata;
        end
    end

endmodule
