//! 最佳化（docs/lispc/optimization.md「named let 變成迴圈」「LIR 的最佳化」）：
//! 程式有變小，而且規定不能變的東西沒有變。答案是手算的。

use emu::machine::Machine;
use emu::run::{Step, step};
use isa::Sysreg;

const RT_HANDLERS: &str = include_str!("../rt/handlers.asm");
const RT_HEX7SEG: &str = include_str!("../rt/hex7seg.asm");
const HEAP: (u32, u32) = (0x0001_4000, 0x0001_8000);
const NO_HEAP: (u32, u32) = (0, 0);
/// 測試自己用的記憶體，在 heap 前面
const LOG: u32 = 0x0001_3000;

fn compile(src: &str) -> String {
    lispc::compile("t", src).unwrap_or_else(|e| panic!("{e:?}\n{src}"))
}

/// 函式 `f0`（第一個 define 的函式）的指令
fn first_function(src: &str) -> Vec<String> {
    compile(src)
        .lines()
        .map(str::trim)
        .skip_while(|l| *l != "t.fn0:")
        .skip(1)
        .take_while(|l| !l.starts_with("t.fn1:"))
        .filter(|l| !l.ends_with(':'))
        .map(String::from)
        .collect()
}

/// 跑到 `halt`，回傳 `(stack 頂端, CAUSE, LOG 的第一個字)`
fn run(src: &str, (hp, hl): (u32, u32)) -> (u32, Option<u32>, u32) {
    let asm = compile(src);
    let out = asm::assemble(&[
        ("handlers.asm".to_string(), RT_HANDLERS.to_string()),
        ("t.s".to_string(), asm.clone()),
        ("hex7seg.asm".to_string(), RT_HEX7SEG.to_string()),
    ])
    .unwrap_or_else(|_| panic!("assemble failed:\n{asm}"));
    let words: Vec<u32> = out
        .hex
        .lines()
        .map(|l| l.split("//").next().unwrap_or("").trim())
        .filter(|l| !l.is_empty())
        .map(|l| u32::from_str_radix(l, 16).expect("bad hex line"))
        .collect();
    let mut m = Machine::new();
    m.mem.write_words(0, &words).expect("program too big");
    m.mem.write_u32(LOG, 0).expect("cannot clear the log");
    for (r, v) in [(Sysreg::Hp, hp), (Sysreg::Hl, hl), (Sysreg::Env, 0)] {
        m.reg.write(r, v);
    }
    for _ in 0..200_000 {
        let r = step(
            &mut m,
            &mut None::<std::io::Sink>,
            &mut None,
            false,
            &mut 0,
            &mut |_, _| {},
        );
        match r {
            Ok(Step::Continue) => continue,
            Ok(Step::Halt) => {}
            Ok(_) => panic!("stopped without halt\n{asm}"),
            Err(e) => panic!("emulator error: {e}\n{asm}"),
        }
        let sp = m.reg.read(Sysreg::Sp).expect("SP unset");
        let top = m.mem.peek_u32(sp - 4).unwrap_or(0);
        let log = m.mem.peek_u32(LOG).expect("cannot read the log");
        return (top, m.reg.read(Sysreg::Cause).ok(), log);
    }
    panic!("no halt\n{asm}");
}

fn value(src: &str, heap: (u32, u32)) -> i32 {
    let (top, cause, _) = run(src, heap);
    assert_eq!(cause, None, "trapped\n{src}");
    assert_eq!(top & 7, 0, "the result is not a FIXNUM\n{src}");
    top as i32 >> 3
}

const MAIN: &str = "(define (main) 0)";

#[test]
fn values_used_once_stay_on_the_stack() {
    let code = first_function(&format!(
        "(define (f v i) (vector-set! v i (shr (* (vector-ref v i) 5) 2)) 7) {MAIN}"
    ));
    let want = "ldarg 0|ldarg 1|ldarg 0|ldarg 1|objref|pushi 5|fxmul|pushraw 2|rsar|settag fixnum|objset|drop|pushi 7|ret";
    assert_eq!(code.join("|"), want);
}

#[test]
fn while_loop_jumps_once_per_round() {
    let code = first_function(&format!(
        "(define (f n) (let ((s 0)) (while (< 0 n) (set! s (+ s n)) (set! n (- n 1))) s)) {MAIN}"
    ));
    let jumps = code.iter().filter(|l| l.starts_with("jmp")).count();
    let branches = code.iter().filter(|l| l.starts_with("br")).count();
    assert_eq!((jumps, branches), (1, 1), "{code:#?}");
    assert_eq!(code[0], "enter 1");
}

