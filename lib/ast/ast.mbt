///|
/// Binary operators.
#derive(Eq, @debug.Debug)
pub(all) enum BinOp {
  Add
  Sub
  Mul
  Div
  IDiv
  Mod
  Pow
  Concat
  BAnd
  BOr
  BXor
  Shl
  Shr
  Eq
  Ne
  Lt
  Le
  Gt
  Ge
  And
  Or
}

///|
/// Unary operators.
#derive(Eq, @debug.Debug)
pub(all) enum UnOp {
  Neg
  BNot
  Not
  Len
}

///|
/// Compound assignment operators.
#derive(Eq, @debug.Debug)
pub(all) enum UpdateOp {
  Add
  Sub
  Mul
  Div
  IDiv
  Mod
  Pow
  Concat
  BAnd
  BOr
  Shl
  Shr
}

///|
/// An identifier with source line.
#derive(Eq, @debug.Debug)
pub(all) struct Ident {
  name : String
  line : Int32
}

///|
/// A destructuring target (used in declarations, generic for, and assignments).
#derive(Eq, @debug.Debug)
pub(all) enum Target {
  Name(Ident)
  Index(Expr, Expr, Int32) // base, key, line (valid only in assignments)
  Pattern(Pattern)
}

///|
/// A table destructuring pattern `{ f1, f2, ...rest }`.
#derive(Eq, @debug.Debug)
pub(all) struct Pattern {
  fields : Array[PatField]
  rest : Target?
  pos_count : Int32
  line : Int32
}

///|
/// A single field in a destructuring pattern.
#derive(Eq, @debug.Debug)
pub(all) enum PatKey {
  Pos(Int32)
  Named(String)
}

///|
/// Pattern field with optional lazy default expression.
#derive(Eq, @debug.Debug)
pub(all) struct PatField {
  key : PatKey
  target : Target
  default : Expr?
  line : Int32
}

///|
/// Function parameter with optional default expression.
#derive(Eq, @debug.Debug)
pub(all) struct Param {
  name : Ident
  default : Expr?
}

///|
/// Function literal `fn(params, ...rest) body end`.
#derive(Eq, @debug.Debug)
pub(all) struct FnLit {
  params : Array[Param]
  rest : Ident?
  body : Block
  line : Int32
}

///|
/// Entry in a table constructor or call argument list.
#derive(Eq, @debug.Debug)
pub(all) enum Field {
  Positional(Expr, Int32)
  Named(String, Expr, Int32)
  Computed(Expr, Expr, Int32)
  Spread(Expr, Int32)
}

///|
/// Conditional branch `if/elseif cond then body`.
#derive(Eq, @debug.Debug)
pub(all) struct IfBranch {
  cond : Expr
  body : Block
  line : Int32
}

///|
/// Control-flow constructs usable both as statements and expressions.
#derive(Eq, @debug.Debug)
pub(all) enum Control {
  If(Array[IfBranch], Block?, Int32)
  Do(String?, Block, Int32)
  While(String?, Expr, Block, Int32)
  Repeat(String?, Block, Expr, Int32)
  ForNum(String?, Ident, Expr, Expr, Expr?, Block, Int32)
  ForIn(String?, Target, Expr, Block, Int32)
}

///|
/// Declaration kinds.
#derive(Eq, @debug.Debug)
pub(all) enum DeclKind {
  Local
  Const
  ConstRec
  ConstClose
}

///|
/// A lexical body (sequence of statements; exit statements appear last).
#derive(Eq, @debug.Debug)
pub(all) struct Block {
  stmts : Array[Stmt]
  line : Int32
}

///|
/// A single suffix step in a short-circuiting optional chain (`?.` / `?[...]`).
#derive(Eq, @debug.Debug)
pub(all) enum ChainStep {
  Index(Expr, Int32)
  OptIndex(Expr, Int32)
  Call(Array[Field], Int32)
}

///|
/// Statements in a body.
#derive(Eq, @debug.Debug)
pub(all) enum Stmt {
  Decl(DeclKind, Target, Expr, Int32)
  Assign(Target, Expr, Int32)
  Update(Target, UpdateOp, Expr, Int32)
  Call(Expr, Array[Field], Int32)
  OptCall(Expr, Array[ChainStep], Int32)
  Control(Control)
  Return(Expr?, Int32)
  Yield(Expr, Int32) // `=> expr`
  Break(String?, Expr?, Int32)
  Continue(String?, Int32)
}

///|
/// Expressions.
#derive(Eq, @debug.Debug)
pub(all) enum Expr {
  Nil(Int32)
  Bool(Bool, Int32)
  Num(Double, Int32)
  Str(Bytes, Int32)
  Name(Ident)
  Paren(Expr, Int32)
  Fn(FnLit)
  Table(Array[Field], Int32)
  ConstTable(Array[Field], Int32)
  Index(Expr, Expr, Int32)
  OptChain(Expr, Array[ChainStep], Int32)
  Call(Expr, Array[Field], Int32)
  Unary(UnOp, Expr, Int32)
  Binary(BinOp, Expr, Expr, Int32)
  Control(Control)
}

///|
/// Extract 1-based line number from an expression.
pub fn Expr::line(self : Expr) -> Int32 {
  match self {
    Nil(l)
    | Bool(_, l)
    | Num(_, l)
    | Str(_, l)
    | Paren(_, l)
    | Table(_, l)
    | ConstTable(_, l)
    | Index(_, _, l)
    | OptChain(_, _, l)
    | Call(_, _, l)
    | Unary(_, _, l)
    | Binary(_, _, _, l) => l
    Name(id) => id.line
    Fn(f) => f.line
    Control(c) => c.line()
  }
}

///|
/// Extract 1-based line number from a control construct.
pub fn Control::line(self : Control) -> Int32 {
  match self {
    If(_, _, l)
    | Do(_, _, l)
    | While(_, _, _, l)
    | Repeat(_, _, _, l)
    | ForNum(_, _, _, _, _, _, l)
    | ForIn(_, _, _, _, l) => l
  }
}

///|
/// Extract 1-based line number from a target.
pub fn Target::line(self : Target) -> Int32 {
  match self {
    Name(id) => id.line
    Index(_, _, l) => l
    Pattern(p) => p.line
  }
}

///|
/// Parser error with 1-based line number.
#derive(Eq, @debug.Debug)
pub(all) suberror ParseError {
  ParseError(Int32, String)
}
