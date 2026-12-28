//! LIR 的最佳化（docs/lispc/optimization.md「LIR 的最佳化」）。一次處理一個函式：
//!
//! 1. `thread_jumps`：跳到「只做一件小事」的 block 時，直接做那件事
//! 2. `stackify`：只用一次的值不存進 local，留在 stack 上
//! 3. `forward`、`drop_dead_stores`：存了馬上讀、存了沒人讀的都不存
//! 4. `pack_slots`：不會同時用到的值共用一格 local，`enter n` 就變小
//! 5. `layout`：排 block 的順序，少幾個 `jmp`
//!
//! 照 optimization.md 的規定：計算的順序不變，也不刪會觸發 trap 的運算。

use std::collections::{BTreeSet, HashMap, HashSet};

use super::{Block, Callee, Expr, Func, Place, Stmt, Term};
use crate::backend::hir::PrimOpKind;

type Slots = BTreeSet<u16>;

/// `n_lets`：編號比它小的格子是 `let` 變數，可能寫很多次；其他是暫存值，
/// 除了 block 參數以外只寫一次，而且一定先寫再讀。
pub fn optimize(f: &mut Func, n_lets: u16) {
    thread_jumps(f);
    merge_blocks(f);
    stackify(f, n_lets);
    while drop_dead_stores(f) | forward(f) {}
    thread_jumps(f);
    merge_blocks(f);
    pack_slots(f);
    layout(f);
}

// ---------- 走訪 ----------

impl Expr {
    /// 照計算的順序走訪運算元
    fn children(&self) -> Vec<&Expr> {
        match self {
            Expr::Prim(_, args) | Expr::MakeClosure(_, args) => args.iter().collect(),
            Expr::Call(callee, args) => call_order(callee, args),
            _ => vec![],
        }
    }

    fn children_mut(&mut self) -> Vec<&mut Expr> {
        match self {
            Expr::Prim(_, args) | Expr::MakeClosure(_, args) => args.iter_mut().collect(),
            Expr::Call(callee, args) => call_order_mut(callee, args),
            _ => vec![],
        }
    }

    fn slots(&self, out: &mut impl FnMut(u16)) {
        if let Expr::Slot(s) = self {
            out(*s);
        }
        for c in self.children() {
            c.slots(out);
        }
    }

    /// 只是把一個值放上 stack：先做後做都一樣，不做也可以
    fn is_simple(&self) -> bool {
        self.is_const() || matches!(self, Expr::Arg(_) | Expr::Slot(_) | Expr::Cap(_))
    }

    fn is_const(&self) -> bool {
        matches!(self, Expr::Int(_) | Expr::Char(_) | Expr::Nil | Expr::True)
    }
}

/// 參數由右到左算，closure 最後
fn call_order<'a>(callee: &'a Callee, args: &'a [Expr]) -> Vec<&'a Expr> {
    let mut v: Vec<_> = args.iter().rev().collect();
    if let Callee::Closure(c) = callee {
        v.push(c);
    }
    v
}

fn call_order_mut<'a>(callee: &'a mut Callee, args: &'a mut [Expr]) -> Vec<&'a mut Expr> {
    let mut v: Vec<_> = args.iter_mut().rev().collect();
    if let Callee::Closure(c) = callee {
        v.push(c);
    }
    v
}

fn stmt_exprs(s: &Stmt) -> Vec<&Expr> {
    match s {
        Stmt::Set(_, e) | Stmt::Eval(e) | Stmt::LetWord { addr: e, .. } => vec![e],
    }
}

fn stmt_exprs_mut(s: &mut Stmt) -> Vec<&mut Expr> {
    match s {
        Stmt::Set(_, e) | Stmt::Eval(e) | Stmt::LetWord { addr: e, .. } => vec![e],
    }
}

