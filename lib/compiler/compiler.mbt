///|
/// Lexical builtin lookup matching `LoadBuiltin` IDs in `zua/lib/bytecode`.
fn builtin_id(name : String) -> Int32? {
  match name {
    "require" => Some(@bytecode.BUILTIN_REQUIRE)
    "error" => Some(@bytecode.BUILTIN_ERROR)
    "type" => Some(@bytecode.BUILTIN_TYPE)
    "tostring" => Some(@bytecode.BUILTIN_TOSTRING)
    "pcall" => Some(@bytecode.BUILTIN_PCALL)
    "setmetatable" => Some(@bytecode.BUILTIN_SETMETATABLE)
    _ => None
  }
}

///|
/// Destination context for compiling expressions and blocks.
#derive(Eq)
priv enum Sink {
  Return
  Single(Int32) // dst_reg
  Discard
}

///|
/// Control-flow completion status of a block or statement.
#derive(Eq)
priv enum ExitKind {
  Normal
  Yielded
  Jumped
}

///|
/// Resolved variable binding.
priv enum VarRef {
  Local(Int32)
  Upval(Int32)
  Builtin(Int32)
}

///|
/// Metadata for a local binding inside a lexical scope.
priv struct LocalVar {
  reg : Int32
  is_const : Bool
  decl_order : Int32 // non-negative inside a `repeat` body scope; -1 otherwise
}

///|
/// Active lexical scope within a function.
priv struct Scope {
  base_reg : Int32
  locals : Map[String, LocalVar]
  mut has_close : Bool
  mut has_upval : Bool
  is_repeat_body : Bool
  mut decl_count : Int32
  mut collecting_test_refs : Bool
  test_ref_orders : Array[(Int32, String)]
}

///|
/// Active upvalue metadata parallel to `Proto.upvals`.
priv struct UpvalInfo {
  is_const : Bool
}

///|
/// Enclosing loop or `do` block target for `break` / `continue`.
priv struct LabelState {
  name : String?
  is_do : Bool
  is_repeat : Bool
  sink : Sink
  break_scope_idx : Int32
  continue_scope_idx : Int32
  break_jumps : Array[Int32]
  continue_jumps : Array[Int32]
  repeat_continues : Array[(Int32, Int32)] // (continue_line, decl_count_at_continue)
}

///|
/// A destructuring target after static checks. Declarations and assignments
/// share one destructuring walk and differ only in their leaves: `Declare`
/// binds immediately, so later defaults can see it, while the assignment
/// leaves are written after the whole pattern has been read.
priv enum PrepTarget {
  Skip // `_`
  Declare(String, Int32, Bool) // name, reg, is_const
  Local(Int32)
  Upval(Int32)
  Index(Int32, Int32) // base_reg, key_reg
  Pattern(Array[PrepPatField], PrepTarget?, Int32, Int32) // fields, rest, pos_count, line
}

///|
priv struct PrepPatField {
  key : @ast.PatKey
  target : PrepTarget
  default : @ast.Expr?
  line : Int32
}

///|
/// Per-function compiler state.
priv struct FnState {
  source : String
  line_defined : Int32
  param_names : Array[Bytes]
  has_rest : Bool
  parent : FnState?
  scopes : Array[Scope]
  labels : Array[LabelState]
  code : Array[@bytecode.Op]
  lines : Array[Int32]
  consts : Array[@bytecode.ConstVal]
  const_index : Map[ConstKey, Int32]
  protos : Array[@bytecode.Proto]
  upvals : Array[@bytecode.UpvalDesc]
  upval_infos : Array[UpvalInfo]
  upval_map : Map[String, Int32]
  mut next_reg : Int32
  mut max_regs : Int32
  mut line : Int32
}

///|
fn FnState::new(
  source : String,
  line_defined : Int32,
  param_names : Array[Bytes],
  has_rest : Bool,
  parent : FnState?,
) -> FnState {
  {
    source,
    line_defined,
    param_names,
    has_rest,
    parent,
    scopes: [],
    labels: [],
    code: [],
    lines: [],
    consts: [],
    const_index: Map([]),
    protos: [],
    upvals: [],
    upval_infos: [],
    upval_map: Map([]),
    next_reg: 0,
    max_regs: 0,
    line: line_defined,
  }
}

///|
fn FnState::to_proto(self : FnState) -> @bytecode.Proto {
  {
    source: self.source,
    line_defined: self.line_defined,
    param_names: self.param_names,
    has_rest: self.has_rest,
    max_regs: self.max_regs,
    code: self.code,
    lines: self.lines,
    consts: self.consts,
    protos: self.protos,
    upvals: self.upvals,
  }
}

///|
fn FnState::cur_pc(self : FnState) -> Int32 {
  self.code.length()
}

///|
fn FnState::emit(self : FnState, op : @bytecode.Op) -> Int32 {
  let pc = self.code.length()
  self.code.push(op)
  self.lines.push(self.line)
  pc
}

///|
fn FnState::emit_jump(
  self : FnState,
  make_op : (Int32) -> @bytecode.Op,
) -> Int32 {
  self.emit(make_op(0))
}

///|
fn FnState::patch_jump(self : FnState, pc : Int32, target : Int32) -> Unit {
  self.code[pc] = match self.code[pc] {
    Jump(_) => Jump(target)
    JumpIfFalse(r, _) => JumpIfFalse(r, target)
    JumpIfTrue(r, _) => JumpIfTrue(r, target)
    JumpIfNotNil(r, _) => JumpIfNotNil(r, target)
    JumpIfNil(r, _) => JumpIfNil(r, target)
    JumpIfNotTable(r, _) => JumpIfNotTable(r, target)
    ForPrep(b, _) => ForPrep(b, target)
    op => op
  }
}

///|
fn FnState::alloc_regs(self : FnState, count : Int32) -> Int32 {
  let base = self.next_reg
  self.next_reg = self.next_reg + count
  if self.next_reg > self.max_regs {
    self.max_regs = self.next_reg
  }
  base
}

///|
fn FnState::alloc_reg(self : FnState) -> Int32 {
  self.alloc_regs(1)
}

///|
fn FnState::free_to(self : FnState, reg : Int32) -> Unit {
  if reg < self.next_reg {
    self.next_reg = reg
  }
}

///|
fn FnState::has_active_close(self : FnState) -> Bool {
  for s in self.scopes {
    if s.has_close {
      return true
    }
  }
  false
}

