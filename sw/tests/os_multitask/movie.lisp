; 給人看的 demo：從 SDRAM 一張一張讀動畫出來播，每秒 30 張。
; 資料由 scripts/make_torus_movie.py 產生，用 `just load-sdram` 放進去。
; 還沒放資料時顯示 LOAD SDRAM，一直等；放好就自己開始播。

(extern (draw-char col row ch fg bg) rt.draw_char)

(define (put col ch) (draw-char col 7 ch 15 1))

(define (show-waiting)
    (fb-rect! 0 0 120 20 (color16 1) (color16 1))
    (put 5 #\L) (put 6 #\O) (put 7 #\A) (put 8 #\D)
    (put 10 #\S) (put 11 #\D) (put 12 #\R) (put 13 #\A) (put 14 #\M)
    (swap-wait!))

(define (main)
    (show-waiting)
    (while #t
        (while (= (movie-frames) 0) (yield))
        (let loop ((n (movie-frames)) (word 4))
            (if (> n 0)
                (begin
                    (wait-ticks 1)          ; 上一張至少留兩次 vblank
                    (fb-from-sdram! word)
                    (swap-wait!)
                    (loop (- n 1) (+ word 2400)))
                0))))
