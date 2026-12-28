; 沒有 OS 時的起點，組譯時緊接在 handlers.asm 後面。有 OS 時改用 idle_os.asm。
        pushnil
        wrreg env                   ; call 會存 ENV，所以要先有值（有 OS 時由 bootstrap.asm 設）
        jmp nyan.start

; 等畫面交換時什麼都不做
nyan.idle:
        pushnil
        ret