#[test]
fn slots_are_shared() {
    // 20 個變數，但同時用到的只有一個
    let lets = "(let ((a (g x))) (set! x (+ a a))) ".repeat(20);
    let code = first_function(&format!("(define (f x) {lets} x) (define (g x) x) {MAIN}"));
    assert_eq!(code[0], "enter 1", "{code:#?}");
}

#[test]
fn many_values_that_are_not_live_together_fit() {
    let lets = "(let ((a (g x))) (set! x (- a (+ a 1)))) ".repeat(300);
    let src = format!("(define (f x) {lets} x) (define (g x) x) (define (main) (f 5))");
    assert_eq!(value(&src, NO_HEAP), -1); // 每次都變成 −1
}

#[test]
fn too_many_live_values_is_an_error() {
    let binds: String = (0..256).map(|i| format!("(v{i} (g {i})) ")).collect();
    let uses: String = (0..256).map(|i| format!("(g v{i}) ")).collect();
    let src = format!("(define (g x) x) (define (main) (let ({binds}) {uses} 0))");
    let errors = lispc::compile("t", &src).expect_err("256 values are live at once");
    assert_eq!(errors.len(), 1);
    assert!(errors[0].to_string().contains("at most 255"), "{errors:?}");
}

#[test]
fn named_let_does_not_allocate() {
    // k 是外層的變數，以前要做一個 closure
    let src = "(define (f k)
        (let loop ((i 0) (s 0)) (if (= i 10) s (loop (+ i 1) (+ s k)))))
        (define (main) (+ (f 3) (let loop ((i 5)) (if (> i 100) i (loop (* i 2))))))";
    assert!(!compile(src).contains("makeclosure"));
    assert_eq!(value(src, NO_HEAP), 30 + 160);
}

#[test]
fn nested_named_lets() {
    // 內層的最後一步呼叫外層。i、j 從 0 到 3，加總 10i + j
    let src = "(define (main)
        (let outer ((i 0) (s 0))
          (if (= i 4) s
            (let inner ((j 0) (s s))
              (if (= j 4) (outer (+ i 1) s)
                (inner (+ j 1) (+ s (+ (* i 10) j))))))))";
    assert_eq!(value(src, NO_HEAP), 240 + 24);
}

#[test]
fn loop_variables_change_together() {
    let src = "(define (main)
        (let loop ((a 1) (b 2) (n 5)) (if (= n 0) (+ (* a 10) b) (loop b a (- n 1)))))";
    assert_eq!(value(src, NO_HEAP), 21);
}

#[test]
fn named_let_not_at_the_last_step_still_works() {
    let src = "(define (main) (let f ((n 5)) (if (= n 0) 1 (* n (f (- n 1))))))";
    assert_eq!(value(src, HEAP), 120);
}

#[test]
fn every_round_has_its_own_variables() {
    // 第 0、1、2 圈各留下一個 closure，之後的 set! 只改自己那一圈的
    let src = "(define (main)
        (let ((fs (let loop ((i 0) (fs #nil))
                (if (= i 3) fs
                  (let ((f (lambda (x) (set! i (+ i x)) i)))
                    (loop (+ i 1) (cons f fs)))))))
          (+ (* 100 ((car fs) 5))
             (+ (* 10 ((car (cdr fs)) 1)) ((car (cdr (cdr fs))) 0)))))";
    assert_eq!(value(src, HEAP), 720);
}

#[test]
fn a_global_is_read_before_the_call_that_changes_it() {
    let src = "(define g 1) (define (h) (set! g 50) 7)
        (define (main) (let ((a g) (b (h))) (+ a b)))";
    assert_eq!(value(src, NO_HEAP), 8);
    let src = "(define g 1) (define (h) (set! g 50) 7)
        (define (main) (let ((b (h))) (+ g b)))";
    assert_eq!(value(src, NO_HEAP), 57);
}

#[test]
fn unused_results_still_trap() {
    let (_, cause, _) = run("(define (main) (let ((a (car 5))) 1))", NO_HEAP);
    assert_eq!(cause, Some(1)); // TYPE_ERROR
}

#[test]
fn a_bad_address_does_not_move_before_a_side_effect() {
    let src = format!("(define (main) (mem-set! #t (begin (mem-set! {LOG} 9) 1)))");
    assert_eq!(run(&src, NO_HEAP).1, Some(1));
    assert_eq!(run(&src, NO_HEAP).2, 9);
    let src = format!("(define (main) (mem-set! #t (null? (mem-set! {LOG} 9))))");
    assert_eq!(run(&src, NO_HEAP).1, Some(1));
    assert_eq!(run(&src, NO_HEAP).2, 9);
}
