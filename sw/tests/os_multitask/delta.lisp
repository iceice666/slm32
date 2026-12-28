; 2 個 task 同時用 Bad Apple 的解碼程式各播一段 4 張的影片，中間一直被切走。
; 影片由 check.py 產生。最後兩張留在兩張 buffer 裡，由 check.py 在 RTL 上比對，
; 因為每張只記和上上張的差別，中間任何一張錯了，最後兩張幾乎一定會錯。
; 共用的第 0、1 格：做完了沒有

(extern (decode addr) badapple.decode)
(define SDRAM #x4000000)

(define (main)
    (let loop ((n 0) (addr (+ SDRAM (mem-ref (+ SDRAM (shl TASK-ID 2))))))
        (if (< n 4)
            (let ((next (decode addr)))
                (check (+ 1 n) (> next addr))
                (swap-wait!)
                (loop (+ n 1) next))
            0))
    ; ticks 系統呼叫和 OS 的變數一樣，也會跟著前進
    (let ((t (syscall0 1)))
        (check 7 (<= (- (ticks) t) 1))
        (wait-ticks 2)
        (check 8 (>= (syscall0 1) (+ t 2))))
    ; 壞掉的資料：控制字要跳到畫面外面，不能真的寫下去
    (check 9 (= (decode (+ SDRAM 8)) 0))
    (sset! TASK-ID 1)
    (if (= TASK-ID 0)
        (begin
            (while (< (+ (sget 0) (sget 1)) 2) (yield))
            (finish 0))
        (while #t (yield))))
