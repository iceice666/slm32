; Bad Apple：從 SDRAM 讀影片播放，播完從頭再來。
; 影片由 scripts/make_badapple.py 轉好，用 `just load-sdram` 放進去。還沒放時顯示 LOAD SDRAM。
; Padoru（sw/padoru/）也用這支播。MOVIE 是影片在 SDRAM 的位址，由 check.py 加在最前面。

(extern (decode addr) badapple.decode)
(extern (movie-frames movie) badapple.frames)
(extern (syscall0 i) rt.syscall0)
(extern (swap-request!) rt.swap_request)
(extern (swap-pending?) rt.swap_pending)
(extern (fb-fill hi lo) rt.fb_fill)
(extern (draw-char col row ch fg bg) rt.draw_char)

; 等的時候都把 CPU 讓給別的 task
(define (yield) (syscall0 0))
(define (ticks) (syscall0 1))
(define (wait-until t) (while (< (ticks) t) (yield)))
(define (swap)
    (swap-request!)
    (while (swap-pending?) (yield)))

(define (put col ch) (draw-char col 7 ch 15 0))
(define (show-waiting)
    (fb-fill 0 0)
    (put 5 #\L) (put 6 #\O) (put 7 #\A) (put 8 #\D)
    (put 10 #\S) (put 11 #\D) (put 12 #\R) (put 13 #\A) (put 14 #\M)
    (swap))

; 兩張 buffer 都清成黑的，第一張和第二張才有東西可以比
(define (clear)
    (fb-fill 0 0) (swap)
    (fb-fill 0 0))

; due 是這一張該出現的時間，從開始播就固定好，所以慢了一張之後會自己追上
(define (play frames per-frame)
    (let loop ((n frames) (addr (+ MOVIE 16)) (due (+ (ticks) per-frame)))
        (if (= n 0)
            0
            (let ((next (decode addr)))
                (if (= next 0)
                    0                       ; 資料壞了，或正在換另一部影片
                    (begin
                        (wait-until (- due 1))
                        (swap)
                        (loop (- n 1) next (+ due per-frame))))))))

(define (main)
    (show-waiting)
    (while #t
        (while (= (movie-frames MOVIE) 0) (yield))
        (clear)
        (play (movie-frames MOVIE) (mem-ref (+ MOVIE 8)))))
