///|
/// Built-ins, `require` and the standard modules other than `std.string`
/// (see text.mbt). Every module table is frozen after setup.

///|
/// Collect a positional-only argument list as a dense array with Nil gaps.
/// Named and other non-positional arguments are leftovers, and are ignored.
fn positional_args(
  pos_args : Array[Value],
  args_tbl : ZTable?,
) -> Array[Value] raise ZuaErr {
  guard args_tbl is Some(tbl) else { return pos_args }
  let span = tbl.raw_span()
  if span > MAX_SPREAD_ARGS {
    raise err_str("too many arguments")
  }
  let first = pos_args.length()
  Array::makei(first + span.to_int(), fn(i) {
    if i < first {
      pos_args[i]
    } else {
      tbl.raw_get(Value::Num((i - first).to_double()))
    }
  })
}

///|
/// Wrap a fixed-parameter native function using VM parameter binding rules.
fn VM::make_fixed_fn(
  self : VM,
  name : String,
  params : Array[String],
  f : (VM, Array[Value]) -> Value raise ZuaErr,
) -> Value {
  let param_names = params.map(fn(p) { @utf8.encode(p) })
  NativeFn({
    id: self.fresh_id(),
    name,
    param_names,
    has_rest: false,
    func: (vm, pos_args, args_tbl) => {
      let (bound, _) = bind_args(vm, param_names, false, pos_args, args_tbl)
      f(vm, bound)
    },
  })
}

///|
/// Wrap a native function with one parameter plus a rest table.
fn VM::make_rest_fn(
  self : VM,
  name : String,
  param : String,
  f : (VM, Value, ZTable?) -> Value raise ZuaErr,
) -> Value {
  let param_names = [@utf8.encode(param)]
  NativeFn({
    id: self.fresh_id(),
    name,
    param_names,
    has_rest: true,
    func: (vm, pos_args, args_tbl) => {
      let (bound, rest) = bind_args(vm, param_names, true, pos_args, args_tbl)
      f(vm, bound[0], rest)
    },
  })
}

///|
/// Wrap a positional-only variadic native function.
fn VM::make_variadic_fn(
  self : VM,
  name : String,
  f : (VM, Array[Value]) -> Value raise ZuaErr,
) -> Value {
  NativeFn({
    id: self.fresh_id(),
    name,
    param_names: [],
    has_rest: true,
    func: (vm, pos_args, args_tbl) => f(vm, positional_args(pos_args, args_tbl)),
  })
}

///|
fn bad_argument(
  index : Int32,
  func : String,
  expected : String,
  got : Value,
) -> ZuaErr {
  err_str(
    "bad argument #\{index} to '\{func}' (\{expected} expected, got \{type_name(got)})",
  )
}

///|
/// Convert to display text, honoring `__tostring`. Shared by `tostring` and `print`.
pub fn VM::tostring(self : VM, v : Value) -> Bytes raise ZuaErr {
  match get_metamethod(v, b"__tostring") {
    Nil => if v is Str(s) { s } else { @utf8.encode(format_value(v)) }
    mm =>
      match self.call_sync(mm, [v], None) {
        Str(s) => s
        _ => raise err_str("'__tostring' must return a string")
      }
  }
}

///|
/// Initialize the lexical built-in functions.
fn VM::init_builtins(self : VM) -> Unit {
  let builtins = self.builtins
  builtins[@bytecode.BUILTIN_REQUIRE] = self.make_fixed_fn(
    "require",
    ["name", "reload"],
    (vm, args) => vm.do_require(args[0], reload=is_truthy(args[1])),
  )
  builtins[@bytecode.BUILTIN_ERROR] = self.make_fixed_fn("error", ["message"], (
    _vm,
    args,
  ) => raise ZuaErr(args[0]))
  builtins[@bytecode.BUILTIN_TYPE] = self.make_fixed_fn("type", ["value"], (
    _vm,
    args,
  ) => Str(@utf8.encode(type_name(args[0]))))
  builtins[@bytecode.BUILTIN_TOSTRING] = self.make_fixed_fn(
    "tostring",
    ["value"],
    (vm, args) => Str(vm.tostring(args[0])),
  )
  // `VM::call` normally intercepts `pcall`. This body only runs where there is
  // no frame to protect, such as `pcall` used directly as a metamethod.
  let pcall = self.make_rest_fn("pcall", "f", (vm, f, rest) => {
    let res = vm.call_sync(f, [], rest) catch {
      ZuaErr(e) => {
        vm.err_at = None
        return vm.make_pair(Bool(false), e)
      }
    }
    vm.make_pair(Bool(true), res)
  })
  if pcall is NativeFn(nf) {
    self.pcall_id = nf.id
  }
  builtins[@bytecode.BUILTIN_PCALL] = pcall
  builtins[@bytecode.BUILTIN_SETMETATABLE] = self.make_fixed_fn(
    "setmetatable",
    ["t", "mt"],
    (vm, args) => {
      let tbl = match args[0] {
        Table(t) => t
        v => raise bad_argument(1, "setmetatable", "table", v)
      }
      let mt = match args[1] {
        Nil => None
        Table(mt) => Some(mt)
        v => raise bad_argument(2, "setmetatable", "nil or table", v)
      }
      if !tbl.frozen {
        tbl.set_metatable(mt)
        return Table(tbl)
      }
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
      Table(copy)
    },
  )
}

