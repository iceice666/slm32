; 輪流的順序：yield 和 vblank 都要照 0、1、2、3、0、1、2、3……
; 前 16 筆紀錄是 yield 換的，後 16 筆是 vblank 換的。

(define PHASE 0)    ; 共用的第 0 格：0 等 task 0 準備好，1 用 yield，2 用 vblank

(define (check-order i)
    (if (< i 32)
        (begin
            (check (+ 1 i) (= (log-ref i) (logand i 3)))
            (check-order (+ i 1)))
        0))

(define (main)
    ; 關掉中斷，讓第一段只有 yield 會切換
    (if (= TASK-ID 0)
        (begin (irq-off) (sset! PHASE 1))
        (while (= (sget PHASE) 0) (yield)))
    (let loop ((n 4))
        (if (> n 0)
            (begin (mark TASK-ID) (yield) (loop (- n 1)))
            0))

    ; 第二段沒有人呼叫 yield，切換只可能是 vblank 造成的
    (if (= TASK-ID 0)
        (begin
            (check #x41 (= (log-count) 16))
            ; 關中斷時欠著的那次會在這裡補上，可能緊接著又來一次真的，
            ; 讓剛換上的 task 一條指令都沒跑到。先等到一次新的再開始記
            (irq-on)
            (wait-ticks 2)
            (sset! 1 (ticks))
            (sset! PHASE 2))
        (while (= (sget PHASE) 1) (yield)))
    (while (< (log-count) 32) (mark-switch TASK-ID))

    (if (= TASK-ID 0)
        (begin
            (check-order 0)
            ; 16 筆之間換了 15 次，每次都要有一個 vblank
            (check #x42 (>= (- (ticks) (sget 1)) 15))
            (finish 0))
        (while #t 0)))