fn term_exprs(t: &Term) -> Vec<&Expr> {
    match t {
        Term::Return(e) | Term::Branch(e, _, _) => vec![e],
        Term::Jump { moves, .. } => moves.iter().map(|(_, e)| e).collect(),
        Term::TailCall(callee, args) => call_order(callee, args),
    }
}

fn term_exprs_mut(t: &mut Term) -> Vec<&mut Expr> {
    match t {
        Term::Return(e) | Term::Branch(e, _, _) => vec![e],
        Term::Jump { moves, .. } => moves.iter_mut().map(|(_, e)| e).collect(),
        Term::TailCall(callee, args) => call_order_mut(callee, args),
    }
}

fn successors(t: &Term) -> Vec<usize> {
    match t {
        Term::Jump { target, .. } => vec![*target],
        Term::Branch(_, a, b) => vec![*a, *b],
        Term::Return(_) | Term::TailCall(..) => vec![],
    }
}

/// 每一格在整個函式裡被讀幾次
fn count_reads(f: &Func) -> HashMap<u16, usize> {
    let mut n = HashMap::new();
    for (_, b) in &f.blocks {
        for e in b
            .stmts
            .iter()
            .flat_map(stmt_exprs)
            .chain(term_exprs(&b.term))
        {
            e.slots(&mut |s| *n.entry(s).or_insert(0) += 1);
        }
    }
    n
}

// ---------- 1. 跳躍 ----------

/// 一個沒有指令的 block 在做什麼
enum Trivial {
    /// 再跳到別的地方，不帶值
    Goto(usize),
    /// 看自己的參數決定往哪走
    Test(u16, usize, usize),
    /// 回傳自己的參數
    Return(u16),
}

fn thread_jumps(f: &mut Func) {
    // 每次改寫都少繞一個 block；跳回自己的空迴圈會一直繞，所以有上限
    for _ in 0..f.blocks.len() + 1 {
        let reads = count_reads(f);
        let only_read = |s: &u16| reads.get(s) == Some(&1);
        let trivial: HashMap<usize, Trivial> = f
            .blocks
            .iter()
            .filter(|(_, b)| b.stmts.is_empty())
            .filter_map(|(i, b)| {
                let what = match &b.term {
                    Term::Jump { target, moves } if moves.is_empty() && target != i => {
                        Trivial::Goto(*target)
                    }
                    Term::Branch(Expr::Slot(p), t, e) if only_read(p) => Trivial::Test(*p, *t, *e),
                    Term::Return(Expr::Slot(p)) if only_read(p) => Trivial::Return(*p),
                    _ => return None,
                };
                Some((*i, what))
            })
            .collect();

        let mut changed = false;
        for (_, b) in f.blocks.iter_mut() {
            if let Term::Branch(cond, t, e) = &mut b.term {
                while let Expr::Prim(PrimOpKind::Not | PrimOpKind::IsNull, args) = cond {
                    *cond = args.pop().unwrap();
                    std::mem::swap(t, e);
                }
                for to in [t, e] {
                    if let Some(Trivial::Goto(next)) = trivial.get(to) {
                        *to = *next;
                        changed = true;
                    }
                }
            }
            let Term::Jump { target, moves } = &mut b.term else {
                continue;
            };
            let carried = |p: &u16, moves: &mut Vec<(u16, Expr)>| {
                (moves.len() == 1 && moves[0].0 == *p).then(|| moves.pop().unwrap().1)
            };
            match trivial.get(target) {
                Some(Trivial::Goto(next)) => {
                    // 帶過去的值沒人用（那個 block 不看），但計算不能丟
                    *target = *next;
                    for (_, e) in moves.drain(..) {
                        b.stmts.push(Stmt::Eval(e));
                    }
                }
                Some(Trivial::Test(p, t, e)) => {
                    let Some(v) = carried(p, moves) else { continue };
                    b.term = if v.is_const() {
                        Term::Jump {
                            target: if matches!(v, Expr::Nil) { *e } else { *t },
                            moves: vec![],
                        }
                    } else {
                        Term::Branch(v, *t, *e)
                    };
                }
                Some(Trivial::Return(p)) => {
                    let Some(v) = carried(p, moves) else { continue };
                    b.term = Term::Return(v);
                }
                None => continue,
            }
            changed = true;
        }
        drop_unreachable(f);
        if !changed {
            break;
        }
    }
}

