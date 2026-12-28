mod lower;
mod opt;
pub use lower::*;

use crate::backend::hir::PrimOpKind;

pub struct Program {
    pub funcs: Vec<Func>,
    pub init: Func,
    pub externs: Vec<String>,
    pub n_globals: u32,
}

pub struct Func {
    pub name: String,
    pub n_args: u8,
    /// 最多 255，`lower_program` 會檢查
    pub n_slots: u16,
    pub blocks: Vec<(usize, Block)>,
}

pub struct Block {
    pub stmts: Vec<Stmt>,
    pub term: Term,
}

pub enum Expr {
    Char(char),
    Int(i32),
    Arg(u8),
    Slot(u16),
    Prim(PrimOpKind, Vec<Expr>),
    Nil,
    True,
    Call(Callee, Vec<Expr>),
    Cap(u8),                       // ldenv
    Global(u16),                   // ldglobal
    MakeClosure(usize, Vec<Expr>), // 函式編號、captures
}
pub enum Place {
    Arg(u8),
    Slot(u16),
    Global(u16),
}

pub enum Stmt {
    Set(Place, Expr),
    Eval(Expr),
    LetWord { hi: u16, lo: u16, addr: Expr },
}

pub enum Term {
    Return(Expr),
    /// 先依序 push 所有值，再倒著存進各個 slot
    Jump {
        target: usize,
        moves: Vec<(u16, Expr)>,
    },
    /// 值是 #nil 時走第二個
    Branch(Expr, usize, usize),
    TailCall(Callee, Vec<Expr>),
}

pub enum Callee {
    Func(usize),
    SelfFn,
    Extern(usize),
    Closure(Box<Expr>),
}