///|
/// Open a lexical scope whose registers start at `base` (default: the next free
/// register) and return its index.
fn FnState::push_scope(
  self : FnState,
  is_repeat_body~ : Bool = false,
  base? : Int32,
) -> Int32 {
  self.scopes.push({
    base_reg: base.unwrap_or(self.next_reg),
    locals: Map([]),
    has_close: false,
    has_upval: false,
    is_repeat_body,
    decl_count: 0,
    collecting_test_refs: false,
    test_ref_orders: [],
  })
  self.scopes.length() - 1
}

///|
fn FnState::pop_scope(self : FnState, emit_close : Bool) -> Unit {
  match self.scopes.pop() {
    Some(scope) => {
      if emit_close && (scope.has_close || scope.has_upval) {
        let _ = self.emit(CloseTo(scope.base_reg))
      }
      self.free_to(scope.base_reg)
    }
    None => ()
  }
}

///|
fn FnState::declare_local(
  self : FnState,
  name : String,
  reg : Int32,
  is_const : Bool,
) -> Unit {
  let scope = self.scopes[self.scopes.length() - 1]
  let ord = if scope.is_repeat_body {
    let o = scope.decl_count
    scope.decl_count = o + 1
    o
  } else {
    -1
  }
  scope.locals[name] = { reg, is_const, decl_order: ord, }
}

///|
fn FnState::check_not_builtin(
  _self : FnState,
  name : String,
  line : Int32,
) -> Unit raise @diagnostic.SyntaxError {
  if builtin_id(name) is Some(_) {
    raise @diagnostic.SyntaxError(line, "cannot rebind " + name)
  }
}

///|
/// Hashable identity for pooled constants. Numbers compare by bit pattern so
/// that `0.0` and `-0.0` stay distinct.
#derive(Eq, Hash)
priv enum ConstKey {
  Num(UInt64)
  Str(Bytes)
}

///|
/// Return the pool index for `key`, appending `val` on first use.
fn FnState::intern_const(
  self : FnState,
  key : ConstKey,
  val : @bytecode.ConstVal,
) -> Int32 {
  match self.const_index.get(key) {
    Some(idx) => idx
    None => {
      let idx = self.consts.length()
      self.consts.push(val)
      self.const_index[key] = idx
      idx
    }
  }
}

///|
fn FnState::const_num(self : FnState, v : Double) -> Int32 {
  self.intern_const(Num(v.reinterpret_as_uint64()), Num(v))
}

///|
fn FnState::const_bytes(self : FnState, b : Bytes) -> Int32 {
  self.intern_const(Str(b), Str(b))
}

///|
fn FnState::const_str(self : FnState, s : String) -> Int32 {
  self.const_bytes(@utf8.encode(s))
}

///|
fn FnState::const_key_list(self : FnState, keys : Array[Bytes]) -> Int32 {
  let idx = self.consts.length()
  self.consts.push(KeyList(keys))
  idx
}

///|
/// Resolve a variable recursively up through enclosing functions, capturing upvalues.
fn FnState::resolve_upval_in_parent(
  self : FnState,
  name : String,
) -> (Int32, Bool)? {
  match self.upval_map.get(name) {
    Some(idx) => return Some((idx, self.upval_infos[idx].is_const))
    None => ()
  }
  let parent = match self.parent {
    Some(p) => p
    None => return None
  }
  // Search parent's local scopes from innermost to outermost.
  for i = parent.scopes.length() - 1; i >= 0; i = i - 1 {
    let scope = parent.scopes[i]
    match scope.locals.get(name) {
      Some(lv) => {
        scope.has_upval = true
        if scope.collecting_test_refs && lv.decl_order >= 0 {
          scope.test_ref_orders.push((lv.decl_order, name))
        }
        let idx = self.upvals.length()
        self.upvals.push({ in_stack: true, index: lv.reg, name, })
        self.upval_infos.push({ is_const: lv.is_const, })
        self.upval_map[name] = idx
        return Some((idx, lv.is_const))
      }
      None => ()
    }
  }
  // Otherwise recursively capture from grandparent.
  match parent.resolve_upval_in_parent(name) {
    Some((parent_uv_idx, is_const)) => {
      let idx = self.upvals.length()
      self.upvals.push({ in_stack: false, index: parent_uv_idx, name, })
      self.upval_infos.push({ is_const, })
      self.upval_map[name] = idx
      Some((idx, is_const))
    }
    None => None
  }
}

///|
fn FnState::resolve_var(
  self : FnState,
  name : String,
  line : Int32,
  is_write : Bool,
) -> VarRef raise @diagnostic.SyntaxError {
  // Check current function's lexical scopes innermost-first.
  for i = self.scopes.length() - 1; i >= 0; i = i - 1 {
    let scope = self.scopes[i]
    match scope.locals.get(name) {
      Some(lv) => {
        if scope.collecting_test_refs && lv.decl_order >= 0 {
          scope.test_ref_orders.push((lv.decl_order, name))
        }
        if is_write && lv.is_const {
          raise @diagnostic.SyntaxError(line, "cannot assign to " + name)
        }
        return Local(lv.reg)
      }
      None => ()
    }
  }
  // Check enclosing functions (upvalues).
  match self.resolve_upval_in_parent(name) {
    Some((uv_idx, is_const)) => {
      if is_write && is_const {
        raise @diagnostic.SyntaxError(line, "cannot assign to " + name)
      }
      return Upval(uv_idx)
    }
    None => ()
  }
  // Check lexical const builtins.
  match builtin_id(name) {
    Some(id) => {
      if is_write {
        raise @diagnostic.SyntaxError(line, "cannot assign to " + name)
      }
      Builtin(id)
    }
    None => raise @diagnostic.SyntaxError(line, "unknown name " + name)
  }
}

///|
fn FnState::emit_load_var(self : FnState, vref : VarRef, dst : Int32) -> Unit {
  match vref {
    Local(reg) => if reg != dst { let _ = self.emit(Move(dst, reg)) }
    Upval(idx) => {
      let _ = self.emit(GetUpval(dst, idx))
    }
    Builtin(id) => {
      let _ = self.emit(LoadBuiltin(dst, id))
    }
  }
}

///|
fn FnState::emit_store_var(self : FnState, vref : VarRef, src : Int32) -> Unit {
  match vref {
    Local(reg) => if reg != src { let _ = self.emit(Move(reg, src)) }
    Upval(idx) => {
      let _ = self.emit(SetUpval(idx, src))
    }
    Builtin(_) => abort("unreachable: validated before store")
  }
}

