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
/// True if an expression expands to multiple results in trailing position.
/// Note: `Expr::Paren` forces a single result and is intentionally excluded.
fn is_multi_expr(e : @ast.Expr) -> Bool {
  match e {
    Call(_, _, _) | Control(_) => true
    _ => false
  }
}

///|
/// Destination context for compiling expressions and blocks.
priv enum Sink {
  Return
  Multi(Int32, Int32) // dst_reg, owner_scope_idx (first scope belonging to this control construct)
  Single(Int32) // dst_reg
  Discard
}

///|
/// Control-flow completion status of a block or statement.
#derive(Eq)
priv enum ExitKind {
  Normal
  Yielded
  YieldedClosed // ended with => and already emitted CloseTo early for Multi overlap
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
/// Deferred destination write for 4-phase assignment (emitted R->L).
priv enum WriteOp {
  Local(Int32, Int32) // dst_reg, val_reg
  Upval(Int32, Int32) // upval_idx, val_reg
  Index(Int32, Int32, Int32) // base_reg, key_reg, val_reg
}

///|
/// Prepared assignment destination target.
priv enum PrepTarget {
  NameSkip
  NameLocal(Int32)
  NameUpval(Int32)
  Index(Int32, Int32) // base_reg, key_reg
  Pattern(Array[PrepPatField], PrepTarget?, Int32) // fields, rest, pos_count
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
fn FnState::push_scope(self : FnState, is_repeat_body~ : Bool = false) -> Unit {
  self.scopes.push({
    base_reg: self.next_reg,
    locals: Map([]),
    has_close: false,
    has_upval: false,
    is_repeat_body,
    decl_count: 0,
    collecting_test_refs: false,
    test_ref_orders: [],
  })
}

///|
fn FnState::needs_close_down_to(self : FnState, min_scope_idx : Int32) -> Bool {
  for i = self.scopes.length() - 1; i >= min_scope_idx; i = i - 1 {
    if self.scopes[i].has_close || self.scopes[i].has_upval {
      return true
    }
  }
  false
}

///|
fn FnState::min_close_base_from(
  self : FnState,
  min_scope_idx : Int32,
) -> Int32? {
  let start = if min_scope_idx < 0 { 0 } else { min_scope_idx }
  for i = start; i < self.scopes.length(); i = i + 1 {
    if self.scopes[i].has_close || self.scopes[i].has_upval {
      return Some(self.scopes[i].base_reg)
    }
  }
  None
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
) -> Unit raise @bytecode.CompileError {
  if builtin_id(name) is Some(_) {
    raise @bytecode.CompileError(line, "cannot rebind " + name)
  }
}

///|
/// Constant pool helpers with exact equality (Float compared by bits, Int != Float).
fn const_eq(a : @bytecode.ConstVal, b : @bytecode.ConstVal) -> Bool {
  match (a, b) {
    (Nil, Nil) => true
    (Bool(x), Bool(y)) => x == y
    (Int(x), Int(y)) => x == y
    (Float(x), Float(y)) =>
      x.reinterpret_as_uint64() == y.reinterpret_as_uint64()
    (Str(x), Str(y)) => x == y
    (KeyList(xs), KeyList(ys)) => {
      if xs.length() != ys.length() {
        return false
      }
      for i = 0; i < xs.length(); i = i + 1 {
        if xs[i] != ys[i] {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn FnState::add_const(self : FnState, val : @bytecode.ConstVal) -> Int32 {
  for i = 0; i < self.consts.length(); i = i + 1 {
    if const_eq(self.consts[i], val) {
      return i
    }
  }
  let idx = self.consts.length()
  self.consts.push(val)
  idx
}

///|
fn FnState::const_int(self : FnState, v : Int64) -> Int32 {
  self.add_const(Int(v))
}

///|
fn FnState::const_float(self : FnState, v : Double) -> Int32 {
  self.add_const(Float(v))
}

///|
fn FnState::const_bytes(self : FnState, b : Bytes) -> Int32 {
  self.add_const(Str(b))
}

///|
fn FnState::const_str(self : FnState, s : String) -> Int32 {
  self.add_const(Str(@utf8.encode(s)))
}

///|
fn FnState::const_key_list(self : FnState, keys : Array[Bytes]) -> Int32 {
  self.add_const(KeyList(keys))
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
) -> VarRef raise @bytecode.CompileError {
  // Check current function's lexical scopes innermost-first.
  for i = self.scopes.length() - 1; i >= 0; i = i - 1 {
    let scope = self.scopes[i]
    match scope.locals.get(name) {
      Some(lv) => {
        if scope.collecting_test_refs && lv.decl_order >= 0 {
          scope.test_ref_orders.push((lv.decl_order, name))
        }
        if is_write && lv.is_const {
          raise @bytecode.CompileError(line, "cannot assign to " + name)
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
        raise @bytecode.CompileError(line, "cannot assign to " + name)
      }
      return Upval(uv_idx)
    }
    None => ()
  }
  // Check lexical const builtins.
  match builtin_id(name) {
    Some(id) => {
      if is_write {
        raise @bytecode.CompileError(line, "cannot assign to " + name)
      }
      Builtin(id)
    }
    None => raise @bytecode.CompileError(line, "unknown name " + name)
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
fn FnState::emit_update_op(
  self : FnState,
  op : @ast.UpdateOp,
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
      Shl => Shl(dst, l, r)
      Shr => Shr(dst, l, r)
    },
  )
}

///|
fn FnState::check_no_dup_label(
  self : FnState,
  label_opt : String?,
  line : Int32,
) -> Unit raise @bytecode.CompileError {
  match label_opt {
    Some(name) =>
      for outer in self.labels {
        match outer.name {
          Some(oname) =>
            if oname == name {
              raise @bytecode.CompileError(line, "duplicate label " + name)
            }
          None => ()
        }
      }
    None => ()
  }
}

///|
/// Build a table constructor into `dst` and return `dst`.
fn FnState::build_table(
  self : FnState,
  fields : Array[@ast.Field],
  dst : Int32,
) -> Unit raise @bytecode.CompileError {
  let _ = self.emit(NewTable(dst))
  let cursor = self.alloc_reg()
  let zero_idx = self.const_int(0L)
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
        if i == n - 1 && is_multi_expr(e) {
          let tmp = self.alloc_reg()
          self.compile_multi(e, tmp)
          let _ = self.emit(TableAppendMulti(dst, cursor, tmp))
          self.free_to(tmp)
        } else {
          let v_reg = self.alloc_reg()
          self.compile_expr_into(e, v_reg)
          let _ = self.emit(TablePush(dst, cursor, v_reg))
          self.free_to(v_reg)
        }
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
) -> Int32 raise @bytecode.CompileError {
  let param_names : Array[Bytes] = []
  let seen : Map[String, Bool] = Map([])
  for p in fn_lit.params {
    let name = p.name.name
    if name == "_" {
      raise @bytecode.CompileError(p.name.line, "expected a binding name")
    }
    self.check_not_builtin(name, p.name.line)
    if seen.contains(name) {
      raise @bytecode.CompileError(p.name.line, "duplicate binding " + name)
    }
    seen[name] = true
    param_names.push(@utf8.encode(name))
  }
  let has_rest = match fn_lit.rest {
    Some(r) => {
      if r.name == "_" {
        raise @bytecode.CompileError(r.line, "expected a binding name")
      }
      self.check_not_builtin(r.name, r.line)
      if seen.contains(r.name) {
        raise @bytecode.CompileError(r.line, "duplicate binding " + r.name)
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
  child.push_scope()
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
  let _ = child.emit(Return(0, 0, false))
  let idx = self.protos.length()
  self.protos.push(child.to_proto())
  idx
}

///|
/// Compile a call expression in the given `Sink`.
fn FnState::compile_call(
  self : FnState,
  callee : @ast.Expr,
  fields : Array[@ast.Field],
  line : Int32,
  sink : Sink,
  is_tail : Bool,
) -> Unit raise @bytecode.CompileError {
  self.line = line
  let mut has_named = false
  for f in fields {
    match f {
      Named(_, _, _) | Computed(_, _, _) | Spread(_, _) => {
        has_named = true
        break
      }
      Positional(_, _) => ()
    }
  }
  let func_reg = self.alloc_reg()
  self.compile_expr_into(callee, func_reg)
  let do_tail = is_tail && !self.has_active_close()
  if has_named {
    let args_reg = self.alloc_reg()
    self.build_table(fields, args_reg)
    self.line = line
    if do_tail {
      let _ = self.emit(TailCallNamed(func_reg, args_reg))
    } else {
      match sink {
        Return => {
          let _ = self.emit(CallNamed(func_reg, args_reg, func_reg, -1))
          let _ = self.emit(Return(func_reg, 0, true))
        }
        Multi(dst, _) => {
          let _ = self.emit(CallNamed(func_reg, args_reg, dst, -1))
        }
        Single(dst) => {
          let _ = self.emit(CallNamed(func_reg, args_reg, dst, 1))
        }
        Discard => {
          let _ = self.emit(CallNamed(func_reg, args_reg, func_reg, 0))
        }
      }
    }
    self.free_to(func_reg)
    return
  }
  // Pure positional call: arguments occupy contiguous slots func_reg+1..
  let nargs = fields.length()
  let mut nfixed = nargs
  let mut last_is_multi = false
  if nargs > 0 {
    let _ = self.alloc_regs(nargs)
    for i = 0; i < nargs; i = i + 1 {
      let arg_expr = match fields[i] {
        Positional(e, _) => e
        _ => abort("unreachable: checked !has_named")
      }
      if i == nargs - 1 && is_multi_expr(arg_expr) {
        self.compile_multi(arg_expr, func_reg + 1 + i)
        nfixed = nargs - 1
        last_is_multi = true
      } else {
        self.compile_expr_into(arg_expr, func_reg + 1 + i)
      }
    }
  }
  self.line = line
  if do_tail {
    let _ = self.emit(TailCall(func_reg, nfixed, last_is_multi))
  } else {
    match sink {
      Return => {
        let _ = self.emit(Call(func_reg, nfixed, last_is_multi, func_reg, -1))
        let _ = self.emit(Return(func_reg, 0, true))
      }
      Multi(dst, _) => {
        let _ = self.emit(Call(func_reg, nfixed, last_is_multi, dst, -1))
      }
      Single(dst) => {
        let _ = self.emit(Call(func_reg, nfixed, last_is_multi, dst, 1))
      }
      Discard => {
        let _ = self.emit(Call(func_reg, nfixed, last_is_multi, func_reg, 0))
      }
    }
  }
  self.free_to(func_reg)
}

///|
/// Compile an expression producing a single scalar value in `dst`.
fn FnState::compile_expr_into(
  self : FnState,
  expr : @ast.Expr,
  dst : Int32,
) -> Unit raise @bytecode.CompileError {
  self.line = expr.line()
  match expr {
    Nil(_) => {
      let _ = self.emit(LoadNil(dst, 1))
    }
    Bool(b, _) => {
      let _ = self.emit(LoadBool(dst, b))
    }
    Int(v, _) => {
      let _ = self.emit(LoadConst(dst, self.const_int(v)))
    }
    Float(v, _) => {
      let _ = self.emit(LoadConst(dst, self.const_float(v)))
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
    Table(fields, line) => {
      self.line = line
      self.build_table(fields, dst)
    }
    Index(base, key, line) => {
      let base_reg = self.alloc_reg()
      self.compile_expr_into(base, base_reg)
      let key_reg = self.alloc_reg()
      self.compile_expr_into(key, key_reg)
      self.line = line
      let _ = self.emit(GetTable(dst, base_reg, key_reg))
      self.free_to(base_reg)
    }
    Call(callee, fields, line) =>
      self.compile_call(callee, fields, line, Single(dst), false)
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
    Binary(And, left, right, _) => {
      self.compile_expr_into(left, dst)
      let end_jmp = self.emit_jump(fn(pc) { JumpIfFalse(dst, pc) })
      self.compile_expr_into(right, dst)
      self.patch_jump(end_jmp, self.cur_pc())
    }
    Binary(Or, left, right, _) => {
      self.compile_expr_into(left, dst)
      let end_jmp = self.emit_jump(fn(pc) { JumpIfTrue(dst, pc) })
      self.compile_expr_into(right, dst)
      self.patch_jump(end_jmp, self.cur_pc())
    }
    Binary(op, left, right, line) => {
      let l = self.alloc_reg()
      self.compile_expr_into(left, l)
      let r = self.alloc_reg()
      self.compile_expr_into(right, r)
      self.line = line
      self.emit_binop(op, dst, l, r)
      self.free_to(l)
    }
    Control(ctrl) => self.compile_control(ctrl, Single(dst))
  }
}

///|
/// Compile an expression with `Sink::Multi(dst, owner_scope_idx)`.
fn FnState::compile_multi(
  self : FnState,
  expr : @ast.Expr,
  dst : Int32,
) -> Unit raise @bytecode.CompileError {
  self.line = expr.line()
  match expr {
    Call(callee, fields, line) =>
      self.compile_call(
        callee,
        fields,
        line,
        Multi(dst, self.scopes.length()),
        false,
      )
    Control(ctrl) =>
      self.compile_control(ctrl, Multi(dst, self.scopes.length()))
    _ => {
      self.compile_expr_into(expr, dst)
      let _ = self.emit(SetMulti(dst, 1, false))
    }
  }
}

///|
/// Compile an expression discarding its result (still executing side effects).
fn FnState::compile_expr_discard(
  self : FnState,
  expr : @ast.Expr,
) -> Unit raise @bytecode.CompileError {
  self.line = expr.line()
  match expr {
    Call(callee, fields, line) =>
      self.compile_call(callee, fields, line, Discard, false)
    Control(ctrl) => self.compile_control(ctrl, Discard)
    Paren(inner, _) => self.compile_expr_discard(inner)
    Nil(_) | Bool(_, _) | Int(_, _) | Float(_, _) | Str(_, _) | Fn(_) => ()
    _ => {
      let tmp = self.alloc_reg()
      self.compile_expr_into(expr, tmp)
      self.free_to(tmp)
    }
  }
}

///|
/// Emit an expression list into `sink`.
/// For `Multi(dst, owner_idx)`, returns `true` if `CloseTo` was already emitted
/// early to avoid clobbering a live close/upval slot overlapping `dst..dst+n-1`.
fn FnState::emit_send(
  self : FnState,
  sink : Sink,
  list : Array[@ast.Expr],
  close_scope_idx : Int32?,
) -> Bool raise @bytecode.CompileError {
  let n = list.length()
  match sink {
    Return => {
      if n == 0 {
        let _ = self.emit(Return(0, 0, false))
        return true
      }
      if n == 1 {
        match list[0] {
          Control(ctrl) => {
            self.compile_control(ctrl, Return)
            return true
          }
          Call(callee, fields, line) => {
            self.compile_call(callee, fields, line, Return, true)
            return true
          }
          e => {
            let r = self.alloc_reg()
            self.compile_expr_into(e, r)
            let _ = self.emit(Return(r, 1, false))
            self.free_to(r)
            return true
          }
        }
      }
      let base = self.alloc_regs(n)
      for i = 0; i < n - 1; i = i + 1 {
        self.compile_expr_into(list[i], base + i)
      }
      let last = list[n - 1]
      if is_multi_expr(last) {
        self.compile_multi(last, base + n - 1)
        let _ = self.emit(Return(base, n - 1, true))
      } else {
        self.compile_expr_into(last, base + n - 1)
        let _ = self.emit(Return(base, n, false))
      }
      self.free_to(base)
      true
    }
    Multi(dst, owner_idx) => {
      if n == 0 {
        let _ = self.emit(SetMulti(dst, 0, false))
        return false
      }
      let last = list[n - 1]
      if n == 1 && is_multi_expr(last) {
        match last {
          Control(ctrl) => self.compile_control(ctrl, Multi(dst, owner_idx))
          Call(callee, fields, line) => {
            self.compile_call(
              callee,
              fields,
              line,
              Multi(dst, owner_idx),
              false,
            )
            let _ = self.emit(SetMulti(dst, 0, true))
          }
          _ => abort("unreachable")
        }
        return false
      }
      if is_multi_expr(last) {
        // n > 1 and last expands: keep fixed values in temps until last finishes.
        let tmp = self.alloc_regs(n - 1)
        for i = 0; i < n - 1; i = i + 1 {
          self.compile_expr_into(list[i], tmp + i)
        }
        match last {
          Control(ctrl) =>
            self.compile_control(ctrl, Multi(dst + n - 1, owner_idx))
          Call(callee, fields, line) =>
            self.compile_call(
              callee,
              fields,
              line,
              Multi(dst + n - 1, owner_idx),
              false,
            )
          _ => abort("unreachable")
        }
        for i = 0; i < n - 1; i = i + 1 {
          let _ = self.emit(Move(dst + i, tmp + i))
        }
        let _ = self.emit(SetMulti(dst, n - 1, true))
        self.free_to(tmp)
        return false
      }
      // Fixed-length multi result: evaluate into fresh temps above live locals/TBCs.
      let tmp = self.alloc_regs(n)
      for i = 0; i < n; i = i + 1 {
        self.compile_expr_into(list[i], tmp + i)
      }
      let check_idx = match close_scope_idx {
        Some(idx) => idx
        None => owner_idx
      }
      let closed_early = match self.min_close_base_from(check_idx) {
        Some(cb) if cb > dst && dst + n > cb => {
          let _ = self.emit(CloseTo(cb))
          true
        }
        _ => false
      }
      for i = 0; i < n; i = i + 1 {
        let _ = self.emit(Move(dst + i, tmp + i))
      }
      let _ = self.emit(SetMulti(dst, n, false))
      self.free_to(tmp)
      closed_early
    }
    Single(dst) => {
      if n == 0 {
        let _ = self.emit(LoadNil(dst, 1))
        return false
      }
      self.compile_expr_into(list[0], dst)
      for i = 1; i < n; i = i + 1 {
        self.compile_expr_discard(list[i])
      }
      false
    }
    Discard => {
      for e in list {
        self.compile_expr_discard(e)
      }
      false
    }
  }
}

///|
/// Emit normal-completion zero-result sentinel for `sink`.
fn FnState::emit_empty_result(self : FnState, sink : Sink) -> Unit {
  match sink {
    Multi(dst, _) => {
      let _ = self.emit(SetMulti(dst, 0, false))
    }
    Single(dst) => {
      let _ = self.emit(LoadNil(dst, 1))
    }
    Return | Discard => ()
  }
}

///|
/// Validate declaration/for binding targets for duplicates and builtins,
/// returning the list of non-wildcard binding names in L->R order.
fn FnState::collect_decl_names(
  self : FnState,
  targets : Array[@ast.Target],
  seen : Map[String, Bool],
  out : Array[String],
) -> Unit raise @bytecode.CompileError {
  for t in targets {
    match t {
      Name(id) =>
        if id.name != "_" {
          self.check_not_builtin(id.name, id.line)
          if seen.contains(id.name) {
            raise @bytecode.CompileError(
              id.line,
              "duplicate binding " + id.name,
            )
          }
          seen[id.name] = true
          out.push(id.name)
        }
      Index(_, _, line) =>
        raise @bytecode.CompileError(line, "invalid binding target")
      Pattern(pat) => {
        for f in pat.fields {
          self.collect_decl_names([f.target], seen, out)
        }
        match pat.rest {
          Some(r) => self.collect_decl_names([r], seen, out)
          None => ()
        }
      }
    }
  }
}

///|
/// Evaluate an RHS expression list into `nt` contiguous registers starting at `dst_base`.
/// Extra RHS expressions are evaluated for side effects and discarded.
fn FnState::eval_rhs_into(
  self : FnState,
  values : Array[@ast.Expr],
  dst_base : Int32,
  nt : Int32,
) -> Unit raise @bytecode.CompileError {
  let nv = values.length()
  if nv == 0 {
    if nt > 0 {
      let _ = self.emit(LoadNil(dst_base, nt))
    }
    return
  }
  if nt >= nv && is_multi_expr(values[nv - 1]) {
    for i = 0; i < nv - 1; i = i + 1 {
      self.compile_expr_into(values[i], dst_base + i)
    }
    self.compile_multi(values[nv - 1], dst_base + nv - 1)
    let _ = self.emit(
      UnpackMulti(dst_base + nv - 1, dst_base + nv - 1, nt - nv + 1),
    )
    return
  }
  for i = 0; i < nv; i = i + 1 {
    if i < nt {
      self.compile_expr_into(values[i], dst_base + i)
    } else {
      self.compile_expr_discard(values[i])
    }
  }
  if nt > nv {
    let _ = self.emit(LoadNil(dst_base + nv, nt - nv))
  }
}

///|
/// Destructure `val_reg` against a declaration/for target, binding into pre-allocated regs.
fn FnState::destructure_decl(
  self : FnState,
  target : @ast.Target,
  val_reg : Int32,
  is_const : Bool,
  reg_pool : Array[Int32],
  cursor : Ref[Int32],
) -> Unit raise @bytecode.CompileError {
  match target {
    Name(id) =>
      if id.name != "_" {
        let r = reg_pool[cursor.val]
        cursor.val = cursor.val + 1
        if val_reg != r {
          let _ = self.emit(Move(r, val_reg))
        }
        self.declare_local(id.name, r, is_const)
      }
    Index(_, _, line) =>
      raise @bytecode.CompileError(line, "invalid binding target")
    Pattern(pat) => {
      let consumed : Array[Bytes] = []
      for f in pat.fields {
        self.line = f.line
        let k_idx = match f.key {
          Pos(idx) => self.const_int(idx.to_int64())
          Named(name) => {
            let b = @utf8.encode(name)
            consumed.push(b)
            self.const_bytes(b)
          }
        }
        let f_reg = self.alloc_reg()
        let key_reg = self.alloc_reg()
        let _ = self.emit(LoadConst(key_reg, k_idx))
        let _ = self.emit(GetTable(f_reg, val_reg, key_reg))
        self.free_to(key_reg)
        match f.default {
          Some(def_expr) => {
            let skip = self.emit_jump(fn(pc) { JumpIfNotNil(f_reg, pc) })
            self.compile_expr_into(def_expr, f_reg)
            self.patch_jump(skip, self.cur_pc())
          }
          None => ()
        }
        self.destructure_decl(f.target, f_reg, is_const, reg_pool, cursor)
        self.free_to(f_reg)
      }
      match pat.rest {
        Some(rest_target) => {
          self.line = pat.line
          let rest_reg = self.alloc_reg()
          let consumed_idx = self.const_key_list(consumed)
          let _ = self.emit(
            TableRest(rest_reg, val_reg, pat.pos_count, consumed_idx),
          )
          self.destructure_decl(
            rest_target, rest_reg, is_const, reg_pool, cursor,
          )
          self.free_to(rest_reg)
        }
        None => ()
      }
    }
  }
}

///|
/// Compile a declaration statement (`local`, `const`, `const rec`, `const close`).
fn FnState::compile_decl(
  self : FnState,
  kind : @ast.DeclKind,
  targets : Array[@ast.Target],
  values : Array[@ast.Expr],
  line : Int32,
) -> Unit raise @bytecode.CompileError {
  self.line = line
  match kind {
    ConstRec => {
      if targets.length() != 1 || values.length() != 1 {
        raise @bytecode.CompileError(
          line, "const rec requires a single binding and function",
        )
      }
      let id = match targets[0] {
        Name(id) => id
        _ =>
          raise @bytecode.CompileError(line, "const rec requires a single name")
      }
      if id.name == "_" {
        raise @bytecode.CompileError(id.line, "expected a binding name")
      }
      self.check_not_builtin(id.name, id.line)
      let fn_lit = match values[0] {
        Fn(f) => f
        _ =>
          raise @bytecode.CompileError(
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
      if targets.length() != 1 || values.length() != 1 {
        raise @bytecode.CompileError(
          line, "const close requires a single binding and initializer",
        )
      }
      let id = match targets[0] {
        Name(id) => id
        _ =>
          raise @bytecode.CompileError(
            line, "const close requires a single name",
          )
      }
      if id.name != "_" {
        self.check_not_builtin(id.name, id.line)
      }
      let r = self.alloc_reg()
      self.compile_expr_into(values[0], r)
      self.line = line
      let _ = self.emit(MarkClose(r))
      self.scopes[self.scopes.length() - 1].has_close = true
      if id.name != "_" {
        self.declare_local(id.name, r, true)
      }
    }
    Local | Const => {
      let is_const = kind == Const
      let seen : Map[String, Bool] = Map([])
      let names : Array[String] = []
      self.collect_decl_names(targets, seen, names)
      // Fast path: single plain name target.
      if targets.length() == 1 {
        match targets[0] {
          Name(id) => {
            if id.name == "_" {
              for v in values {
                self.compile_expr_discard(v)
              }
              return
            }
            let r = self.alloc_reg()
            if values.length() == 0 {
              let _ = self.emit(LoadNil(r, 1))
            } else {
              self.compile_expr_into(values[0], r)
              for i = 1; i < values.length(); i = i + 1 {
                self.compile_expr_discard(values[i])
              }
            }
            self.declare_local(id.name, r, is_const)
            return
          }
          _ => ()
        }
      }
      // Pre-allocate surviving local registers before temporaries.
      let reg_pool : Array[Int32] = []
      let local_base = self.alloc_regs(names.length())
      for i = 0; i < names.length(); i = i + 1 {
        reg_pool.push(local_base + i)
      }
      let temp_base = self.next_reg
      let nt = targets.length()
      let src_base = self.alloc_regs(nt)
      self.eval_rhs_into(values, src_base, nt)
      let cursor = Ref(0)
      for i = 0; i < nt; i = i + 1 {
        self.destructure_decl(
          targets[i],
          src_base + i,
          is_const,
          reg_pool,
          cursor,
        )
      }
      self.free_to(temp_base)
    }
  }
}

///|
/// Build a canonical duplicate-check key for static literal table indexing.
fn static_lit_key(key : @ast.Expr) -> String? {
  match key {
    Nil(_) => Some("nil")
    Bool(b, _) => Some("bool:" + b.to_string())
    Int(v, _) => Some("int:" + v.to_string())
    Float(v, _) => Some("flt:" + v.reinterpret_as_uint64().to_string())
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
) -> PrepTarget raise @bytecode.CompileError {
  match target {
    Name(id) => {
      if id.name == "_" {
        return NameSkip
      }
      if seen.contains("n:" + id.name) {
        raise @bytecode.CompileError(
          id.line,
          "duplicate destination " + id.name,
        )
      }
      seen["n:" + id.name] = true
      match self.resolve_var(id.name, id.line, true) {
        Local(reg) => NameLocal(reg)
        Upval(idx) => NameUpval(idx)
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
                raise @bytecode.CompileError(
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
    Pattern(pat) => {
      let prep_fields : Array[PrepPatField] = []
      for f in pat.fields {
        let pt = self.prepare_target(f.target, seen)
        prep_fields.push({
          key: f.key,
          target: pt,
          default: f.default,
          line: f.line,
        })
      }
      let prep_rest = match pat.rest {
        Some(r) => Some(self.prepare_target(r, seen))
        None => None
      }
      Pattern(prep_fields, prep_rest, pat.pos_count)
    }
  }
}

///|
/// Phase 3 of assignment: destructure in source order L->R and collect writes.
fn FnState::extract_assign(
  self : FnState,
  pt : PrepTarget,
  val_reg : Int32,
  writes : Array[WriteOp],
) -> Unit raise @bytecode.CompileError {
  match pt {
    NameSkip => ()
    NameLocal(dst) => writes.push(Local(dst, val_reg))
    NameUpval(idx) => writes.push(Upval(idx, val_reg))
    Index(base_reg, key_reg) => writes.push(Index(base_reg, key_reg, val_reg))
    Pattern(fields, rest_opt, pos_count) => {
      let consumed : Array[Bytes] = []
      for f in fields {
        self.line = f.line
        let k_idx = match f.key {
          Pos(idx) => self.const_int(idx.to_int64())
          Named(name) => {
            let b = @utf8.encode(name)
            consumed.push(b)
            self.const_bytes(b)
          }
        }
        let f_reg = self.alloc_reg()
        let key_reg = self.alloc_reg()
        let _ = self.emit(LoadConst(key_reg, k_idx))
        let _ = self.emit(GetTable(f_reg, val_reg, key_reg))
        self.free_to(key_reg)
        match f.default {
          Some(def_expr) => {
            let skip = self.emit_jump(fn(pc) { JumpIfNotNil(f_reg, pc) })
            self.compile_expr_into(def_expr, f_reg)
            self.patch_jump(skip, self.cur_pc())
          }
          None => ()
        }
        self.extract_assign(f.target, f_reg, writes)
      }
      match rest_opt {
        Some(rest_pt) => {
          let rest_reg = self.alloc_reg()
          let consumed_idx = self.const_key_list(consumed)
          let _ = self.emit(
            TableRest(rest_reg, val_reg, pos_count, consumed_idx),
          )
          self.extract_assign(rest_pt, rest_reg, writes)
        }
        None => ()
      }
    }
  }
}

///|
/// Compile 4-phase assignment.
fn FnState::compile_assign(
  self : FnState,
  targets : Array[@ast.Target],
  values : Array[@ast.Expr],
  line : Int32,
) -> Unit raise @bytecode.CompileError {
  self.line = line
  let temp_base = self.next_reg
  // Phase 1: check duplicates, constness, and evaluate Index bases/keys once L->R.
  let seen : Map[String, Bool] = Map([])
  let prepped : Array[PrepTarget] = []
  for t in targets {
    prepped.push(self.prepare_target(t, seen))
  }
  // Phase 2: evaluate RHS expressions L->R into temp regs.
  let nt = targets.length()
  let src_base = self.alloc_regs(nt)
  self.eval_rhs_into(values, src_base, nt)
  // Phase 3: destructure L->R collecting writes.
  let writes : Array[WriteOp] = []
  for i = 0; i < nt; i = i + 1 {
    self.extract_assign(prepped[i], src_base + i, writes)
  }
  // Phase 4: emit writes in reverse order (R->L).
  self.line = line
  for i = writes.length() - 1; i >= 0; i = i - 1 {
    match writes[i] {
      Local(dst, val) => {
        let _ = self.emit(Move(dst, val))
      }
      Upval(idx, val) => {
        let _ = self.emit(SetUpval(idx, val))
      }
      Index(base, key, val) => {
        let _ = self.emit(SetTable(base, key, val))
      }
    }
  }
  self.free_to(temp_base)
}

///|
/// Compile compound update `dest op= rhs`.
fn FnState::compile_update(
  self : FnState,
  target : @ast.Target,
  op : @ast.UpdateOp,
  rhs : @ast.Expr,
  line : Int32,
) -> Unit raise @bytecode.CompileError {
  self.line = line
  let temp_base = self.next_reg
  match target {
    Name(id) => {
      let vref = self.resolve_var(id.name, id.line, true)
      let old_reg = self.alloc_reg()
      self.emit_load_var(vref, old_reg)
      let rhs_reg = self.alloc_reg()
      self.compile_expr_into(rhs, rhs_reg)
      self.line = line
      self.emit_update_op(op, old_reg, old_reg, rhs_reg)
      self.emit_store_var(vref, old_reg)
    }
    Index(base, key, _) => {
      let base_reg = self.alloc_reg()
      self.compile_expr_into(base, base_reg)
      let key_reg = self.alloc_reg()
      self.compile_expr_into(key, key_reg)
      let old_reg = self.alloc_reg()
      self.line = line
      let _ = self.emit(GetTable(old_reg, base_reg, key_reg))
      let rhs_reg = self.alloc_reg()
      self.compile_expr_into(rhs, rhs_reg)
      self.line = line
      self.emit_update_op(op, old_reg, old_reg, rhs_reg)
      let _ = self.emit(SetTable(base_reg, key_reg, old_reg))
    }
    Pattern(p) =>
      raise @bytecode.CompileError(
        p.line,
        "compound assignment requires a single destination",
      )
  }
  self.free_to(temp_base)
}

///|
/// Compile `break [@label] [exprlist]` or `continue [@label]`.
fn FnState::compile_jump(
  self : FnState,
  is_continue : Bool,
  label_opt : String?,
  values : Array[@ast.Expr],
  line : Int32,
) -> Unit raise @bytecode.CompileError {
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
          raise @bytecode.CompileError(line, "continue requires a loop")
        }
        if lbl.is_repeat {
          let body_scope_idx = lbl.break_scope_idx
          let decl_count = self.scopes[body_scope_idx].decl_count
          lbl.repeat_continues.push((line, decl_count))
          if self.needs_close_down_to(lbl.continue_scope_idx) {
            let _ = self.emit(
              CloseTo(self.scopes[lbl.continue_scope_idx].base_reg),
            )
          }
        }
        let j = self.emit_jump(fn(pc) { Jump(pc) })
        lbl.continue_jumps.push(j)
      } else {
        let already_closed = self.emit_send(
          lbl.sink,
          values,
          Some(lbl.break_scope_idx),
        )
        if !already_closed && self.needs_close_down_to(lbl.break_scope_idx) {
          let _ = self.emit(CloseTo(self.scopes[lbl.break_scope_idx].base_reg))
        }
        let j = self.emit_jump(fn(pc) { Jump(pc) })
        lbl.break_jumps.push(j)
      }
      return
    }
  }
  let msg = if is_continue {
    "no target for continue"
  } else {
    "no target for break"
  }
  raise @bytecode.CompileError(line, msg)
}

///|
/// Compile any control construct (`if`, `do`, `while`, `repeat`, `for`).
fn FnState::compile_control(
  self : FnState,
  ctrl : @ast.Control,
  sink : Sink,
) -> Unit raise @bytecode.CompileError {
  self.line = ctrl.line()
  match ctrl {
    If(branches, else_body, _) => {
      let end_jumps : Array[Int32] = []
      let n = branches.length()
      for i = 0; i < n; i = i + 1 {
        let b = branches[i]
        self.line = b.line
        let cond_reg = self.alloc_reg()
        self.compile_expr_into(b.cond, cond_reg)
        let next_jmp = self.emit_jump(fn(pc) { JumpIfFalse(cond_reg, pc) })
        self.free_to(cond_reg)
        self.push_scope()
        let exit_kind = self.compile_block(b.body, sink)
        self.pop_scope(exit_kind == Normal || exit_kind == Yielded)
        if exit_kind != Jumped {
          if i < n - 1 || else_body is Some(_) {
            end_jumps.push(self.emit_jump(fn(pc) { Jump(pc) }))
          }
        }
        self.patch_jump(next_jmp, self.cur_pc())
      }
      match else_body {
        Some(eb) => {
          self.push_scope()
          let exit_kind = self.compile_block(eb, sink)
          self.pop_scope(exit_kind == Normal || exit_kind == Yielded)
        }
        None => self.emit_empty_result(sink)
      }
      let end_pc = self.cur_pc()
      for j in end_jumps {
        self.patch_jump(j, end_pc)
      }
    }
    Do(label_opt, block, line) => {
      self.check_no_dup_label(label_opt, line)
      self.push_scope()
      let do_scope_idx = self.scopes.length() - 1
      let lbl : LabelState = {
        name: label_opt,
        is_do: true,
        is_repeat: false,
        sink,
        break_scope_idx: do_scope_idx,
        continue_scope_idx: -1,
        break_jumps: [],
        continue_jumps: [],
        repeat_continues: [],
      }
      self.labels.push(lbl)
      let exit_kind = self.compile_block(block, sink)
      self.pop_scope(exit_kind == Normal || exit_kind == Yielded)
      let _ = self.labels.pop()
      let done_pc = self.cur_pc()
      for j in lbl.break_jumps {
        self.patch_jump(j, done_pc)
      }
    }
    While(label_opt, cond, body, line) => {
      self.check_no_dup_label(label_opt, line)
      let loop_top = self.cur_pc()
      let cond_reg = self.alloc_reg()
      self.compile_expr_into(cond, cond_reg)
      let exit_jmp = self.emit_jump(fn(pc) { JumpIfFalse(cond_reg, pc) })
      self.free_to(cond_reg)
      self.push_scope()
      let body_scope_idx = self.scopes.length() - 1
      let lbl : LabelState = {
        name: label_opt,
        is_do: false,
        is_repeat: false,
        sink,
        break_scope_idx: body_scope_idx,
        continue_scope_idx: body_scope_idx,
        break_jumps: [],
        continue_jumps: [],
        repeat_continues: [],
      }
      self.labels.push(lbl)
      let exit_kind = self.compile_block(body, Discard)
      let again_pc = self.cur_pc()
      for j in lbl.continue_jumps {
        self.patch_jump(j, again_pc)
      }
      let reachable = exit_kind != Jumped || lbl.continue_jumps.length() > 0
      self.pop_scope(reachable)
      if reachable {
        let _ = self.emit(Jump(loop_top))
      }
      let _ = self.labels.pop()
      self.patch_jump(exit_jmp, self.cur_pc())
      self.emit_empty_result(sink)
      let done_pc = self.cur_pc()
      for j in lbl.break_jumps {
        self.patch_jump(j, done_pc)
      }
    }
    Repeat(label_opt, body, test_expr, line) => {
      self.check_no_dup_label(label_opt, line)
      // Allocate test_reg BEFORE repeat_body_base so CloseTo(repeat_body_base) preserves it.
      let test_reg = self.alloc_reg()
      let loop_top = self.cur_pc()
      self.push_scope(is_repeat_body=true)
      let body_scope_idx = self.scopes.length() - 1
      let lbl : LabelState = {
        name: label_opt,
        is_do: false,
        is_repeat: true,
        sink,
        break_scope_idx: body_scope_idx,
        continue_scope_idx: body_scope_idx + 1,
        break_jumps: [],
        continue_jumps: [],
        repeat_continues: [],
      }
      self.labels.push(lbl)
      let _ = self.compile_block(body, Discard)
      let again_pc = self.cur_pc()
      for j in lbl.continue_jumps {
        self.patch_jump(j, again_pc)
      }
      // Evaluate `until test` while repeat body's `const close` handles remain open.
      self.scopes[body_scope_idx].collecting_test_refs = true
      self.compile_expr_into(test_expr, test_reg)
      self.scopes[body_scope_idx].collecting_test_refs = false
      // Reject any `continue` that jumped over a local referenced in `test`.
      for cont in lbl.repeat_continues {
        let (cont_line, decls_at_cont) = cont
        for r in self.scopes[body_scope_idx].test_ref_orders {
          let (ord, name) = r
          if ord >= decls_at_cont {
            raise @bytecode.CompileError(
              cont_line,
              "continue jumps over local " + name,
            )
          }
        }
      }
      // Close repeat body TBCs & upvalues immediately after `until test`.
      self.pop_scope(true)
      let _ = self.emit(JumpIfFalse(test_reg, loop_top))
      self.free_to(test_reg)
      let _ = self.labels.pop()
      self.emit_empty_result(sink)
      let done_pc = self.cur_pc()
      for j in lbl.break_jumps {
        self.patch_jump(j, done_pc)
      }
    }
    ForNum(label_opt, var_id, start, stop, step_opt, body, line) => {
      self.check_no_dup_label(label_opt, line)
      self.line = line
      // Slots: b=idx, b+1=stop, b+2=step, b+3=loop_var
      let b = self.alloc_regs(4)
      self.compile_expr_into(start, b)
      self.compile_expr_into(stop, b + 1)
      match step_opt {
        Some(step) => self.compile_expr_into(step, b + 2)
        None => {
          let _ = self.emit(LoadConst(b + 2, self.const_int(1L)))
        }
      }
      let prep_jmp = self.emit_jump(fn(pc) { ForPrep(b, pc) })
      let body_pc = self.cur_pc()
      // Force body_scope base_reg = b + 3 so CloseTo(b + 3) closes loop-var upvalues & body TBCs.
      self.scopes.push({
        base_reg: b + 3,
        locals: Map([]),
        has_close: false,
        has_upval: false,
        is_repeat_body: false,
        decl_count: 0,
        collecting_test_refs: false,
        test_ref_orders: [],
      })
      let body_scope_idx = self.scopes.length() - 1
      if var_id.name != "_" {
        self.check_not_builtin(var_id.name, var_id.line)
        self.declare_local(var_id.name, b + 3, true)
      }
      let lbl : LabelState = {
        name: label_opt,
        is_do: false,
        is_repeat: false,
        sink,
        break_scope_idx: body_scope_idx,
        continue_scope_idx: body_scope_idx,
        break_jumps: [],
        continue_jumps: [],
        repeat_continues: [],
      }
      self.labels.push(lbl)
      let _ = self.compile_block(body, Discard)
      let again_pc = self.cur_pc()
      for j in lbl.continue_jumps {
        self.patch_jump(j, again_pc)
      }
      self.pop_scope(true)
      let _ = self.emit(ForLoop(b, body_pc))
      let _ = self.labels.pop()
      let exit_pc = self.cur_pc()
      self.patch_jump(prep_jmp, exit_pc)
      self.emit_empty_result(sink)
      self.free_to(b)
      let done_pc = self.cur_pc()
      for j in lbl.break_jumps {
        self.patch_jump(j, done_pc)
      }
    }
    ForIn(label_opt, targets, iter_expr, body, line) => {
      self.check_no_dup_label(label_opt, line)
      self.line = line
      // Outer scope owns iter_fn (iter_base) and close_h (iter_base + 1).
      self.push_scope()
      let iter_scope_idx = self.scopes.length() - 1
      let iter_base = self.alloc_regs(2)
      self.compile_multi(iter_expr, iter_base)
      let _ = self.emit(UnpackMulti(iter_base, iter_base, 2))
      let _ = self.emit(MarkClose(iter_base + 1))
      self.scopes[iter_scope_idx].has_close = true
      let loop_top = self.cur_pc()
      // Per-iteration body scope starts at res_base.
      self.push_scope()
      let body_scope_idx = self.scopes.length() - 1
      let nt = targets.length()
      let res_base = self.alloc_regs(if nt > 0 { nt } else { 1 })
      let _ = self.emit(Call(iter_base, 0, false, res_base, nt))
      let normal_exit_jmp = self.emit_jump(fn(pc) { JumpIfNil(res_base, pc) })
      // Validate and destructure loop targets (const, dup-checked).
      let seen : Map[String, Bool] = Map([])
      let names : Array[String] = []
      self.collect_decl_names(targets, seen, names)
      let reg_pool : Array[Int32] = []
      let mut need_pool = false
      for t in targets {
        match t {
          Pattern(_) => {
            need_pool = true
            break
          }
          _ => ()
        }
      }
      if !need_pool {
        // Fast path: bind Name targets directly at res_base + i.
        for i = 0; i < nt; i = i + 1 {
          match targets[i] {
            Name(id) =>
              if id.name != "_" {
                self.declare_local(id.name, res_base + i, true)
              }
            _ => abort("unreachable")
          }
        }
      } else {
        let local_base = self.alloc_regs(names.length())
        for i = 0; i < names.length(); i = i + 1 {
          reg_pool.push(local_base + i)
        }
        let cursor = Ref(0)
        for i = 0; i < nt; i = i + 1 {
          self.destructure_decl(
            targets[i],
            res_base + i,
            true,
            reg_pool,
            cursor,
          )
        }
      }
      let lbl : LabelState = {
        name: label_opt,
        is_do: false,
        is_repeat: false,
        sink,
        break_scope_idx: iter_scope_idx,
        continue_scope_idx: body_scope_idx,
        break_jumps: [],
        continue_jumps: [],
        repeat_continues: [],
      }
      self.labels.push(lbl)
      let _ = self.compile_block(body, Discard)
      let again_pc = self.cur_pc()
      for j in lbl.continue_jumps {
        self.patch_jump(j, again_pc)
      }
      // Close per-iteration TBCs & upvalues (does NOT close iter_base/close_h).
      self.pop_scope(true)
      let _ = self.emit(Jump(loop_top))
      let _ = self.labels.pop()
      // Normal exit closes iter_base (including close_h).
      let normal_exit_pc = self.cur_pc()
      self.patch_jump(normal_exit_jmp, normal_exit_pc)
      self.pop_scope(true)
      self.emit_empty_result(sink)
      let done_pc = self.cur_pc()
      for j in lbl.break_jumps {
        self.patch_jump(j, done_pc)
      }
    }
  }
}

///|
/// Compile a block of statements in `sink`.
/// For `Normal` completion, emits `SetMulti(dst, 0, false)` or `LoadNil(dst, 1)`.
fn FnState::compile_block(
  self : FnState,
  block : @ast.Block,
  sink : Sink,
) -> ExitKind raise @bytecode.CompileError {
  self.line = block.line
  let mut exit_kind = Normal
  for stmt in block.stmts {
    match stmt {
      Decl(kind, targets, values, line) =>
        self.compile_decl(kind, targets, values, line)
      Assign(targets, values, line) =>
        self.compile_assign(targets, values, line)
      Update(target, op, rhs, line) =>
        self.compile_update(target, op, rhs, line)
      Call(callee, fields, line) =>
        self.compile_call(callee, fields, line, Discard, false)
      Control(ctrl) => self.compile_control(ctrl, Discard)
      Return(values, line) => {
        self.line = line
        let _ = self.emit_send(Return, values, None)
        exit_kind = Jumped
      }
      Yield(values, line) => {
        self.line = line
        let closed_early = self.emit_send(sink, values, None)
        exit_kind = if closed_early { YieldedClosed } else { Yielded }
      }
      Break(label_opt, values, line) => {
        self.compile_jump(false, label_opt, values, line)
        exit_kind = Jumped
      }
      Continue(label_opt, line) => {
        self.compile_jump(true, label_opt, [], line)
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
) -> @bytecode.Proto raise @bytecode.CompileError {
  let root = FnState::new(source, 1, [], false, None)
  root.push_scope()
  let _ = root.compile_block(chunk, Return)
  root.pop_scope(false)
  let _ = root.emit(Return(0, 0, false))
  root.to_proto()
}
