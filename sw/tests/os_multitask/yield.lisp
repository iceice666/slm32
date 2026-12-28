; 4 個 task 一直 yield，大部分時間都在 trap 裡。
; vblank 還是要進得來，而且每個 task 輪到的次數要差不多。
; 共用的第 0–3 格：每個 task yield 了幾次；第 4 格：yield 回傳的不是 #nil

(define (near? a b d) (and (<= (- a b) d) (<= (- b a) d)))

(define (main)
    (let ((start (ticks)))
        (while (or (> TASK-ID 0) (< (- (ticks) start) 6))
            (if (null? (yield)) 0 (sset! 4 1))
            (sset! TASK-ID (+ (sget TASK-ID) 1)))
        (irq-off)
        (check 1 (= (sget 4) 0))
        (check 2 (> (sget 0) 0))
        ; 一次 vblank 最多讓一個 task 少輪到一次
        (let ((d (+ 1 (- (ticks) start))))
            (check 3 (near? (sget 0) (sget 1) d))
            (check 4 (near? (sget 0) (sget 2) d))
            (check 5 (near? (sget 0) (sget 3) d)))
        (finish 0)))
