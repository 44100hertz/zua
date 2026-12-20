///|
/// Outcome of running a coroutine/thread step loop.
pub(all) enum ResumeResult {
  Finished(Value)
  Yielded(Value)
  Errored(Value)
}

///|
/// The Zua bytecode virtual machine.
pub struct VM {
  host : Host
  mut next_id : Int64
  main_thread : ZThread
  mut current_thread : ZThread
  /// Number of active non-yieldable boundaries (synchronous metamethods, require, etc.).
  mut non_yieldable : Int32
  /// Yield signaling state set by `std.coroutine.yield` and consumed by VM dispatch.
  mut is_yielding : Bool
  mut yield_value : Value
  /// Lexical built-in functions.
  mut require_fn : Value
  mut error_fn : Value
  mut type_fn : Value
  mut tostring_fn : Value
  mut pcall_id : Int64
  mut pcall_fn : Value
  mut setmetatable_fn : Value
  /// Built-in standard library modules keyed by name (e.g. "std.math").
  std_libs : Map[String, ZTable]
  /// Module cache keyed by host-provided `cache_id`.
  module_cache : Map[String, Value]
  /// Set of `cache_id` currently loading (for cycle detection).
  loading : Map[String, Bool]
  /// Source location captured at the exact point of an uncaught error before unwinding.
  mut last_err_source : String
  mut last_err_line : Int32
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
    is_yielding: false,
    yield_value: Value::Nil,
    require_fn: Value::Nil,
    error_fn: Value::Nil,
    type_fn: Value::Nil,
    tostring_fn: Value::Nil,
    pcall_id: -1L,
    pcall_fn: Value::Nil,
    setmetatable_fn: Value::Nil,
    std_libs: {},
    module_cache: {},
    loading: {},
    last_err_source: "",
    last_err_line: 0,
  }
  vm.init_builtins()
  vm.init_std_libs() catch {
    _ => ()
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
/// Find an existing open upvalue for `(thread, slot)`, or create and register a new one.
fn find_or_create_open_upval(thread : ZThread, slot : Int32) -> Upval {
  for i = 0; i < thread.open_upvals.length(); i = i + 1 {
    let uv = thread.open_upvals[i]
    match uv.state {
      Open(th, s) => if th.id == thread.id && s == slot { return uv }
      Closed(_) => ()
    }
  }
  let uv : Upval = { state: UpvalState::Open(thread, slot), }
  thread.open_upvals.push(uv)
  uv
}

///|
/// Close all open upvalues in `thread` with stack index `>= from_slot`.
fn close_open_upvals(thread : ZThread, from_slot : Int32) -> Unit {
  let keep : Array[Upval] = []
  for i = 0; i < thread.open_upvals.length(); i = i + 1 {
    let uv = thread.open_upvals[i]
    match uv.state {
      Open(th, s) =>
        if th.id == thread.id && s >= from_slot {
          let v = if s < th.stack.length() { th.stack[s] } else { Value::Nil }
          uv.state = UpvalState::Closed(v)
        } else {
          keep.push(uv)
        }
      Closed(_) => ()
    }
  }
  thread.open_upvals.clear()
  for i = 0; i < keep.length(); i = i + 1 {
    thread.open_upvals.push(keep[i])
  }
}

///|
/// Bind positional arguments and optional named/spread table to a function signature.
/// Returns `(bound_fixed_args, rest_table_opt)`.
/// Checks duplicate positional+named bindings and excess arguments BEFORE defaults run.
pub fn bind_args(
  vm : VM,
  param_names : Array[Bytes],
  has_rest : Bool,
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> (Array[Value], ZTable?) raise ZuaErr {
  let nparams = param_names.length()
  let bound : Array[Value] = Array::make(nparams, Value::Nil)
  let occupied : Array[Bool] = Array::make(nparams, false)
  let rest : ZTable? = if has_rest { Some(vm.new_table()) } else { None }

  let pos_len = pos_args.length()
  for i = 0; i < pos_len; i = i + 1 {
    let v = pos_args[i]
    if i < nparams {
      match v {
        Nil => ()
        _ => {
          bound[i] = v
          occupied[i] = true
        }
      }
    } else {
      match v {
        Nil => ()
        _ => {
          let excess_idx = (i - nparams).to_int64()
          match rest {
            None =>
              raise err_str("unexpected argument " + excess_idx.to_string())
            Some(rt) => rt.raw_set(Value::Num(excess_idx.to_double()), v)
          }
        }
      }
    }
  }

  match args_tbl {
    None => ()
    Some(tbl) => {
      let entries = tbl.raw_entries()
      if entries.length() > 0 {
        let base_pos = pos_len.to_int64()
        for i = 0; i < entries.length(); i = i + 1 {
          let (k, v) = entries[i]
          match v {
            Nil => ()
            _ =>
              match k {
                Num(kf) =>
                  match double_to_safe_int(kf) {
                    Some(ki) if ki >= 0L => {
                      if MAX_SAFE_INT - base_pos < ki {
                        raise err_str("table position overflow")
                      }
                      let index = base_pos + ki
                      if index < nparams.to_int64() {
                        let slot = index.to_int()
                        if occupied[slot] {
                          raise err_str(
                            "multiple values for " +
                            bytes_to_string_lossy(param_names[slot]),
                          )
                        }
                        bound[slot] = v
                        occupied[slot] = true
                      } else {
                        let excess_idx = index - nparams.to_int64()
                        match rest {
                          None =>
                            raise err_str(
                              "unexpected argument " + excess_idx.to_string(),
                            )
                          Some(rt) =>
                            rt.raw_set(Value::Num(excess_idx.to_double()), v)
                        }
                      }
                    }
                    _ => ()
                  }
                Str(sk) => {
                  let mut found_slot = -1
                  for j = 0; j < nparams; j = j + 1 {
                    if param_names[j] == sk {
                      found_slot = j
                      break
                    }
                  }
                  if found_slot >= 0 {
                    if occupied[found_slot] {
                      raise err_str(
                        "multiple values for " + bytes_to_string_lossy(sk),
                      )
                    }
                    bound[found_slot] = v
                    occupied[found_slot] = true
                  } else {
                    match rest {
                      None =>
                        raise err_str(
                          "unexpected argument " + bytes_to_string_lossy(sk),
                        )
                      Some(rt) => rt.raw_set(Value::Str(sk), v)
                    }
                  }
                }
                _ => () // Other key types are ignored per spec
              }
          }
        }
      }
    }
  }

  (bound, rest)
}

///|
/// Write a single call result into `thread.stack[ret_base]`.
fn write_result(thread : ZThread, ret_base : Int32, val : Value) -> Unit {
  thread.ensure_stack(ret_base + 1)
  thread.stack[ret_base] = val
}

///|
/// Resolve `__call` metamethod chain, prepending each receiver as positional arg 0.
/// Returns `(resolved_callable, final_pos_args)`.
fn resolve_callable(
  func : Value,
  pos_args : Array[Value],
) -> (Value, Array[Value]) raise ZuaErr {
  let mut cur = func
  let args = pos_args.copy()
  for _step = 0; _step < MAX_TAG_LOOP; _step = _step + 1 {
    match cur {
      Closure(_) | NativeFn(_) => return (cur, args)
      Table(_) =>
        match get_metamethod(cur, "__call") {
          Nil => raise err_str("attempt to call a table value")
          mm => {
            // Prepend receiver as positional arg 0
            let next_args : Array[Value] = [cur]
            for i = 0; i < args.length(); i = i + 1 {
              next_args.push(args[i])
            }
            cur = mm
            args.clear()
            for i = 0; i < next_args.length(); i = i + 1 {
              args.push(next_args[i])
            }
          }
        }
      _ => raise err_str("attempt to call a " + type_name(cur) + " value")
    }
  }
  raise err_str("'__call' chain too long; possible loop")
}

///|
/// Collect `nargs` positional arguments from `thread.stack` starting at `abs_first`.
fn collect_pos_args(
  thread : ZThread,
  abs_first : Int32,
  nargs : Int32,
) -> Array[Value] {
  let out : Array[Value] = []
  for i = 0; i < nargs; i = i + 1 {
    let idx = abs_first + i
    out.push(
      if idx < thread.stack.length() {
        thread.stack[idx]
      } else {
        Value::Nil
      },
    )
  }
  out
}

///|
/// Load a bound closure's arguments into `thread.stack` starting at `base`.
fn load_closure_frame_args(
  thread : ZThread,
  base : Int32,
  closure : ZClosure,
  bound : Array[Value],
  rest : ZTable?,
) -> Unit {
  let max_regs = closure.proto.max_regs
  let min_slots = bound.length() + (if rest is Some(_) { 1 } else { 0 })
  let needed = base + (if max_regs > min_slots { max_regs } else { min_slots })
  thread.ensure_stack(needed)
  for i = 0; i < max_regs; i = i + 1 {
    thread.stack[base + i] = Value::Nil
  }
  for i = 0; i < bound.length(); i = i + 1 {
    thread.stack[base + i] = bound[i]
  }
  match rest {
    Some(rt) => thread.stack[base + bound.length()] = Value::Table(rt)
    None => ()
  }
}

///|
/// Close TBCs in `frame` with slot `>= target_slot` in reverse order, passing `err`.
/// If a `__close` hook raises a new error, remaining TBCs still close and the new error propagates.
fn VM::close_frame_tbcs(
  self : VM,
  thread : ZThread,
  frame : CallFrame,
  target_slot : Int32,
  err : Value,
) -> Unit raise ZuaErr {
  while frame.tbc_slots.length() > 0 {
    let top_slot = frame.tbc_slots[frame.tbc_slots.length() - 1]
    if top_slot < target_slot {
      break
    }
    let _ = frame.tbc_slots.pop()
    let obj = if top_slot < thread.stack.length() {
      thread.stack[top_slot]
    } else {
      Value::Nil
    }
    close_open_upvals(thread, top_slot + 1)
    self.call_close_metamethod(obj, err)
    close_open_upvals(thread, top_slot)
  }
  close_open_upvals(thread, target_slot)
}

///|
/// Close all remaining TBCs in `frame` during error unwinding, returning the final error.
fn VM::unwind_frame_tbcs(
  self : VM,
  thread : ZThread,
  frame : CallFrame,
  initial_err : Value,
) -> Value {
  let mut cur_err = initial_err
  while frame.tbc_slots.length() > 0 {
    let slot = frame.tbc_slots.pop().unwrap()
    let obj = if slot < thread.stack.length() {
      thread.stack[slot]
    } else {
      Value::Nil
    }
    close_open_upvals(thread, slot + 1)
    self.call_close_metamethod(obj, cur_err) catch {
      ZuaErr(new_err) => cur_err = new_err
    }
    close_open_upvals(thread, slot)
  }
  close_open_upvals(thread, frame.base)
  cur_err
}

///|
/// Synchronously invoke a Zua callable (disallows yielding across this boundary).
pub fn VM::call_sync(
  self : VM,
  func : Value,
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> Value raise ZuaErr {
  let thread = self.current_thread
  let saved_non_yieldable = self.non_yieldable
  let saved_stack_len = thread.stack.length()
  let saved_frame_count = thread.frames.length()
  self.non_yieldable = saved_non_yieldable + 1

  let (resolved, final_pos) = resolve_callable(func, pos_args) catch {
    ZuaErr(e) => {
      self.non_yieldable = saved_non_yieldable
      raise ZuaErr(e)
    }
  }

  let result : ResumeResult = match resolved {
    NativeFn(nf) =>
      try {
        let res = (nf.func)(self, final_pos, args_tbl)
        if self.is_yielding {
          self.is_yielding = false
          self.yield_value = Value::Nil
          ResumeResult::Errored(
            Value::Str(
              @utf8.encode(
                "attempt to yield across a metamethod/C-call boundary",
              ),
            ),
          )
        } else {
          ResumeResult::Finished(res)
        }
      } catch {
        ZuaErr(e) => ResumeResult::Errored(e)
      }
    Closure(cl) => {
      let bind_res = Ok(
        bind_args(
          self,
          cl.proto.param_names,
          cl.proto.has_rest,
          final_pos,
          args_tbl,
        ),
      ) catch {
        ZuaErr(e) => Err(e)
      }
      match bind_res {
        Err(e) => ResumeResult::Errored(e)
        Ok((bound, rest)) => {
          let base = saved_stack_len
          load_closure_frame_args(thread, base, cl, bound, rest)
          let frame : CallFrame = {
            closure: Some(cl),
            pc: 0,
            base,
            ret_base: base,
            is_pcall: false,
            is_root: true,
            tbc_slots: [],
            max_top: base + cl.proto.max_regs,
          }
          thread.frames.push(frame)
          self.run_thread(thread, true)
        }
      }
    }
    _ =>
      ResumeResult::Errored(
        Value::Str(@utf8.encode("attempt to call non-callable value")),
      )
  }

  // Restore caller VM state
  while thread.frames.length() > saved_frame_count {
    let _ = thread.frames.pop()
  }
  while thread.stack.length() > saved_stack_len {
    let _ = thread.stack.pop()
  }
  self.non_yieldable = saved_non_yieldable

  match result {
    Finished(val) => val
    Yielded(_) =>
      raise err_str("attempt to yield across a metamethod/C-call boundary")
    Errored(err) => raise ZuaErr(err)
  }
}

///|
/// Dispatch a `Call` / `TailCall` / `CallNamed` / `TailCallNamed` inside `run_thread`.
/// Returns `Some(ResumeResult)` if `run_thread` must exit (finished/yielded/errored);
/// returns `None` to continue executing the top frame of `thread`.
fn VM::dispatch_call(
  self : VM,
  thread : ZThread,
  func : Value,
  pos_args : Array[Value],
  args_tbl : ZTable?,
  ret_base : Int32,
  is_tail : Bool,
  is_sync : Bool,
) -> ResumeResult? raise ZuaErr {
  let (resolved, final_pos) = resolve_callable(func, pos_args)

  // Check if calling built-in `pcall`
  match resolved {
    NativeFn(nf) =>
      if nf.id == self.pcall_id {
        // Bind `pcall(f, ...args)` — errors here are errors calling `pcall` itself
        let (pbound, prest) = bind_args(
          self,
          [@utf8.encode("f")],
          true,
          final_pos,
          args_tbl,
        )
        let target_fn = pbound[0]

        // Setup pcall result destination
        let mut eff_ret_base = ret_base
        let mut eff_is_root = false

        if is_tail {
          let cur = thread.frames[thread.frames.length() - 1]
          close_open_upvals(thread, cur.base)
          if !cur.is_pcall {
            let _ = thread.frames.pop()
            eff_ret_base = cur.ret_base
            eff_is_root = cur.is_root
          } else {
            // Preserve the outer pcall frame by turning it into a PcallReturn wrapper
            let wrapper : CallFrame = {
              closure: None,
              pc: 0,
              base: cur.base,
              ret_base: cur.ret_base,
              is_pcall: true,
              is_root: cur.is_root,
              tbc_slots: [],
              max_top: cur.base + 1,
            }
            thread.frames[thread.frames.length() - 1] = wrapper
            eff_ret_base = cur.base
            eff_is_root = false
          }
        }

        // Now resolve & invoke `target_fn` under pcall protection
        let inner_resolve = Ok(resolve_callable(target_fn, [])) catch {
          ZuaErr(e) => Err(e)
        }
        match inner_resolve {
          Err(e) => {
            let out = self.make_pair(Value::Bool(false), e)
            if eff_is_root {
              return Some(ResumeResult::Finished(out))
            }
            write_result(thread, eff_ret_base, out)
            return None
          }
          Ok((inner_fn, inner_pos)) =>
            match inner_fn {
              Closure(cl) => {
                let inner_bind = Ok(
                  bind_args(
                    self,
                    cl.proto.param_names,
                    cl.proto.has_rest,
                    inner_pos,
                    prest,
                  ),
                ) catch {
                  ZuaErr(e) => Err(e)
                }
                match inner_bind {
                  Err(e) => {
                    let out = self.make_pair(Value::Bool(false), e)
                    if eff_is_root {
                      return Some(ResumeResult::Finished(out))
                    }
                    write_result(thread, eff_ret_base, out)
                    return None
                  }
                  Ok((ibound, irest)) => {
                    let new_base = if thread.frames.length() > 0 {
                      thread.frames[thread.frames.length() - 1].max_top
                    } else {
                      0
                    }
                    load_closure_frame_args(thread, new_base, cl, ibound, irest)
                    let new_frame : CallFrame = {
                      closure: Some(cl),
                      pc: 0,
                      base: new_base,
                      ret_base: eff_ret_base,
                      is_pcall: true,
                      is_root: eff_is_root,
                      tbc_slots: [],
                      max_top: new_base + cl.proto.max_regs,
                    }
                    thread.frames.push(new_frame)
                    return None
                  }
                }
              }
              NativeFn(inf) => {
                // Direct native call under pcall protection (also supports pcall(yield, ...))
                let native_res = Ok((inf.func)(self, inner_pos, prest)) catch {
                  ZuaErr(e) => Err(e)
                }
                if self.is_yielding {
                  self.is_yielding = false
                  let yval = self.yield_value
                  self.yield_value = Value::Nil
                  thread.yield_ret_base = eff_ret_base
                  thread.yield_wrap_pcall = true
                  thread.yield_is_root = eff_is_root
                  thread.status = ThreadStatus::Suspended
                  return Some(ResumeResult::Yielded(yval))
                }
                let out = match native_res {
                  Ok(res) => self.make_pair(Value::Bool(true), res)
                  Err(e) => self.make_pair(Value::Bool(false), e)
                }
                if eff_is_root {
                  return Some(ResumeResult::Finished(out))
                }
                write_result(thread, eff_ret_base, out)
                return None
              }
              _ => {
                let out = self.make_pair(
                  Value::Bool(false),
                  Value::Str(@utf8.encode("attempt to call non-callable value")),
                )
                if eff_is_root {
                  return Some(ResumeResult::Finished(out))
                }
                write_result(thread, eff_ret_base, out)
                return None
              }
            }
        }
      }
    _ => ()
  }

  // Regular call (ZClosure or non-pcall ZNativeFn)
  match resolved {
    NativeFn(nf) => {
      let mut eff_ret_base = ret_base
      let mut eff_is_pcall = false
      let mut eff_is_root = false

      if is_tail {
        let cur = thread.frames[thread.frames.length() - 1]
        close_open_upvals(thread, cur.base)
        let _ = thread.frames.pop()
        eff_ret_base = cur.ret_base
        eff_is_pcall = cur.is_pcall
        eff_is_root = cur.is_root
      }

      let call_res = if eff_is_pcall {
        Ok((nf.func)(self, final_pos, args_tbl)) catch {
          ZuaErr(e) => Err(e)
        }
      } else {
        Ok((nf.func)(self, final_pos, args_tbl))
      }
      if self.is_yielding {
        self.is_yielding = false
        let yval = self.yield_value
        self.yield_value = Value::Nil
        thread.yield_ret_base = eff_ret_base
        thread.yield_wrap_pcall = eff_is_pcall
        thread.yield_is_root = eff_is_root
        thread.status = ThreadStatus::Suspended
        return Some(ResumeResult::Yielded(yval))
      }
      let final_out = match call_res {
        Ok(res) =>
          if eff_is_pcall {
            self.make_pair(Value::Bool(true), res)
          } else {
            res
          }
        Err(e) => self.make_pair(Value::Bool(false), e)
      }
      if eff_is_root {
        return Some(ResumeResult::Finished(final_out))
      }
      write_result(thread, eff_ret_base, final_out)
      ignore(is_sync)
      None
    }
    Closure(cl) => {
      let (bound, rest) = bind_args(
        self,
        cl.proto.param_names,
        cl.proto.has_rest,
        final_pos,
        args_tbl,
      )
      if is_tail {
        let cur = thread.frames[thread.frames.length() - 1]
        if cur.tbc_slots.length() > 0 {
          self.close_frame_tbcs(thread, cur, cur.base, Value::Nil)
        } else {
          close_open_upvals(thread, cur.base)
        }
        let base = cur.base
        load_closure_frame_args(thread, base, cl, bound, rest)
        let reused : CallFrame = {
          closure: Some(cl),
          pc: 0,
          base,
          ret_base: cur.ret_base,
          is_pcall: cur.is_pcall,
          is_root: cur.is_root,
          tbc_slots: [],
          max_top: base + cl.proto.max_regs,
        }
        thread.frames[thread.frames.length() - 1] = reused
        None
      } else {
        let new_base = if thread.frames.length() > 0 {
          thread.frames[thread.frames.length() - 1].max_top
        } else {
          0
        }
        load_closure_frame_args(thread, new_base, cl, bound, rest)
        let new_frame : CallFrame = {
          closure: Some(cl),
          pc: 0,
          base: new_base,
          ret_base,
          is_pcall: false,
          is_root: false,
          tbc_slots: [],
          max_top: new_base + cl.proto.max_regs,
        }
        thread.frames.push(new_frame)
        None
      }
    }
    _ => raise err_str("attempt to call non-callable value")
  }
}

///|
/// Handle a raised `ZuaErr` inside `run_thread`.
/// Returns `Some(ResumeResult::Errored(err))` if uncaught in this run loop;
/// returns `None` if caught by a `pcall` frame (execution continues in caller).
fn VM::handle_error(
  self : VM,
  thread : ZThread,
  err_val : Value,
  is_sync : Bool,
) -> ResumeResult? {
  // First scan downward (stopping at any `is_root` frame if `is_sync`) to see if a `pcall` frame catches this.
  let mut pcall_idx = -1
  let mut stop_idx = 0
  for i = thread.frames.length() - 1; i >= 0; i = i - 1 {
    let f = thread.frames[i]
    if f.is_pcall {
      pcall_idx = i
      break
    }
    if f.is_root && is_sync {
      stop_idx = i
      break
    }
  }

  if pcall_idx >= 0 {
    // Caught by pcall: clear any pending uncaught error location.
    self.last_err_line = 0
    self.last_err_source = ""
    // Unwind all frames down to and including `pcall_idx`, closing TBCs with `cur_err`
    let mut cur_err = err_val
    while thread.frames.length() - 1 > pcall_idx {
      let frame = thread.frames.pop().unwrap()
      cur_err = self.unwind_frame_tbcs(thread, frame, cur_err)
    }
    let pframe = thread.frames.pop().unwrap()
    cur_err = self.unwind_frame_tbcs(thread, pframe, cur_err)
    let out = self.make_pair(Value::Bool(false), cur_err)
    if pframe.is_root {
      return Some(ResumeResult::Finished(out))
    }
    write_result(thread, pframe.ret_base, out)
    return None
  }

  // No `pcall` caught it!
  if !is_sync && thread.id != self.main_thread.id {
    // Lua 5.5 coroutine rule: leave coroutine stack intact until `coroutine.close(co)` unwinds TBCs!
    return Some(ResumeResult::Errored(err_val))
  }

  // Main thread or sync call: capture innermost Zua frame location BEFORE unwinding.
  if (!is_sync || thread.id == self.main_thread.id) && self.last_err_line == 0 {
    for i = thread.frames.length() - 1; i >= stop_idx; i = i - 1 {
      match thread.frames[i].closure {
        Some(cl) => {
          let pc_idx = thread.frames[i].pc - 1
          let line = if pc_idx >= 0 && pc_idx < cl.proto.lines.length() {
            cl.proto.lines[pc_idx]
          } else {
            cl.proto.line_defined
          }
          self.last_err_source = cl.proto.source
          self.last_err_line = line
          break
        }
        None => ()
      }
    }
  }
  let mut cur_err = err_val
  while thread.frames.length() > stop_idx {
    let frame = thread.frames.pop().unwrap()
    cur_err = self.unwind_frame_tbcs(thread, frame, cur_err)
  }
  Some(ResumeResult::Errored(cur_err))
}

///|
/// Main bytecode execution loop for `thread`.
fn VM::run_thread(self : VM, thread : ZThread, is_sync : Bool) -> ResumeResult {
  while thread.frames.length() > 0 {
    let frame_idx = thread.frames.length() - 1
    let frame = thread.frames[frame_idx]

    let closure = match frame.closure {
      Some(cl) => cl
      None => {
        // Synthetic PcallReturn frame (created when a pcall frame tail-calls another pcall)
        let _ = thread.frames.pop()
        let val = if frame.base < thread.stack.length() {
          thread.stack[frame.base]
        } else {
          Value::Nil
        }
        let out = if frame.is_pcall {
          self.make_pair(Value::Bool(true), val)
        } else {
          val
        }
        if frame.is_root {
          return ResumeResult::Finished(out)
        }
        write_result(thread, frame.ret_base, out)
        continue
      }
    }

    let proto = closure.proto
    let base = frame.base

    if frame.pc >= proto.code.length() {
      // Implicit return of nil
      let step_res = try {
        self.close_frame_tbcs(thread, frame, base, Value::Nil)
        Ok(())
      } catch {
        ZuaErr(e) => Err(e)
      }
      match step_res {
        Err(e) =>
          match self.handle_error(thread, e, is_sync) {
            Some(r) => return r
            None => continue
          }
        Ok(_) => {
          let _ = thread.frames.pop()
          let out = if frame.is_pcall {
            self.make_pair(Value::Bool(true), Value::Nil)
          } else {
            Value::Nil
          }
          if frame.is_root {
            return ResumeResult::Finished(out)
          }
          write_result(thread, frame.ret_base, out)
          continue
        }
      }
    }

    let op = proto.code[frame.pc]
    frame.pc = frame.pc + 1

    let step_res : Result[ResumeResult?, Value] = try {
      match op {
        LoadNil(dst, count) => {
          for i = 0; i < count; i = i + 1 {
            thread.stack[base + dst + i] = Value::Nil
          }
          Ok(None)
        }
        LoadBool(dst, b) => {
          thread.stack[base + dst] = Value::Bool(b)
          Ok(None)
        }
        LoadConst(dst, cidx) => {
          thread.stack[base + dst] = match proto.consts[cidx] {
            Nil => Value::Nil
            Bool(b) => Value::Bool(b)
            Num(f) => Value::Num(f)
            Str(s) => Value::Str(s)
            KeyList(_) => Value::Nil
          }
          Ok(None)
        }
        LoadBuiltin(dst, bid) => {
          thread.stack[base + dst] = match bid {
            0 =>
              match closure.require_fn {
                Nil => self.require_fn
                rf => rf
              }
            1 => self.error_fn
            2 => self.type_fn
            3 => self.tostring_fn
            4 => self.pcall_fn
            5 => self.setmetatable_fn
            _ => Value::Nil
          }
          Ok(None)
        }
        Move(dst, src) => {
          thread.stack[base + dst] = thread.stack[base + src]
          Ok(None)
        }
        GetUpval(dst, uv_idx) => {
          let v = match closure.upvals[uv_idx].state {
            Open(th, slot) => th.stack[slot]
            Closed(val) => val
          }
          thread.stack[base + dst] = v
          Ok(None)
        }
        SetUpval(uv_idx, src) => {
          let v = thread.stack[base + src]
          let uv = closure.upvals[uv_idx]
          match uv.state {
            Open(th, slot) => th.stack[slot] = v
            Closed(_) => uv.state = UpvalState::Closed(v)
          }
          Ok(None)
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
            require_fn: closure.require_fn,
          }
          thread.stack[base + dst] = Value::Closure(sub_cl)
          Ok(None)
        }
        CloseUpvals(from_reg) => {
          close_open_upvals(thread, base + from_reg)
          Ok(None)
        }
        MarkClose(reg) => {
          let v = thread.stack[base + reg]
          match v {
            Nil | Bool(false) => ()
            Table(_) =>
              match get_metamethod(v, "__close") {
                Nil => raise err_str("variable got a non-closable value")
                _ => frame.tbc_slots.push(base + reg)
              }
            _ => raise err_str("variable got a non-closable value")
          }
          Ok(None)
        }
        MarkIterClose(reg) => {
          let v = thread.stack[base + reg]
          match v {
            Table(_) =>
              match get_metamethod(v, "__close") {
                Nil => ()
                _ => frame.tbc_slots.push(base + reg)
              }
            _ => ()
          }
          Ok(None)
        }
        CloseTo(from_reg) => {
          self.close_frame_tbcs(thread, frame, base + from_reg, Value::Nil)
          Ok(None)
        }
        NewTable(dst) => {
          thread.stack[base + dst] = Value::Table(self.new_table())
          Ok(None)
        }
        GetTable(dst, tbl_reg, key_reg) => {
          let v = self.get_table(
            thread.stack[base + tbl_reg],
            thread.stack[base + key_reg],
          )
          thread.stack[base + dst] = v
          Ok(None)
        }
        SetTable(tbl_reg, key_reg, val_reg) => {
          self.set_table(
            thread.stack[base + tbl_reg],
            thread.stack[base + key_reg],
            thread.stack[base + val_reg],
          )
          Ok(None)
        }
        RawSet(tbl_reg, key_reg, val_reg) => {
          let tbl = expect_table(thread.stack[base + tbl_reg], "expected table")
          tbl.raw_set(
            thread.stack[base + key_reg],
            thread.stack[base + val_reg],
          )
          Ok(None)
        }
        TablePush(tbl_reg, cursor_reg, val_reg) => {
          let tbl = expect_table(thread.stack[base + tbl_reg], "expected table")
          let cursor = expect_cursor(thread.stack[base + cursor_reg])
          if cursor > MAX_SAFE_INT {
            raise err_str("table position overflow")
          }
          tbl.raw_set(
            Value::Num(cursor.to_double()),
            thread.stack[base + val_reg],
          )
          thread.stack[base + cursor_reg] = Value::Num(
            (cursor + 1L).to_double(),
          )
          Ok(None)
        }
        TableSpread(tbl_reg, cursor_reg, src_reg) => {
          let tbl = expect_table(thread.stack[base + tbl_reg], "expected table")
          let cursor = expect_cursor(thread.stack[base + cursor_reg])
          let src = expect_table(
            thread.stack[base + src_reg],
            "spread requires a table",
          )
          let span = src.raw_span()
          if MAX_SAFE_INT + 1L - cursor < span {
            raise err_str("table position overflow")
          }
          let finish = cursor + span
          let entries = src.raw_entries()
          for i = 0; i < entries.length(); i = i + 1 {
            let (k, v) = entries[i]
            match k {
              Num(kf) =>
                match double_to_safe_int(kf) {
                  Some(ki) if ki >= 0L => {
                    if MAX_SAFE_INT - cursor < ki {
                      raise err_str("table position overflow")
                    }
                    tbl.raw_set(Value::Num((cursor + ki).to_double()), v)
                  }
                  _ => tbl.raw_set(k, v)
                }
              _ => tbl.raw_set(k, v)
            }
          }
          thread.stack[base + cursor_reg] = Value::Num(finish.to_double())
          Ok(None)
        }
        TableRest(dst, src_reg, pos_count, consumed_cidx) => {
          let src = expect_table(
            thread.stack[base + src_reg],
            "rest requires a table",
          )
          let consumed : Map[Bytes, Bool] = Map([])
          match proto.consts[consumed_cidx] {
            KeyList(ks) =>
              for i = 0; i < ks.length(); i = i + 1 {
                consumed[ks[i]] = true
              }
            _ => ()
          }
          let rest = self.new_table()
          let pc64 = pos_count.to_int64()
          let entries = src.raw_entries()
          for i = 0; i < entries.length(); i = i + 1 {
            let (k, v) = entries[i]
            match k {
              Num(kf) =>
                match double_to_safe_int(kf) {
                  Some(ki) if ki >= 0L =>
                    if ki >= pc64 {
                      rest.raw_set(Value::Num((ki - pc64).to_double()), v)
                    }
                  _ => rest.raw_set(k, v)
                }
              Str(sk) => if !consumed.contains(sk) { rest.raw_set(k, v) }
              _ => rest.raw_set(k, v)
            }
          }
          thread.stack[base + dst] = Value::Table(rest)
          Ok(None)
        }
        Add(dst, a, b) => {
          thread.stack[base + dst] = self.op_add(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        Sub(dst, a, b) => {
          thread.stack[base + dst] = self.op_sub(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        Mul(dst, a, b) => {
          thread.stack[base + dst] = self.op_mul(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        Div(dst, a, b) => {
          thread.stack[base + dst] = self.op_div(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        IDiv(dst, a, b) => {
          thread.stack[base + dst] = self.op_idiv(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        Mod(dst, a, b) => {
          thread.stack[base + dst] = self.op_mod(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        Pow(dst, a, b) => {
          thread.stack[base + dst] = self.op_pow(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        Concat(dst, a, b) => {
          thread.stack[base + dst] = self.op_concat(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        BAnd(dst, a, b) => {
          thread.stack[base + dst] = self.op_band(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        BOr(dst, a, b) => {
          thread.stack[base + dst] = self.op_bor(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        BXor(dst, a, b) => {
          thread.stack[base + dst] = self.op_bxor(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        Shl(dst, a, b) => {
          thread.stack[base + dst] = self.op_shl(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        Shr(dst, a, b) => {
          thread.stack[base + dst] = self.op_shr(
            thread.stack[base + a],
            thread.stack[base + b],
          )
          Ok(None)
        }
        Neg(dst, src) => {
          thread.stack[base + dst] = self.op_neg(thread.stack[base + src])
          Ok(None)
        }
        BNot(dst, src) => {
          thread.stack[base + dst] = self.op_bnot(thread.stack[base + src])
          Ok(None)
        }
        Not(dst, src) => {
          thread.stack[base + dst] = Value::Bool(
            !is_truthy(thread.stack[base + src]),
          )
          Ok(None)
        }
        Len(dst, src) => {
          thread.stack[base + dst] = self.op_len(thread.stack[base + src])
          Ok(None)
        }
        Eq(dst, a, b) => {
          thread.stack[base + dst] = Value::Bool(
            self.val_eq(thread.stack[base + a], thread.stack[base + b]),
          )
          Ok(None)
        }
        Ne(dst, a, b) => {
          thread.stack[base + dst] = Value::Bool(
            !self.val_eq(thread.stack[base + a], thread.stack[base + b]),
          )
          Ok(None)
        }
        Lt(dst, a, b) => {
          thread.stack[base + dst] = Value::Bool(
            self.val_lt(thread.stack[base + a], thread.stack[base + b]),
          )
          Ok(None)
        }
        Le(dst, a, b) => {
          thread.stack[base + dst] = Value::Bool(
            self.val_le(thread.stack[base + a], thread.stack[base + b]),
          )
          Ok(None)
        }
        Gt(dst, a, b) => {
          thread.stack[base + dst] = Value::Bool(
            self.val_lt(thread.stack[base + b], thread.stack[base + a]),
          )
          Ok(None)
        }
        Ge(dst, a, b) => {
          thread.stack[base + dst] = Value::Bool(
            self.val_le(thread.stack[base + b], thread.stack[base + a]),
          )
          Ok(None)
        }
        Jump(target) => {
          frame.pc = target
          Ok(None)
        }
        JumpIfFalse(reg, target) => {
          if !is_truthy(thread.stack[base + reg]) {
            frame.pc = target
          }
          Ok(None)
        }
        JumpIfTrue(reg, target) => {
          if is_truthy(thread.stack[base + reg]) {
            frame.pc = target
          }
          Ok(None)
        }
        JumpIfNotNil(reg, target) => {
          match thread.stack[base + reg] {
            Nil => ()
            _ => frame.pc = target
          }
          Ok(None)
        }
        JumpIfNil(reg, target) => {
          match thread.stack[base + reg] {
            Nil => frame.pc = target
            _ => ()
          }
          Ok(None)
        }
        JumpIfNotTable(reg, target) => {
          match thread.stack[base + reg] {
            Table(_) => ()
            _ => frame.pc = target
          }
          Ok(None)
        }
        ForPrep(r, exit_pc) =>
          match
            (
              thread.stack[base + r],
              thread.stack[base + r + 1],
              thread.stack[base + r + 2],
            ) {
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
                thread.stack[base + r + 3] = Value::Num(idx)
              } else {
                frame.pc = exit_pc
              }
              Ok(None)
            }
            _ => raise err_str("numeric loop needs numbers")
          }
        ForLoop(r, body_pc) =>
          match
            (
              thread.stack[base + r],
              thread.stack[base + r + 1],
              thread.stack[base + r + 2],
            ) {
            (Num(idx), Num(stop), Num(step)) => {
              let next = idx + step
              if (step > 0.0 && next > idx && next < stop) ||
                (step < 0.0 && next < idx && stop < next) {
                thread.stack[base + r] = Value::Num(next)
                thread.stack[base + r + 3] = Value::Num(next)
                frame.pc = body_pc
              }
              Ok(None)
            }
            _ => Ok(None)
          }
        Call(func_reg, nargs, ret_reg) => {
          let func = thread.stack[base + func_reg]
          let args = collect_pos_args(thread, base + func_reg + 1, nargs)
          let r = self.dispatch_call(
            thread,
            func,
            args,
            None,
            base + ret_reg,
            false,
            is_sync,
          )
          Ok(r)
        }
        TailCall(func_reg, nargs) => {
          let func = thread.stack[base + func_reg]
          let args = collect_pos_args(thread, base + func_reg + 1, nargs)
          let r = self.dispatch_call(
            thread,
            func,
            args,
            None,
            frame.ret_base,
            true,
            is_sync,
          )
          Ok(r)
        }
        CallNamed(func_reg, args_tbl_reg, ret_reg) => {
          let func = thread.stack[base + func_reg]
          let args_tbl = expect_table(
            thread.stack[base + args_tbl_reg],
            "expected arguments table",
          )
          let r = self.dispatch_call(
            thread,
            func,
            [],
            Some(args_tbl),
            base + ret_reg,
            false,
            is_sync,
          )
          Ok(r)
        }
        TailCallNamed(func_reg, args_tbl_reg) => {
          let func = thread.stack[base + func_reg]
          let args_tbl = expect_table(
            thread.stack[base + args_tbl_reg],
            "expected arguments table",
          )
          let r = self.dispatch_call(
            thread,
            func,
            [],
            Some(args_tbl),
            frame.ret_base,
            true,
            is_sync,
          )
          Ok(r)
        }
        Return(val_reg) => {
          // 1. Capture outgoing return value FIRST before closing any TBCs or upvals!
          let val = thread.stack[base + val_reg]
          // 2. Close all remaining TBCs & open upvals of this frame with err = Nil.
          self.close_frame_tbcs(thread, frame, base, Value::Nil)
          // 3. Pop frame and deliver result to caller.
          let _ = thread.frames.pop()
          let out = if frame.is_pcall {
            self.make_pair(Value::Bool(true), val)
          } else {
            val
          }
          if frame.is_root {
            Ok(Some(ResumeResult::Finished(out)))
          } else {
            write_result(thread, frame.ret_base, out)
            Ok(None)
          }
        }
        ReturnNil => {
          self.close_frame_tbcs(thread, frame, base, Value::Nil)
          let _ = thread.frames.pop()
          let out = if frame.is_pcall {
            self.make_pair(Value::Bool(true), Value::Nil)
          } else {
            Value::Nil
          }
          if frame.is_root {
            Ok(Some(ResumeResult::Finished(out)))
          } else {
            write_result(thread, frame.ret_base, out)
            Ok(None)
          }
        }
      }
    } catch {
      ZuaErr(e) => Err(e)
    }

    match step_res {
      Ok(Some(done)) => return done
      Ok(None) => ()
      Err(e) =>
        match self.handle_error(thread, e, is_sync) {
          Some(done) => return done
          None => ()
        }
    }
  }
  ResumeResult::Finished(Value::Nil)
}

///|
/// Resume a coroutine `co` with arguments.
/// First resume forwards `(pos_args, args_tbl)` to the coroutine function;
/// subsequent resumes accept a single optional `value` returned from `coroutine.yield`.
/// Follows Lua 5.5 semantics: errors leave `co`'s stack intact until `close_thread(co)`.
pub fn VM::resume_thread(
  self : VM,
  co : ZThread,
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> Result[Value, Value] raise ZuaErr {
  match co.status {
    Dead => return Err(Value::Str(@utf8.encode("cannot resume dead coroutine")))
    Running | Normal =>
      return Err(
        Value::Str(@utf8.encode("cannot resume non-suspended coroutine")),
      )
    Suspended => ()
  }

  // Validate single-value argument before switching threads on a subsequent resume.
  let resume_val : Value = match co.init_fn {
    Some(_) => Value::Nil
    None => {
      let (bound, _) = bind_args(
        self,
        [@utf8.encode("value")],
        false,
        pos_args,
        args_tbl,
      )
      bound[0]
    }
  }

  let prev_thread = self.current_thread
  let prev_non_yieldable = self.non_yieldable
  if prev_thread.id != co.id {
    prev_thread.status = ThreadStatus::Normal
  }
  self.current_thread = co
  self.non_yieldable = 0
  co.status = ThreadStatus::Running

  let res : ResumeResult = match co.init_fn {
    Some(init_f) => {
      co.init_fn = None
      match init_f {
        Closure(cl) => {
          let bind_res = Ok(
            bind_args(
              self,
              cl.proto.param_names,
              cl.proto.has_rest,
              pos_args,
              args_tbl,
            ),
          ) catch {
            ZuaErr(e) => Err(e)
          }
          match bind_res {
            Err(e) => ResumeResult::Errored(e)
            Ok((bound, rest)) => {
              load_closure_frame_args(co, 0, cl, bound, rest)
              let root : CallFrame = {
                closure: Some(cl),
                pc: 0,
                base: 0,
                ret_base: 0,
                is_pcall: false,
                is_root: true,
                tbc_slots: [],
                max_top: cl.proto.max_regs,
              }
              co.frames.push(root)
              self.run_thread(co, false)
            }
          }
        }
        NativeFn(nf) => {
          let nres = Ok((nf.func)(self, pos_args, args_tbl)) catch {
            ZuaErr(e) => Err(e)
          }
          if self.is_yielding {
            self.is_yielding = false
            let yval = self.yield_value
            self.yield_value = Value::Nil
            co.yield_ret_base = 0
            co.yield_wrap_pcall = false
            co.yield_is_root = true
            co.status = ThreadStatus::Suspended
            ResumeResult::Yielded(yval)
          } else {
            match nres {
              Ok(val) => ResumeResult::Finished(val)
              Err(e) => ResumeResult::Errored(e)
            }
          }
        }
        _ =>
          ResumeResult::Errored(
            Value::Str(@utf8.encode("coroutine function expected")),
          )
      }
    }
    None => {
      let deliver = if co.yield_wrap_pcall {
        co.yield_wrap_pcall = false
        self.make_pair(Value::Bool(true), resume_val)
      } else {
        resume_val
      }
      if co.yield_is_root {
        co.yield_is_root = false
        ResumeResult::Finished(deliver)
      } else {
        write_result(co, co.yield_ret_base, deliver)
        self.run_thread(co, false)
      }
    }
  }

  self.current_thread = prev_thread
  prev_thread.status = ThreadStatus::Running
  self.non_yieldable = prev_non_yieldable

  match res {
    Finished(val) => {
      co.status = ThreadStatus::Dead
      co.frames.clear()
      co.stack.clear()
      Ok(val)
    }
    Yielded(val) => {
      co.status = ThreadStatus::Suspended
      Ok(val)
    }
    Errored(err) => {
      // Leave co.frames and co.stack intact until coroutine.close(co)!
      co.status = ThreadStatus::Dead
      co.pending_err = Some(err)
      Err(err)
    }
  }
}

///|
/// Close a suspended or dead coroutine, unwinding all pending TBCs in reverse order.
/// Returns `None` on clean close, or `Some(final_err)` on error.
pub fn VM::close_thread(self : VM, co : ZThread) -> Value? raise ZuaErr {
  match co.status {
    Running => raise err_str("cannot close a running coroutine")
    Normal => raise err_str("cannot close a normal coroutine")
    Suspended | Dead => {
      let mut cur_err : Value? = co.pending_err
      co.pending_err = None
      co.init_fn = None
      co.status = ThreadStatus::Dead
      while co.frames.length() > 0 {
        let frame = co.frames.pop().unwrap()
        while frame.tbc_slots.length() > 0 {
          let slot = frame.tbc_slots.pop().unwrap()
          let obj = if slot < co.stack.length() {
            co.stack[slot]
          } else {
            Value::Nil
          }
          let err_arg = match cur_err {
            Some(e) => e
            None => Value::Nil
          }
          close_open_upvals(co, slot + 1)
          self.call_close_metamethod(obj, err_arg) catch {
            ZuaErr(new_err) => cur_err = Some(new_err)
          }
          close_open_upvals(co, slot)
        }
        close_open_upvals(co, frame.base)
      }
      co.stack.clear()
      cur_err
    }
  }
}

///|
/// Format an uncaught error using the top Zua frame's `source:line: message`.
fn format_uncaught_error(
  thread : ZThread,
  fallback_source : String,
  err : Value,
) -> String {
  let msg = format_value(err)
  for i = thread.frames.length() - 1; i >= 0; i = i - 1 {
    match thread.frames[i].closure {
      Some(cl) => {
        let pc_idx = thread.frames[i].pc - 1
        let line = if pc_idx >= 0 && pc_idx < cl.proto.lines.length() {
          cl.proto.lines[pc_idx]
        } else {
          cl.proto.line_defined
        }
        let src = if cl.proto.source.length() > 0 {
          cl.proto.source
        } else {
          fallback_source
        }
        return src + ":" + line.to_string() + ": " + msg
      }
      None => ()
    }
  }
  if fallback_source.length() > 0 {
    fallback_source + ": " + msg
  } else {
    msg
  }
}

///|
/// Execute a top-level compiled Proto on the VM's main thread.
/// Returns `Ok(result)` or `Err("source:line: message")`.
pub fn VM::run_proto(
  self : VM,
  proto : @bytecode.Proto,
) -> Result[Value, String] {
  let thread = self.main_thread
  self.current_thread = thread
  thread.status = ThreadStatus::Running
  thread.frames.clear()
  thread.stack.clear()
  thread.open_upvals.clear()
  self.non_yieldable = 0
  self.is_yielding = false
  self.yield_value = Value::Nil

  let closure : ZClosure = {
    id: self.fresh_id(),
    proto,
    upvals: [],
    require_fn: self.require_fn,
  }
  load_closure_frame_args(thread, 0, closure, [], None)
  let root : CallFrame = {
    closure: Some(closure),
    pc: 0,
    base: 0,
    ret_base: 0,
    is_pcall: false,
    is_root: true,
    tbc_slots: [],
    max_top: proto.max_regs,
  }
  thread.frames.push(root)

  // Execute while capturing top frame source/line BEFORE unwinding on uncaught error
  while thread.frames.length() > 0 {
    let res = self.run_thread_capturing_err(thread)
    match res {
      Ok(val) => return Ok(val)
      Err(formatted) => return Err(formatted)
    }
  }
  Ok(Value::Nil)
}

///|
/// Helper to run the main thread and capture top Zua frame location before unwinding TBCs.
fn VM::run_thread_capturing_err(
  self : VM,
  thread : ZThread,
) -> Result[Value, String] {
  let fallback = match thread.frames[0].closure {
    Some(cl) => cl.proto.source
    None => ""
  }
  self.last_err_source = ""
  self.last_err_line = 0
  match self.run_thread(thread, true) {
    Finished(val) => Ok(val)
    Yielded(_) => Err(fallback + ": attempt to yield from outside a coroutine")
    Errored(err) => {
      let msg = format_value(err)
      if self.last_err_line > 0 {
        let src = if self.last_err_source.length() > 0 {
          self.last_err_source
        } else {
          fallback
        }
        Err(src + ":" + self.last_err_line.to_string() + ": " + msg)
      } else {
        Err(format_uncaught_error(thread, fallback, err))
      }
    }
  }
}