///|
/// Every standard module and the function that fills in its table.
let std_modules : Array[(String, (VM, ZTable) -> Unit raise ZuaErr)] = [
  ("std.io", init_std_io),
  ("std.math", init_std_math),
  ("std.coroutine", init_std_coroutine),
  ("std.iter", init_std_iter),
  ("std.string", init_std_string),
]

///|
/// Default module allowlist for bundled front ends. Embedders still supply
/// their own resolver, which is consulted even on cache hits.
pub fn is_std_module(name : String) -> Bool {
  std_modules.iter().any(fn(m) { m.0 == name })
}

///|
/// Build and freeze the standard library modules.
fn VM::init_std_libs(self : VM) -> Unit raise ZuaErr {
  for entry in std_modules {
    let (name, init) = entry
    let tbl = self.new_table()
    init(self, tbl)
    self.std_libs[name] = Table(self.snapshot(tbl))
  }
}

///|
/// Execute `require(name, reload)`.
///
/// The host resolves every call, cached or not, so it can revoke a module or
/// hand out a new `cache_id` to replace one. A module's result is frozen before
/// it is cached: importers share it without being able to alter it, and a
/// module keeps private state in its closures.
///
/// With `reload`, the module runs again and its new result replaces the cached
/// one. If it fails, the cached result stays, so a running program survives a
/// broken edit.
pub fn VM::do_require(
  self : VM,
  name_val : Value,
  reload~ : Bool = false,
) -> Value raise ZuaErr {
  let name = match name_val {
    Str(b) => bytes_to_string_lossy(b)
    _ => raise err_str("expected module name")
  }
  match (self.host.resolve_module)(name) {
    Std(std_name) if self.std_libs.get(std_name) is Some(lib) => lib
    Std(_) | Denied(_) => raise err_str("module not authorized: " + name)
    Authorized(cache_id, load_source) => {
      if self.loading.contains(cache_id) {
        raise err_str("cyclic import: " + name)
      }
      if !reload && self.module_cache.get(cache_id) is Some(cached) {
        return cached
      }
      self.loading[cache_id] = true
      let result = self.load_module(cache_id, load_source) catch {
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
/// Compile and run a module, freezing the table it returns.
fn VM::load_module(
  self : VM,
  cache_id : String,
  load_source : () -> String raise ZuaErr,
) -> Value raise ZuaErr {
  let proto = (self.host.compile_source)(cache_id, load_source())
  let closure : ZClosure = { id: self.fresh_id(), proto, upvals: [], }
  match self.call_sync(Closure(closure), [], None) {
    Table(t) => Table(self.snapshot(t))
    value => value
  }
}

///|
fn init_std_iter(vm : VM, tbl : ZTable) -> Unit raise ZuaErr {
  tbl.raw_set_str(
    "entries",
    vm.make_fixed_fn("entries", ["t"], (vm, args) => {
      let pairs = expect_table(args[0], "entries expects a table").raw_entries()
      let mut i = 0
      vm.make_fixed_fn("entries iterator", [], (vm, _) => {
        if i == pairs.length() {
          return Nil
        }
        let (key, value) = pairs[i]
        i += 1
        vm.make_pair(key, value)
      })
    }),
  )
}

///|
fn init_std_io(vm : VM, tbl : ZTable) -> Unit raise ZuaErr {
  tbl.raw_set_str(
    "print",
    vm.make_variadic_fn("print", (vm, args) => {
      let buf = StringBuilder()
      for i, v in args {
        if i > 0 {
          buf.write_char('\t')
        }
        buf.write_string(bytes_to_string_lossy(vm.tostring(v)))
      }
      (vm.host.print_line)(buf.to_string())
      Nil
    }),
  )
}

///|
fn init_std_math(vm : VM, tbl : ZTable) -> Unit raise ZuaErr {
  tbl.raw_set_str("pi", Num(@math.PI))
  tbl.raw_set_str("huge", Num(@double.infinity))
  tbl.raw_set_str("mininteger", Num(MIN_SAFE_INT_DBL))
  tbl.raw_set_str("maxinteger", Num(MAX_SAFE_INT_DBL))
  let unary : Array[(String, (Double) -> Double)] = [
    ("abs", fn(x) { x.abs() }),
    ("floor", fn(x) { x.floor() }),
    ("ceil", fn(x) { x.ceil() }),
    ("sqrt", fn(x) { x.sqrt() }),
    ("exp", fn(x) { @math.exp(x) }),
    ("sin", fn(x) { @math.sin(x) }),
    ("cos", fn(x) { @math.cos(x) }),
    ("tan", fn(x) { @math.tan(x) }),
  ]
  for entry in unary {
    let (name, f) = entry
    tbl.raw_set_str(
      name,
      vm.make_fixed_fn(name, ["x"], (_vm, args) => {
        match args[0] {
          Num(x) => Num(f(x))
          v => raise bad_argument(1, name, "number", v)
        }
      }),
    )
  }
  for is_max in [false, true] {
    let name = if is_max { "max" } else { "min" }
    tbl.raw_set_str(
      name,
      vm.make_variadic_fn(name, (vm, args) => {
        if args.is_empty() {
          raise err_str("bad argument #1 to '\{name}' (value expected)")
        }
        let mut best = args[0]
        for i = 1; i < args.length(); i = i + 1 {
          let v = args[i]
          if (if is_max { vm.val_lt(best, v) } else { vm.val_lt(v, best) }) {
            best = v
          }
        }
        best
      }),
    )
  }
}

///|
fn thread_argument(v : Value, func : String) -> ZThread raise ZuaErr {
  match v {
    Thread(co) => co
    _ => raise bad_argument(1, func, "thread", v)
  }
}

///|
fn VM::new_coroutine(
  self : VM,
  f : Value,
  func : String,
) -> ZThread raise ZuaErr {
  if f is (Closure(_) | NativeFn(_)) {
    ZThread::new(self.fresh_id(), Some(f))
  } else {
    raise bad_argument(1, func, "function", f)
  }
}

///|
fn init_std_coroutine(vm : VM, tbl : ZTable) -> Unit raise ZuaErr {
  fn add(
    name : String,
    params : Array[String],
    f : (VM, Array[Value]) -> Value raise ZuaErr,
  ) -> Unit raise ZuaErr {
    tbl.raw_set_str(name, vm.make_fixed_fn("coroutine." + name, params, f))
  }

  add("create", ["f"], (vm, args) => Thread(vm.new_coroutine(args[0], "create")))
  tbl.raw_set_str(
    "resume",
    vm.make_rest_fn("coroutine.resume", "thread", (vm, thread, rest) => {
      match vm.resume_thread(thread_argument(thread, "resume"), [], rest) {
        Ok(res) => vm.make_pair(Bool(true), res)
        Err(e) => vm.make_pair(Bool(false), e)
      }
    }),
  )
  add("yield", ["value"], (vm, args) => {
    if vm.current_thread.id == vm.main_thread.id {
      raise err_str("attempt to yield from outside a coroutine")
    }
    if vm.non_yieldable > 0 {
      raise err_str(yield_boundary_error)
    }
    vm.yielding = Some(args[0])
    Nil
  })
  add("status", ["thread"], (_vm, args) => {
    let status = match thread_argument(args[0], "status").status {
      Suspended => b"suspended"
      Running => b"running"
      Normal => b"normal"
      Dead => b"dead"
    }
    Str(status)
  })
  add("running", [], (vm, _args) => {
    vm.make_pair(
      Thread(vm.current_thread),
      Bool(vm.current_thread.id == vm.main_thread.id),
    )
  })
  add("close", ["thread"], (vm, args) => {
    match vm.close_thread(thread_argument(args[0], "close")) {
      None => vm.make_pair(Bool(true), Nil)
      Some(err) => vm.make_pair(Bool(false), err)
    }
  })
  add("wrap", ["f"], (vm, args) => {
    let co = vm.new_coroutine(args[0], "wrap")
    NativeFn({
      id: vm.fresh_id(),
      name: "coroutine.wrapped",
      param_names: [],
      has_rest: true,
      func: (vm, pos_args, args_tbl) => {
        match vm.resume_thread(co, pos_args, args_tbl) {
          Ok(res) => res
          // As in Lua, `wrap` closes the coroutine on error and re-raises.
          Err(e) => raise ZuaErr(vm.close_thread(co).unwrap_or(e))
        }
      },
    })
  })
}
