; 沒有 task 可以跑時停機，七段顯示最後一個錯誤。
; task 1 用錯系統呼叫（cause 0x80），之後 task 0 觸發 TYPE_ERROR（cause 1）。
; 正確的結果是停在 rt.trap.halt、cause 是 1，由 check.py 檢查；走到 finish 就是錯的。

(define (main)
    (if (= TASK-ID 1)
        (begin (sset! 0 1) (syscall0 99) (sset! 1 1) (while #t 0))
        0)
    (while (= (sget 0) 0) (yield))
    (wait-ticks 3)
    (check 1 (= (sget 1) 0))
    (car #nil)
    (finish 2))
