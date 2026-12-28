; OS 測試共用的小函式，lib.lisp 有對應的 extern。
; 所有 task 共用這裡的變數；一個格子只讓一個 task 寫，所以不用鎖。

; (sget i)、(sset! i v)：共用的 32 格，初始都是 0
test.sget:
        pushraw test.shared
        ldarg 0
        fixraw
        pushraw 2
        rshl
        radd
        load_32
        ret

test.sset:
        pushraw test.shared
        ldarg 0
        fixraw
        pushraw 2
        rshl
        radd
        ldarg 1
        store_32
        pushnil
        ret

; (irq-off)、(irq-on)：改 IE。IE 全機只有一個，關掉之後對每個 task 都有效
test.irq_off:
        pushraw 0
        wrreg status
        pushnil
        ret

test.irq_on:
        pushraw 1
        wrreg status
        pushnil
        ret

; (ticks)：OS 數到第幾次 vblank。ticks 是 os.lisp 的第一個全域變數（check.py 會檢查）
test.ticks:
        pushraw os.globals
        load_32
        ret

; (mark id)：在紀錄後面加一筆，滿 64 筆就不再加
test.mark:
        load_abs test.count
        dup
        pushraw 64
        rult
        brnil test.mark.full
        dup
        pushraw 2
        rshl
        pushraw test.log
        radd
        ldarg 0
        store_32
        pushraw 1
        radd
        store_abs test.count
        pushnil
        ret
test.mark.full:
        pushnil
        ret

; (mark-switch id)：上一筆不是自己才加，所以紀錄就是 task 輪流的順序。
; 比較和寫入之間不能被切走，所以先關中斷；回去時中斷一定是開的
test.mark_switch:
        pushraw 0
        wrreg status
        load_abs test.last
        ldarg 0
        eq
        brtrue test.mark_switch.done
        ldarg 0
        store_abs test.last
        ldarg 0
        call test.mark, 1
        drop
test.mark_switch.done:
        pushraw 1
        wrreg status
        pushnil
        ret

; (log-count)、(log-ref i)
test.log_count:
        load_abs test.count
        rawfix
        ret

test.log_ref:
        pushraw test.log
        ldarg 0
        fixraw
        pushraw 2
        rshl
        radd
        load_32
        ret

; (stack-check seed n)：推 n 個不同的 32 位元字，再一個一個拿出來比。
; 中間被切走時，stack 和 CPU 裡的 TOS cache 都要原樣回來。全對回傳 #t
test.stack_check:
        enter 3                     ; local 0 = 目前的字，1 = 還剩幾個，2 = 每次加多少
        ldarg 0
        fixraw
        stlocal 0
        ldarg 1
        stlocal 1
        pushraw 0x9E37
        pushraw 16
        rshl
        pushraw 0x79B1
        ror
        stlocal 2
test.stack_check.push:
        ldlocal 0                   ; 留在 stack 上
        ldlocal 0
        ldlocal 2
        radd
        stlocal 0
        ldlocal 1
        pushi 1
        fxsub
        dup
        stlocal 1
        pushi 0
        fxeq
        brnil test.stack_check.push
        ldarg 1
        stlocal 1
test.stack_check.pop:
        ldlocal 0
        ldlocal 2
        rsub
        stlocal 0
        ldlocal 0
        req
        brnil test.stack_check.bad
        ldlocal 1
        pushi 1
        fxsub
        dup
        stlocal 1
        pushi 0
        fxeq
        brnil test.stack_check.pop
        pusht
        ret
test.stack_check.bad:
        pushnil
        ret

; SDRAM 的第 k 個字在 0x0400_0000 + 4 × k

; (sdram-check word n)：從第 word 個字開始的 n 個字，是不是都等於由位址 a 算出來的
; a ^ (a << 16) ^ 0x9E37_0000。高低 16 位元放反、少一條位址線都會不一樣。
test.sdram_check:
        ldarg 0
        fixraw
        pushraw 2
        rshl
        pushraw 0x0400
        pushraw 16
        rshl
        radd                        ; a
        dup
        ldarg 1
        fixraw
        pushraw 2
        rshl
        radd
        swap                        ; end a
test.sdram_check.loop:
        dup
        pushraw 16
        rshl
        pick 1
        rxor
        pushraw 0x9E37
        pushraw 16
        rshl
        rxor                        ; end a want
        pick 1
        load_32
        req
        brnil test.sdram_check.bad
        pushraw 4
        radd
        dup
        pick 2
        req
        brnil test.sdram_check.loop
        drop
        drop
        pusht
        ret