///|
fn FnState::emit_binop(
  self : FnState,
  op : @ast.BinOp,
  dst : Int32,
  l : Int32,
  r : Int32,
) -> Unit {
  let _ = self.emit(
    match op {
      Add => Add(dst, l, r)
      Sub => Sub(dst, l, r)
      Mul => Mul(dst, l, r)
      Div => Div(dst, l, r)
      IDiv => IDiv(dst, l, r)
      Mod => Mod(dst, l, r)
      Pow => Pow(dst, l, r)
      Concat => Concat(dst, l, r)
      BAnd => BAnd(dst, l, r)
      BOr => BOr(dst, l, r)
      BXor => BXor(dst, l, r)
      Shl => Shl(dst, l, r)
      Shr => Shr(dst, l, r)
      Eq => Eq(dst, l, r)
      Ne => Ne(dst, l, r)
      Lt => Lt(dst, l, r)
      Le => Le(dst, l, r)
      Gt => Gt(dst, l, r)
      Ge => Ge(dst, l, r)
      And | Or => abort("unreachable: short-circuit handled separately")
    },
  )
}

///|
/// Enter a loop or `do` block that `break` / `continue` can target.
fn FnState::push_label(
  self : FnState,
  name : String?,
  line : Int32,
  sink : Sink,
  break_scope_idx~ : Int32,
  continue_scope_idx~ : Int32,
  is_do~ : Bool = false,
  is_repeat~ : Bool = false,
) -> LabelState raise @diagnostic.SyntaxError {
  if name is Some(n) && self.labels.iter().any(fn(l) { l.name == name }) {
    raise @diagnostic.SyntaxError(line, "duplicate label " + n)
  }
  let label : LabelState = {
    name,
    is_do,
    is_repeat,
    sink,
    break_scope_idx,
    continue_scope_idx,
    break_jumps: [],
    continue_jumps: [],
    repeat_continues: [],
  }
  self.labels.push(label)
  label
}

///|
/// Leave the innermost label; its breaks land here.
fn FnState::pop_label(self : FnState) -> Unit {
  if self.labels.pop() is Some(label) {
    self.patch_here(label.break_jumps)
  }
}

///|
/// Point pending jumps at the next instruction.
fn FnState::patch_here(self : FnState, jumps : Array[Int32]) -> Unit {
  for pc in jumps {
    self.patch_jump(pc, self.cur_pc())
  }
}

///|
/// Build a table constructor into `dst` and return `dst`.
fn FnState::build_table(
  self : FnState,
  fields : Array[@ast.Field],
  dst : Int32,
) -> Unit raise @diagnostic.SyntaxError {
  let _ = self.emit(NewTable(dst))
  let cursor = self.alloc_reg()
  let zero_idx = self.const_num(0.0)
  let _ = self.emit(LoadConst(cursor, zero_idx))
  let n = fields.length()
  for i = 0; i < n; i = i + 1 {
    match fields[i] {
      Named(k, v, line) => {
        self.line = line
        let k_reg = self.alloc_reg()
        let _ = self.emit(LoadConst(k_reg, self.const_str(k)))
        let v_reg = self.alloc_reg()
        self.compile_expr_into(v, v_reg)
        let _ = self.emit(RawSet(dst, k_reg, v_reg))
        self.free_to(k_reg)
      }
      Computed(k, v, line) => {
        self.line = line
        let k_reg = self.alloc_reg()
        self.compile_expr_into(k, k_reg)
        let v_reg = self.alloc_reg()
        self.compile_expr_into(v, v_reg)
        let _ = self.emit(RawSet(dst, k_reg, v_reg))
        self.free_to(k_reg)
      }
      Spread(e, line) => {
        self.line = line
        let v_reg = self.alloc_reg()
        self.compile_expr_into(e, v_reg)
        let _ = self.emit(TableSpread(dst, cursor, v_reg))
        self.free_to(v_reg)
      }
      Positional(e, line) => {
        self.line = line
        let v_reg = self.alloc_reg()
        self.compile_expr_into(e, v_reg)
        let _ = self.emit(TablePush(dst, cursor, v_reg))
        self.free_to(v_reg)
      }
    }
  }
  self.free_to(cursor)
}

///|
/// Compile a function literal and push its Proto into `self.protos`, returning its index.
fn FnState::compile_fn(
  self : FnState,
  fn_lit : @ast.FnLit,
) -> Int32 raise @diagnostic.SyntaxError {
  let param_names : Array[Bytes] = []
  let seen : Map[String, Bool] = Map([])
  for p in fn_lit.params {
    let name = p.name.name
    if name == "_" {
      raise @diagnostic.SyntaxError(p.name.line, "expected a binding name")
    }
    self.check_not_builtin(name, p.name.line)
    if seen.contains(name) {
      raise @diagnostic.SyntaxError(p.name.line, "duplicate binding " + name)
    }
    seen[name] = true
    param_names.push(@utf8.encode(name))
  }
  let has_rest = match fn_lit.rest {
    Some(r) => {
      if r.name == "_" {
        raise @diagnostic.SyntaxError(r.line, "expected a binding name")
      }
      self.check_not_builtin(r.name, r.line)
      if seen.contains(r.name) {
        raise @diagnostic.SyntaxError(r.line, "duplicate binding " + r.name)
      }
      seen[r.name] = true
      true
    }
    None => false
  }
  let child = FnState::new(
    self.source,
    fn_lit.line,
    param_names,
    has_rest,
    Some(self),
  )
  let _ = child.push_scope()
  // Reserve fixed param slots 0..params.length()-1 and optional rest slot.
  let nparams = fn_lit.params.length()
  let _ = child.alloc_regs(nparams + (if has_rest { 1 } else { 0 }))
  // Evaluate parameter defaults left-to-right with earlier params already in scope.
  for i = 0; i < nparams; i = i + 1 {
    let p = fn_lit.params[i]
    match p.default {
      Some(def_expr) => {
        child.line = def_expr.line()
        let skip = child.emit_jump(fn(pc) { JumpIfNotNil(i, pc) })
        child.compile_expr_into(def_expr, i)
        child.patch_jump(skip, child.cur_pc())
      }
      None => ()
    }
    child.declare_local(p.name.name, i, false)
  }
  match fn_lit.rest {
    Some(r) => child.declare_local(r.name, nparams, false)
    None => ()
  }
  let _ = child.compile_block(fn_lit.body, Return)
  child.pop_scope(false)
  let _ = child.emit(ReturnNil)
  let idx = self.protos.length()
  self.protos.push(child.to_proto())
  idx
}

