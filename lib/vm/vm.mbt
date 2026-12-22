///|
/// The bytecode interpreter: call frames, coroutines, cleanup and errors.
///
/// A coroutine is a `ZThread` with its own value stack, call frames, open
/// upvalues and pending `const close` handles, all on the managed heap. Zua
/// calls, `pcall` and `__call` only push frames, so they can yield and recurse
/// without native recursion. Metamethods, `__close` hooks and
/// `require` go through `call_sync`, which runs a nested interpreter loop; code
/// under it cannot yield, and `MAX_NATIVE_DEPTH` bounds the nesting.
///
/// `run_thread` drives a thread until its root frame finishes, it yields, or an
/// error escapes. `execute` runs instructions and raises on error; `run_thread`
/// catches, and `handle_error` unwinds to the nearest `pcall` frame. A root
/// frame marks where a nested loop began, and unwinding never crosses it: the
/// frames below belong to an outer loop.

///|
/// Outcome of running a coroutine/thread step loop.
pub(all) enum ResumeResult {
  Finished(Value)
  Yielded(Value)
  Errored(Value)
}

///|
/// Register slots available to one coroutine. Exceeding it raises a catchable
/// "stack overflow". Matches Lua's LUAI_MAXSTACK.
pub const MAX_STACK_SLOTS : Int32 = 1000000

///|
/// Nested interpreter loops (metamethods, `require`, `resume`). Each uses the
/// host's own stack, which Zua cannot grow, so this is much lower. The tightest
/// known host is JavaScript: Node's default stack fails somewhere past 150.
pub const MAX_NATIVE_DEPTH : Int32 = 100

///|
/// The Zua bytecode virtual machine.
pub struct VM {
  host : Host
  mut next_id : Int64
  main_thread : ZThread
  mut current_thread : ZThread
  /// Number of active non-yieldable boundaries (synchronous metamethods, require, etc.).
  mut non_yieldable : Int32
  /// Nested interpreter loops currently on the host's stack.
  mut native_depth : Int32
  /// Set by `std.coroutine.yield` and consumed by whoever called it.
  mut yielding : Value?
  /// Lexical built-ins indexed by the `BUILTIN_*` constants.
  builtins : Array[Value]
  mut pcall_id : Int64
  /// Built-in standard library modules keyed by name (e.g. "std.math").
  std_libs : Map[String, Value]
  /// Module cache keyed by host-provided `cache_id`.
  module_cache : Map[String, Value]
  /// Set of `cache_id` currently loading (for cycle detection).
  loading : Map[String, Bool]
  /// Location of the innermost uncaught error, recorded before unwinding.
  mut err_at : (String, Int32)?
}

///|
/// Construct a new VM initialized with built-ins and standard libraries.
pub fn VM::new(host : Host) -> VM {
  let main_th = ZThread::new(1L, None)
  main_th.status = ThreadStatus::Running
  let vm : VM = {
    host,
    next_id: 2L,
    main_thread: main_th,
    current_thread: main_th,
    non_yieldable: 0,
    native_depth: 0,
    yielding: None,
    builtins: Array::make(6, Value::Nil),
    pcall_id: -1L,
    std_libs: {},
    module_cache: {},
    loading: {},
    err_at: None,
  }
  vm.init_builtins()
  vm.init_std_libs() catch {
    ZuaErr(e) => abort("standard library setup failed: " + format_value(e))
  }
  vm
}

///|
/// Allocate a fresh unique object ID (WasmGC-safe identity).
pub fn VM::fresh_id(self : VM) -> Int64 {
  let id = self.next_id
  self.next_id = id + 1L
  id
}

///|
/// Allocate a fresh empty ZTable.
pub fn VM::new_table(self : VM) -> ZTable {
  ZTable::new(self.fresh_id())
}

///|
/// Build a 2-element positional table `{a, b}` (omitting key 1 if `b` is Nil).
pub fn VM::make_pair(self : VM, a : Value, b : Value) -> Value {
  let tbl = self.new_table()
  match (a, b) {
    (Nil, Nil) => ()
    (Nil, _) => {
      tbl.arr.push(Value::Nil)
      tbl.arr.push(b)
      tbl.has_max_pos = true
      tbl.max_pos_key = 1L
    }
    (_, Nil) => {
      tbl.arr.push(a)
      tbl.has_max_pos = true
      tbl.max_pos_key = 0L
    }
    (_, _) => {
      tbl.arr.push(a)
      tbl.arr.push(b)
      tbl.has_max_pos = true
      tbl.max_pos_key = 1L
    }
  }
  Value::Table(tbl)
}

///|
/// Expect a table Value or raise a runtime error.
fn expect_table(v : Value, msg : String) -> ZTable raise ZuaErr {
  match v {
    Table(t) => t
    _ => raise err_str(msg)
  }
}

