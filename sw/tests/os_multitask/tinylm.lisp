; TinyLM 的計算（sw/tinylm/model.lisp）和 Python 的標準答案一樣：
; 每一步 512 個分數做一個檢查碼，EXPECT-0 到 EXPECT-5 由 check.py 算。
; 前兩步是故事的開頭；然後跳到位置 62，讓第 65 個 token 開始蓋掉最舊的。
; 跳過的那些 key、value 當成 0，存起來是 byte 128。
; VARIANT 1 只算第一層的幾小段，給 RTL 跑（完整的一步要約兩千萬個時脈）。

(extern (finish code) test.finish)

(define (checksum v n)
    (let ((i 0) (h 0))
        (while (< i n)
            (set! h (logand (+ (* h 31) (vector-ref v i)) #x3FFFFF))
            (set! i (+ i 1)))
        h))

(define (forget from words)
    (let ((i 0))
        (while (< i words)
            (mem-set2! (+ from (* i 4)) #x8080 #x8080)
            (set! i (+ i 1)))))

(define (forget-all)
    (let ((i 0))
        (while (< i 10)
            (forget (vector-ref blocks i) 512)
            (set! i (+ i 1)))))

(define (check-step token pos expect code)
    (step! token pos)
    (if (= (checksum logits 512) expect) 0 (finish code)))

; attention 的一半，位置 2（要看 3 個 token）；再算一個 172 寬的矩陣，它的輸入是隨便編的
(define (check-pieces)
    (let ((i 0) (p 0))
        (set! ROPE (file-ref 4))
        (set! EXP (file-ref 5))
        (set! SILU (file-ref 6))
        (set! p (file-ref 3))
        (while (< i 64)
            (vector-set! x i (mem-ref (+ p (* i 4))))
            (set! i (+ i 1)))
        (attention! (file-ref 1) (vector-ref blocks 0) (vector-ref blocks 1) 2)
        (if (= (checksum x 64) EXPECT-0) 0 (finish 1))
        (set! i 0)
        (while (< i 172)
            (vector-set! a i (- (* i 23) 2000))
            (vector-set! b i (- 1500 (* i 17)))
            (set! i (+ i 1)))
        (gate!)
        (mat-mul! W2-ROWS 172 16 q)
        (if (= (checksum q 16) EXPECT-1) 0 (finish 2))))

(define (main)
    (setup)
    (if (= VARIANT 1)
        (begin
            (forget (vector-ref blocks 0) 16)
            (forget (vector-ref blocks 1) 16)
            (check-pieces))
        (begin
            (forget-all)
            (if (model-ready?) 0 (finish 9))
            (check-step TOKEN-0 0 EXPECT-0 1)
            (check-step TOKEN-1 1 EXPECT-1 2)
            (check-step TOKEN-2 62 EXPECT-2 3)
            (check-step TOKEN-3 63 EXPECT-3 4)
            (check-step TOKEN-4 64 EXPECT-4 5)
            (check-step TOKEN-5 65 EXPECT-5 6)))
    (finish 0))