///|
/// Emit a call to the callable already stored in top register `func_reg`.
/// Caller must ensure `func_reg == self.next_reg - 1`, and frees `func_reg` afterward.
fn FnState::emit_call_on_reg(
  self : FnState,
  func_reg : Int32,
  fields : Array[@ast.Field],
  line : Int32,
  sink : Sink,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = line
  let ret_reg = if sink is Single(dst) { dst } else { func_reg }
  // Pending `const close` handles must outlive the call, so it cannot be a tail call.
  let is_tail = sink is Return && !self.has_active_close()
  let op : @bytecode.Op = if fields.iter().all(fn(f) { f is Positional(_, _) }) {
    // Arguments occupy contiguous slots func_reg+1..
    let nargs = fields.length()
    let first = self.alloc_regs(nargs)
    for i, field in fields {
      if field is Positional(arg, _) {
        self.compile_expr_into(arg, first + i)
      }
    }
    if is_tail {
      TailCall(func_reg, nargs)
    } else {
      Call(func_reg, nargs, ret_reg)
    }
  } else {
    let args_reg = self.alloc_reg()
    self.build_table(fields, args_reg)
    if is_tail {
      TailCallNamed(func_reg, args_reg)
    } else {
      CallNamed(func_reg, args_reg, ret_reg)
    }
  }
  self.line = line
  let _ = self.emit(op)
  if sink is Return {
    let _ = self.emit(Return(func_reg))
  }
  self.free_to(func_reg + 1)
}

///|
/// Compile a call expression in the given `Sink`.
fn FnState::compile_call(
  self : FnState,
  callee : @ast.Expr,
  fields : Array[@ast.Field],
  line : Int32,
  sink : Sink,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = line
  let func_reg = self.alloc_reg()
  self.compile_expr_into(callee, func_reg)
  self.emit_call_on_reg(func_reg, fields, line, sink)
  self.free_to(func_reg)
}

///|
/// Compile a short-circuiting optional indexing chain in the given `Sink`.
fn FnState::compile_opt_chain(
  self : FnState,
  base : @ast.Expr,
  steps : Array[@ast.ChainStep],
  line : Int32,
  sink : Sink,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = line
  let cur_reg = self.alloc_reg()
  self.compile_expr_into(base, cur_reg)
  let short_jumps : Array[Int32] = []
  let n = steps.length()
  for i = 0; i < n; i = i + 1 {
    let is_last = i == n - 1
    match steps[i] {
      OptIndex(key_expr, step_line) => {
        self.line = step_line
        short_jumps.push(self.emit_jump(fn(pc) { JumpIfNotTable(cur_reg, pc) }))
        let key_reg = self.alloc_reg()
        self.compile_expr_into(key_expr, key_reg)
        self.line = step_line
        let _ = self.emit(GetTable(cur_reg, cur_reg, key_reg))
        self.free_to(cur_reg + 1)
      }
      Index(key_expr, step_line) => {
        let key_reg = self.alloc_reg()
        self.compile_expr_into(key_expr, key_reg)
        self.line = step_line
        let _ = self.emit(GetTable(cur_reg, cur_reg, key_reg))
        self.free_to(cur_reg + 1)
      }
      Call(fields, step_line) =>
        self.emit_call_on_reg(
          cur_reg,
          fields,
          step_line,
          if is_last && !(sink is Single(_)) {
            sink
          } else {
            Single(cur_reg)
          },
        )
    }
  }
  match sink {
    Return => {
      if !(steps.last() is Some(Call(_, _))) {
        let _ = self.emit(Return(cur_reg))
      }
      self.patch_here(short_jumps)
      let _ = self.emit(ReturnNil)
    }
    Single(dst) => {
      if dst != cur_reg {
        let _ = self.emit(Move(dst, cur_reg))
      }
      let done_jmp = self.emit_jump(fn(pc) { Jump(pc) })
      self.patch_here(short_jumps)
      let _ = self.emit(LoadNil(dst, 1))
      self.patch_jump(done_jmp, self.cur_pc())
    }
    Discard => self.patch_here(short_jumps)
  }
  self.free_to(cur_reg)
}

///|
/// The register of a plain local, for reading it in place without a `Move`.
fn FnState::local_reg(
  self : FnState,
  expr : @ast.Expr,
) -> Int32? raise @diagnostic.SyntaxError {
  if expr is Name(id) && self.resolve_var(id.name, id.line, false) is Local(reg) {
    Some(reg)
  } else {
    None
  }
}

///|
/// Evaluate the last operand of an instruction, allocating only if needed.
/// Earlier operands must use `first_operand`: a later one might assign to them.
fn FnState::last_operand(
  self : FnState,
  expr : @ast.Expr,
) -> Int32 raise @diagnostic.SyntaxError {
  match self.local_reg(expr) {
    Some(reg) => reg
    None => {
      let reg = self.alloc_reg()
      self.compile_expr_into(expr, reg)
      reg
    }
  }
}

///|
/// Evaluate an operand that is followed by `next`. A local can be read in place
/// only when evaluating `next` cannot change it; otherwise copy it to `dst`.
fn FnState::first_operand(
  self : FnState,
  expr : @ast.Expr,
  next : @ast.Expr,
  dst : Int32,
) -> Int32 raise @diagnostic.SyntaxError {
  if next is (Name(_) | Num(_, _) | Str(_, _) | Bool(_, _) | Nil(_)) &&
    self.local_reg(expr) is Some(reg) {
    return reg
  }
  self.compile_expr_into(expr, dst)
  dst
}

