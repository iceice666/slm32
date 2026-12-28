; TinyLM 最內層的迴圈。其他部分在 model.lisp；每一步在算什麼見 scripts/make_tinylm.py 的 class Model。
;
; 這個檔要先用 make_tinylm.py 的 expand() 展開：;%repeat i a b 到 ;%end 重複，{算式} 換成數字。
; 迴圈攤開是為了省時間。矩陣乘法在 mat_mul.asm。
; 都不配置記憶體。陣列裡的數字都是 FIXNUM。

; (scores! q at keys n table)：一個 head 的 q（vector 的第 at 到 at + 7 個）和 n 個 key 內積，
; 結果經過 exp 表（SDRAM 的 table）放在 lm.s，回傳總和。
; key 一個 8 bytes，相鄰的 token 隔 32 bytes。byte 存的是值 + 128：取出來不用處理正負號，
; 而且每個內積多出來的量都一樣（128 × q 的總和），和最大的相減時剛好消掉。
lm.scores:
        enter 5                     ; local 0 = key，1 = lm.s 的哪裡，2 = 停在哪，3 = key 的字、總和，4 = 最大的
;%repeat j 0 7
        ldarg 0
        ldarg 1
        pushi {j}
        fxadd
        objref
;%soft
        store_abs lm.h.w{j}
;%hard
        store_abs {0xFFC0+4*j}
;%both
;%end
        ldarg 2
        fixraw
        stlocal 0
        pushraw lm.s
        dup
        stlocal 1
        ldarg 3
        fixraw
        pushraw 2
        rshl
        radd
        stlocal 2
        pushraw 0x8000
        pushraw 16
        rshl
        stlocal 4                   ; 最小的 FIXNUM
lm.scores.dot:
;%soft
        pushi 0
        ldlocal 0
        load_32
        stlocal 3
;%repeat j 0 3
        ldlocal 3
        pushraw {abs(8*j-3)}
        {'rshr' if j else 'rshl'}
        pushraw 0x7F8
        rand                        ; 第 j 個 byte 的 FIXNUM
        load_abs lm.h.w{j}
        fxmul
        fxadd
;%end
        ldlocal 0
        pushraw 4
        radd
        load_32
        stlocal 3
;%repeat j 0 3
        ldlocal 3
        pushraw {abs(8*j-3)}
        {'rshr' if j else 'rshl'}
        pushraw 0x7F8
        rand
        load_abs lm.h.w{j+4}
        fxmul
        fxadd
;%end
;%hard
        ldlocal 0
        dup
        load_32
        store_abs 0xFFE0            ; head_sum：內積
        pushraw 4
        radd
        load_32
        store_abs 0xFFE4
        load_abs 0xFFE0
;%both
        dup
        ldlocal 4
        fxgt
        brnil lm.scores.keep
        dup
        stlocal 4
lm.scores.keep:
        ldlocal 1
        swap
        store_32
        ldlocal 0
        pushraw 32
        radd
        stlocal 0
        ldlocal 1
        pushraw 4
        radd
        dup
        stlocal 1
        ldlocal 2
        req
        brnil lm.scores.dot

        pushi 0
        stlocal 3
        pushraw lm.s
        stlocal 1
lm.scores.exp:
        ldlocal 1                   ; p
        ldlocal 4
        ldlocal 1
        load_32
        fxsub
        pushraw 6
        rshr
        pushraw 3
        rnot
        rand                        ; p 4 × ((最大的 − 這個) >> 5)
        dup
        pushraw 4096
        rult
        brnil lm.scores.zero
        ldarg 4
        fixraw
        radd
        load_32
        jmp lm.scores.add
lm.scores.zero:
        drop
        pushi 0
lm.scores.add:
        dup
        ldlocal 3
        fxadd
        stlocal 3
        store_32
        ldlocal 1
        pushraw 4
        radd
        dup
        stlocal 1
        ldlocal 2
        req
        brnil lm.scores.exp
        ldlocal 3
        ret

