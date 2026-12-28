; 4 個 task 一起讀 SDRAM，中間一直被 vblank 切走。
; 資料檔由 check.py 產生：前 16,384 個字是由位址算出來的樣式，後面是 4 張圖。
; 每個 task 檢查自己那一段樣式，再把自己的圖搬到畫面上（圖由 check.py 看 RTL 的 buffer）。
; 共用的第 0–3 格：做完了沒有

(define (main)
    (let loop ((n 0))
        (if (< n 4)
            (begin
                (check (+ 1 n) (sdram-check (+ (shl TASK-ID 12) (shl n 9)) 300))
                (loop (+ n 1)))
            0))
    (fb-from-sdram! (+ 16384 (* TASK-ID 2400)))
    (swap-wait!)
    ; 最後幾個字：讀得到最遠的地方，而且搬圖沒有弄壞樣式
    (check 5 (sdram-check (+ (shl TASK-ID 12) 3796) 300))
    (sset! TASK-ID 1)
    (if (= TASK-ID 0)
        (begin
            (while (< (+ (sget 0) (sget 1) (sget 2) (sget 3)) 4) (yield))
            (finish 0))
        (while #t (yield))))