///|
/// Compile an expression producing a single scalar value in `dst`. Nothing may
/// read `dst` until this returns, so it also serves as scratch space.
fn FnState::compile_expr_into(
  self : FnState,
  expr : @ast.Expr,
  dst : Int32,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = expr.line()
  match expr {
    Nil(_) => {
      let _ = self.emit(LoadNil(dst, 1))
    }
    Bool(b, _) => {
      let _ = self.emit(LoadBool(dst, b))
    }
    Num(v, _) => {
      let _ = self.emit(LoadConst(dst, self.const_num(v)))
    }
    Str(b, _) => {
      let _ = self.emit(LoadConst(dst, self.const_bytes(b)))
    }
    Name(id) => {
      let vref = self.resolve_var(id.name, id.line, false)
      self.emit_load_var(vref, dst)
    }
    Paren(inner, _) => self.compile_expr_into(inner, dst)
    Fn(fn_lit) => {
      let proto_idx = self.compile_fn(fn_lit)
      self.line = fn_lit.line
      let _ = self.emit(Closure(dst, proto_idx))
    }
    Table(fields, _) => self.build_table(fields, dst)
    ConstTable(fields, line) => {
      self.build_table(fields, dst)
      self.line = line
      let _ = self.emit(Snapshot(dst))
    }
    Index(base, key, line) => {
      let temp_base = self.next_reg
      let base_reg = self.first_operand(base, key, dst)
      let key_reg = self.last_operand(key)
      self.line = line
      let _ = self.emit(GetTable(dst, base_reg, key_reg))
      self.free_to(temp_base)
    }
    OptChain(base, steps, line) =>
      self.compile_opt_chain(base, steps, line, Single(dst))
    Call(callee, fields, line) =>
      self.compile_call(callee, fields, line, Single(dst))
    Unary(op, inner, line) => {
      self.compile_expr_into(inner, dst)
      self.line = line
      let _ = self.emit(
        match op {
          Neg => Neg(dst, dst)
          BNot => BNot(dst, dst)
          Not => Not(dst, dst)
          Len => Len(dst, dst)
        },
      )
    }
    Binary(_, _, _, _) => {
      // Walk the left spine with a loop, so `a + b + c + ...` needs neither
      // native recursion nor one register per term.
      let spine : Array[(@ast.BinOp, @ast.Expr, Int32)] = []
      let mut left = expr
      while left is Binary(op, l, r, line) {
        spine.push((op, r, line))
        left = l
      }
      let mut acc = dst
      match spine.last() {
        Some((op, right, _)) if !(op is (And | Or)) =>
          acc = self.first_operand(left, right, dst)
        _ => self.compile_expr_into(left, dst)
      }
      while spine.pop() is Some((op, right, line)) {
        match op {
          And | Or => {
            let end_jmp = self.emit_jump(fn(pc) {
              if op is And {
                JumpIfFalse(dst, pc)
              } else {
                JumpIfTrue(dst, pc)
              }
            })
            self.compile_expr_into(right, dst)
            self.patch_jump(end_jmp, self.cur_pc())
          }
          _ => {
            let temp_base = self.next_reg
            let r = self.last_operand(right)
            self.line = line
            self.emit_binop(op, dst, acc, r)
            self.free_to(temp_base)
          }
        }
        acc = dst
      }
    }
    Control(ctrl) => self.compile_control(ctrl, Single(dst))
  }
}

///|
/// Compile an expression discarding its result (still executing side effects).
fn FnState::compile_expr_discard(
  self : FnState,
  expr : @ast.Expr,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = expr.line()
  match expr {
    Call(callee, fields, line) =>
      self.compile_call(callee, fields, line, Discard)
    OptChain(base, steps, line) =>
      self.compile_opt_chain(base, steps, line, Discard)
    Control(ctrl) => self.compile_control(ctrl, Discard)
    Paren(inner, _) => self.compile_expr_discard(inner)
    Nil(_) | Bool(_, _) | Num(_, _) | Str(_, _) | Fn(_) => ()
    _ => {
      let tmp = self.alloc_reg()
      self.compile_expr_into(expr, tmp)
      self.free_to(tmp)
    }
  }
}

///|
/// Emit an optional single expression into `sink`.
fn FnState::emit_send(
  self : FnState,
  sink : Sink,
  expr_opt : @ast.Expr?,
) -> Unit raise @diagnostic.SyntaxError {
  match sink {
    Return =>
      match expr_opt {
        None => {
          let _ = self.emit(ReturnNil)
        }
        Some(Paren(inner, _)) => self.emit_send(Return, Some(inner))
        Some(Control(ctrl)) => self.compile_control(ctrl, Return)
        Some(Call(callee, fields, line)) =>
          self.compile_call(callee, fields, line, Return)
        Some(OptChain(base, steps, line)) =>
          self.compile_opt_chain(base, steps, line, Return)
        Some(e) => {
          let r = self.alloc_reg()
          self.compile_expr_into(e, r)
          let _ = self.emit(Return(r))
          self.free_to(r)
        }
      }
    Single(dst) =>
      match expr_opt {
        None => {
          let _ = self.emit(LoadNil(dst, 1))
        }
        Some(e) => self.compile_expr_into(e, dst)
      }
    Discard =>
      match expr_opt {
        None => ()
        Some(e) => self.compile_expr_discard(e)
      }
  }
}

///|
/// Emit normal-completion `nil` result for `sink`.
fn FnState::emit_empty_result(self : FnState, sink : Sink) -> Unit {
  match sink {
    Single(dst) => {
      let _ = self.emit(LoadNil(dst, 1))
    }
    Return => {
      let _ = self.emit(ReturnNil)
    }
    Discard => ()
  }
}

///|
/// Check a declaration target and reserve one register per bound name, so the
/// names outlive the temporaries used to read the pattern.
fn FnState::prepare_decl(
  self : FnState,
  target : @ast.Target,
  is_const : Bool,
  seen : Map[String, Bool],
) -> PrepTarget raise @diagnostic.SyntaxError {
  match target {
    Name({ name: "_", .. }) => Skip
    Name(id) => {
      self.check_not_builtin(id.name, id.line)
      if seen.contains(id.name) {
        raise @diagnostic.SyntaxError(id.line, "duplicate binding " + id.name)
      }
      seen[id.name] = true
      Declare(id.name, self.alloc_reg(), is_const)
    }
    Index(_, _, line) =>
      raise @diagnostic.SyntaxError(line, "invalid binding target")
    Pattern(pat) =>
      prepare_pattern(pat, fn(t) raise @diagnostic.SyntaxError {
        self.prepare_decl(t, is_const, seen)
      })
  }
}

///|
/// Prepare every target of a pattern in source order.
fn prepare_pattern(
  pat : @ast.Pattern,
  prepare : (@ast.Target) -> PrepTarget raise @diagnostic.SyntaxError,
) -> PrepTarget raise @diagnostic.SyntaxError {
  let fields : Array[PrepPatField] = []
  for f in pat.fields {
    fields.push({
      key: f.key,
      target: prepare(f.target),
      default: f.default,
      line: f.line,
    })
  }
  let rest = match pat.rest {
    Some(r) => Some(prepare(r))
    None => None
  }
  Pattern(fields, rest, pat.pos_count, pat.line)
}

