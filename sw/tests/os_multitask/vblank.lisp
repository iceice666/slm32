; vblank 中斷：每次 vblank 剛好進一次 handler，關中斷時不會漏也不會多。
; 只有 task 0，所以也測到「下一個 task 是自己」。
; 另一把尺是 swap-wait!：它看硬體的交換記號，剛好等一次 vblank，和中斷無關。

(define (main)
    (swap-wait!)
    ; 1：3 次 vblank，ticks 剛好加 3
    (let ((t (ticks)))
        (swap-wait!) (swap-wait!) (swap-wait!)
        (check 1 (= (ticks) (+ t 3))))

    ; 2：關中斷，ticks 不動
    (irq-off)
    (let ((t (ticks)))
        (swap-wait!) (swap-wait!)
        (check 2 (= (ticks) t))
        ; 3：打開之後馬上補一次；過了兩次 vblank 也只記得一次
        (irq-on)
        (check 3 (= (ticks) (+ t 1)))
        ; 4：之後恢復正常
        (swap-wait!)
        (check 4 (= (ticks) (+ t 2))))

    ; 5：一直在 trap 裡進出時，vblank 會等到 iret 之後，不會漏
    (let ((t (ticks)))
        (swap-request!)
        (while (swap-pending?) (yield))
        (swap-request!)
        (while (swap-pending?) (yield))
        (check 5 (= (ticks) (+ t 2))))
    (finish 0))