fn drop_unreachable(f: &mut Func) {
    let entry = f.blocks[0].0;
    let seen = reachable(f, entry);
    f.blocks.retain(|(i, _)| *i == entry || seen.contains(i));
}

/// 從 `from` 走一步以上到得了的 block
fn reachable(f: &Func, from: usize) -> HashSet<usize> {
    let mut seen = HashSet::new();
    let mut todo = successors(&f.block(from).term);
    while let Some(i) = todo.pop() {
        if seen.insert(i) {
            todo.extend(successors(&f.block(i).term));
        }
    }
    seen
}

impl Func {
    fn block(&self, i: usize) -> &Block {
        &self.blocks.iter().find(|(n, _)| *n == i).unwrap().1
    }
}

/// 只有一個地方會跳過來的 block 接在那個地方後面
fn merge_blocks(f: &mut Func) {
    let entry = f.blocks[0].0;
    loop {
        let mut preds: HashMap<usize, usize> = HashMap::new();
        for (_, b) in &f.blocks {
            for s in successors(&b.term) {
                *preds.entry(s).or_insert(0) += 1;
            }
        }
        let found = f.blocks.iter().position(|(i, b)| {
            matches!(&b.term, Term::Jump { target, moves }
                if moves.len() <= 1 && target != i && *target != entry && preds[target] == 1)
        });
        let Some(at) = found else { return };
        let Term::Jump { target, moves } =
            std::mem::replace(&mut f.blocks[at].1.term, Term::Return(Expr::Nil))
        else {
            unreachable!()
        };
        let from = f.blocks[at].0;
        let next = f.blocks.iter().position(|(i, _)| *i == target).unwrap();
        let (_, next) = f.blocks.remove(next);
        let (_, b) = f.blocks.iter_mut().find(|(i, _)| *i == from).unwrap();
        for (s, e) in moves {
            b.stmts.push(Stmt::Set(Place::Slot(s), e));
        }
        b.stmts.extend(next.stmts);
        b.term = next.term;
    }
}

// ---------- 2. 留在 stack 上 ----------

/// 一句話的運算元由後往前看：剛好是前一句算出來、又只用這一次的值，就把那個算式搬進來。
/// 前一句本來就緊接在這個運算元的前面算，所以順序不變。
fn stackify(f: &mut Func, n_lets: u16) {
    let reads = count_reads(f);
    let once = |s: u16| s >= n_lets && reads.get(&s) == Some(&1);

    for (_, b) in f.blocks.iter_mut() {
        let mut done: Vec<Stmt> = Vec::new();
        for mut s in std::mem::take(&mut b.stmts) {
            for e in stmt_exprs_mut(&mut s).into_iter().rev() {
                pull_in(e, &mut done, &once);
            }
            done.push(s);
        }
        for e in term_exprs_mut(&mut b.term).into_iter().rev() {
            pull_in(e, &mut done, &once);
        }
        b.stmts = done;
    }
}

fn pull_in(e: &mut Expr, before: &mut Vec<Stmt>, once: &impl Fn(u16) -> bool) {
    if let Expr::Slot(t) = e {
        if once(*t) && matches!(before.last(), Some(Stmt::Set(Place::Slot(s), _)) if s == t) {
            let Some(Stmt::Set(_, value)) = before.pop() else {
                unreachable!()
            };
            *e = value;
        }
        return;
    }
    for c in e.children_mut().into_iter().rev() {
        pull_in(c, before, once);
    }
}

// ---------- 活著的格子 ----------

type LiveIn = HashMap<usize, Slots>;