///|
/// Compile a declaration statement (`local`, `const`, `const rec`, `const close`).
fn FnState::compile_decl(
  self : FnState,
  kind : @ast.DeclKind,
  target : @ast.Target,
  value : @ast.Expr,
  line : Int32,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = line
  match kind {
    ConstRec => {
      let id = match target {
        Name(id) => id
        _ =>
          raise @diagnostic.SyntaxError(
            line, "const rec requires a single name",
          )
      }
      if id.name == "_" {
        raise @diagnostic.SyntaxError(id.line, "expected a binding name")
      }
      self.check_not_builtin(id.name, id.line)
      let fn_lit = match value {
        Fn(f) => f
        _ =>
          raise @diagnostic.SyntaxError(
            line, "const rec requires a function literal",
          )
      }
      let r = self.alloc_reg()
      let _ = self.emit(LoadNil(r, 1))
      self.declare_local(id.name, r, true)
      let proto_idx = self.compile_fn(fn_lit)
      self.line = line
      let _ = self.emit(Closure(r, proto_idx))
    }
    ConstClose => {
      let id = match target {
        Name(id) => id
        _ =>
          raise @diagnostic.SyntaxError(
            line, "const close requires a single name",
          )
      }
      if id.name != "_" {
        self.check_not_builtin(id.name, id.line)
      }
      let r = self.alloc_reg()
      self.compile_expr_into(value, r)
      self.line = line
      let _ = self.emit(MarkClose(r))
      self.scopes[self.scopes.length() - 1].has_close = true
      if id.name != "_" {
        self.declare_local(id.name, r, true)
      }
    }
    Local | Const => {
      let is_const = kind == Const
      match target {
        Name(id) => {
          if id.name == "_" {
            self.compile_expr_discard(value)
            return
          }
          self.check_not_builtin(id.name, id.line)
          let r = self.alloc_reg()
          self.compile_expr_into(value, r)
          self.declare_local(id.name, r, is_const)
        }
        _ => {
          let prepped = self.prepare_decl(target, is_const, Map([]))
          let src_reg = self.alloc_reg()
          self.compile_expr_into(value, src_reg)
          self.destructure(prepped, src_reg, [])
          self.free_to(src_reg)
        }
      }
    }
  }
}

///|
/// Build a canonical duplicate-check key for static literal table indexing.
fn static_lit_key(key : @ast.Expr) -> String? {
  match key {
    Nil(_) => Some("nil")
    Bool(b, _) => Some("bool:" + b.to_string())
    Num(v, _) => {
      let norm = if v == 0.0 { 0.0 } else { v }
      Some("num:" + norm.reinterpret_as_uint64().to_string())
    }
    Str(b, _) => Some("str:" + b.to_string())
    _ => None
  }
}

///|
/// Phase 1 of assignment: check duplicates & constness, and evaluate Index bases/keys ONCE L->R.
fn FnState::prepare_target(
  self : FnState,
  target : @ast.Target,
  seen : Map[String, Bool],
) -> PrepTarget raise @diagnostic.SyntaxError {
  match target {
    Name(id) => {
      if id.name == "_" {
        return Skip
      }
      if seen.contains("n:" + id.name) {
        raise @diagnostic.SyntaxError(
          id.line,
          "duplicate destination " + id.name,
        )
      }
      seen["n:" + id.name] = true
      match self.resolve_var(id.name, id.line, true) {
        Local(reg) => Local(reg)
        Upval(idx) => Upval(idx)
        Builtin(_) => abort("unreachable: builtin write rejected")
      }
    }
    Index(base, key, line) => {
      match base {
        Name(base_id) =>
          match static_lit_key(key) {
            Some(ktag) => {
              let dkey = "i:" + base_id.name + ":" + ktag
              if seen.contains(dkey) {
                raise @diagnostic.SyntaxError(
                  line,
                  "duplicate destination " + base_id.name,
                )
              }
              seen[dkey] = true
            }
            None => ()
          }
        _ => ()
      }
      let base_reg = self.alloc_reg()
      self.compile_expr_into(base, base_reg)
      let key_reg = self.alloc_reg()
      self.compile_expr_into(key, key_reg)
      Index(base_reg, key_reg)
    }
    Pattern(pat) =>
      prepare_pattern(pat, fn(t) raise @diagnostic.SyntaxError {
        self.prepare_target(t, seen)
      })
  }
}

///|
/// Read `val_reg` into a prepared target in source order. Declarations bind as
/// they are reached; assignments are queued in `writes` as `(leaf, value_reg)`.
fn FnState::destructure(
  self : FnState,
  target : PrepTarget,
  val_reg : Int32,
  writes : Array[(PrepTarget, Int32)],
) -> Unit raise @diagnostic.SyntaxError {
  match target {
    Skip => ()
    Declare(name, reg, is_const) => {
      let _ = self.emit(Move(reg, val_reg))
      self.declare_local(name, reg, is_const)
    }
    Local(_) | Upval(_) | Index(_, _) => writes.push((target, val_reg))
    Pattern(fields, rest, pos_count, line) => {
      self.line = line
      let _ = self.emit(CheckPattern(val_reg))
      let consumed : Array[Bytes] = []
      for f in fields {
        self.line = f.line
        let k_idx = match f.key {
          Pos(idx) => self.const_num(idx.to_double())
          Named(name) => {
            let b = @utf8.encode(name)
            consumed.push(b)
            self.const_bytes(b)
          }
        }
        let queued = writes.length()
        let f_reg = self.alloc_reg()
        let _ = self.emit(LoadConst(f_reg, k_idx))
        let _ = self.emit(GetTable(f_reg, val_reg, f_reg))
        if f.default is Some(def_expr) {
          let skip = self.emit_jump(fn(pc) { JumpIfNotNil(f_reg, pc) })
          self.compile_expr_into(def_expr, f_reg)
          self.patch_jump(skip, self.cur_pc())
        }
        self.destructure(f.target, f_reg, writes)
        // Queued writes still need their value registers.
        if writes.length() == queued {
          self.free_to(f_reg)
        }
      }
      if rest is Some(rest_target) {
        self.line = line
        let rest_reg = self.alloc_reg()
        let _ = self.emit(
          TableRest(rest_reg, val_reg, pos_count, self.const_key_list(consumed)),
        )
        self.destructure(rest_target, rest_reg, writes)
      }
    }
  }
}

