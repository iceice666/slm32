; 被切走再回來，自己的東西要全部不變。4 個 task 都不讓出 CPU，
; 一直重複同樣的檢查，在任意一條指令被 vblank 打斷：
;   遞迴（SP、FP）、stack 上的 raw 字、closure（ENV）、
;   全域變數（GB）、一直長的 list（HP）
; 共用的第 0–3 格：每個 task 做完幾輪；第 4–7 格：第一個錯誤的編號

(define rounds 0)
(define items #nil)

(define (sum-to n) (if (= n 0) 0 (+ n (sum-to (- n 1)))))
; 在 closure 裡待久一點，才會在用到 ENV 的時候被切走
(define (make-adder k)
    (lambda (x)
        (let loop ((j 0) (s x))
            (if (< j 100) (loop (+ j 1) (+ s k)) s))))
(define (sum-list l acc) (if (null? l) acc (sum-list (cdr l) (+ acc (car l)))))

(define (fail code)
    (if (= (sget (+ 4 TASK-ID)) 0) (sset! (+ 4 TASK-ID) code) 0))

(define (round add i n)
    ; 30、31、32、33 層；答案是 465、496、528、561
    (let ((d (+ 30 TASK-ID)))
        (if (= (* 2 (sum-to d)) (* d (+ d 1))) 0 (fail 1)))
    (if (stack-check (+ (* TASK-ID 4096) i) 60) 0 (fail 2))
    (if (= (add i) (+ i (* 100 (+ 1000 TASK-ID)))) 0 (fail 3))
    (set! rounds (+ rounds 1))
    (if (= rounds (+ i 1)) 0 (fail 4))
    ; list 是 n 個一樣的數字；前 60 輪每輪多一個
    (if (< i 60) (set! items (cons (+ 7 TASK-ID) items)) 0)
    (if (= (sum-list items 0) (* n (+ 7 TASK-ID))) 0 (fail 5))
    (sset! TASK-ID rounds))

(define (judge i)
    (if (< i 4)
        (begin
            (check (+ (* 16 (+ i 1)) (sget (+ 4 i))) (= (sget (+ 4 i)) 0))
            (check (+ (* 16 (+ i 1)) 15) (> (sget i) 0))
            (judge (+ i 1)))
        (finish 0)))

(define (main)
    (let ((add (make-adder (+ 1000 TASK-ID))) (end (+ (ticks) 24)))
        (let loop ((i 0))
            (round add i (if (< i 60) (+ i 1) 60))
            (if (and (= TASK-ID 0) (>= (ticks) end))
                (judge 0)
                (loop (+ i 1))))))
