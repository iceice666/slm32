`timescale 1ns/1ps

// ip/jtag_vjtag 的模擬替身。testbench 呼叫 set_ir、scan 當作電腦那一端。
module jtag_vjtag (
    output reg        tck,
    output reg        tdi,
    input  wire       tdo,
    output reg  [1:0] ir,
    output reg        cdr,
    output reg        sdr,
    output reg        udr
);

    parameter HALF = 20.7;      // TCK 24 MHz，USB-Blaster II 最快的速度
    localparam MAX_BITS = 8192;

    initial {tck, tdi, ir, cdr, sdr, udr} = 7'd0;

    task clock;
        begin
            #HALF tck = 1'b1;
            #HALF tck = 1'b0;
        end
    endtask

    task set_ir;
        input [1:0] value;
        begin
            // 真的 JTAG 要移兩次 IR（USER1、USER0）再移 virtual IR，至少約 40 個 TCK
            repeat (30) clock;
            ir = value;
            repeat (10) clock;
        end
    endtask

    // 移入 bits 個位元，最低位元先走；data_out 是同時移出來的。
    // 和板子上量到的一樣（Quartus 25.1）：資料前面會多 (7 - bits) mod 8 個 0，移出來的不受影響。
    task scan;
        input  integer          bits;
        input  [MAX_BITS-1:0]   data_in;
        output [MAX_BITS-1:0]   data_out;
        integer i, pad;
        begin
            pad = (7 - bits % 8) % 8;
            data_out = {MAX_BITS{1'b0}};
            cdr = 1'b1; clock; cdr = 1'b0;
            sdr = 1'b1;
            for (i = 0; i < bits + pad; i = i + 1) begin
                tdi = (i < pad) ? 1'b0 : data_in[i - pad];
                #1 if (i < bits) data_out[i] = tdo;
                clock;
            end
            sdr = 1'b0;
            clock;
            udr = 1'b1; clock; udr = 1'b0;
            repeat (4) clock;
        end
    endtask
endmodule