; (mix! values n m shift to)：lm.s 的每一格先 × m >> shift 變成比例，再拿來加權 n 個 value，
; 8 個結果寫到位址 to 開始的 8 個字。value 的格式和 key 一樣，多出來的 128 × 比例的總和最後扣掉。
lm.mix:
        enter 6                     ; local 0 = value，1 = lm.s 的哪裡，2 = 停在哪，3 = 比例，4 = value 的字，5 = 比例的總和
;%soft
;%repeat j 0 7
        pushi 0
        store_abs lm.h.w{j}
;%end
        pushi 0
        stlocal 5
;%hard
        pushi 0
        store_abs 0xFFEC            ; head_sum：總和從 0 開始
;%both
        ldarg 0
        fixraw
        stlocal 0
        pushraw lm.s
        dup
        stlocal 1
        ldarg 1
        fixraw
        pushraw 2
        rshl
        radd
        stlocal 2
lm.mix.next:
        ldlocal 1
        load_32
        ldarg 2
        fxmul
        ldarg 3
        fixraw
        rsar
        settag fixnum
        dup
;%soft
        stlocal 3
;%hard
        store_abs 0xFFE8
;%both
        pushi 0
        eq
        brtrue lm.mix.skip          ; 比例是 0 的很多，跳過省時間
;%soft
        ldlocal 5
        ldlocal 3
        fxadd
        stlocal 5
        ldlocal 0
        load_32
        stlocal 4
;%repeat j 0 3
        load_abs lm.h.w{j}
        ldlocal 4
        pushraw {abs(8*j-3)}
        {'rshr' if j else 'rshl'}
        pushraw 0x7F8
        rand
        ldlocal 3
        fxmul
        fxadd
        store_abs lm.h.w{j}
;%end
        ldlocal 0
        pushraw 4
        radd
        load_32
        stlocal 4
;%repeat j 0 3
        load_abs lm.h.w{j+4}
        ldlocal 4
        pushraw {abs(8*j-3)}
        {'rshr' if j else 'rshl'}
        pushraw 0x7F8
        rand
        ldlocal 3
        fxmul
        fxadd
        store_abs lm.h.w{j+4}
;%end
;%hard
        ldlocal 0
        dup
        load_32
        store_abs 0xFFF0            ; 每一格 += 比例 × value
        pushraw 4
        radd
        load_32
        store_abs 0xFFF4
;%both
lm.mix.skip:
        ldlocal 0
        pushraw 32
        radd
        stlocal 0
        ldlocal 1
        pushraw 4
        radd
        dup
        stlocal 1
        ldlocal 2
        req
        brnil lm.mix.next
;%repeat j 0 7
        ldarg 4
        fixraw
        pushraw {4*j}
        radd
;%soft
        load_abs lm.h.w{j}
        ldlocal 5
        pushraw 7
        rshl
        fxsub
;%hard
        load_abs {0xFFC0+4*j}
;%both
        pushraw 9
        rsar
        settag fixnum
        store_32
;%end
        pushnil
        ret

; (vector-addr v)：v 第 0 格的位址
lm.vector_addr:
        ldarg 0
        ptraddr
        pushraw 4
        radd
        rawfix
        ret

; (kv-addr)：lm.kv 的位址
lm.kv_addr:
        pushraw lm.kv
        rawfix
        ret

;%soft
; 一個 head 的 q，或加權到一半的 value
;%repeat j 0 7
lm.h.w{j}:
        .word 0
;%end
;%both
; 每個前面的 token 的分數
lm.s:
;%repeat i 0 7
        .word 0, 0, 0, 0, 0, 0, 0, 0
;%end
; 記得的 key 和 value，一共要 10 塊，每塊 2 KB。這裡放 7 塊，其他的在 heap（model.lisp 的 setup）
lm.kv:
;%repeat i 0 447
        .word 0, 0, 0, 0, 0, 0, 0, 0
;%end