test.sdram_check.bad:
        drop
        drop
        pushnil
        ret

; (fb-from-sdram! word)：從第 word 個字開始的 2,400 個字，整張搬到目前 task 的背面。
; 一圈搬 4 個字，每個字 8 條指令。
test.fb_from_sdram:
        ldarg 0
        fixraw
        pushraw 2
        rshl
        pushraw 0x0400
        pushraw 16
        rshl
        radd                        ; src
        dup
        pushraw 0x2580              ; 2400 × 4
        radd
        swap                        ; end src
        pushraw 16
        pushraw 16
        rshl                        ; end src 0x0010_0000
        pick 1
        rsub                        ; end src delta（dst = src + delta）
        swap                        ; end delta src
test.fb_from_sdram.loop:
        dup
        pick 2
        radd
        pick 1
        load_32
        store_32
        pushraw 4
        radd
        dup
        pick 2
        radd
        pick 1
        load_32
        store_32
        pushraw 4
        radd
        dup
        pick 2
        radd
        pick 1
        load_32
        store_32
        pushraw 4
        radd
        dup
        pick 2
        radd
        pick 1
        load_32
        store_32
        pushraw 4
        radd
        dup
        pick 3
        req
        brnil test.fb_from_sdram.loop
        drop
        drop
        drop
        pushnil
        ret

; (movie-frames)：SDRAM 裡有動畫（開頭是 "SMOV"）就回傳幾張，沒有就是 0
test.movie_frames:
        pushraw 0x0400
        pushraw 16
        rshl
        load_32
        pushraw 0x564F
        pushraw 16
        rshl
        pushraw 0x4D53
        ror
        req
        brnil test.movie_frames.none
        pushraw 0x0400
        pushraw 16
        rshl
        pushraw 4
        ror
        load_32
        rawfix
        ret
test.movie_frames.none:
        pushi 0
        ret

; (finish code)：顯示結果並停機，只有 task 0 呼叫。
; code 是 0：七段 PASS，LED 全亮，stack 最上面是 0x600D
; 其他：    七段 FAIL 加兩位十六進位的 code，stack 最上面是 0xBA00 + code
test.finish:
        pushraw 0
        wrreg status
        ldarg 0
        pushi 0
        eq
        brnil test.finish.fail
        pushraw 0x8C                ; P
        store_abs 0xFF24
        pushraw 0x88                ; A
        store_abs 0xFF20
        pushraw 0x92                ; S
        store_abs 0xFF1C
        pushraw 0x92                ; S
        store_abs 0xFF18
        pushraw 0x1FF
        store_abs 0xFF08
        pushraw 1
        pushraw 16
        rshl
        wrreg sp                    ; 停機時模擬器從 0x10000 印到 SP，別的 task 中間有沒用過的記憶體
        pushraw 0x600D
        halt
test.finish.fail:
        pushraw 0x8E                ; F
        store_abs 0xFF24
        pushraw 0x88                ; A
        store_abs 0xFF20
        pushraw 0xF9                ; I
        store_abs 0xFF1C
        pushraw 0xC7                ; L
        store_abs 0xFF18
        ldarg 0
        fixraw
        pushraw 4
        rshr
        call test.hex_digit, 1
        store_abs 0xFF14
        ldarg 0
        fixraw
        call test.hex_digit, 1
        store_abs 0xFF10
        pushraw 0xBA00
        ldarg 0
        fixraw
        ror
        store_abs test.verdict
        pushraw 1
        pushraw 16
        rshl
        wrreg sp
        load_abs test.verdict
        halt
test.verdict:
        .word 0

; 什麼都不做的 task
test.idle:
        pushi 0
        trap user
        drop                        ; yield 留下的 #nil
        jmp test.idle

; 參數和回傳值都是 raw：低 4 bit 的七段碼
test.hex_digit:
        ldarg 0
        pushraw 15
        rand
        pushraw 2
        rshl
        pushraw rt.hex7seg
        radd
        load_32
        ret

test.shared:
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
test.last:
        .word -8                    ; FIXNUM -1：還沒有人
test.count:
        .word 0
test.log:
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
        .word 0, 0, 0, 0, 0, 0, 0, 0