/// 結尾的運算元算完之後，哪些格子之後還會被讀
fn live_after_term(t: &Term, live_in: &LiveIn) -> Slots {
    let mut live: Slots = successors(t)
        .iter()
        .flat_map(|s| live_in[s].iter().copied())
        .collect();
    if let Term::Jump { moves, .. } = t {
        for (s, _) in moves {
            live.remove(s);
        }
    }
    live
}

fn live_before_term(t: &Term, mut live: Slots) -> Slots {
    for e in term_exprs(t) {
        e.slots(&mut |s| {
            live.insert(s);
        });
    }
    live
}

fn live_before_stmt(s: &Stmt, mut live: Slots) -> Slots {
    for d in written(s) {
        live.remove(&d);
    }
    for e in stmt_exprs(s) {
        e.slots(&mut |s| {
            live.insert(s);
        });
    }
    live
}

fn written(s: &Stmt) -> Vec<u16> {
    match s {
        Stmt::Set(Place::Slot(s), _) => vec![*s],
        Stmt::LetWord { hi, lo, .. } => vec![*hi, *lo],
        _ => vec![],
    }
}

fn liveness(f: &Func) -> LiveIn {
    let mut live_in: LiveIn = f.blocks.iter().map(|(i, _)| (*i, Slots::new())).collect();
    loop {
        let mut changed = false;
        for (i, b) in f.blocks.iter().rev() {
            let mut live = live_before_term(&b.term, live_after_term(&b.term, &live_in));
            for s in b.stmts.iter().rev() {
                live = live_before_stmt(s, live);
            }
            if live_in[i] != live {
                live_in.insert(*i, live);
                changed = true;
            }
        }
        if !changed {
            return live_in;
        }
    }
}

// ---------- 3. 不必要的寫入 ----------

/// 不算也沒關係：不會觸發 trap，也沒有副作用。少配置記憶體是可以的。
fn droppable(e: &Expr) -> bool {
    match e {
        Expr::MakeClosure(_, caps) => caps.iter().all(droppable),
        Expr::Global(_) => true,
        _ => e.is_simple(),
    }
}

fn drop_dead_stores(f: &mut Func) -> bool {
    let live_in = liveness(f);
    let mut changed = false;
    for (_, b) in f.blocks.iter_mut() {
        if let Term::Jump { target, moves } = &mut b.term {
            let wanted = &live_in[target];
            let before = moves.len();
            if let [(s, e)] = moves.as_slice()
                && !wanted.contains(s)
                && !droppable(e)
            {
                let (_, e) = moves.pop().unwrap();
                b.stmts.push(Stmt::Eval(e));
            }
            moves.retain(|(s, e)| wanted.contains(s) || !droppable(e));
            changed |= moves.len() != before;
        }

        let mut live = live_before_term(&b.term, live_after_term(&b.term, &live_in));
        let mut kept = Vec::new();
        for s in std::mem::take(&mut b.stmts).into_iter().rev() {
            let s = match s {
                Stmt::Set(Place::Slot(d), e) if !live.contains(&d) => {
                    changed = true;
                    Stmt::Eval(e)
                }
                s => s,
            };
            if matches!(&s, Stmt::Eval(e) if droppable(e)) {
                changed = true;
                continue;
            }
            live = live_before_stmt(&s, live);
            kept.push(s);
        }
        kept.reverse();
        b.stmts = kept;
    }
    changed
}

