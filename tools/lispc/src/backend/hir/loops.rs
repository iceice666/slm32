//! named let 變成迴圈（docs/lispc/optimization.md「named let 變成迴圈」）。
//!
//! `(let loop ((i 0)) ... (loop (+ i 1)))` 的名字如果只在最後一步被呼叫，就不需要 lambda：
//! 參數變成一般的變數，呼叫自己變成改寫變數、跳回開頭。不做 closure，所以不配置記憶體。
//!
//! 要排在 assignment conversion 前面：lambda 不見之後，外層的變數就不算被捕獲，也不用放進盒子。

use super::{Expr, ExprKind, LocalId, Program, for_each_child, for_each_child_mut};

pub fn named_let_to_loop(prog: &mut Program<'_>) {
    for def in prog.globals.iter_mut() {
        rewrite(&mut def.init);
    }
    for def in prog.funcs.iter_mut() {
        rewrite(&mut def.body);
    }

    // 有些 lambda 不見了，重算誰還被捕獲
    for local in prog.locals.iter_mut() {
        local.captured = false;
    }
    let mut captured = Vec::new();
    for def in prog.globals.iter() {
        collect_captures(&def.init, &mut captured);
    }
    for def in prog.funcs.iter() {
        collect_captures(&def.body, &mut captured);
    }
    for id in captured {
        prog.locals[id.idx()].captured = true;
    }
}

fn collect_captures(e: &Expr, out: &mut Vec<LocalId>) {
    if let ExprKind::Lambda(lam) | ExprKind::LetRec(_, lam, _) = &e.kind {
        out.extend(&lam.captures);
    }
    for_each_child(e, |c| collect_captures(c, out));
}

/// 從裡面往外做：內層先變成迴圈，外層才看得出「在內層的最後一步呼叫外層」也是最後一步。
fn rewrite(e: &mut Expr) {
    for_each_child_mut(e, rewrite);

    let ExprKind::LetRec(name, lam, body) = &e.kind else {
        return;
    };
    let name = *name;
    let ExprKind::Call(callee, args) = &body.kind else {
        return;
    };
    if callee.kind != ExprKind::Local(name)
        || args.iter().any(|a| mentions(a, name))
        || !only_tail_calls(&lam.body, name, true)
    {
        return;
    }

    let kind = std::mem::replace(&mut e.kind, ExprKind::Error);
    let ExprKind::LetRec(_, lam, body) = kind else {
        unreachable!()
    };
    let ExprKind::Call(_, args) = body.kind else {
        unreachable!()
    };
    let mut lam = *lam;
    calls_to_recur(&mut lam.body, name);
    let binds = lam.params.into_iter().zip(args).collect();
    e.kind = ExprKind::Loop(name, binds, Box::new(lam.body));
}

fn mentions(e: &Expr, name: LocalId) -> bool {
    let mut found = matches!(&e.kind, ExprKind::Local(l) if *l == name)
        || matches!(&e.kind, ExprKind::Recur(l, _) if *l == name);
    for_each_child(e, |c| found |= mentions(c, name));
    found
}

/// `name` 是不是只出現在最後一步的呼叫。`tail` 是 `e` 自己在不在最後一步。
fn only_tail_calls(e: &Expr, name: LocalId, tail: bool) -> bool {
    let not_in = |e: &Expr| !mentions(e, name);
    match &e.kind {
        ExprKind::Call(f, args) if f.kind == ExprKind::Local(name) => {
            tail && args.iter().all(not_in)
        }
        ExprKind::If(c, t, f) => {
            not_in(c) && only_tail_calls(t, name, tail) && only_tail_calls(f, name, tail)
        }
        ExprKind::Seq(es) => match es.split_last() {
            Some((last, init)) => init.iter().all(not_in) && only_tail_calls(last, name, tail),
            None => true,
        },
        ExprKind::Let(binds, body) | ExprKind::Loop(_, binds, body) => {
            binds.iter().all(|(_, init)| not_in(init)) && only_tail_calls(body, name, tail)
        }
        ExprKind::LetWord(_, _, addr, body) => not_in(addr) && only_tail_calls(body, name, tail),
        ExprKind::LetRec(_, lam, body) => not_in(&lam.body) && only_tail_calls(body, name, tail),
        _ => not_in(e),
    }
}

fn calls_to_recur(e: &mut Expr, name: LocalId) {
    for_each_child_mut(e, |c| calls_to_recur(c, name));
    if matches!(&e.kind, ExprKind::Call(f, _) if f.kind == ExprKind::Local(name)) {
        let ExprKind::Call(_, args) = std::mem::replace(&mut e.kind, ExprKind::Error) else {
            unreachable!()
        };
        e.kind = ExprKind::Recur(name, args);
    }
}