///|
/// Expect a non-negative table cursor value (`0 ..= MAX_SAFE_INT + 1`).
fn expect_cursor(v : Value) -> Int64 raise ZuaErr {
  match v {
    Num(f) =>
      if f == 9007199254740992.0 {
        MAX_SAFE_INT + 1L
      } else {
        match double_to_safe_int(f) {
          Some(i) if i >= 0L => i
          _ => raise err_str("expected integer cursor")
        }
      }
    _ => raise err_str("expected integer cursor")
  }
}

///|
fn open_slot(uv : Upval) -> Int32 {
  match uv.state {
    Open(_, slot) => slot
    Closed(_) => -1
  }
}

///|
/// Find an existing open upvalue for `slot`, or create one. The list is ordered
/// by slot, and captures are usually of recent locals, so search from the end.
fn find_or_create_open_upval(thread : ZThread, slot : Int32) -> Upval {
  let open = thread.open_upvals
  let mut i = open.length()
  while i > 0 && open_slot(open[i - 1]) > slot {
    i = i - 1
  }
  if i > 0 && open_slot(open[i - 1]) == slot {
    return open[i - 1]
  }
  let uv : Upval = { state: UpvalState::Open(thread, slot), }
  open.insert(i, uv)
  uv
}

///|
/// Close all open upvalues in `thread` with stack index `>= from_slot`.
fn close_open_upvals(thread : ZThread, from_slot : Int32) -> Unit {
  let open = thread.open_upvals
  while open.length() > 0 {
    let uv = open[open.length() - 1]
    let slot = open_slot(uv)
    if slot < from_slot {
      break
    }
    uv.state = UpvalState::Closed(thread.stack[slot])
    let _ = open.pop()
  }
}