/// 存進一格、下一句第一個就讀它、之後不再用：直接留在 stack 上。
fn forward(f: &mut Func) -> bool {
    let live_in = liveness(f);
    let mut changed = false;
    for (_, b) in f.blocks.iter_mut() {
        let mut later: Vec<Stmt> = Vec::new(); // 倒過來放
        let mut after = live_after_term(&b.term, &live_in);
        while let Some(s) = b.stmts.pop() {
            let s = match s {
                Stmt::Set(Place::Slot(d), e) => {
                    let (reads, rewritten) = match later.last() {
                        Some(next) => (stmt_exprs(next), written(next).contains(&d)),
                        None => (term_exprs(&b.term), false),
                    };
                    let mut n = 0;
                    for r in reads {
                        r.slots(&mut |x| n += usize::from(x == d));
                    }
                    let mut e = Some(e);
                    if n == 1 && (rewritten || !after.contains(&d)) {
                        let roots = match later.last_mut() {
                            Some(next) => stmt_exprs_mut(next),
                            None => term_exprs_mut(&mut b.term),
                        };
                        for r in roots {
                            if fill_first(r, d, &mut e) != Walk::Next {
                                break;
                            }
                        }
                    }
                    match e {
                        None => {
                            changed = true;
                            continue;
                        }
                        Some(e) => Stmt::Set(Place::Slot(d), e),
                    }
                }
                s => s,
            };
            after = match later.last() {
                Some(next) => live_before_stmt(next, after),
                None => live_before_term(&b.term, after),
            };
            later.push(s);
        }
        later.reverse();
        b.stmts = later;
    }
    changed
}

#[derive(PartialEq)]
enum Walk {
    /// 到目前為止只放了簡單的值，可以繼續往後找
    Next,
    Stop,
}

/// 照計算的順序找 `slot`，找到就換成 `e`。前面只要做過任何運算就不能換，因為順序會變。
fn fill_first(at: &mut Expr, slot: u16, e: &mut Option<Expr>) -> Walk {
    if matches!(at, Expr::Slot(s) if *s == slot) {
        *at = e.take().unwrap();
        return Walk::Stop;
    }
    if at.is_simple() {
        return Walk::Next;
    }
    for c in at.children_mut() {
        if fill_first(c, slot, e) == Walk::Stop {
            return Walk::Stop;
        }
    }
    Walk::Stop
}

// ---------- 4. 共用格子 ----------

#[derive(Default)]
struct Graph {
    /// 不能放同一格的
    clash: HashMap<u16, Slots>,
    /// 一個抄自另一個，放同一格就不用抄
    copies: Vec<(u16, u16)>,
}

impl Graph {
    fn write(&mut self, d: u16, e: Option<&Expr>, live: &Slots) {
        self.clash.entry(d).or_default();
        let from = match e {
            Some(Expr::Slot(s)) => Some(*s),
            _ => None,
        };
        if let Some(s) = from {
            self.copies.push((d, s));
        }
        for &o in live {
            // 剛抄完時兩格的值一樣，放一起沒關係；之後有人改寫時，在那裡會記成衝突
            if o != d && Some(o) != from {
                self.add(d, o);
            }
        }
    }

    fn add(&mut self, a: u16, b: u16) {
        self.clash.entry(a).or_default().insert(b);
        self.clash.entry(b).or_default().insert(a);
    }
}

