; 給人看的 demo：每個 task 有自己的底色、一個左右移動的方塊、畫了幾張的計數器。
; 用 SW1、SW0 選要看哪個 task，這是 OS 做的，程式不用管。

(extern (draw-char col row ch fg bg) rt.draw_char)

; 底色：深藍、深綠、深紅、深紫；方塊：青、黃、白、洋紅
(define (pick a b c d)
    (if (= TASK-ID 0) a (if (= TASK-ID 1) b (if (= TASK-ID 2) c d))))
(define bg (pick 1 2 4 5))
(define fg (pick 11 14 15 13))

(define (rect y w h n c) (fb-rect! y w h n (color16 c) (color16 c)))
(define (put col row ch) (draw-char col row ch 15 bg))

(define (hex-digit col x)
    (let ((d (logand x 15)))
        (put col 6 (integer->char (+ d (if (< d 10) 48 55))))))

; 正面、背面都要畫一次不會變的部分
(define (draw-still)
    (rect 0 0 120 20 bg)
    (put 7 4 #\T) (put 8 4 #\A) (put 9 4 #\S) (put 10 4 #\K)
    (put 12 4 (integer->char (+ 48 TASK-ID))))

(define (show)
    (swap-request!)
    (while (swap-pending?) (yield)))

(define (draw pos n)
    (hex-digit 8 (shr n 12)) (hex-digit 9 (shr n 8))
    (hex-digit 10 (shr n 4)) (hex-digit 11 n)
    (rect 72 0 24 20 bg)
    (rect 72 pos 24 3 fg)
    (show))

(define (main)
    (draw-still) (show)
    (draw-still) (show)
    ; 每 4 張移一格，0 到 17 來回
    (let loop ((n 0) (pos 0) (step 1))
        (draw pos n)
        (let ((next (if (= (logand n 3) 3) (+ pos step) pos)))
            (loop (logand (+ n 1) #xFFFF)
                  next
                  (if (= next 17) -1 (if (= next 0) 1 step))))))
