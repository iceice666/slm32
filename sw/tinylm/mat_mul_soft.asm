; 軟體版的矩陣乘法，只用來和 mat_mul.asm（硬體 mac_unit）比快慢：check.py --soft-mul。
; 一次乘加 4 條指令、約 50 拍，其中沒有一條是在算位址或數圈數。
; 要先用 make_tinylm.py 的 expand() 展開；SDRAM 的檔案也要用 make_tinylm.py --soft-mul 做。

; (mat-mul! addr cols rows out)：out = 矩陣 × lm.in，每列再右移自己的位移。回傳矩陣後面的位址。
; cols 只能是 64 或 172。out 是 vector。
; ENV 指著現在這一列（SDRAM 裡的 environment 物件），ldenv 0 是位移，ldenv i+1 是第 i 個權重。
lm.mat_mul:
        enter 4                     ; local 0 = 寫到哪裡，1 = 寫到哪裡停，2 = cols 是不是 64，3 = 一列幾個 byte
        ldarg 0
        fixraw
        pushraw 2
        ror
        wrreg env
        ldarg 3
        ptraddr
        pushraw 4
        radd
        dup
        stlocal 0
        ldarg 2
        fixraw
        pushraw 2
        rshl
        radd
        stlocal 1
        ldarg 1
        pushi 64
        fxeq
        stlocal 2
        ldarg 1
        fixraw
        pushraw 2
        radd
        pushraw 2
        rshl
        stlocal 3
lm.mat_mul.row:
        pushi 0
        ldlocal 2
        brtrue lm.mat_mul.narrow
;%repeat i 171 64
        ldenv {i+1}
        load_abs lm.in.w{i}
        fxmul
        fxadd
;%end
lm.mat_mul.narrow:
;%repeat i 63 0
        ldenv {i+1}
        load_abs lm.in.w{i}
        fxmul
        fxadd
;%end
        ldenv 0
        rsar
        settag fixnum
        ldlocal 0
        swap
        store_32
        rdreg env
        ldlocal 3
        radd
        wrreg env
        ldlocal 0
        pushraw 4
        radd
        dup
        stlocal 0
        ldlocal 1
        req
        brnil lm.mat_mul.row
        rdreg env
        pushraw 2
        rsub
        rawfix
        ret

; (in-addr)：矩陣乘法的輸入在哪裡
lm.in_addr:
        pushraw lm.in.w0
        rawfix
        ret

; (file-kind)：檔案第一個字的高半
lm.file_kind:
        pushi 0x4D4
        ret

;%repeat i 0 171
lm.in.w{i}:
        .word 0
;%end
