; 彩虹貓。圖片資料由 scripts/make_nyan.py 產生（nyan.first、nyan.frames），格式寫在那裡。
;
; 可以當 OS 的 task，也可以沒有 OS、reset 後直接跑（spec 的 N4），差別只在 nyan.idle：
; 等畫面交換的時候要做什麼，見 idle_os.asm、bare.asm。不用中斷、不用 heap。
;
; 每張只記和前一張不同的地方，所以同一份差別要畫兩次，兩張 buffer 才會都跟上。
; 一張停留 4 次 vblank（66.7 ms，原本的 GIF 是 70 ms）：畫、交換、另一張也畫、交換 3 次。
; 後面幾次交換時兩張 buffer 一樣，看不出來，只是拿來數 vblank，這樣不用 OS 也知道時間。

nyan.start:
        call nyan.begin, 0
        drop
        call nyan.begin, 0
        drop
nyan.loop:
        pushraw nyan.frames         ; p
nyan.frame:
        dup
        call nyan.draw, 1           ; p next
        call nyan.swap, 0
        drop
        swap
        call nyan.draw, 1           ; next next
        drop
        call nyan.swap, 0
        drop
        call nyan.swap, 0
        drop
        call nyan.swap, 0
        drop
        dup
        pushraw nyan.frames.end
        req
        brnil nyan.frame
        drop
        jmp nyan.loop

; 整張畫成第 0 張，然後交換
nyan.begin:
        pushraw nyan.sky
        rawfix
        dup
        call rt.fb_fill, 2
        drop
        pushraw nyan.first
        call nyan.draw, 1
        drop
        call nyan.swap, 0
        ret

; 請求交換，等到換好
nyan.swap:
        pushi 0
        store_abs 0xFF48
nyan.swap.wait:
        call nyan.idle, 0
        drop
        load_abs 0xFF48
        pushraw 1
        rand
        pushraw 0
        req
        brnil nyan.swap.wait
        pushnil
        ret

; nyan.draw(p)：把 p 開始的一份差別畫進背面，回傳下一份的位址。p 和回傳值都是 raw。
; local 0 = 讀到哪裡。一個字（8 個像素）放大成 2 行、每行 2 個字。
nyan.draw:
        enter 1
        ldarg 0
        stlocal 0
nyan.draw.run:
        ldlocal 0
        load_32
        ldlocal 0
        pushraw 4
        radd
        stlocal 0                   ; ctrl
        dup
        pushraw 0
        req
        brtrue nyan.draw.end
        dup
        pushraw 0xFFFF
        rand
        swap
        pushraw 16
        rshr
        pushraw 16
        pushraw 16
        rshl
        ror                         ; n dst（0x0010_0000 + 第幾個 byte）
nyan.draw.word:
        ldlocal 0
        load_32
        ldlocal 0
        pushraw 4
        radd
        stlocal 0                   ; n dst w
        dup
        pushraw 16
        rshr
        call nyan.double, 1         ; n dst w 左
        dup
        pick 3
        swap
        store_32
        pick 2
        pushraw 80
        radd
        swap
        store_32                    ; n dst w
        pushraw 0xFFFF
        rand
        call nyan.double, 1         ; n dst 右
        dup
        pick 2
        pushraw 4
        radd
        swap
        store_32
        pick 1
        pushraw 84
        radd
        swap
        store_32                    ; n dst
        pushraw 8
        radd
        swap
        pushraw 1
        rsub
        swap
        pick 1
        pushraw 0
        req
        brnil nyan.draw.word
        drop
        drop
        jmp nyan.draw.run
nyan.draw.end:
        drop
        ldlocal 0
        ret

; 0x0000ABCD → 0xAABBCCDD：4 個像素變成 8 個
nyan.double:
        ldarg 0
        dup
        pushraw 8
        rshl
        ror
        load_abs nyan.mask8
        rand                        ; 0x00AB00CD
        dup
        pushraw 4
        rshl
        ror
        load_abs nyan.mask4
        rand                        ; 0x0A0B0C0D
        dup
        pushraw 4
        rshl
        ror
        ret
nyan.mask8:
        .word 0x00FF00FF
nyan.mask4:
        .word 0x0F0F0F0F
