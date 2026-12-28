; TinyLM 的計算。每一步都和 scripts/make_tinylm.py 的 class Model 完全一樣，數字的格式（Q12 等）也寫在那裡。
; 最內層的迴圈在 kernel.asm。
;
; OS 還沒有 GC，所以 setup 之後不能再配置記憶體。

(extern (make-vector n x) rt.make_vector)
(extern (isqrt n) rt.isqrt)
(extern (mat-mul! addr cols rows out) lm.mat_mul)
(extern (scores! q at keys n table) lm.scores)
(extern (mix! values n m shift to) lm.mix)
(extern (in-addr) lm.in_addr)
(extern (file-kind) lm.file_kind)
(extern (kv-addr) lm.kv_addr)
(extern (vector-addr v) lm.vector_addr)

; SDRAM 裡的檔案，表頭的意思見 make_tinylm.py
(define FILE #x6000000)
(define (file-ref i) (mem-ref (+ FILE (* i 4))))
(define (model-ready?) (= (mem-hi FILE) (file-kind)))

(define IN 0)                       ; 矩陣乘法的輸入從哪個位址開始
(define ROPE 0)
(define EXP 0)
(define SILU 0)
(define x #nil)                     ; 每一層都往上加的那個 vector，Q12
(define q #nil)
(define k #nil)                     ; key 和 value 共用
(define a #nil)                     ; FFN 的兩個分支
(define b #nil)
(define logits #nil)
(define blocks #nil)                ; 記得的 key 和 value 在哪：第 2i 格是第 i 層的 key，第 2i + 1 格是 value

(define (setup)
    (set! IN (in-addr))
    (set! x (make-vector 64 0))
    (set! q (make-vector 64 0))
    (set! k (make-vector 32 0))
    (set! a (make-vector 172 0))
    (set! b (make-vector 172 0))
    (set! logits (make-vector 512 0))
    ; 一塊是 64 個 token × 32 bytes。程式碼那 64 KB 放不下 10 塊，後 3 塊放 heap
    (set! blocks (make-vector 10 0))
    (let ((i 0))
        (while (< i 10)
            (vector-set! blocks i
                (if (< i 7)
                    (+ (kv-addr) (* i 2048))
                    (vector-addr (make-vector 512 0))))
            (set! i (+ i 1)))))

; m = 2^t / r，m 有 11 或 12 個位元。兩個答案放在全域變數。
(define m 0)
(define t 0)
(define (reciprocal! r)
    (let ((bit 2048) (v r))
        (set! t 10)
        (while (> v 0) (set! t (+ t 1)) (set! v (shr v 1)))
        (let ((one (shl 1 t)))
            (set! m 0)
            (while (> bit 0)
                (if (<= (* (+ m bit) r) one) (set! m (+ m bit)))
                (set! bit (shr bit 1))))))

; IN = x / rms(x) × gain
(define (norm! gain)
    (let ((i 0) (sum 0) (v 0) (to IN))
        (while (< i 64)
            (set! v (shr (vector-ref x i) 5))
            (set! sum (+ sum (* v v)))
            (set! i (+ i 1)))
        (set! v (isqrt sum))
        (reciprocal! (if (= v 0) 1 v))
        (let ((scale m) (shift (- t 8)))
            (set! i 0)
            (while (< i 64)
                (set! v (shr (* (shr (* (vector-ref x i) scale) shift) (mem-ref gain)) 10))
                (mem-set! to (* v 8))           ; 記憶體裡是 FIXNUM，也就是值 × 8
                (set! gain (+ gain 4))
                (set! to (+ to 4))
                (set! i (+ i 1))))))

; v 的前 n 個，兩個一組轉一個角度，角度由位置決定
(define (rotate! v n pos)
    (let ((row (+ ROPE (* pos 32))) (i 0) (at 0) (c 0) (s 0) (p 0) (r 0))
        (while (< i n)
            (set! at (+ row (* (logand i 6) 4)))
            (set! c (mem-ref at))
            (set! s (mem-ref (+ at 4)))
            (set! p (vector-ref v i))
            (set! r (vector-ref v (+ i 1)))
            (vector-set! v i (shr (- (* p c) (* r s)) 12))
            (vector-set! v (+ i 1) (shr (+ (* p s) (* r c)) 12))
            (set! i (+ i 2)))))

; 值 >> shift，限制在 −127 到 127，加 128 變成一個 byte
(define (to-byte v shift)
    (set! v (shr v shift))
    (if (> v 127) 255 (if (< v -127) 1 (+ v 128))))

; k 的 32 個值存成 32 個 byte
(define (remember! to shift)
    (let ((i 0))
        (while (< i 32)
            (mem-set2! to
                (+ (* (to-byte (vector-ref k (+ i 3)) shift) 256) (to-byte (vector-ref k (+ i 2)) shift))
                (+ (* (to-byte (vector-ref k (+ i 1)) shift) 256) (to-byte (vector-ref k i) shift)))
            (set! to (+ to 4))
            (set! i (+ i 4)))))

; 8 個 head 的結果放進 IN。兩個 head 共用一組 key 和 value。
(define (attend! keys values n)
    (let ((h 0) (at 0))
        (while (< h 8)
            (set! at (* (shr h 1) 8))
            (reciprocal! (shr (scores! q (* h 8) (+ keys at) n EXP) 4))
            (mix! (+ values at) n m (- t 10) (+ IN (* h 32)))
            (set! h (+ h 1)))))

(define (add-to-x! v)
    (let ((i 0))
        (while (< i 64)
            (vector-set! x i (+ (vector-ref x i) (vector-ref v i)))
            (set! i (+ i 1)))))

; IN = silu(a) × b
(define (gate!)
    (let ((i 0) (v 0) (to IN))
        (while (< i 172)
            (set! v (+ (shr (vector-ref a i) 3) 1024))
            (if (< v 0) (set! v 0) (if (> v 2047) (set! v 2047)))
            (set! v (shr (* (mem-ref (+ SILU (* v 4))) (vector-ref b i)) 10))
            (mem-set! to (* v 8))
            (set! to (+ to 4))
            (set! i (+ i 1)))))

; 一層的前半：看前面的 token。p 是權重在 SDRAM 的位址，回傳後半的位址。
(define (attention! p keys values pos)
    (let ((slot (* (logand pos 63) 32)) (n (if (> pos 62) 64 (+ pos 1))))
        (norm! p)
        (set! p (mat-mul! (+ p 256) 64 64 q))
        (rotate! q 64 pos)
        (set! p (mat-mul! p 64 32 k))
        (rotate! k 32 pos)
        (remember! (+ keys slot) 6)
        (set! p (mat-mul! p 64 32 k))
        (remember! (+ values slot) 0)
        (attend! keys values n)
        (set! p (mat-mul! p 64 64 q))
        (add-to-x! q)
        p))

; 一層的後半：每個 token 自己算（FFN）。回傳下一層的位址。
(define (ffn! p)
    (norm! p)
    (set! p (mat-mul! (+ p 256) 64 172 a))
    (set! p (mat-mul! p 64 172 b))
    (gate!)
    (set! p (mat-mul! p 172 64 q))
    (add-to-x! q)
    p)

; 餵一個 token，logits 是每個 token 接在後面的分數（Q8）
(define (step! token pos)
    (let ((i 0) (p (+ (file-ref 3) (* token 256))))
        (set! ROPE (file-ref 4))
        (set! EXP (file-ref 5))
        (set! SILU (file-ref 6))
        (while (< i 64)
            (vector-set! x i (mem-ref p))
            (set! p (+ p 4))
            (set! i (+ i 1)))
        (set! i 0)
        (set! p (file-ref 1))
        (while (< i 5)
            (set! p (ffn! (attention! p
                (vector-ref blocks (* i 2)) (vector-ref blocks (+ (* i 2) 1)) pos)))
            (set! i (+ i 1)))
        (set! p (file-ref 2))
        (norm! p)
        (mat-mul! (+ p 256) 64 512 logits)))
