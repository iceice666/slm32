; 每支測試的共用開頭。check.py 編譯每個 task 時，把
;   (define TASK-ID i)、(define VARIANT v)、這個檔案、測試本身
; 接成一個檔案，所以同一支測試的每個 task 跑同一份原始碼，用 TASK-ID 分工。
; task 0 是裁判：檢查結果，最後呼叫 finish。main 不能回來，回來會停掉整台機器。

(extern (sget i) test.sget)
(extern (sset! i v) test.sset)
(extern (irq-off) test.irq_off)
(extern (irq-on) test.irq_on)
(extern (ticks) test.ticks)
(extern (mark id) test.mark)
(extern (mark-switch id) test.mark_switch)
(extern (log-count) test.log_count)
(extern (log-ref i) test.log_ref)
(extern (stack-check seed n) test.stack_check)
(extern (finish code) test.finish)
(extern (sdram-check word n) test.sdram_check)
(extern (fb-from-sdram! word) test.fb_from_sdram)
(extern (movie-frames) test.movie_frames)
(extern (syscall0 i) rt.syscall0)
(extern (make-vector n x) rt.make_vector)
(extern (swap-request!) rt.swap_request)
(extern (swap-pending?) rt.swap_pending)
(extern (swap-wait!) rt.swap_wait)
(extern (debug-out x) rt.debug_out)
(extern (color16 c) rt.fb_color16)
(extern (fb-rect! y w h n hi lo) rt.fb_rect)

(define (yield) (syscall0 0))

; 不是真的就停機，七段顯示 FAIL 和 code
(define (check code ok) (if ok 0 (finish code)))

; 等 n 次 vblank，不讓出 CPU
(define (wait-ticks n)
    (let ((end (+ (ticks) n)))
        (while (< (ticks) end) 0)))

