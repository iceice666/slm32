; 每個 task 有自己的畫面。task i 在自己的背面畫第 i 條橫帶（30 行），
; 換了兩次，所以正面、背面都畫過，顏色不同。畫到一半會被切走，
; 不能畫進別人的 buffer。buffer 不能讀，由 check.py 檢查：
;   模擬器：看它存的圖（開關固定是 0，顯示 task 0）
;   RTL：直接看 8 張 buffer；另外每次 vblank 換一次開關，看 OS 有沒有跟著換顯示的 task

(define (draw c)
    (let ((c16 (color16 c)))
        (fb-rect! (* TASK-ID 30) 0 30 20 c16 c16))
    (swap-request!)
    (while (swap-pending?) (yield)))

(define (main)
    (draw (+ (* TASK-ID 4) 1))
    (draw (+ (* TASK-ID 4) 2))
    (sset! TASK-ID 1)
    (while (or (> TASK-ID 0) (= (sget 1) 0) (= (sget 2) 0) (= (sget 3) 0)) (yield))
    (finish 0))