fn pack_slots(f: &mut Func) {
    let live_in = liveness(f);
    let mut g = Graph::default();
    for (_, b) in &f.blocks {
        if let Term::Jump { target, moves } = &b.term {
            for (i, (d, e)) in moves.iter().enumerate() {
                g.write(*d, Some(e), &live_in[target]);
                for (o, _) in &moves[..i] {
                    g.add(*d, *o);
                }
            }
        }
        let mut live = live_before_term(&b.term, live_after_term(&b.term, &live_in));
        for s in b.stmts.iter().rev() {
            match s {
                Stmt::Set(Place::Slot(d), e) => g.write(*d, Some(e), &live),
                Stmt::LetWord { hi, lo, .. } => {
                    g.write(*hi, None, &live);
                    g.write(*lo, None, &live);
                    g.add(*hi, *lo);
                }
                _ => {}
            }
            live = live_before_stmt(s, live);
        }
    }

    // 抄來抄去的先合成一組，再從小的編號開始分
    let mut group: HashMap<u16, u16> = g.clash.keys().map(|s| (*s, *s)).collect();
    for (a, b) in std::mem::take(&mut g.copies) {
        let (Some(&a), Some(&b)) = (group.get(&a), group.get(&b)) else {
            continue;
        };
        if a == b || g.clash[&a].contains(&b) {
            continue;
        }
        let moved = g.clash.remove(&b).unwrap();
        for o in moved {
            g.clash.get_mut(&o).unwrap().remove(&b);
            g.add(a, o);
        }
        for r in group.values_mut() {
            if *r == b {
                *r = a;
            }
        }
    }
    let mut order: Vec<u16> = g.clash.keys().copied().collect();
    order.sort_unstable();
    let mut color: HashMap<u16, u16> = HashMap::new();
    for s in order {
        let taken: HashSet<u16> = g.clash[&s]
            .iter()
            .filter_map(|o| color.get(o).copied())
            .collect();
        color.insert(s, (0..).find(|c| !taken.contains(c)).unwrap());
    }

    f.n_slots = color.values().map(|c| c + 1).max().unwrap_or(0);
    let at = |s: &mut u16| *s = color[&group[s]];
    for (_, b) in f.blocks.iter_mut() {
        for s in b.stmts.iter_mut() {
            for e in stmt_exprs_mut(s) {
                rename(e, &at);
            }
            match s {
                Stmt::Set(Place::Slot(d), _) => at(d),
                Stmt::LetWord { hi, lo, .. } => {
                    at(hi);
                    at(lo);
                }
                _ => {}
            }
        }
        b.stmts
            .retain(|s| !matches!(s, Stmt::Set(Place::Slot(d), Expr::Slot(e)) if d == e));
        for e in term_exprs_mut(&mut b.term) {
            rename(e, &at);
        }
        if let Term::Jump { moves, .. } = &mut b.term {
            for (d, _) in moves.iter_mut() {
                at(d);
            }
            moves.retain(|(d, e)| !matches!(e, Expr::Slot(s) if s == d));
        }
    }
}

fn rename(e: &mut Expr, at: &impl Fn(&mut u16)) {
    if let Expr::Slot(s) = e {
        at(s);
    }
    for c in e.children_mut() {
        rename(c, at);
    }
}

// ---------- 5. block 的順序 ----------

/// 盡量讓每個 block 後面就是它要去的地方。迴圈把判斷條件的 block 排在本體後面，
/// 每一圈就只有一次跳躍。
fn layout(f: &mut Func) {
    let mut order: Vec<usize> = Vec::new();
    let mut todo = vec![f.blocks[0].0];
    while let Some(start) = todo.pop() {
        let mut cur = Some(start);
        while let Some(i) = cur.filter(|i| !order.contains(i)) {
            order.push(i);
            cur = match &f.block(i).term {
                Term::Jump { target, .. } if order.contains(target) => None,
                Term::Jump { target, .. } => match loop_body(f, *target) {
                    Some(body) if !order.contains(&body) && !reachable(f, *target).contains(&i) => {
                        todo.push(*target);
                        Some(body)
                    }
                    _ => Some(*target),
                },
                Term::Branch(_, t, e) => {
                    let (first, second) = if order.contains(t) { (e, t) } else { (t, e) };
                    todo.push(*second);
                    Some(*first)
                }
                Term::Return(_) | Term::TailCall(..) => None,
            };
        }
    }
    let mut blocks: HashMap<usize, Block> = std::mem::take(&mut f.blocks).into_iter().collect();
    f.blocks = order
        .into_iter()
        .map(|i| (i, blocks.remove(&i).unwrap()))
        .collect();
}

/// `head` 是迴圈的開頭、而且以分支結尾時，哪一邊會繞回來
fn loop_body(f: &Func, head: usize) -> Option<usize> {
    let Term::Branch(_, t, e) = &f.block(head).term else {
        return None;
    };
    let back = |i: &usize| *i != head && reachable(f, *i).contains(&head);
    match (back(t), back(e)) {
        (true, false) => Some(*t),
        (false, true) => Some(*e),
        _ => None,
    }
}