///|
/// Compile 4-phase assignment.
fn FnState::compile_assign(
  self : FnState,
  target : @ast.Target,
  value : @ast.Expr,
  line : Int32,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = line
  let temp_base = self.next_reg
  // Phase 1: check duplicates, constness, and evaluate Index bases/keys once L->R.
  let seen : Map[String, Bool] = Map([])
  let prepped = self.prepare_target(target, seen)
  // Phase 2: evaluate RHS expression into temp reg.
  let src_reg = self.alloc_reg()
  self.compile_expr_into(value, src_reg)
  // Phase 3: destructure L->R collecting writes.
  let writes : Array[(PrepTarget, Int32)] = []
  self.destructure(prepped, src_reg, writes)
  // Phase 4: emit writes in reverse order (R->L).
  self.line = line
  while writes.pop() is Some((leaf, val)) {
    let _ = self.emit(
      match leaf {
        Local(dst) => Move(dst, val)
        Upval(idx) => SetUpval(idx, val)
        Index(base, key) => SetTable(base, key, val)
        Skip | Declare(_, _, _) | Pattern(_, _, _, _) =>
          abort("unreachable: only assignment leaves are queued")
      },
    )
  }
  self.free_to(temp_base)
}

///|
/// Compile compound update `dest op= rhs`.
fn FnState::compile_update(
  self : FnState,
  target : @ast.Target,
  op : @ast.BinOp,
  rhs : @ast.Expr,
  line : Int32,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = line
  let temp_base = self.next_reg
  match target {
    Name(id) => {
      let vref = self.resolve_var(id.name, id.line, true)
      let tmp = self.alloc_reg()
      let old_reg = self.first_operand(Name(id), rhs, tmp)
      let rhs_reg = self.last_operand(rhs)
      self.line = line
      let dst = if vref is Local(reg) { reg } else { tmp }
      self.emit_binop(op, dst, old_reg, rhs_reg)
      self.emit_store_var(vref, dst)
    }
    Index(base, key, _) => {
      let base_reg = self.alloc_reg()
      self.compile_expr_into(base, base_reg)
      let key_reg = self.alloc_reg()
      self.compile_expr_into(key, key_reg)
      let old_reg = self.alloc_reg()
      self.line = line
      let _ = self.emit(GetTable(old_reg, base_reg, key_reg))
      let rhs_reg = self.last_operand(rhs)
      self.line = line
      self.emit_binop(op, old_reg, old_reg, rhs_reg)
      let _ = self.emit(SetTable(base_reg, key_reg, old_reg))
    }
    Pattern(p) =>
      raise @diagnostic.SyntaxError(
        p.line,
        "compound assignment requires a single destination",
      )
  }
  self.free_to(temp_base)
}

///|
/// Compile `break [@label] [expr]` or `continue [@label]`.
fn FnState::compile_jump(
  self : FnState,
  is_continue : Bool,
  label_opt : String?,
  value_opt : @ast.Expr?,
  line : Int32,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = line
  for i = self.labels.length() - 1; i >= 0; i = i - 1 {
    let lbl = self.labels[i]
    let matches = match label_opt {
      Some(want) =>
        match lbl.name {
          Some(have) => have == want
          None => false
        }
      None => !lbl.is_do
    }
    if matches {
      if is_continue {
        if lbl.is_do {
          raise @diagnostic.SyntaxError(line, "continue requires a loop")
        }
        if lbl.is_repeat {
          let body_scope_idx = lbl.break_scope_idx
          let decl_count = self.scopes[body_scope_idx].decl_count
          lbl.repeat_continues.push((line, decl_count))
          if lbl.continue_scope_idx < self.scopes.length() {
            let _ = self.emit(
              CloseTo(self.scopes[lbl.continue_scope_idx].base_reg),
            )
          }
        }
        let j = self.emit_jump(fn(pc) { Jump(pc) })
        lbl.continue_jumps.push(j)
      } else {
        self.emit_send(lbl.sink, value_opt)
        if lbl.sink != Return {
          // Always close: a closure later in the source can already have
          // captured these scopes on an earlier pass through an inner loop.
          let _ = self.emit(CloseTo(self.scopes[lbl.break_scope_idx].base_reg))
          let j = self.emit_jump(fn(pc) { Jump(pc) })
          lbl.break_jumps.push(j)
        }
      }
      return
    }
  }
  let msg = if is_continue {
    "no target for continue"
  } else {
    "no target for break"
  }
  raise @diagnostic.SyntaxError(line, msg)
}

