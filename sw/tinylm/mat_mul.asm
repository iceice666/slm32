; 矩陣乘法，用硬體的 mac_unit（rtl/mac/mac_unit.v，介面在 docs/interfaces.md「M」）。
; 同時只能有一個 task 用。乘到一半被切走沒關係：硬體算完一列就停下來等人讀。

; (mat-mul! addr cols rows out)：out = 矩陣 × 輸入，每列再右移自己的位移。回傳矩陣後面的位址。
; cols 是 4 的倍數，最多 252。out 是 vector。輸入先寫在 (in-addr) 開始的地方。
lm.mat_mul:
        enter 2                     ; local 0 = 寫到哪裡，1 = 寫到哪裡停
        ldarg 1
        fixraw
        pushraw 2
        rshr
        store_abs 0xFF84            ; 一列有幾個字的權重
        ldarg 2
        fixraw
        store_abs 0xFF88
        ldarg 0
        fixraw
        store_abs 0xFF80            ; 開始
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
lm.mat_mul.row:
        ldlocal 0
        load_abs 0xFF80             ; 下一列的結果，還沒好就等
        store_32
        ldlocal 0
        pushraw 4
        radd
        dup
        stlocal 0
        ldlocal 1
        req
        brnil lm.mat_mul.row
        ldarg 0
        ldarg 1
        pushi 4
        fxadd                       ; 一列幾個 byte：cols 加上位移那個字
        ldarg 2
        fxmul
        fxadd
        ret

; (in-addr)：輸入在哪裡，0x0020_0000
lm.in_addr:
        pushraw 0x20
        pushraw 16
        rshl
        rawfix
        ret

; (file-kind)：SDRAM 檔案第一個字的高半
lm.file_kind:
        pushi 0x4D5
        ret