///|
/// Bind positional arguments and an optional argument table to a signature,
/// returning `(bound_fixed_args, rest_table)`. Leftovers go to the rest
/// parameter, or are ignored without one. Binding one parameter both by
/// position and by name is an error.
pub fn bind_args(
  vm : VM,
  param_names : Array[Bytes],
  has_rest : Bool,
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> (Array[Value], ZTable?) raise ZuaErr {
  let nparams = param_names.length()
  let bound : Array[Value] = Array::make(nparams, Value::Nil)
  let rest : ZTable? = if has_rest { Some(vm.new_table()) } else { None }
  let pos_len = pos_args.length()
  for i, v in pos_args {
    if i < nparams {
      bound[i] = v
    } else if rest is Some(rt) {
      rt.raw_set(Value::Num((i - nparams).to_double()), v)
    }
  }
  guard args_tbl is Some(tbl) else { return (bound, rest) }
  // Only positional keys take part in receiver shifts and rest rebasing.
  // All other keys keep their identity unless consumed by name.
  for entry in tbl.raw_entries() {
    let (key, value) = entry
    let mut leftover = key
    let mut slot = -1
    if position_key(key) is Some(i) {
      if MAX_SAFE_INT - pos_len.to_int64() < i {
        raise err_str("table position overflow")
      }
      let index = pos_len.to_int64() + i
      if index < nparams.to_int64() {
        slot = index.to_int()
      } else {
        leftover = Num((index - nparams.to_int64()).to_double())
      }
    } else if key is Str(name) {
      slot = param_names.search(name).unwrap_or(-1)
    }
    if slot >= 0 {
      // Raw entries are never nil, so a non-nil slot is already bound.
      if !(bound[slot] is Nil) {
        raise err_str(
          "multiple values for " + bytes_to_string_lossy(param_names[slot]),
        )
      }
      bound[slot] = value
    } else if rest is Some(rt) {
      rt.raw_set(leftover, value)
    }
  }
  (bound, rest)
}

///|
/// Resolve a `__call` metamethod chain, prepending each receiver as positional
/// argument 0. Returns the closure or native function and its arguments.
fn resolve_callable(
  func : Value,
  pos_args : Array[Value],
) -> (Value, Array[Value]) raise ZuaErr {
  let mut cur = func
  let mut args = pos_args
  for _step = 0; _step < MAX_TAG_LOOP; _step = _step + 1 {
    if cur is (Closure(_) | NativeFn(_)) {
      return (cur, args)
    }
    let mm = get_metamethod(cur, b"__call")
    if mm is Nil {
      raise err_str("attempt to call a " + type_name(cur) + " value")
    }
    args = [cur, ..args]
    cur = mm
  }
  raise err_str("'__call' chain too long; possible loop")
}

///|
/// First stack slot above every live frame.
fn ZThread::top(self : ZThread) -> Int32 {
  match self.frames.last() {
    Some(frame) => frame.max_top
    None => 0
  }
}

///|
/// Push a frame for `cl`, or replace the current frame when `is_tail`. The
/// caller fills in the parameters; every other register starts as nil.
fn ZThread::enter(
  self : ZThread,
  cl : ZClosure,
  ret_base : Int32,
  is_tail~ : Bool = false,
  is_pcall~ : Bool = false,
  is_root~ : Bool = false,
) -> Unit raise ZuaErr {
  let base = if is_tail {
    self.frames[self.frames.length() - 1].base
  } else {
    self.top()
  }
  let max_top = base + cl.proto.max_regs
  if max_top > MAX_STACK_SLOTS {
    raise err_str("stack overflow")
  }
  self.ensure_stack(max_top)
  let frame : CallFrame = {
    closure: cl,
    pc: 0,
    base,
    ret_base,
    is_pcall,
    is_root,
    max_top,
  }
  if is_tail {
    let cur = self.frames[self.frames.length() - 1]
    self.frames[self.frames.length() - 1] = {
      ..frame,
      ret_base: cur.ret_base,
      is_pcall: cur.is_pcall,
      is_root: cur.is_root,
    }
  } else {
    self.frames.push(frame)
  }
}

///|
/// Bind arguments under the full calling convention and enter a closure.
fn VM::enter_bound(
  self : VM,
  thread : ZThread,
  cl : ZClosure,
  pos_args : Array[Value],
  args_tbl : ZTable?,
  ret_base : Int32,
  is_tail~ : Bool = false,
  is_pcall~ : Bool = false,
  is_root~ : Bool = false,
) -> Unit raise ZuaErr {
  let proto = cl.proto
  let (bound, rest) = bind_args(
    self,
    proto.param_names,
    proto.has_rest,
    pos_args,
    args_tbl,
  )
  if is_tail {
    close_open_upvals(thread, thread.frames[thread.frames.length() - 1].base)
  }
  thread.enter(cl, ret_base, is_tail~, is_pcall~, is_root~)
  let base = thread.frames[thread.frames.length() - 1].base
  for i = 0; i < proto.max_regs; i = i + 1 {
    thread.stack[base + i] = if i < bound.length() {
      bound[i]
    } else {
      Value::Nil
    }
  }
  if rest is Some(rt) {
    thread.stack[base + bound.length()] = Value::Table(rt)
  }
}

///|
/// Call with positional arguments already in registers `func_slot + 1 ..`.
/// Closures without a rest parameter copy them straight into the new frame;
/// everything else takes the general path.
fn VM::call_registers(
  self : VM,
  thread : ZThread,
  func_slot : Int32,
  nargs : Int32,
  ret_base : Int32,
  is_tail : Bool,
) -> ResumeResult? raise ZuaErr {
  let stack = thread.stack
  let func = stack[func_slot]
  if func is Closure(cl) && !cl.proto.has_rest {
    let nparams = cl.proto.param_names.length()
    let given = if nargs < nparams { nargs } else { nparams }
    if is_tail {
      close_open_upvals(thread, thread.frames[thread.frames.length() - 1].base)
    }
    thread.enter(cl, ret_base, is_tail~)
    let base = thread.frames[thread.frames.length() - 1].base
    // A tail call overlaps, but always copies downwards.
    for i = 0; i < given; i = i + 1 {
      stack[base + i] = stack[func_slot + 1 + i]
    }
    for i = given; i < cl.proto.max_regs; i = i + 1 {
      stack[base + i] = Value::Nil
    }
    return None
  }
  let args = Array::makei(nargs, fn(i) { stack[func_slot + 1 + i] })
  self.call(thread, func, args, None, ret_base, is_tail~)
}

///|
/// Call any value, delivering its result to stack slot `ret_base`. Closures get
/// a frame for `execute` to run; native functions finish immediately. Returns
/// `Some` only when the thread must stop because a native function yielded.
///
/// `pcall` is recognized here instead of running as a native function, so the
/// protected function gets an ordinary frame and can yield. `protect` marks
/// that inner call: errors become `{false, err}` and results `{true, value}`.
fn VM::call(
  self : VM,
  thread : ZThread,
  func : Value,
  pos_args : Array[Value],
  args_tbl : ZTable?,
  ret_base : Int32,
  is_tail~ : Bool = false,
  protect~ : Bool = false,
) -> ResumeResult? raise ZuaErr {
  match resolve_callable(func, pos_args) {
    (Closure(cl), args) =>
      self.enter_bound(
        thread,
        cl,
        args,
        args_tbl,
        ret_base,
        is_tail~,
        is_pcall=protect,
      )
    (NativeFn(nf), args) if nf.id == self.pcall_id && !protect => {
      let (bound, rest) = bind_args(self, nf.param_names, true, args, args_tbl)
      return self.call(thread, bound[0], [], rest, ret_base, protect=true) catch {
        ZuaErr(e) => {
          self.err_at = None
          thread.stack[ret_base] = self.make_pair(Value::Bool(false), e)
          None
        }
      }
    }
    (NativeFn(nf), args) => {
      let res = (nf.func)(self, args, args_tbl)
      if self.take_yield() is Some(value) {
        thread.yield_ret_base = ret_base
        thread.yield_wrap_pcall = protect
        return Some(ResumeResult::Yielded(value))
      }
      thread.stack[ret_base] = if protect {
        self.make_pair(Value::Bool(true), res)
      } else {
        res
      }
    }
    _ => abort("unreachable: resolve_callable returned a non-function")
  }
  None
}

///|
fn VM::take_yield(self : VM) -> Value? {
  let value = self.yielding
  self.yielding = None
  value
}

///|
/// Run the pending `const close` handles at or above `from_slot`, newest first,
/// then close captured variables there. Each hook receives the current error,
/// and an error it raises replaces that one; the final error is returned.
/// Frames above a handle's own frame are dropped before its hook runs.
fn VM::close_slots(
  self : VM,
  thread : ZThread,
  from_slot : Int32,
  err : Value?,
) -> Value? {
  let mut err = err
  while thread.tbc_slots.last() is Some(slot) && slot >= from_slot {
    let _ = thread.tbc_slots.pop()
    while thread.frames.last() is Some(frame) && frame.base > slot {
      let _ = thread.frames.pop()
    }
    close_open_upvals(thread, slot + 1)
    self.call_close_metamethod(thread.stack[slot], err.unwrap_or(Value::Nil)) catch {
      ZuaErr(e) => err = Some(e)
    }
    close_open_upvals(thread, slot)
  }
  close_open_upvals(thread, from_slot)
  err
}

///|
/// Leave a scope normally: close everything from `from_slot` up.
fn VM::close_scope(
  self : VM,
  thread : ZThread,
  from_slot : Int32,
) -> Unit raise ZuaErr {
  if self.close_slots(thread, from_slot, None) is Some(e) {
    raise ZuaErr(e)
  }
}

///|
/// Return `val` from the top frame. Returns `Some` when it was the root frame.
fn VM::finish_frame(
  self : VM,
  thread : ZThread,
  frame : CallFrame,
  val : Value,
) -> ResumeResult? raise ZuaErr {
  self.close_scope(thread, frame.base)
  let _ = thread.frames.pop()
  if frame.is_root {
    return Some(ResumeResult::Finished(val))
  }
  thread.stack[frame.ret_base] = if frame.is_pcall {
    self.make_pair(Value::Bool(true), val)
  } else {
    val
  }
  None
}

///|
/// Synchronously invoke a Zua callable (disallows yielding across this boundary).
pub fn VM::call_sync(
  self : VM,
  func : Value,
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> Value raise ZuaErr {
  if self.native_depth >= MAX_NATIVE_DEPTH {
    raise err_str("stack overflow")
  }
  self.native_depth += 1
  self.non_yieldable += 1
  let result = Ok(self.call_nested(func, pos_args, args_tbl)) catch {
    ZuaErr(e) => Err(e)
  }
  self.native_depth -= 1
  self.non_yieldable -= 1
  match result {
    Ok(val) => val
    Err(e) => raise ZuaErr(e)
  }
}

///|
/// Body of `call_sync`: run a callable to completion in a nested loop.
fn VM::call_nested(
  self : VM,
  func : Value,
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> Value raise ZuaErr {
  match resolve_callable(func, pos_args) {
    (Closure(cl), args) => {
      let thread = self.current_thread
      self.enter_bound(thread, cl, args, args_tbl, 0, is_root=true)
      match self.run_thread(thread, true) {
        Finished(val) => val
        Errored(e) => raise ZuaErr(e)
        Yielded(_) => raise err_str(yield_boundary_error)
      }
    }
    (NativeFn(nf), args) => (nf.func)(self, args, args_tbl)
    _ => abort("unreachable: resolve_callable returned a non-function")
  }
}

///|
let yield_boundary_error : String = "attempt to yield across a metamethod/C-call boundary"

///|
/// Source location of the instruction `frame` is executing.
fn CallFrame::location(self : CallFrame) -> (String, Int32) {
  let proto = self.closure.proto
  let line = proto.lines.get(self.pc - 1).unwrap_or(proto.line_defined)
  (proto.source, line)
}

///|
/// Unwind after an error in the current `run_thread` loop. Returns `None` if a
/// `pcall` frame caught it, or `Some` if it escapes the loop's root frame.
fn VM::handle_error(
  self : VM,
  thread : ZThread,
  err : Value,
  is_sync : Bool,
) -> ResumeResult? {
  let mut idx = thread.frames.length() - 1
  while !(thread.frames[idx].is_pcall || thread.frames[idx].is_root) {
    idx = idx - 1
  }
  let target = thread.frames[idx]
  if target.is_root {
    if !is_sync && thread.id != self.main_thread.id {
      // As in Lua, a failed coroutine keeps its stack until `coroutine.close`.
      return Some(ResumeResult::Errored(err))
    }
    if thread.id == self.main_thread.id && self.err_at is None {
      self.err_at = Some(thread.frames[thread.frames.length() - 1].location())
    }
  }
  let err = self.close_slots(thread, target.base, Some(err)).unwrap_or(err)
  while thread.frames.length() > idx {
    let _ = thread.frames.pop()
  }
  // Release what a deep recursion left behind.
  thread.stack.truncate(thread.top())
  if target.is_root {
    return Some(ResumeResult::Errored(err))
  }
  self.err_at = None
  thread.stack[target.ret_base] = self.make_pair(Value::Bool(false), err)
  None
}

///|
/// Run `thread` until its root frame finishes, it yields, or an error escapes.
fn VM::run_thread(self : VM, thread : ZThread, is_sync : Bool) -> ResumeResult {
  for ;; {
    let result = Ok(self.execute(thread)) catch { ZuaErr(e) => Err(e) }
    match result {
      Ok(done) => return done
      Err(e) =>
        if self.handle_error(thread, e, is_sync) is Some(done) {
          return done
        }
    }
  }
}

///|
/// Execute instructions until the root frame finishes or the thread yields.
/// The outer loop reloads the top frame after each call and return.
fn VM::execute(self : VM, thread : ZThread) -> ResumeResult raise ZuaErr {
  let stack = thread.stack
  for ;; {
    let frame = thread.frames[thread.frames.length() - 1]
    let closure = frame.closure
    let proto = closure.proto
    let code = proto.code
    let base = frame.base
    while true {
      let op = code[frame.pc]
      frame.pc = frame.pc + 1
      match op {
        LoadNil(dst, count) =>
          for i = 0; i < count; i = i + 1 {
            stack[base + dst + i] = Value::Nil
          }
        LoadBool(dst, b) => stack[base + dst] = Value::Bool(b)
        LoadConst(dst, cidx) =>
          stack[base + dst] = match proto.consts[cidx] {
            Nil => Value::Nil
            Bool(b) => Value::Bool(b)
            Num(f) => Value::Num(f)
            Str(s) => Value::Str(s)
            KeyList(_) => Value::Nil
          }
        LoadBuiltin(dst, id) => stack[base + dst] = self.builtins[id]
        Move(dst, src) => stack[base + dst] = stack[base + src]
        GetUpval(dst, uv_idx) => {
          let v = match closure.upvals[uv_idx].state {
            Open(th, slot) => th.stack[slot]
            Closed(val) => val
          }
          stack[base + dst] = v
        }
        SetUpval(uv_idx, src) => {
          let v = stack[base + src]
          let uv = closure.upvals[uv_idx]
          match uv.state {
            Open(th, slot) => th.stack[slot] = v
            Closed(_) => uv.state = UpvalState::Closed(v)
          }
        }
        Closure(dst, pidx) => {
          let sub_proto = proto.protos[pidx]
          let upvals : Array[Upval] = []
          for i = 0; i < sub_proto.upvals.length(); i = i + 1 {
            let desc = sub_proto.upvals[i]
            if desc.in_stack {
              upvals.push(find_or_create_open_upval(thread, base + desc.index))
            } else {
              upvals.push(closure.upvals[desc.index])
            }
          }
          let sub_cl : ZClosure = {
            id: self.fresh_id(),
            proto: sub_proto,
            upvals,
          }
          stack[base + dst] = Value::Closure(sub_cl)
        }
        MarkClose(reg) => {
          let v = stack[base + reg]
          match v {
            Nil | Bool(false) => ()
            Table(_) =>
              match get_metamethod(v, b"__close") {
                Nil => raise err_str("variable got a non-closable value")
                _ => thread.tbc_slots.push(base + reg)
              }
            _ => raise err_str("variable got a non-closable value")
          }
        }
        MarkIterClose(reg) => {
          let v = stack[base + reg]
          match v {
            Table(_) =>
              match get_metamethod(v, b"__close") {
                Nil => ()
                _ => thread.tbc_slots.push(base + reg)
              }
            _ => ()
          }
        }
        CloseTo(from_reg) => self.close_scope(thread, base + from_reg)
        CheckPattern(reg) => {
          let _ = expect_table(
            stack[base + reg],
            "cannot destructure a non-table value",
          )
        }
        Snapshot(reg) => {
          let t = expect_table(stack[base + reg], "expected table")
          stack[base + reg] = Value::Table(self.snapshot(t))
        }
        NewTable(dst) => stack[base + dst] = Value::Table(self.new_table())
        GetTable(dst, tbl_reg, key_reg) => {
          let v = self.get_table(stack[base + tbl_reg], stack[base + key_reg])
          stack[base + dst] = v
        }
        SetTable(tbl_reg, key_reg, val_reg) =>
          self.set_table(
            stack[base + tbl_reg],
            stack[base + key_reg],
            stack[base + val_reg],
          )
        RawSet(tbl_reg, key_reg, val_reg) => {
          let tbl = expect_table(stack[base + tbl_reg], "expected table")
          tbl.raw_set(stack[base + key_reg], stack[base + val_reg])
        }
        TablePush(tbl_reg, cursor_reg, val_reg) => {
          let tbl = expect_table(stack[base + tbl_reg], "expected table")
          let cursor = expect_cursor(stack[base + cursor_reg])
          if cursor > MAX_SAFE_INT {
            raise err_str("table position overflow")
          }
          tbl.raw_set(Value::Num(cursor.to_double()), stack[base + val_reg])
          stack[base + cursor_reg] = Value::Num((cursor + 1L).to_double())
        }
        TableSpread(tbl_reg, cursor_reg, src_reg) => {
          let tbl = expect_table(stack[base + tbl_reg], "expected table")
          let cursor = expect_cursor(stack[base + cursor_reg])
          let src = expect_table(
            stack[base + src_reg],
            "spread requires a table",
          )
          let span = src.raw_span()
          if MAX_SAFE_INT + 1L - cursor < span {
            raise err_str("table position overflow")
          }
          let finish = cursor + span
          let entries = src.raw_entries()
          for entry in entries {
            let (k, v) = entry
            // Bounded by the span check above.
            let key = match position_key(k) {
              Some(i) => Value::Num((cursor + i).to_double())
              None => k
            }
            tbl.raw_set(key, v)
          }
          stack[base + cursor_reg] = Value::Num(finish.to_double())
        }
        TableRest(dst, src_reg, pos_count, consumed_cidx) => {
          let src = expect_table(stack[base + src_reg], "rest requires a table")
          let consumed = match proto.consts[consumed_cidx] {
            KeyList(names) => names
            _ => []
          }
          let rest = self.new_table()
          for entry in src.raw_entries() {
            let (k, v) = entry
            match (position_key(k), k) {
              (Some(i), _) =>
                if i >= pos_count.to_int64() {
                  rest.raw_set(
                    Value::Num((i - pos_count.to_int64()).to_double()),
                    v,
                  )
                }
              (_, Str(name)) if consumed.contains(name) => ()
              _ => rest.raw_set(k, v)
            }
          }
          stack[base + dst] = Value::Table(rest)
        }
        Add(dst, a, b) =>
          stack[base + dst] = self.op_add(stack[base + a], stack[base + b])
        Sub(dst, a, b) =>
          stack[base + dst] = self.op_sub(stack[base + a], stack[base + b])
        Mul(dst, a, b) =>
          stack[base + dst] = self.op_mul(stack[base + a], stack[base + b])
        Div(dst, a, b) =>
          stack[base + dst] = self.op_div(stack[base + a], stack[base + b])
        IDiv(dst, a, b) =>
          stack[base + dst] = self.op_idiv(stack[base + a], stack[base + b])
        Mod(dst, a, b) =>
          stack[base + dst] = self.op_mod(stack[base + a], stack[base + b])
        Pow(dst, a, b) =>
          stack[base + dst] = self.op_pow(stack[base + a], stack[base + b])
        Concat(dst, a, b) =>
          stack[base + dst] = self.op_concat(stack[base + a], stack[base + b])
        BAnd(dst, a, b) =>
          stack[base + dst] = self.op_band(stack[base + a], stack[base + b])
        BOr(dst, a, b) =>
          stack[base + dst] = self.op_bor(stack[base + a], stack[base + b])
        BXor(dst, a, b) =>
          stack[base + dst] = self.op_bxor(stack[base + a], stack[base + b])
        Shl(dst, a, b) =>
          stack[base + dst] = self.op_shl(stack[base + a], stack[base + b])
        Shr(dst, a, b) =>
          stack[base + dst] = self.op_shr(stack[base + a], stack[base + b])
        Neg(dst, src) => stack[base + dst] = self.op_neg(stack[base + src])
        BNot(dst, src) => stack[base + dst] = self.op_bnot(stack[base + src])
        Not(dst, src) =>
          stack[base + dst] = Value::Bool(!is_truthy(stack[base + src]))
        Len(dst, src) => stack[base + dst] = self.op_len(stack[base + src])
        Eq(dst, a, b) =>
          stack[base + dst] = Value::Bool(
            self.val_eq(stack[base + a], stack[base + b]),
          )
        Ne(dst, a, b) =>
          stack[base + dst] = Value::Bool(
            !self.val_eq(stack[base + a], stack[base + b]),
          )
        Lt(dst, a, b) =>
          stack[base + dst] = Value::Bool(
            self.val_lt(stack[base + a], stack[base + b]),
          )
        Le(dst, a, b) =>
          stack[base + dst] = Value::Bool(
            self.val_le(stack[base + a], stack[base + b]),
          )
        Gt(dst, a, b) =>
          stack[base + dst] = Value::Bool(
            self.val_lt(stack[base + b], stack[base + a]),
          )
        Ge(dst, a, b) =>
          stack[base + dst] = Value::Bool(
            self.val_le(stack[base + b], stack[base + a]),
          )
        Jump(target) => frame.pc = target
        JumpIfFalse(reg, target) =>
          if !is_truthy(stack[base + reg]) {
            frame.pc = target
          }
        JumpIfTrue(reg, target) =>
          if is_truthy(stack[base + reg]) {
            frame.pc = target
          }
        JumpIfNotNil(reg, target) =>
          match stack[base + reg] {
            Nil => ()
            _ => frame.pc = target
          }
        JumpIfNil(reg, target) =>
          match stack[base + reg] {
            Nil => frame.pc = target
            _ => ()
          }
        JumpIfNotTable(reg, target) =>
          match stack[base + reg] {
            Table(_) => ()
            _ => frame.pc = target
          }
        ForPrep(r, exit_pc) =>
          match (stack[base + r], stack[base + r + 1], stack[base + r + 2]) {
            (Num(idx), Num(stop), Num(step)) => {
              if step == 0.0 {
                raise err_str("zero loop step")
              }
              let active = if step > 0.0 {
                idx < stop
              } else if step < 0.0 {
                stop < idx
              } else {
                false
              }
              if active {
                stack[base + r + 3] = Value::Num(idx)
              } else {
                frame.pc = exit_pc
              }
            }
            _ => raise err_str("numeric loop needs numbers")
          }
        ForLoop(r, body_pc) =>
          match (stack[base + r], stack[base + r + 1], stack[base + r + 2]) {
            (Num(idx), Num(stop), Num(step)) => {
              let next = idx + step
              if (step > 0.0 && next > idx && next < stop) ||
                (step < 0.0 && next < idx && stop < next) {
                stack[base + r] = Value::Num(next)
                stack[base + r + 3] = Value::Num(next)
                frame.pc = body_pc
              }
            }
            _ => ()
          }
        Call(func_reg, nargs, ret_reg) =>
          match
            self.call_registers(
              thread,
              base + func_reg,
              nargs,
              base + ret_reg,
              false,
            ) {
            None => break
            done => return done.unwrap()
          }
        TailCall(func_reg, nargs) =>
          match
            self.call_registers(
              thread,
              base + func_reg,
              nargs,
              base + func_reg,
              true,
            ) {
            None => break
            done => return done.unwrap()
          }
        CallNamed(func_reg, args_reg, ret_reg) => {
          let args = expect_table(
            stack[base + args_reg],
            "expected arguments table",
          )
          match
            self.call(
              thread,
              stack[base + func_reg],
              [],
              Some(args),
              base + ret_reg,
            ) {
            None => break
            done => return done.unwrap()
          }
        }
        TailCallNamed(func_reg, args_reg) => {
          let args = expect_table(
            stack[base + args_reg],
            "expected arguments table",
          )
          match
            self.call(
              thread,
              stack[base + func_reg],
              [],
              Some(args),
              base + func_reg,
              is_tail=true,
            ) {
            None => break
            done => return done.unwrap()
          }
        }
        Return(reg) =>
          match self.finish_frame(thread, frame, stack[base + reg]) {
            None => break
            done => return done.unwrap()
          }
        ReturnNil =>
          match self.finish_frame(thread, frame, Value::Nil) {
            None => break
            done => return done.unwrap()
          }
      }
    }
  }
}

///|
/// Resume a coroutine `co` with arguments.
/// The first resume forwards them to the coroutine function; later ones take a
/// single optional `value`, which `coroutine.yield` returns.
/// Follows Lua 5.5 semantics: errors leave `co`'s stack intact until `close_thread(co)`.
pub fn VM::resume_thread(
  self : VM,
  co : ZThread,
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> Result[Value, Value] raise ZuaErr {
  let refusal = match co.status {
    Dead => "cannot resume dead coroutine"
    Running | Normal => "cannot resume non-suspended coroutine"
    Suspended =>
      if self.native_depth >= MAX_NATIVE_DEPTH {
        "stack overflow"
      } else {
        ""
      }
  }
  if refusal != "" {
    return Err(Value::Str(@utf8.encode(refusal)))
  }
  // Bind before switching threads, so a bad call leaves `co` suspended.
  let resume_val = if co.init_fn is None {
    let (bound, _) = bind_args(self, [b"value"], false, pos_args, args_tbl)
    bound[0]
  } else {
    Value::Nil
  }

  let prev_thread = self.current_thread
  let prev_non_yieldable = self.non_yieldable
  prev_thread.status = ThreadStatus::Normal
  co.status = ThreadStatus::Running
  self.current_thread = co
  self.non_yieldable = 0
  self.native_depth += 1

  let res = match co.init_fn {
    Some(f) => {
      co.init_fn = None
      self.start_thread(co, f, pos_args, args_tbl) catch {
        ZuaErr(e) => ResumeResult::Errored(e)
      }
    }
    None => {
      let value = if co.yield_wrap_pcall {
        self.make_pair(Value::Bool(true), resume_val)
      } else {
        resume_val
      }
      if co.frames.is_empty() {
        // The coroutine function was itself a native function that yielded.
        ResumeResult::Finished(value)
      } else {
        co.stack[co.yield_ret_base] = value
        self.run_thread(co, false)
      }
    }
  }

  self.native_depth -= 1
  self.non_yieldable = prev_non_yieldable
  self.current_thread = prev_thread
  prev_thread.status = ThreadStatus::Running

  match res {
    Finished(val) => {
      co.status = ThreadStatus::Dead
      co.stack.clear()
      Ok(val)
    }
    Yielded(val) => {
      co.status = ThreadStatus::Suspended
      Ok(val)
    }
    Errored(err) => {
      co.status = ThreadStatus::Dead
      co.pending_err = Some(err)
      Err(err)
    }
  }
}

///|
/// Run a coroutine's function for the first time.
fn VM::start_thread(
  self : VM,
  co : ZThread,
  func : Value,
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> ResumeResult raise ZuaErr {
  match resolve_callable(func, pos_args) {
    (Closure(cl), args) => {
      self.enter_bound(co, cl, args, args_tbl, 0, is_root=true)
      self.run_thread(co, false)
    }
    (NativeFn(nf), args) => {
      let val = (nf.func)(self, args, args_tbl)
      match self.take_yield() {
        Some(value) => ResumeResult::Yielded(value)
        None => ResumeResult::Finished(val)
      }
    }
    _ => abort("unreachable: resolve_callable returned a non-function")
  }
}

///|
/// Close a suspended or dead coroutine, unwinding all pending handles in reverse order.
/// Returns `None` on clean close, or `Some(final_err)` on error.
pub fn VM::close_thread(self : VM, co : ZThread) -> Value? raise ZuaErr {
  match co.status {
    Running => raise err_str("cannot close a running coroutine")
    Normal => raise err_str("cannot close a normal coroutine")
    Suspended | Dead => ()
  }
  co.status = ThreadStatus::Dead
  co.init_fn = None
  let pending = co.pending_err
  co.pending_err = None
  let err = self.close_slots(co, 0, pending)
  co.frames.clear()
  co.stack.clear()
  err
}

///|
/// Execute a top-level compiled Proto on the VM's main thread.
pub fn VM::run_proto(
  self : VM,
  proto : @bytecode.Proto,
) -> Result[Value, @diagnostic.Diagnostic] {
  let thread = self.main_thread
  self.current_thread = thread
  thread.status = ThreadStatus::Running
  thread.frames.clear()
  thread.stack.clear()
  thread.open_upvals.clear()
  thread.tbc_slots.clear()
  self.non_yieldable = 0
  self.native_depth = 0
  self.yielding = None
  self.err_at = None

  let closure : ZClosure = { id: self.fresh_id(), proto, upvals: [], }
  let result = try {
    self.enter_bound(thread, closure, [], None, 0, is_root=true)
    self.run_thread(thread, true)
  } catch {
    ZuaErr(e) => ResumeResult::Errored(e)
  }
  let err = match result {
    Finished(val) => return Ok(val)
    Errored(e) => e
    Yielded(_) =>
      Value::Str(@utf8.encode("attempt to yield from outside a coroutine"))
  }
  let (source, line) = self.err_at.unwrap_or((proto.source, proto.line_defined))
  Err({ source, line, message: format_value(err), })
}
