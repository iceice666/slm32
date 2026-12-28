; (decode addr)：把 SDRAM 裡 addr 開始的一張畫進目前 task 的背面，回傳下一張的位址。
; 格式見 scripts/make_badapple.py。背面要是上上張的內容。
; 資料壞掉、會寫到畫面外面時停下來，回傳 0：畫面外面可能是主記憶體。
; local 0 = 讀到哪裡，local 1 = 畫到哪裡（都是 raw 位址）。不配置記憶體，不會碰到 GC。
badapple.decode:
        enter 2
        ldarg 0
        fixraw
        stlocal 0
        pushraw 16
        pushraw 16
        rshl
        stlocal 1                   ; 0x0010_0000
badapple.decode.run:
        ldlocal 0
        load_32                     ; ctrl
        ldlocal 0
        pushraw 4
        radd
        stlocal 0
        dup
        pushraw 0
        req
        brtrue badapple.decode.end
        dup
        pushraw 16
        rshr
        ldlocal 1
        radd
        stlocal 1                   ; 跳過沒變的字
        dup
        pushraw 0x7FFF
        rand
        pushraw 2
        rshl                        ; ctrl bytes
        ; dst + bytes 超過 0x0010_2580 就是資料壞了
        pushraw 16
        pushraw 16
        rshl
        pushraw 0x2580
        ror
        ldlocal 1
        pick 2
        radd
        rult
        brtrue badapple.decode.bad
        swap
        pushraw 0x8000
        rand
        pushraw 0
        req
        brnil badapple.decode.fill

        ; 照抄：一個字 8 條指令加 4 條判斷
        ldlocal 0
        dup
        pick 2
        radd
        swap                        ; bytes end src
        ldlocal 1
        pick 1
        rsub                        ; dst − src
        swap                        ; bytes end delta src
badapple.decode.copy:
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
        brnil badapple.decode.copy
        stlocal 0
        drop
        drop                        ; bytes
        ldlocal 1
        radd
        stlocal 1
        jmp badapple.decode.run

badapple.decode.fill:
        ldlocal 0
        load_32
        ldlocal 0
        pushraw 4
        radd
        stlocal 0                   ; bytes word
        swap
        ldlocal 1
        radd                        ; word end
        ldlocal 1                   ; word end dst
badapple.decode.fill.loop:
        dup
        pick 3
        store_32
        pushraw 4
        radd
        dup
        pick 2
        req
        brnil badapple.decode.fill.loop
        stlocal 1
        drop
        drop
        jmp badapple.decode.run

badapple.decode.end:
        drop
        ldlocal 0
        rawfix
        ret
badapple.decode.bad:
        drop
        drop
        pushi 0
        ret

; (movie-frames)：SDRAM 裡有影片（開頭是 "!BAD"）就回傳幾張，沒有就是 0
badapple.frames:
        pushraw 0x0400
        pushraw 16
        rshl
        load_32
        pushraw 0x4441
        pushraw 16
        rshl
        pushraw 0x4221
        ror
        req
        brnil badapple.frames.none
        pushraw 0x0400
        pushraw 16
        rshl
        pushraw 4
        ror
        load_32
        rawfix
        ret
badapple.frames.none:
        pushi 0
        ret
