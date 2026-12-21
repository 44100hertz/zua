///|
/// Validate that a rest table contains only non-negative safe-integer keys.
/// Raises `unexpected argument` for string, boolean, reference, negative or
/// fractional keys. Returns the dense positional slice `0..<raw_span` with Nil gaps.
fn extract_positional_only(
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> Array[Value] raise ZuaErr {
  let out : Array[Value] = pos_args.copy()
  match args_tbl {
    None => ()
    Some(tbl) => {
      let base_len = out.length().to_int64()
      let entries = tbl.raw_entries()
      for i = 0; i < entries.length(); i = i + 1 {
        let (k, _v) = entries[i]
        match k {
          Num(kf) =>
            match double_to_safe_int(kf) {
              Some(ki) if ki >= 0L =>
                if MAX_SAFE_INT - base_len < ki {
                  raise err_str("table position overflow")
                }
              _ => raise err_str("unexpected argument " + format_value(k))
            }
          Str(s) =>
            raise err_str("unexpected argument " + bytes_to_string_lossy(s))
          _ => raise err_str("unexpected argument " + format_value(k))
        }
      }
      let span = tbl.raw_span()
      if span > MAX_SPREAD_ARGS {
        raise err_str("too many arguments")
      }
      if MAX_SAFE_INT + 1L - base_len < span {
        raise err_str("table position overflow")
      }
      let total = (base_len + span).to_int()
      while out.length() < total {
        out.push(Value::Nil)
      }
      for i = 0L; i < span; i = i + 1L {
        let v = tbl.raw_get(Value::Num(i.to_double()))
        match v {
          Nil => ()
          _ => out[(base_len + i).to_int()] = v
        }
      }
    }
  }
  out
}

///|
/// Helper to wrap a fixed-parameter native function using VM parameter binding rules.
fn VM::make_fixed_fn(
  self : VM,
  name : String,
  params : Array[String],
  f : (VM, Array[Value]) -> Value raise ZuaErr,
) -> ZNativeFn {
  let param_names = params.map(fn(p) { @utf8.encode(p) })
  {
    id: self.fresh_id(),
    name,
    param_names,
    has_rest: false,
    func: (vm, pos_args, args_tbl) => {
      let (bound, _rest) = bind_args(vm, param_names, false, pos_args, args_tbl)
      f(vm, bound)
    },
  }
}

///|
/// Helper to wrap a positional-only variadic native function.
fn VM::make_pos_var_fn(
  self : VM,
  name : String,
  f : (VM, Array[Value]) -> Value raise ZuaErr,
) -> ZNativeFn {
  {
    id: self.fresh_id(),
    name,
    param_names: [],
    has_rest: true,
    func: (vm, pos_args, args_tbl) => {
      let args = extract_positional_only(pos_args, args_tbl)
      f(vm, args)
    },
  }
}

///|
/// Initialize the 6 lexical built-in functions.
fn VM::init_builtins(self : VM) -> Unit {
  let require_fn = self.make_fixed_fn("require", ["name"], (vm, args) => {
    vm.do_require(args[0])
  })
  let error_fn = self.make_fixed_fn("error", ["message"], (_vm, args) => {
    raise ZuaErr(args[0])
  })
  let type_fn = self.make_fixed_fn("type", ["value"], (_vm, args) => {
    Value::Str(@utf8.encode(type_name(args[0])))
  })
  let tostring_fn = self.make_fixed_fn("tostring", ["value"], (vm, args) => {
    let v = args[0]
    match get_metamethod(v, "__tostring") {
      Nil => Value::Str(@utf8.encode(format_value(v)))
      mm => {
        let res = vm.call_sync(mm, [v], None)
        match res {
          Str(_) => res
          _ => raise err_str("'__tostring' must return a string")
        }
      }
    }
  })
  // `pcall` is dispatched directly by VM::dispatch_call when id == vm.pcall_id
  // so it pushes an `is_pcall` frame on the active coroutine stack and supports yielding.
  let pcall_id = self.fresh_id()
  let pcall_fn : ZNativeFn = {
    id: pcall_id,
    name: "pcall",
    param_names: [@utf8.encode("f")],
    has_rest: true,
    func: (vm, pos_args, args_tbl) => {
      let (bound, rest) = bind_args(
        vm,
        [@utf8.encode("f")],
        true,
        pos_args,
        args_tbl,
      )
      try {
        let res = vm.call_sync(bound[0], [], rest)
        vm.make_pair(Value::Bool(true), res)
      } catch {
        ZuaErr(e) => vm.make_pair(Value::Bool(false), e)
      }
    },
  }
  let setmetatable_fn = self.make_fixed_fn("setmetatable", ["t", "mt"], (
    vm,
    args,
  ) => {
    let tbl = match args[0] {
      Table(t) => t
      _ =>
        raise err_str(
          "bad argument #1 to 'setmetatable' (table expected, got " +
          type_name(args[0]) +
          ")",
        )
    }
    let mt = match args[1] {
      Nil => None
      Table(mt) => Some(mt)
      _ =>
        raise err_str(
          "bad argument #2 to 'setmetatable' (nil or table expected, got " +
          type_name(args[1]) +
          ")",
        )
    }
    if tbl.frozen {
      // Functional update: the old table and its metatable stay untouched.
      let copy = vm.new_table()
      for entry in tbl.raw_entries() {
        let (k, v) = entry
        copy.raw_set(k, v)
      }
      copy.metatable = match mt {
        Some(m) => Some(vm.snapshot(m))
        None => None
      }
      copy.frozen = true
      Value::Table(copy)
    } else {
      tbl.set_metatable(mt)
      Value::Table(tbl)
    }
  })
  self.require_fn = Value::NativeFn(require_fn)
  self.error_fn = Value::NativeFn(error_fn)
  self.type_fn = Value::NativeFn(type_fn)
  self.tostring_fn = Value::NativeFn(tostring_fn)
  self.pcall_id = pcall_id
  self.pcall_fn = Value::NativeFn(pcall_fn)
  self.setmetatable_fn = Value::NativeFn(setmetatable_fn)
}

///|
/// Default module allowlist for bundled front ends. Embedders still supply
/// their own resolver, which is consulted even on cache hits.
pub fn is_std_module(name : String) -> Bool {
  name == "std.io" ||
  name == "std.math" ||
  name == "std.coroutine" ||
  name == "std.iter" ||
  name == "std.string"
}

///|
/// Execute `require(name)` per Zua spec:
/// Always calls `host.resolve_module(name)` before consulting cache.
pub fn VM::do_require(self : VM, name_val : Value) -> Value raise ZuaErr {
  let name = match name_val {
    Str(b) => bytes_to_string_lossy(b)
    _ => raise err_str("expected module name")
  }
  match (self.host.resolve_module)(name) {
    Denied(_msg) => raise err_str("module not authorized: " + name)
    Std(std_name) =>
      match self.std_libs.get(std_name) {
        Some(tbl) => Value::Table(tbl)
        None => raise err_str("module not authorized: " + name)
      }
    Authorized(cache_id, load_source) => {
      if self.loading.contains(cache_id) {
        raise err_str("cyclic import: " + name)
      }
      match self.module_cache.get(cache_id) {
        Some(cached) => return cached
        None => ()
      }
      self.loading[cache_id] = true
      let result = try {
        let source = load_source()
        let proto = (self.host.compile_source)(cache_id, source)
        let closure : ZClosure = {
          id: self.fresh_id(),
          proto,
          upvals: [],
          require_fn: self.require_fn,
        }
        self.call_sync(Value::Closure(closure), [], None)
      } catch {
        ZuaErr(e) => {
          self.loading.remove(cache_id)
          raise ZuaErr(e)
        }
      }
      self.loading.remove(cache_id)
      self.module_cache[cache_id] = result
      result
    }
  }
}

///|
/// Initialize the built-in standard library modules.
fn VM::init_std_libs(self : VM) -> Unit raise ZuaErr {
  let iter = self.new_table()
  iter.raw_set_str(
    "entries",
    NativeFn(
      self.make_fixed_fn("entries", ["t"], (vm, args) => {
        let t = expect_table(args[0], "entries expects a table")
        let pairs = t.raw_entries()
        let mut i = 0
        NativeFn(
          vm.make_fixed_fn("entries iterator", [], (vm, _) => {
            if i == pairs.length() {
              return Nil
            }
            let (key, value) = pairs[i]
            i += 1
            vm.make_pair(key, value)
          }),
        )
      }),
    ),
  )
  self.std_libs["std.iter"] = iter

  // std.io
  let io_tbl = self.new_table()
  let print_fn = self.make_pos_var_fn("print", (vm, args) => {
    let parts = args.map(format_value)
    let buf = StringBuilder()
    for i = 0; i < parts.length(); i = i + 1 {
      if i > 0 {
        buf.write_char('\t')
      }
      buf.write_string(parts[i])
    }
    (vm.host.print_line)(buf.to_string())
    Value::Nil
  })
  io_tbl.raw_set_str("print", Value::NativeFn(print_fn))
  self.std_libs["std.io"] = io_tbl

  // std.math
  let math_tbl = self.new_table()
  math_tbl.raw_set_str("pi", Value::Num(@math.PI))
  math_tbl.raw_set_str("huge", Value::Num(@double.infinity))
  math_tbl.raw_set_str("mininteger", Value::Num(MIN_SAFE_INT.to_double()))
  math_tbl.raw_set_str("maxinteger", Value::Num(MAX_SAFE_INT.to_double()))

  let expect_num = fn(name : String, v : Value) -> Double raise ZuaErr {
    match v {
      Num(d) => d
      _ =>
        raise err_str(
          "bad argument #1 to '" +
          name +
          "' (number expected, got " +
          type_name(v) +
          ")",
        )
    }
  }

  math_tbl.raw_set_str(
    "abs",
    Value::NativeFn(
      self.make_fixed_fn("abs", ["x"], (_vm, args) => {
        Value::Num(expect_num("abs", args[0]).abs())
      }),
    ),
  )
  math_tbl.raw_set_str(
    "floor",
    Value::NativeFn(
      self.make_fixed_fn("floor", ["x"], (_vm, args) => {
        Value::Num(expect_num("floor", args[0]).floor())
      }),
    ),
  )
  math_tbl.raw_set_str(
    "ceil",
    Value::NativeFn(
      self.make_fixed_fn("ceil", ["x"], (_vm, args) => {
        Value::Num(expect_num("ceil", args[0]).ceil())
      }),
    ),
  )
  math_tbl.raw_set_str(
    "sqrt",
    Value::NativeFn(
      self.make_fixed_fn("sqrt", ["x"], (_vm, args) => {
        Value::Num(expect_num("sqrt", args[0]).sqrt())
      }),
    ),
  )
  math_tbl.raw_set_str(
    "exp",
    Value::NativeFn(
      self.make_fixed_fn("exp", ["x"], (_vm, args) => {
        Value::Num(@math.exp(expect_num("exp", args[0])))
      }),
    ),
  )
  math_tbl.raw_set_str(
    "sin",
    Value::NativeFn(
      self.make_fixed_fn("sin", ["x"], (_vm, args) => {
        Value::Num(@math.sin(expect_num("sin", args[0])))
      }),
    ),
  )
  math_tbl.raw_set_str(
    "cos",
    Value::NativeFn(
      self.make_fixed_fn("cos", ["x"], (_vm, args) => {
        Value::Num(@math.cos(expect_num("cos", args[0])))
      }),
    ),
  )
  math_tbl.raw_set_str(
    "tan",
    Value::NativeFn(
      self.make_fixed_fn("tan", ["x"], (_vm, args) => {
        Value::Num(@math.tan(expect_num("tan", args[0])))
      }),
    ),
  )
  math_tbl.raw_set_str(
    "min",
    Value::NativeFn(
      self.make_pos_var_fn("min", (vm, args) => {
        if args.length() == 0 {
          raise err_str("bad argument #1 to 'min' (value expected)")
        }
        let mut best = args[0]
        for i = 1; i < args.length(); i = i + 1 {
          if vm.val_lt(args[i], best) {
            best = args[i]
          }
        }
        best
      }),
    ),
  )
  math_tbl.raw_set_str(
    "max",
    Value::NativeFn(
      self.make_pos_var_fn("max", (vm, args) => {
        if args.length() == 0 {
          raise err_str("bad argument #1 to 'max' (value expected)")
        }
        let mut best = args[0]
        for i = 1; i < args.length(); i = i + 1 {
          if vm.val_lt(best, args[i]) {
            best = args[i]
          }
        }
        best
      }),
    ),
  )
  self.std_libs["std.math"] = math_tbl

  // std.coroutine
  let co_tbl = self.new_table()
  let create_fn = self.make_fixed_fn("coroutine.create", ["f"], (vm, args) => {
    let f = args[0]
    match f {
      Closure(_) | NativeFn(_) => {
        let th = ZThread::new(vm.fresh_id(), Some(f))
        Value::Thread(th)
      }
      _ =>
        raise err_str(
          "bad argument #1 to 'create' (function expected, got " +
          type_name(f) +
          ")",
        )
    }
  })
  let resume_fn : ZNativeFn = {
    id: self.fresh_id(),
    name: "coroutine.resume",
    param_names: [@utf8.encode("thread")],
    has_rest: true,
    func: (vm, pos_args, args_tbl) => {
      let (bound, rest) = bind_args(
        vm,
        [@utf8.encode("thread")],
        true,
        pos_args,
        args_tbl,
      )
      let co = match bound[0] {
        Thread(th) => th
        _ =>
          raise err_str(
            "bad argument #1 to 'resume' (thread expected, got " +
            type_name(bound[0]) +
            ")",
          )
      }
      match vm.resume_thread(co, [], rest) {
        Ok(res) => vm.make_pair(Value::Bool(true), res)
        Err(e) => vm.make_pair(Value::Bool(false), e)
      }
    },
  }
  let yield_fn = self.make_fixed_fn("coroutine.yield", ["value"], (vm, args) => {
    if vm.current_thread.id == vm.main_thread.id {
      raise err_str("attempt to yield from outside a coroutine")
    }
    if vm.non_yieldable > 0 {
      raise err_str("attempt to yield across a metamethod/C-call boundary")
    }
    vm.is_yielding = true
    vm.yield_value = args[0]
    Value::Nil
  })
  let status_fn = self.make_fixed_fn("coroutine.status", ["thread"], (_vm, args) => {
    let co = match args[0] {
      Thread(th) => th
      _ =>
        raise err_str(
          "bad argument #1 to 'status' (thread expected, got " +
          type_name(args[0]) +
          ")",
        )
    }
    let s = match co.status {
      Suspended => "suspended"
      Running => "running"
      Normal => "normal"
      Dead => "dead"
    }
    Value::Str(@utf8.encode(s))
  })
  let running_fn = self.make_fixed_fn("coroutine.running", [], (vm, _args) => {
    vm.make_pair(
      Value::Thread(vm.current_thread),
      Value::Bool(vm.current_thread.id == vm.main_thread.id),
    )
  })
  let close_fn = self.make_fixed_fn("coroutine.close", ["thread"], (vm, args) => {
    let co = match args[0] {
      Thread(th) => th
      _ =>
        raise err_str(
          "bad argument #1 to 'close' (thread expected, got " +
          type_name(args[0]) +
          ")",
        )
    }
    match vm.close_thread(co) {
      None => vm.make_pair(Value::Bool(true), Value::Nil)
      Some(err) => vm.make_pair(Value::Bool(false), err)
    }
  })
  let wrap_fn = self.make_fixed_fn("coroutine.wrap", ["f"], (vm, args) => {
    let f = args[0]
    let co = match f {
      Closure(_) | NativeFn(_) => ZThread::new(vm.fresh_id(), Some(f))
      _ =>
        raise err_str(
          "bad argument #1 to 'wrap' (function expected, got " +
          type_name(f) +
          ")",
        )
    }
    let wrapper : ZNativeFn = {
      id: vm.fresh_id(),
      name: "coroutine.wrapped",
      param_names: [],
      has_rest: true,
      func: (vm2, wpos, wtbl) => {
        match vm2.resume_thread(co, wpos, wtbl) {
          Ok(res) => res
          Err(e) =>
            // Lua 5.5: coroutine.wrap closes the coroutine on error and re-raises
            match vm2.close_thread(co) {
              Some(final_err) => raise ZuaErr(final_err)
              None => raise ZuaErr(e)
            }
        }
      },
    }
    Value::NativeFn(wrapper)
  })
  co_tbl.raw_set_str("create", Value::NativeFn(create_fn))
  co_tbl.raw_set_str("resume", Value::NativeFn(resume_fn))
  co_tbl.raw_set_str("yield", Value::NativeFn(yield_fn))
  co_tbl.raw_set_str("status", Value::NativeFn(status_fn))
  co_tbl.raw_set_str("running", Value::NativeFn(running_fn))
  co_tbl.raw_set_str("close", Value::NativeFn(close_fn))
  co_tbl.raw_set_str("wrap", Value::NativeFn(wrap_fn))
  self.std_libs["std.coroutine"] = co_tbl

  self.init_std_string()
}