///|
/// Compile any control construct (`if`, `do`, `while`, `repeat`, `for`).
fn FnState::compile_control(
  self : FnState,
  ctrl : @ast.Control,
  sink : Sink,
) -> Unit raise @diagnostic.SyntaxError {
  self.line = ctrl.line()
  match ctrl {
    If(branches, else_body, _) => {
      let end_jumps : Array[Int32] = []
      let n = branches.length()
      for i, b in branches {
        self.line = b.line
        let temp_base = self.next_reg
        let cond_reg = self.last_operand(b.cond)
        let next_jmp = self.emit_jump(fn(pc) { JumpIfFalse(cond_reg, pc) })
        self.free_to(temp_base)
        let _ = self.push_scope()
        let exit_kind = self.compile_block(b.body, sink)
        self.pop_scope(exit_kind != Jumped)
        if exit_kind != Jumped && (i < n - 1 || else_body is Some(_)) {
          end_jumps.push(self.emit_jump(fn(pc) { Jump(pc) }))
        }
        self.patch_jump(next_jmp, self.cur_pc())
      }
      match else_body {
        Some(eb) => {
          let _ = self.push_scope()
          let exit_kind = self.compile_block(eb, sink)
          self.pop_scope(exit_kind != Jumped)
        }
        None => self.emit_empty_result(sink)
      }
      self.patch_here(end_jumps)
    }
    Do(name, block, line) => {
      let scope = self.push_scope()
      let _ = self.push_label(
        name,
        line,
        sink,
        is_do=true,
        break_scope_idx=scope,
        continue_scope_idx=-1,
      )
      let exit_kind = self.compile_block(block, sink)
      self.pop_scope(exit_kind != Jumped)
      self.pop_label()
    }
    While(name, cond, body, line) => {
      let loop_top = self.cur_pc()
      let temp_base = self.next_reg
      let cond_reg = self.last_operand(cond)
      let exit_jmp = self.emit_jump(fn(pc) { JumpIfFalse(cond_reg, pc) })
      self.free_to(temp_base)
      let scope = self.push_scope()
      let label = self.push_label(
        name,
        line,
        sink,
        break_scope_idx=scope,
        continue_scope_idx=scope,
      )
      let exit_kind = self.compile_block(body, Discard)
      self.patch_here(label.continue_jumps)
      let reachable = exit_kind != Jumped || label.continue_jumps.length() > 0
      self.pop_scope(reachable)
      if reachable {
        let _ = self.emit(Jump(loop_top))
      }
      self.patch_jump(exit_jmp, self.cur_pc())
      self.emit_empty_result(sink)
      self.pop_label()
    }
    Repeat(name, body, test_expr, line) => {
      // Allocated below the body scope so closing the body preserves it.
      let test_reg = self.alloc_reg()
      let loop_top = self.cur_pc()
      let scope_idx = self.push_scope(is_repeat_body=true)
      let scope = self.scopes[scope_idx]
      let label = self.push_label(
        name,
        line,
        sink,
        is_repeat=true,
        break_scope_idx=scope_idx,
        continue_scope_idx=scope_idx + 1,
      )
      let _ = self.compile_block(body, Discard)
      self.patch_here(label.continue_jumps)
      // Evaluate `until test` while the body's `const close` handles remain open.
      scope.collecting_test_refs = true
      self.compile_expr_into(test_expr, test_reg)
      scope.collecting_test_refs = false
      // Reject any `continue` that jumped over a local referenced in `test`.
      for cont in label.repeat_continues {
        let (cont_line, decls_at_cont) = cont
        for r in scope.test_ref_orders {
          let (ord, name) = r
          if ord >= decls_at_cont {
            raise @diagnostic.SyntaxError(
              cont_line,
              "continue jumps over local " + name,
            )
          }
        }
      }
      self.pop_scope(true)
      let _ = self.emit(JumpIfFalse(test_reg, loop_top))
      self.free_to(test_reg)
      self.emit_empty_result(sink)
      self.pop_label()
    }
    ForNum(name, var_id, start, stop, step_opt, body, line) => {
      // Slots: b=idx, b+1=stop, b+2=step, b+3=loop_var
      let b = self.alloc_regs(4)
      self.compile_expr_into(start, b)
      self.compile_expr_into(stop, b + 1)
      match step_opt {
        Some(step) => self.compile_expr_into(step, b + 2)
        None => {
          let _ = self.emit(LoadConst(b + 2, self.const_num(1.0)))
        }
      }
      let prep_jmp = self.emit_jump(fn(pc) { ForPrep(b, pc) })
      let body_pc = self.cur_pc()
      // The body scope owns the loop variable, so each iteration closes captures of it.
      let scope = self.push_scope(base=b + 3)
      if var_id.name != "_" {
        self.check_not_builtin(var_id.name, var_id.line)
        self.declare_local(var_id.name, b + 3, true)
      }
      let label = self.push_label(
        name,
        line,
        sink,
        break_scope_idx=scope,
        continue_scope_idx=scope,
      )
      let _ = self.compile_block(body, Discard)
      self.patch_here(label.continue_jumps)
      self.pop_scope(true)
      let _ = self.emit(ForLoop(b, body_pc))
      self.patch_jump(prep_jmp, self.cur_pc())
      self.emit_empty_result(sink)
      self.free_to(b)
      self.pop_label()
    }
    ForIn(name, target, iter_expr, body, line) => {
      // The outer scope owns the iterator, which may also implement `__close`.
      let iter_scope = self.push_scope()
      let iter_reg = self.alloc_reg()
      self.compile_expr_into(iter_expr, iter_reg)
      let _ = self.emit(MarkIterClose(iter_reg))
      self.scopes[iter_scope].has_close = true
      let loop_top = self.cur_pc()
      // The per-iteration scope starts at res_reg.
      let body_scope = self.push_scope()
      let res_reg = self.alloc_reg()
      let _ = self.emit(Call(iter_reg, 0, res_reg))
      let normal_exit_jmp = self.emit_jump(fn(pc) { JumpIfNil(res_reg, pc) })
      match target {
        Name({ name: "_", .. }) => ()
        Name(id) => {
          self.check_not_builtin(id.name, id.line)
          self.declare_local(id.name, res_reg, true)
        }
        _ =>
          self.destructure(self.prepare_decl(target, true, Map([])), res_reg, [])
      }
      let label = self.push_label(
        name,
        line,
        sink,
        break_scope_idx=iter_scope,
        continue_scope_idx=body_scope,
      )
      let _ = self.compile_block(body, Discard)
      self.patch_here(label.continue_jumps)
      // Close this iteration's captures and handles, but not the iterator.
      self.pop_scope(true)
      let _ = self.emit(Jump(loop_top))
      // Normal exit closes the iterator.
      self.patch_jump(normal_exit_jmp, self.cur_pc())
      self.pop_scope(true)
      self.emit_empty_result(sink)
      self.pop_label()
    }
  }
}

///|
/// Compile a block of statements in `sink`.
fn FnState::compile_block(
  self : FnState,
  block : @ast.Block,
  sink : Sink,
) -> ExitKind raise @diagnostic.SyntaxError {
  self.line = block.line
  let mut exit_kind = Normal
  for stmt in block.stmts {
    match stmt {
      Decl(kind, target, value, line) =>
        self.compile_decl(kind, target, value, line)
      Assign(target, value, line) => self.compile_assign(target, value, line)
      Update(target, op, rhs, line) =>
        self.compile_update(target, op, rhs, line)
      Call(callee, fields, line) =>
        self.compile_call(callee, fields, line, Discard)
      OptCall(base, steps, line) =>
        self.compile_opt_chain(base, steps, line, Discard)
      Control(ctrl) => self.compile_control(ctrl, Discard)
      Return(value_opt, line) => {
        self.line = line
        self.emit_send(Return, value_opt)
        exit_kind = Jumped
      }
      Yield(value, line) => {
        self.line = line
        self.emit_send(sink, Some(value))
        exit_kind = Yielded
      }
      Break(label_opt, value_opt, line) => {
        self.compile_jump(false, label_opt, value_opt, line)
        exit_kind = Jumped
      }
      Continue(label_opt, line) => {
        self.compile_jump(true, label_opt, None, line)
        exit_kind = Jumped
      }
    }
  }
  if exit_kind == Normal {
    self.emit_empty_result(sink)
  }
  exit_kind
}

///|
/// Compile a Zua chunk AST into a bytecode `Proto`.
pub fn compile(
  chunk : @ast.Block,
  source : String,
) -> @bytecode.Proto raise @diagnostic.SyntaxError {
  let root = FnState::new(source, 1, [], false, None)
  let _ = root.push_scope()
  let _ = root.compile_block(chunk, Return)
  root.pop_scope(false)
  let _ = root.emit(ReturnNil)
  root.to_proto()
}
