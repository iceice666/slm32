; 一個 task 出錯，只結束那個 task。task 1、2 各做 3 次事情之後出錯，
; task 3 一直跑，task 0 檢查。VARIANT 0–3 換不同的錯誤。
; 共用的第 0–3 格：做了幾次；第 4–7 格：快要出錯了；第 8–11 格：出錯之後還繼續跑

(define one 1)
(define vec #nil)

(define (do-fault)
    (let ((kind (+ (* VARIANT 2) (- TASK-ID 1))))
        (if (= kind 0) (car #nil)                       ; TYPE_ERROR
        (if (= kind 1) (syscall0 99)                    ; 不認得的系統呼叫
        (if (= kind 2) (while #t (cons one one))        ; HEAP_FULL
        (if (= kind 3) (syscall0 -1)                    ; 開機專用的編號
        (if (= kind 4) (debug-out one)                  ; UNIMPL
        (if (= kind 5) (+ 268435455 one)                ; OVERFLOW
        (if (= kind 6) (syscall0 #t)                    ; 編號不是 FIXNUM
            (vector-ref vec 99))))))))))                ; BOUNDS

(define (work) (sset! TASK-ID (+ (sget TASK-ID) 1)))

(define (judge)
    (while (or (= (sget 5) 0) (= (sget 6) 0)) (yield))
    (wait-ticks 4)
    (check 1 (= (sget 1) 3))
    (check 2 (= (sget 2) 3))
    (check 3 (= (sget 9) 0))
    (check 4 (= (sget 10) 0))
    ; 兩個 task 結束之後，task 3 還在跑
    (let ((n (sget 3)))
        (wait-ticks 3)
        (check 5 (> (sget 3) n)))
    (finish 0))

(define (main)
    (if (= TASK-ID 0) (judge) 0)
    (if (= TASK-ID 3) (while #t (work)) 0)
    (set! vec (make-vector 4 0))
    (work) (yield) (work) (yield) (work)
    (sset! (+ 4 TASK-ID) 1)
    (do-fault)
    (sset! (+ 8 TASK-ID) 1)
    (while #t 0))
