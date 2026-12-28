; TinyLM：一個 token 一個 token 寫英文小故事，寫到哪就顯示到哪。寫完一篇等 4 秒，再寫下一篇。
; 模型的計算在 model.lisp（組譯前接在這個檔前面）。權重用 `just load-sdram` 放進 SDRAM，還沒放時顯示 LOAD SDRAM。
; 和 model.lisp 一樣，setup 之後不配置記憶體。

(extern (syscall0 i) rt.syscall0)
(extern (swap-request!) rt.swap_request)
(extern (swap-pending?) rt.swap_pending)
(extern (fb-fill hi lo) rt.fb_fill)
(extern (draw-char col row ch fg bg) rt.draw_char)
(extern (vector-fill! v x) rt.vector_fill)
(extern (xorshift s) rt.xorshift)

(define (yield) (syscall0 0))
(define (ticks) (syscall0 1))
(define (wait-until t) (while (< (ticks) t) (yield)))

; ---- 畫面：第 0 列是標題，下面 14 列、每列 20 個字是故事 ----

(define COLS 20)
(define LAST-ROW 13)
(define page #nil)                  ; 280 個字元的編號
(define row 0)
(define col 0)                      ; 下一個字寫在哪，20 代表這一列滿了
(define tenths 0)                   ; 上一個 token 花了幾個 0.1 秒

(define (cell r c) (+ (* r COLS) c))

(define (clear-page)
    (vector-fill! page 32)
    (set! row 0)
    (set! col 0))

(define (new-line)
    (set! col 0)
    (if (< row LAST-ROW)
        (set! row (+ row 1))
        (let ((i 0))                ; 全部往上移一列
            (while (< i 260)
                (vector-set! page i (vector-ref page (+ i COLS)))
                (set! i (+ i 1)))
            (while (< i 280)
                (vector-set! page i 32)
                (set! i (+ i 1))))))

; 這一列滿了：換行，寫到一半的字整個搬到下一列
(define (wrap)
    (let ((from COLS) (above 0) (c 0))
        (while (and (> from 0) (not (= (vector-ref page (cell row (- from 1))) 32)))
            (set! from (- from 1)))
        (new-line)
        (set! above (- row 1))
        (if (> from 0)              ; 一個字比一列還長時就直接切斷
            (while (< from COLS)
                (set! c (cell above from))
                (vector-set! page (cell row col) (vector-ref page c))
                (vector-set! page c 32)
                (set! col (+ col 1))
                (set! from (+ from 1))))))

(define (write-char ch)
    (if (= ch 10)
        (if (> col 0) (new-line))
        (if (= ch 32)
            (if (= col COLS)
                (new-line)
                (if (> col 0) (set! col (+ col 1))))        ; 格子本來就是空白
            (begin
                (if (= col COLS) (wrap))
                (vector-set! page (cell row col) ch)
                (set! col (+ col 1))))))

(define (write-token token)
    (let ((p (+ (file-ref 7) (* token 64))))
        (while (> (mem-ref p) 0)
            (write-char (mem-ref p))
            (set! p (+ p 4)))))

(define (title c ch) (draw-char c 0 ch 15 1))
(define (digit c n) (title c (integer->char (+ n 48))))

; 標題：TINYLM，右邊是一個 token 花幾秒
(define (draw-title)
    (let ((c 0) (tens 0) (ones tenths))
        (while (< c COLS)
            (title c #\space)
            (set! c (+ c 1)))
        (title 1 #\T) (title 2 #\I) (title 3 #\N) (title 4 #\Y) (title 5 #\L) (title 6 #\M)
        (if (> ones 99) (set! ones 99))
        (while (> ones 9)
            (set! ones (- ones 10))
            (set! tens (+ tens 1)))
        (digit 11 tens) (title 12 #\.) (digit 13 ones)
        (title 15 #\s) (title 16 #\/) (title 17 #\t) (title 18 #\o) (title 19 #\k)))

(define (draw-page)
    (let ((r 0) (c 0) (i 0))
        (while (<= r LAST-ROW)
            (set! c 0)
            (while (< c COLS)
                (draw-char c (+ r 1) (integer->char (vector-ref page i)) 15 0)
                (set! i (+ i 1))
                (set! c (+ c 1)))
            (set! r (+ r 1)))
        (if (< col COLS) (draw-char col (+ row 1) #\_ 10 0))))

(define (show)
    (while (swap-pending?) (yield))
    (draw-title)
    (draw-page)
    (swap-request!))

(define (put c ch) (draw-char c 7 ch 15 0))
(define (show-waiting)
    (fb-fill 0 0)
    (put 5 #\L) (put 6 #\O) (put 7 #\A) (put 8 #\D)
    (put 10 #\S) (put 11 #\D) (put 12 #\R) (put 13 #\A) (put 14 #\M)
    (swap-request!))

; ---- 選下一個 token ----

(define seed 1)

; 溫度 0.8。比最好的差太多（機率不到它的 5%）就不選，其他照機率抽。
; exp 表一格是 1/90.5，分數是 Q8：格數 = 差 × 90.5 / 256 / 0.8 = 差 × 113 / 256。ln 20 是 271 格。
(define (chance i top)
    (let ((d (shr (* (- top (vector-ref logits i)) 113) 8)))
        (if (< d 271) (shr (mem-ref (+ EXP (* d 4))) 10) 0)))      ; 表是 Q14 的 FIXNUM，這裡剩 0 到 128

(define (choose)
    (let ((i 1) (top (vector-ref logits 0)) (sum 0))
        (while (< i 512)
            (if (> (vector-ref logits i) top) (set! top (vector-ref logits i)))
            (set! i (+ i 1)))
        (set! i 0)
        (while (< i 512)
            (set! sum (+ sum (chance i top)))
            (set! i (+ i 1)))
        (set! seed (xorshift seed))
        (set! sum (shr (* sum (logand (shr seed 8) 2047)) 11))      ; 0 到 sum − 1
        (set! i 0)
        (set! sum (- sum (chance 0 top)))
        (while (>= sum 0)
            (set! i (+ i 1))
            (set! sum (- sum (chance i top))))
        i))

; ---- 主程式 ----

(define (tell-story)
    (let ((token 1) (pos 0) (start 0))
        (clear-page)
        (while (and (< pos 512) (or (= pos 0) (> token 2)))        ; 1、2 是故事的開頭和結尾
            (show)
            (set! start (ticks))
            (step! token pos)
            (set! token (choose))
            (write-token token)
            (set! tenths (let ((n 0) (left (- (ticks) start)))
                (while (>= left 6) (set! left (- left 6)) (set! n (+ n 1)))
                n))
            (set! pos (+ pos 1)))
        (show)))

(define (main)
    (setup)
    (set! page (make-vector 280 32))
    (show-waiting)
    (while (not (model-ready?)) (yield))
    (set! seed (+ (ticks) 1))
    (while #t
        (tell-story)
        (wait-until (+ (ticks) 240))))
