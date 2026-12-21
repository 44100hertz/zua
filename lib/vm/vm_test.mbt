///|
/// Build a minimal test @vm.Host recording printed lines and optional module resolver.
fn make_test_host(
  printed : Array[String],
  resolve : (String) -> @vm.ModuleTarget,
  compile : (String, String) -> @bytecode.Proto raise @vm.ZuaErr,
) -> @vm.Host {
  {
    print_line: fn(s) { printed.push(s) },
    resolve_module: resolve,
    compile_source: compile,
  }
}

///|
fn simple_vm(printed : Array[String]) -> @vm.VM {
  @vm.VM::new(
    make_test_host(
      printed,
      fn(name) {
        if @vm.is_std_module(name) {
          @vm.ModuleTarget::Std(name)
        } else {
          @vm.ModuleTarget::Denied("denied")
        }
      },
      (_id, _src) => raise @vm.err_str("not implemented"),
    ),
  )
}

///|
fn mk_proto(
  source : String,
  param_names : Array[String],
  has_rest : Bool,
  max_regs : Int32,
  consts : Array[@bytecode.ConstVal],
  protos : Array[@bytecode.Proto],
  upvals : Array[@bytecode.UpvalDesc],
  code : Array[@bytecode.Op],
  lines~ : Array[Int32] = [],
) -> @bytecode.Proto {
  let ls = if lines.length() == code.length() {
    lines
  } else {
    Array::make(code.length(), 1)
  }
  {
    source,
    line_defined: 1,
    param_names: param_names.map(fn(s) { @utf8.encode(s) }),
    has_rest,
    max_regs,
    code,
    lines: ls,
    consts,
    protos,
    upvals,
  }
}

///|
fn assert_num(v : @vm.Value, expected : Double) -> Unit raise {
  match v {
    Num(f) => assert_eq(f, expected)
    _ =>
      fail(
        "expected Num(" + expected.to_string() + "), got " + @vm.format_value(v),
      )
  }
}

///|
fn assert_nan(v : @vm.Value) -> Unit raise {
  match v {
    Num(f) => assert_true(f.is_nan())
    _ => fail("expected Num(nan), got " + @vm.format_value(v))
  }
}

///|
fn assert_bool(v : @vm.Value, expected : Bool) -> Unit raise {
  match v {
    Bool(b) => assert_eq(b, expected)
    _ =>
      fail(
        "expected Bool(" +
        expected.to_string() +
        "), got " +
        @vm.format_value(v),
      )
  }
}

///|
fn assert_str(v : @vm.Value, expected : String) -> Unit raise {
  match v {
    Str(b) => assert_eq(@vm.bytes_to_string_lossy(b), expected)
    _ => fail("expected Str(" + expected + "), got " + @vm.format_value(v))
  }
}

///|
test "arithmetic, floor div/mod, 32-bit bitwise, and no coercion" {
  let vm = simple_vm([])
  let p = mk_proto(
    "arith.zua",
    [],
    false,
    18,
    [
      @bytecode.ConstVal::Num(-7.0), // 0
      @bytecode.ConstVal::Num(3.0), // 1
      @bytecode.ConstVal::Num(10.0), // 2
      @bytecode.ConstVal::Num(4.0), // 3
      @bytecode.ConstVal::Num(32.0), // 4
      @bytecode.ConstVal::Num(-1.0), // 5
      @bytecode.ConstVal::Num(2.0), // 6
      @bytecode.ConstVal::Num(8.0), // 7
      @bytecode.ConstVal::Num(0.0), // 8
    ],
    [],
    [],
    [
      @bytecode.Op::LoadConst(0, 0), // -7
      @bytecode.Op::LoadConst(1, 1), // 3
      @bytecode.Op::IDiv(2, 0, 1), // -7 // 3 = -3
      @bytecode.Op::Mod(3, 0, 1), // -7 % 3 = 2
      @bytecode.Op::LoadConst(4, 2), // 10
      @bytecode.Op::LoadConst(5, 3), // 4
      @bytecode.Op::Div(6, 4, 5), // 10 / 4 = 2.5
      @bytecode.Op::Pow(7, 1, 5), // 3 ^ 4 = 81.0
      @bytecode.Op::LoadConst(8, 4), // 32
      @bytecode.Op::Shl(9, 1, 8), // 3 << 32 = 3 (shift count masked by & 31)
      @bytecode.Op::LoadConst(10, 5), // -1
      @bytecode.Op::LoadConst(11, 7), // 8
      @bytecode.Op::Shr(12, 10, 11), // -1 >> 8 = -1 (arithmetic signed right shift)
      @bytecode.Op::LoadConst(13, 6), // 2.0
      @bytecode.Op::Shl(14, 1, 13), // 3 << 2 = 12
      @bytecode.Op::BNot(15, 10), // ~(-1) = 0
      @bytecode.Op::Return(2),
    ],
  )
  // Test IDiv result
  match vm.run_proto(p) {
    Ok(res) => assert_num(res, -3.0)
    Err(e) => fail(e)
  }

  // Test Mod result
  let p_mod = {
    ..p,
    code: {
      let c = p.code.copy()
      let _ = c.pop()
      c.push(@bytecode.Op::Return(3))
      c
    },
  }
  match vm.run_proto(p_mod) {
    Ok(res) => assert_num(res, 2.0)
    Err(e) => fail(e)
  }

  // Test div/pow/bitwise results returned in a positional table
  let p2 = {
    ..p,
    code: {
      let c = p.code.copy()
      let _ = c.pop()
      c.push(@bytecode.Op::NewTable(0))
      c.push(@bytecode.Op::LoadConst(1, 8)) // cursor = 0
      c.push(@bytecode.Op::TablePush(0, 1, 6)) // 2.5
      c.push(@bytecode.Op::TablePush(0, 1, 7)) // 81.0
      c.push(@bytecode.Op::TablePush(0, 1, 9)) // 3
      c.push(@bytecode.Op::TablePush(0, 1, 12)) // -1
      c.push(@bytecode.Op::TablePush(0, 1, 14)) // 12
      c.push(@bytecode.Op::TablePush(0, 1, 15)) // 0
      c.push(@bytecode.Op::Return(0))
      c
    },
  }
  match vm.run_proto(p2) {
    Ok(Table(res)) => {
      assert_num(res.raw_get(@vm.Value::Num(0.0)), 2.5)
      assert_num(res.raw_get(@vm.Value::Num(1.0)), 81.0)
      assert_num(res.raw_get(@vm.Value::Num(2.0)), 3.0)
      assert_num(res.raw_get(@vm.Value::Num(3.0)), -1.0)
      assert_num(res.raw_get(@vm.Value::Num(4.0)), 12.0)
      assert_num(res.raw_get(@vm.Value::Num(5.0)), 0.0)
    }
    Ok(v) => fail("expected table, got " + @vm.format_value(v))
    Err(e) => fail(e)
  }

  // Direct VM ops: floor div/mod with zero, 32-bit JS bitwise edge cases
  assert_num(
    vm.op_idiv(@vm.Value::Num(1.0), @vm.Value::Num(0.0)),
    @double.infinity,
  )
  assert_num(
    vm.op_idiv(@vm.Value::Num(-1.0), @vm.Value::Num(0.0)),
    @double.neg_infinity,
  )
  assert_nan(vm.op_idiv(@vm.Value::Num(0.0), @vm.Value::Num(0.0)))
  assert_nan(vm.op_mod(@vm.Value::Num(1.0), @vm.Value::Num(0.0)))
  assert_nan(vm.op_mod(@vm.Value::Num(0.0), @vm.Value::Num(0.0)))

  assert_num(vm.op_shr(@vm.Value::Num(-8.0), @vm.Value::Num(1.0)), -4.0)
  assert_num(vm.op_shr(@vm.Value::Num(-1.0), @vm.Value::Num(8.0)), -1.0)
  assert_num(vm.op_shl(@vm.Value::Num(3.0), @vm.Value::Num(32.0)), 3.0)
  assert_num(vm.op_band(@vm.Value::Num(3.7), @vm.Value::Num(1.0)), 1.0)
  assert_num(
    vm.op_bor(@vm.Value::Num(2147483648.0), @vm.Value::Num(0.0)),
    -2147483648.0,
  )
  assert_num(vm.op_bnot(@vm.Value::Num(0.0)), -1.0)
  assert_num(vm.op_bnot(@vm.Value::Num(-1.0)), 0.0)
  assert_num(vm.op_bnot(@vm.Value::Num(0.0 / 0.0)), -1.0)
  assert_num(vm.op_bnot(@vm.Value::Num(@double.infinity)), -1.0)
  assert_num(vm.op_bnot(@vm.Value::Num(-0.0)), -1.0)
  assert_num(
    vm.op_bor(@vm.Value::Num(@double.infinity), @vm.Value::Num(5.0)),
    5.0,
  )
  assert_num(vm.op_band(@vm.Value::Num(0.0 / 0.0), @vm.Value::Num(7.0)), 0.0)

  // double_to_int32 and double_to_safe_int helpers
  assert_eq(@vm.double_to_int32(0.0 / 0.0), 0)
  assert_eq(@vm.double_to_int32(@double.infinity), 0)
  assert_eq(@vm.double_to_int32(@double.neg_infinity), 0)
  assert_eq(@vm.double_to_int32(-0.0), 0)
  assert_eq(@vm.double_to_int32(4294967296.0), 0)
  assert_eq(@vm.double_to_int32(2147483648.0), -2147483648)
  assert_eq(@vm.double_to_int32(-2147483649.0), 2147483647)
  assert_eq(@vm.double_to_int32(3.9), 3)
  assert_eq(@vm.double_to_int32(-3.9), -3)
  assert_eq(@vm.double_to_safe_int(-0.0), Some(0L))
  assert_eq(@vm.double_to_safe_int(9007199254740991.0), Some(9007199254740991L))
  assert_eq(
    @vm.double_to_safe_int(-9007199254740991.0),
    Some(-9007199254740991L),
  )
  assert_eq(@vm.double_to_safe_int(9007199254740992.0), None)
  assert_eq(@vm.double_to_safe_int(1.5), None)
  assert_eq(@vm.double_to_safe_int(0.0 / 0.0), None)
  assert_eq(@vm.double_to_safe_int(@double.infinity), None)

  // "2" + 2 must fail with line number
  let p_err = mk_proto(
    "bad.zua",
    [],
    false,
    4,
    [@bytecode.ConstVal::Str(@utf8.encode("2")), @bytecode.ConstVal::Num(2.0)],
    [],
    [],
    [
      @bytecode.Op::LoadConst(0, 0),
      @bytecode.Op::LoadConst(1, 1),
      @bytecode.Op::Add(2, 0, 1),
      @bytecode.Op::Return(2),
    ],
    lines=[1, 2, 7, 8],
  )
  match vm.run_proto(p_err) {
    Ok(_) => fail("expected error for '2' + 2")
    Err(e) => assert_true(e.contains("bad.zua:7:"))
  }

  // "foo" .. 1 must fail
  let p_concat_err = mk_proto(
    "bad.zua",
    [],
    false,
    4,
    [@bytecode.ConstVal::Str(@utf8.encode("foo")), @bytecode.ConstVal::Num(1.0)],
    [],
    [],
    [
      @bytecode.Op::LoadConst(0, 0),
      @bytecode.Op::LoadConst(1, 1),
      @bytecode.Op::Concat(2, 0, 1),
      @bytecode.Op::Return(2),
    ],
  )
  assert_true(vm.run_proto(p_concat_err) is Err(_))
}

///|
test "snapshot bytecode prevents writes from the host" {
  let vm = simple_vm([])
  let proto = mk_proto("snap.zua", [], false, 1, [], [], [], [
    @bytecode.Op::NewTable(0),
    @bytecode.Op::Snapshot(0),
    @bytecode.Op::Return(0),
  ])
  let t = match vm.run_proto(proto) {
    Ok(Table(t)) => t
    _ => abort("expected a snapshot")
  }
  try {
    t.raw_set_str("x", @vm.Value::Num(1.0))
    fail("host write to immutable table succeeded")
  } catch {
    @vm.ZuaErr(e) => assert_str(e, "cannot modify immutable table")
    other => raise other
  }
  try {
    t.set_metatable(Some(vm.new_table()))
    fail("host metatable write to immutable table succeeded")
  } catch {
    @vm.ZuaErr(e) => assert_str(e, "cannot modify immutable table")
    other => raise other
  }
}

///|
test "zero-based sparse tables, raw_span, and std.table removal" {
  let vm = simple_vm([])
  let t = vm.new_table()
  t.raw_set(@vm.Value::Num(1000000000.0), @vm.Value::Num(7.0))
  t.raw_set(
    @vm.Value::Str(@utf8.encode("tag")),
    @vm.Value::Str(@utf8.encode("ok")),
  )
  assert_eq(t.raw_entries().length(), 2)
  assert_eq(t.raw_span(), 1000000001L)
  // -0.0 key normalizes to 0
  t.raw_set(@vm.Value::Num(-0.0), @vm.Value::Num(12.0))
  assert_num(t.raw_get(@vm.Value::Num(0.0)), 12.0)
  // Nil and NaN keys rejected
  let nil_err = try {
    t.raw_set(@vm.Value::Nil, @vm.Value::Num(1.0))
    false
  } catch {
    @vm.ZuaErr(_) => true
  }
  assert_true(nil_err)
  let nan_err = try {
    t.raw_set(@vm.Value::Num(0.0 / 0.0), @vm.Value::Num(1.0))
    false
  } catch {
    @vm.ZuaErr(_) => true
  }
  assert_true(nan_err)

  // MAX_SAFE_INT (2^53 - 1) is a valid positional key; 2^53 is not
  let ov = vm.new_table()
  ov.raw_set(
    @vm.Value::Num(@vm.MAX_SAFE_INT.to_double()),
    @vm.Value::Bool(true),
  )
  assert_eq(ov.raw_span(), @vm.MAX_SAFE_INT + 1L)
  let non_safe = vm.new_table()
  non_safe.raw_set(@vm.Value::Num(9007199254740992.0), @vm.Value::Bool(true))
  assert_eq(non_safe.raw_span(), 0L)
  assert_bool(non_safe.raw_get(@vm.Value::Num(9007199254740992.0)), true)

  // Delete max key recomputes span properly
  let d = vm.new_table()
  d.raw_set(@vm.Value::Num(0.0), @vm.Value::Num(1.0))
  d.raw_set(@vm.Value::Num(4.0), @vm.Value::Bool(false))
  assert_eq(d.raw_span(), 5L)
  d.raw_set(@vm.Value::Num(4.0), @vm.Value::Nil)
  assert_eq(d.raw_span(), 1L)
  d.raw_set(@vm.Value::Num(0.0), @vm.Value::Nil)
  assert_eq(d.raw_span(), 0L)

  // std.table is removed and denied
  let p_tbl = mk_proto(
    "no_std_table.zua",
    [],
    false,
    4,
    [@bytecode.ConstVal::Str(@utf8.encode("std.table"))],
    [],
    [],
    [
      @bytecode.Op::LoadBuiltin(0, @bytecode.BUILTIN_REQUIRE),
      @bytecode.Op::LoadConst(1, 0),
      @bytecode.Op::Call(0, 1, 0),
      @bytecode.Op::Return(0),
    ],
  )
  match vm.run_proto(p_tbl) {
    Ok(v) => fail("expected error, got " + @vm.format_value(v))
    Err(e) => assert_true(e.contains("module not authorized: std.table"))
  }
}

///|
test "named calls, excess-arg check before defaults, and __call forwarding" {
  let vm = simple_vm([])
  // fn(self, x, y = 5, ...rest) => {self.tag, x, y, rest.z, #rest}
  let call_mm = mk_proto(
    "call_mm.zua",
    ["self", "x", "y"],
    true,
    12,
    [
      @bytecode.ConstVal::Str(@utf8.encode("tag")), // 0
      @bytecode.ConstVal::Num(5.0), // 1
      @bytecode.ConstVal::Str(@utf8.encode("z")), // 2
      @bytecode.ConstVal::Num(0.0), // 3
    ],
    [],
    [],
    [
      // if y == nil then y = 5 end
      @bytecode.Op::JumpIfNotNil(2, 2),
      @bytecode.Op::LoadConst(2, 1),
      @bytecode.Op::NewTable(9),
      @bytecode.Op::LoadConst(10, 3), // cursor = 0
      @bytecode.Op::LoadConst(4, 0),
      @bytecode.Op::GetTable(4, 0, 4), // self.tag
      @bytecode.Op::TablePush(9, 10, 4),
      @bytecode.Op::TablePush(9, 10, 1), // x
      @bytecode.Op::TablePush(9, 10, 2), // y
      @bytecode.Op::LoadConst(7, 2),
      @bytecode.Op::GetTable(7, 3, 7), // rest.z
      @bytecode.Op::TablePush(9, 10, 7),
      @bytecode.Op::Len(8, 3), // #rest
      @bytecode.Op::TablePush(9, 10, 8),
      @bytecode.Op::Return(9),
    ],
  )
  let main_p = mk_proto(
    "main.zua",
    [],
    false,
    16,
    [
      @bytecode.ConstVal::Str(@utf8.encode("tag")), // 0
      @bytecode.ConstVal::Str(@utf8.encode("T")), // 1
      @bytecode.ConstVal::Str(@utf8.encode("__call")), // 2
      @bytecode.ConstVal::Str(@utf8.encode("x")), // 3
      @bytecode.ConstVal::Num(2.0), // 4
      @bytecode.ConstVal::Str(@utf8.encode("z")), // 5
      @bytecode.ConstVal::Num(9.0), // 6
      @bytecode.ConstVal::Str(@utf8.encode("self")), // 7
      @bytecode.ConstVal::Num(1.0), // 8
      @bytecode.ConstVal::Num(0.0), // 9
    ],
    [call_mm],
    [],
    [
      // obj = setmetatable({tag: "T"}, {__call: call_mm})
      @bytecode.Op::LoadBuiltin(0, @bytecode.BUILTIN_SETMETATABLE),
      @bytecode.Op::NewTable(1),
      @bytecode.Op::LoadConst(2, 0),
      @bytecode.Op::LoadConst(3, 1),
      @bytecode.Op::RawSet(1, 2, 3),
      @bytecode.Op::NewTable(2),
      @bytecode.Op::LoadConst(3, 2),
      @bytecode.Op::Closure(4, 0),
      @bytecode.Op::RawSet(2, 3, 4),
      @bytecode.Op::Call(0, 2, 0), // r0 = obj
      // CallNamed: obj(x: 2, z: 9)
      @bytecode.Op::NewTable(1),
      @bytecode.Op::LoadConst(2, 3),
      @bytecode.Op::LoadConst(3, 4),
      @bytecode.Op::RawSet(1, 2, 3),
      @bytecode.Op::LoadConst(2, 5),
      @bytecode.Op::LoadConst(3, 6),
      @bytecode.Op::RawSet(1, 2, 3),
      @bytecode.Op::CallNamed(0, 1, 2), // r2 = {T, 2, 5, 9, 0}
      // pcall(obj, self: 1) -> {false, err}
      @bytecode.Op::NewTable(8),
      @bytecode.Op::LoadConst(9, 7),
      @bytecode.Op::LoadConst(10, 8),
      @bytecode.Op::RawSet(8, 9, 10),
      @bytecode.Op::LoadConst(9, 9), // 0
      @bytecode.Op::RawSet(8, 9, 0), // {[0]: obj, self: 1}
      @bytecode.Op::LoadBuiltin(11, @bytecode.BUILTIN_PCALL),
      @bytecode.Op::CallNamed(11, 8, 7), // r7 = {false, err}
      @bytecode.Op::NewTable(3),
      @bytecode.Op::LoadConst(4, 9),
      @bytecode.Op::TablePush(3, 4, 2),
      @bytecode.Op::TablePush(3, 4, 7),
      @bytecode.Op::Return(3),
    ],
  )
  match vm.run_proto(main_p) {
    Ok(Table(outer)) => {
      match outer.raw_get(@vm.Value::Num(0.0)) {
        Table(res) => {
          assert_str(res.raw_get(@vm.Value::Num(0.0)), "T")
          assert_num(res.raw_get(@vm.Value::Num(1.0)), 2.0)
          assert_num(res.raw_get(@vm.Value::Num(2.0)), 5.0)
          assert_num(res.raw_get(@vm.Value::Num(3.0)), 9.0)
          assert_num(res.raw_get(@vm.Value::Num(4.0)), 0.0)
        }
        v => fail("expected table, got " + @vm.format_value(v))
      }
      match outer.raw_get(@vm.Value::Num(1.0)) {
        Table(pcall_res) =>
          assert_bool(pcall_res.raw_get(@vm.Value::Num(0.0)), false)
        v => fail("expected pcall pair table, got " + @vm.format_value(v))
      }
    }
    Ok(v) => fail("expected outer table, got " + @vm.format_value(v))
    Err(e) => fail(e)
  }
}

///|
test "proper tail recursion sum(100000)" {
  let vm = simple_vm([])
  // sum(n, acc = 0) => if n == 0 then => acc else => sum(n - 1, acc + n) end
  let sum_proto = mk_proto(
    "tail.zua",
    ["n", "acc"],
    false,
    8,
    [@bytecode.ConstVal::Num(0.0), @bytecode.ConstVal::Num(1.0)],
    [],
    [@bytecode.UpvalDesc::{ in_stack: true, index: 0, name: "sum", }],
    [
      // r0=n, r1=acc
      @bytecode.Op::JumpIfNotNil(1, 2),
      @bytecode.Op::LoadConst(1, 0),
      @bytecode.Op::LoadConst(2, 0),
      @bytecode.Op::Eq(3, 0, 2),
      @bytecode.Op::JumpIfFalse(3, 6),
      @bytecode.Op::Return(1),
      @bytecode.Op::GetUpval(4, 0), // sum
      @bytecode.Op::LoadConst(2, 1), // 1
      @bytecode.Op::Sub(5, 0, 2), // n - 1
      @bytecode.Op::Add(6, 1, 0), // acc + n
      @bytecode.Op::TailCall(4, 2),
    ],
  )
  let main_p = mk_proto(
    "tail.zua",
    [],
    false,
    4,
    [@bytecode.ConstVal::Num(100000.0)],
    [sum_proto],
    [],
    [
      @bytecode.Op::Closure(0, 0), // r0 = sum (captures r0)
      @bytecode.Op::LoadConst(1, 0), // 100000
      @bytecode.Op::TailCall(0, 1),
    ],
  )
  match vm.run_proto(main_p) {
    Ok(res) => assert_num(res, 5000050000.0)
    Err(e) => fail(e)
  }
}

///|
test "const close reverse order, error replacement, and pcall" {
  let vm = simple_vm([])
  let close_mm = mk_proto(
    "close.zua",
    ["obj", "err"],
    false,
    8,
    [
      @bytecode.ConstVal::Str(@utf8.encode("name")), // 0
      @bytecode.ConstVal::Str(@utf8.encode(":")), // 1
      @bytecode.ConstVal::Str(@utf8.encode(";")), // 2
    ],
    [],
    [@bytecode.UpvalDesc::{ in_stack: true, index: 0, name: "log", }],
    [
      @bytecode.Op::GetUpval(2, 0), // log
      @bytecode.Op::LoadConst(3, 0),
      @bytecode.Op::GetTable(3, 0, 3), // obj.name
      @bytecode.Op::Concat(2, 2, 3),
      @bytecode.Op::LoadConst(3, 1),
      @bytecode.Op::Concat(2, 2, 3),
      @bytecode.Op::LoadBuiltin(3, @bytecode.BUILTIN_TOSTRING),
      @bytecode.Op::Move(4, 1),
      @bytecode.Op::Call(3, 1, 3), // tostring(err)
      @bytecode.Op::Concat(2, 2, 3),
      @bytecode.Op::LoadConst(3, 2),
      @bytecode.Op::Concat(2, 2, 3),
      @bytecode.Op::SetUpval(0, 2),
      @bytecode.Op::ReturnNil,
    ],
  )
  // inner fn: close a, close b, error("bad")
  let inner_fn = mk_proto(
    "close.zua",
    [],
    false,
    8,
    [
      @bytecode.ConstVal::Str(@utf8.encode("name")), // 0
      @bytecode.ConstVal::Str(@utf8.encode("a")), // 1
      @bytecode.ConstVal::Str(@utf8.encode("b")), // 2
      @bytecode.ConstVal::Str(@utf8.encode("bad")), // 3
    ],
    [],
    [@bytecode.UpvalDesc::{ in_stack: true, index: 1, name: "mt", }],
    [
      @bytecode.Op::GetUpval(0, 0), // mt
      // a = setmetatable({name: "a"}, mt)
      @bytecode.Op::LoadBuiltin(1, @bytecode.BUILTIN_SETMETATABLE),
      @bytecode.Op::NewTable(2),
      @bytecode.Op::LoadConst(3, 0),
      @bytecode.Op::LoadConst(4, 1),
      @bytecode.Op::RawSet(2, 3, 4),
      @bytecode.Op::Move(3, 0),
      @bytecode.Op::Call(1, 2, 1),
      @bytecode.Op::MarkClose(1),
      // b = setmetatable({name: "b"}, mt)
      @bytecode.Op::LoadBuiltin(2, @bytecode.BUILTIN_SETMETATABLE),
      @bytecode.Op::NewTable(3),
      @bytecode.Op::LoadConst(4, 0),
      @bytecode.Op::LoadConst(5, 2),
      @bytecode.Op::RawSet(3, 4, 5),
      @bytecode.Op::Move(4, 0),
      @bytecode.Op::Call(2, 2, 2),
      @bytecode.Op::MarkClose(2),
      // error("bad")
      @bytecode.Op::LoadBuiltin(3, @bytecode.BUILTIN_ERROR),
      @bytecode.Op::LoadConst(4, 3),
      @bytecode.Op::Call(3, 1, 3),
      @bytecode.Op::ReturnNil,
    ],
  )
  let main_p = mk_proto(
    "close.zua",
    [],
    false,
    8,
    [
      @bytecode.ConstVal::Str(@utf8.encode("")), // 0
      @bytecode.ConstVal::Str(@utf8.encode("__close")), // 1
      @bytecode.ConstVal::Num(0.0), // 2
    ],
    [close_mm, inner_fn],
    [],
    [
      @bytecode.Op::LoadConst(0, 0), // log = ""
      @bytecode.Op::NewTable(1), // mt = {__close: close_mm}
      @bytecode.Op::LoadConst(2, 1),
      @bytecode.Op::Closure(3, 0),
      @bytecode.Op::RawSet(1, 2, 3),
      @bytecode.Op::Closure(2, 1), // inner
      @bytecode.Op::LoadBuiltin(3, @bytecode.BUILTIN_PCALL),
      @bytecode.Op::Move(4, 2),
      @bytecode.Op::Call(3, 1, 3), // r3 = {ok, err}
      @bytecode.Op::Move(5, 0), // log
      @bytecode.Op::CloseUpvals(0),
      @bytecode.Op::NewTable(6),
      @bytecode.Op::LoadConst(7, 2),
      @bytecode.Op::TablePush(6, 7, 3),
      @bytecode.Op::TablePush(6, 7, 5),
      @bytecode.Op::Return(6), // {{ok, err}, log}
    ],
  )
  match vm.run_proto(main_p) {
    Ok(Table(outer)) => {
      match outer.raw_get(@vm.Value::Num(0.0)) {
        Table(pair) => {
          assert_bool(pair.raw_get(@vm.Value::Num(0.0)), false)
          assert_str(pair.raw_get(@vm.Value::Num(1.0)), "bad")
        }
        v => fail("expected pair, got " + @vm.format_value(v))
      }
      assert_str(outer.raw_get(@vm.Value::Num(1.0)), "b:bad;a:bad;")
    }
    Ok(v) => fail("expected table, got " + @vm.format_value(v))
    Err(e) => fail(e)
  }

  // Test error replacement inside __close while remaining TBCs still close!
  let log_arr : Array[String] = []
  let mt = vm.new_table()
  let mut close_count = 0
  let close_native : @vm.ZNativeFn = {
    id: vm.fresh_id(),
    name: "test_close",
    param_names: [@utf8.encode("o"), @utf8.encode("err")],
    has_rest: false,
    func: (_vm, pos, _tbl) => {
      close_count = close_count + 1
      let name = @vm.format_value(pos[0])
      let err_s = @vm.format_value(pos[1])
      log_arr.push(name + ":" + err_s)
      if close_count == 1 {
        raise @vm.err_str("close_boom")
      }
      @vm.Value::Nil
    },
  }
  mt.raw_set_str("__close", @vm.Value::NativeFn(close_native))
  let r1 = vm.new_table()
  r1.set_metatable(Some(mt))
  let r2 = vm.new_table()
  r2.set_metatable(Some(mt))
  let p_rep = mk_proto(
    "rep.zua",
    [],
    false,
    8,
    [@bytecode.ConstVal::Str(@utf8.encode("orig"))],
    [],
    [],
    [
      @bytecode.Op::MarkClose(0),
      @bytecode.Op::MarkClose(1),
      @bytecode.Op::LoadBuiltin(2, @bytecode.BUILTIN_ERROR),
      @bytecode.Op::LoadConst(3, 0),
      @bytecode.Op::Call(2, 1, 2),
      @bytecode.Op::ReturnNil,
    ],
  )
  // Pass r1, r2 as params via pcall
  let p_rep_fn = {
    ..p_rep,
    param_names: [@utf8.encode("a"), @utf8.encode("b")],
  }
  let cl : @vm.ZClosure = {
    id: vm.fresh_id(),
    proto: p_rep_fn,
    upvals: [],
    require_fn: vm.require_fn,
  }
  let res_err = try {
    let _ = vm.call_sync(
      @vm.Value::Closure(cl),
      [@vm.Value::Table(r1), @vm.Value::Table(r2)],
      None,
    )
    ""
  } catch {
    @vm.ZuaErr(e) => @vm.format_value(e)
  }
  assert_eq(res_err, "close_boom")
  assert_eq(log_arr.length(), 2)
  assert_true(log_arr[0].has_suffix(":orig"))
  assert_true(log_arr[1].has_suffix(":close_boom"))
}

///|
test "coroutines: resume, yield, failed resume keeps TBCs until close, and wrap" {
  let vm = simple_vm([])
  let events : Array[String] = []
  let mt = vm.new_table()
  let close_nf : @vm.ZNativeFn = {
    id: vm.fresh_id(),
    name: "co_close",
    param_names: [@utf8.encode("obj"), @utf8.encode("err")],
    has_rest: false,
    func: (_vm, pos, _tbl) => {
      let tbl = match pos[0] {
        Table(t) => t
        _ => raise @vm.err_str("expected table")
      }
      let nm = @vm.format_value(tbl.raw_get_str("name"))
      events.push(nm + ":" + @vm.format_value(pos[1]))
      @vm.Value::Nil
    },
  }
  mt.raw_set_str("__close", @vm.Value::NativeFn(close_nf))

  let make_res = fn(name : String) -> @vm.Value {
    let t = vm.new_table()
    t.set_metatable(Some(mt)) catch {
      _ => abort("fresh table must be mutable")
    }
    t.raw_set_str("name", @vm.Value::Str(@utf8.encode(name))) catch {
      _ => ()
    }
    @vm.Value::Table(t)
  }

  // Coroutine that yields a+1, then yields x*2, then returns y+3
  let co_proto = mk_proto(
    "co.zua",
    ["a"],
    false,
    8,
    [
      @bytecode.ConstVal::Str(@utf8.encode("std.coroutine")), // 0
      @bytecode.ConstVal::Str(@utf8.encode("yield")), // 1
      @bytecode.ConstVal::Num(1.0), // 2
      @bytecode.ConstVal::Num(2.0), // 3
      @bytecode.ConstVal::Num(3.0), // 4
    ],
    [],
    [],
    [
      @bytecode.Op::LoadBuiltin(1, @bytecode.BUILTIN_REQUIRE),
      @bytecode.Op::LoadConst(2, 0),
      @bytecode.Op::Call(1, 1, 1), // std.coroutine
      @bytecode.Op::LoadConst(2, 1),
      @bytecode.Op::GetTable(1, 1, 2), // r1 = yield
      @bytecode.Op::LoadConst(2, 2),
      @bytecode.Op::Add(2, 0, 2), // a + 1
      @bytecode.Op::Call(1, 1, 3), // x = yield(a + 1)
      @bytecode.Op::LoadConst(2, 3),
      @bytecode.Op::Mul(2, 3, 2), // r2 = x * 2
      @bytecode.Op::Call(1, 1, 5), // y = yield(x * 2)
      @bytecode.Op::LoadConst(6, 4),
      @bytecode.Op::Add(6, 5, 6), // y + 3
      @bytecode.Op::Return(6),
    ],
  )
  let co_cl : @vm.ZClosure = {
    id: vm.fresh_id(),
    proto: co_proto,
    upvals: [],
    require_fn: vm.require_fn,
  }
  let co = @vm.ZThread::new(vm.fresh_id(), Some(@vm.Value::Closure(co_cl)))
  match vm.resume_thread(co, [@vm.Value::Num(4.0)], None) {
    Ok(v) => assert_num(v, 5.0)
    Err(e) => fail(@vm.format_value(e))
  }
  assert_true(co.status is @vm.ThreadStatus::Suspended)
  match vm.resume_thread(co, [@vm.Value::Num(10.0)], None) {
    Ok(v) => assert_num(v, 20.0)
    Err(e) => fail(@vm.format_value(e))
  }
  match vm.resume_thread(co, [@vm.Value::Num(7.0)], None) {
    Ok(v) => assert_num(v, 10.0)
    Err(e) => fail(@vm.format_value(e))
  }
  assert_true(co.status is @vm.ThreadStatus::Dead)
  match vm.resume_thread(co, [@vm.Value::Num(99.0)], None) {
    Ok(_) => fail("expected dead coroutine error")
    Err(e) => assert_str(e, "cannot resume dead coroutine")
  }

  // Failed resume MUST leave TBCs open until close_thread(co) is called!
  let bad_proto = mk_proto(
    "bad_co.zua",
    ["ra", "rb"],
    false,
    6,
    [@bytecode.ConstVal::Str(@utf8.encode("failure"))],
    [],
    [],
    [
      @bytecode.Op::MarkClose(0),
      @bytecode.Op::MarkClose(1),
      @bytecode.Op::LoadBuiltin(2, @bytecode.BUILTIN_ERROR),
      @bytecode.Op::LoadConst(3, 0),
      @bytecode.Op::Call(2, 1, 2),
      @bytecode.Op::ReturnNil,
    ],
  )
  let bad_cl : @vm.ZClosure = {
    id: vm.fresh_id(),
    proto: bad_proto,
    upvals: [],
    require_fn: vm.require_fn,
  }
  let bad_co = @vm.ZThread::new(vm.fresh_id(), Some(@vm.Value::Closure(bad_cl)))
  match vm.resume_thread(bad_co, [make_res("a"), make_res("b")], None) {
    Ok(_) => fail("expected coroutine failure")
    Err(e) => assert_str(e, "failure")
  }
  assert_true(bad_co.status is @vm.ThreadStatus::Dead)
  // TBCs must NOT have closed yet!
  assert_eq(events.length(), 0)
  // Now close_thread unwinds them in reverse order with pending_err!
  match vm.close_thread(bad_co) {
    Some(e) => assert_str(e, "failure")
    None => fail("expected close to return pending error")
  }
  assert_eq(events, ["b:failure", "a:failure"])
  // Closing again returns None (clean)
  assert_true(vm.close_thread(bad_co) is None)

  // Test pcall(yield, 42) inside a coroutine!
  let py_proto = mk_proto(
    "py.zua",
    [],
    false,
    6,
    [
      @bytecode.ConstVal::Str(@utf8.encode("std.coroutine")),
      @bytecode.ConstVal::Str(@utf8.encode("yield")),
      @bytecode.ConstVal::Num(42.0),
    ],
    [],
    [],
    [
      @bytecode.Op::LoadBuiltin(0, @bytecode.BUILTIN_REQUIRE),
      @bytecode.Op::LoadConst(1, 0),
      @bytecode.Op::Call(0, 1, 0),
      @bytecode.Op::LoadConst(1, 1),
      @bytecode.Op::GetTable(0, 0, 1), // yield
      @bytecode.Op::LoadBuiltin(1, @bytecode.BUILTIN_PCALL),
      @bytecode.Op::Move(2, 0),
      @bytecode.Op::LoadConst(3, 2),
      @bytecode.Op::Call(1, 2, 1), // r1 = {ok, resumed_val} = pcall(yield, 42)
      @bytecode.Op::Return(1),
    ],
  )
  let py_cl : @vm.ZClosure = {
    id: vm.fresh_id(),
    proto: py_proto,
    upvals: [],
    require_fn: vm.require_fn,
  }
  let py_co = @vm.ZThread::new(vm.fresh_id(), Some(@vm.Value::Closure(py_cl)))
  match vm.resume_thread(py_co, [], None) {
    Ok(v) => assert_num(v, 42.0)
    Err(e) => fail(@vm.format_value(e))
  }
  match
    vm.resume_thread(py_co, [@vm.Value::Str(@utf8.encode("resumed"))], None) {
    Ok(Table(pair)) => {
      assert_bool(pair.raw_get(@vm.Value::Num(0.0)), true)
      assert_str(pair.raw_get(@vm.Value::Num(1.0)), "resumed")
    }
    Ok(v) => fail("expected pair table, got " + @vm.format_value(v))
    Err(e) => fail(@vm.format_value(e))
  }
}

///|
test "require authorization, caching (false/nil), cycle detection, and retry" {
  let mut resolve_calls = 0
  let mut flaky_attempts = 0
  let vm = @vm.VM::new(
    make_test_host(
      [],
      fn(name) {
        resolve_calls = resolve_calls + 1
        match name {
          "std.io" | "std.math" | "std.coroutine" => @vm.ModuleTarget::Std(name)
          "empty" => @vm.ModuleTarget::Authorized("id:empty", () => "")
          "falsy" => @vm.ModuleTarget::Authorized("id:falsy", () => "false")
          "cyc_a" => @vm.ModuleTarget::Authorized("id:cyc_a", () => "cyc_a")
          "cyc_b" => @vm.ModuleTarget::Authorized("id:cyc_b", () => "cyc_b")
          "flaky" => @vm.ModuleTarget::Authorized("id:flaky", () => "flaky")
          _ => @vm.ModuleTarget::Denied("no")
        }
      },
      (id, _src) => {
        match id {
          "id:empty" =>
            mk_proto("empty", [], false, 1, [], [], [], [
              @bytecode.Op::ReturnNil,
            ])
          "id:falsy" =>
            mk_proto(
              "falsy",
              [],
              false,
              2,
              [@bytecode.ConstVal::Bool(false)],
              [],
              [],
              [@bytecode.Op::LoadConst(0, 0), @bytecode.Op::Return(0)],
            )
          "id:cyc_a" =>
            mk_proto(
              "cyc_a",
              [],
              false,
              4,
              [@bytecode.ConstVal::Str(@utf8.encode("cyc_b"))],
              [],
              [],
              [
                @bytecode.Op::LoadBuiltin(0, @bytecode.BUILTIN_REQUIRE),
                @bytecode.Op::LoadConst(1, 0),
                @bytecode.Op::Call(0, 1, 0),
                @bytecode.Op::Return(0),
              ],
            )
          "id:cyc_b" =>
            mk_proto(
              "cyc_b",
              [],
              false,
              4,
              [@bytecode.ConstVal::Str(@utf8.encode("cyc_a"))],
              [],
              [],
              [
                @bytecode.Op::LoadBuiltin(0, @bytecode.BUILTIN_REQUIRE),
                @bytecode.Op::LoadConst(1, 0),
                @bytecode.Op::Call(0, 1, 0),
                @bytecode.Op::Return(0),
              ],
            )
          "id:flaky" => {
            flaky_attempts = flaky_attempts + 1
            if flaky_attempts == 1 {
              mk_proto(
                "flaky",
                [],
                false,
                4,
                [@bytecode.ConstVal::Str(@utf8.encode("first fail"))],
                [],
                [],
                [
                  @bytecode.Op::LoadBuiltin(0, @bytecode.BUILTIN_ERROR),
                  @bytecode.Op::LoadConst(1, 0),
                  @bytecode.Op::Call(0, 1, 0),
                  @bytecode.Op::ReturnNil,
                ],
              )
            } else {
              mk_proto(
                "flaky",
                [],
                false,
                4,
                [@bytecode.ConstVal::Str(@utf8.encode("ok"))],
                [],
                [],
                [@bytecode.Op::LoadConst(0, 0), @bytecode.Op::Return(0)],
              )
            }
          }
          _ => raise @vm.err_str("unknown module")
        }
      },
    ),
  )

  // empty returns Nil
  let e1 = vm.do_require(@vm.Value::Str(@utf8.encode("empty")))
  assert_true(e1 is Nil)
  let e2 = vm.do_require(@vm.Value::Str(@utf8.encode("empty")))
  assert_true(e2 is Nil)
  assert_eq(resolve_calls, 2) // resolve_module called even on cache hit!

  // falsy caches false
  let f1 = vm.do_require(@vm.Value::Str(@utf8.encode("falsy")))
  assert_bool(f1, false)
  let f2 = vm.do_require(@vm.Value::Str(@utf8.encode("falsy")))
  assert_bool(f2, false)

  // denied
  let denied_err = try {
    let _ = vm.do_require(@vm.Value::Str(@utf8.encode("secret")))
    ""
  } catch {
    @vm.ZuaErr(e) => @vm.format_value(e)
  }
  assert_eq(denied_err, "module not authorized: secret")

  // cycle
  let cyc_err = try {
    let _ = vm.do_require(@vm.Value::Str(@utf8.encode("cyc_a")))
    ""
  } catch {
    @vm.ZuaErr(e) => @vm.format_value(e)
  }
  assert_eq(cyc_err, "cyclic import: cyc_a")

  // retry after failure
  let flaky1 = try {
    let _ = vm.do_require(@vm.Value::Str(@utf8.encode("flaky")))
    ""
  } catch {
    @vm.ZuaErr(e) => @vm.format_value(e)
  }
  assert_eq(flaky1, "first fail")
  let flaky2 = vm.do_require(@vm.Value::Str(@utf8.encode("flaky")))
  assert_str(flaky2, "ok")
}

///|
test "format_value, std.io.print, and std.math" {
  let printed : Array[String] = []
  let vm = simple_vm(printed)
  assert_eq(@vm.format_value(@vm.Value::Nil), "nil")
  assert_eq(@vm.format_value(@vm.Value::Bool(true)), "true")
  assert_eq(@vm.format_value(@vm.Value::Bool(false)), "false")
  assert_eq(@vm.format_value(@vm.Value::Num(42.0)), "42")
  assert_eq(@vm.format_value(@vm.Value::Num(1.0)), "1")
  assert_eq(@vm.format_value(@vm.Value::Num(-0.0)), "0")
  assert_eq(
    @vm.format_value(@vm.Value::Num(9007199254740991.0)),
    "9007199254740991",
  )
  assert_eq(
    @vm.format_value(@vm.Value::Num(-9007199254740991.0)),
    "-9007199254740991",
  )
  assert_eq(@vm.format_value(@vm.Value::Num(2.5)), "2.5")
  assert_eq(@vm.format_value(@vm.Value::Num(@double.infinity)), "inf")
  assert_eq(@vm.format_value(@vm.Value::Num(@double.neg_infinity)), "-inf")
  assert_eq(@vm.format_value(@vm.Value::Num(0.0 / 0.0)), "nan")

  let io_tbl = vm.std_libs["std.io"]
  let print_fn = io_tbl.raw_get_str("print")
  let _ = vm.call_sync(
    print_fn,
    [@vm.Value::Num(1.0), @vm.Value::Nil, @vm.Value::Num(2.0)],
    None,
  )
  assert_eq(printed, ["1\tnil\t2"])

  let math_tbl = vm.std_libs["std.math"]
  let floor_fn = math_tbl.raw_get_str("floor")
  assert_num(vm.call_sync(floor_fn, [@vm.Value::Num(3.9)], None), 3.0)
  assert_num(math_tbl.raw_get_str("mininteger"), -9007199254740991.0)
  assert_num(math_tbl.raw_get_str("maxinteger"), 9007199254740991.0)
  assert_true(math_tbl.raw_get_str("type") is Nil)
  assert_true(math_tbl.raw_get_str("tointeger") is Nil)
  let min_fn = math_tbl.raw_get_str("min")
  assert_num(
    vm.call_sync(
      min_fn,
      [@vm.Value::Num(5.0), @vm.Value::Num(2.0), @vm.Value::Num(9.0)],
      None,
    ),
    2.0,
  )
}

///|
test "unary metamethods take 1 operand, comparisons coerce to Bool, and no primitive metatables" {
  let vm = simple_vm([])
  let unary_p = mk_proto(
    "unary.zua",
    ["a"],
    true,
    5,
    [
      @bytecode.ConstVal::Str(@utf8.encode("extra")),
      @bytecode.ConstVal::Num(0.0),
    ],
    [],
    [],
    [
      // r0 = arg0, r1 = rest -> #rest == 0!
      @bytecode.Op::Len(2, 1),
      @bytecode.Op::LoadConst(4, 1), // 0
      @bytecode.Op::Eq(2, 2, 4), // true iff #rest == 0
      @bytecode.Op::LoadConst(3, 0), // "extra"
      @bytecode.Op::JumpIfTrue(2, 6),
      @bytecode.Op::Return(3),
      @bytecode.Op::Return(0),
    ],
  )
  let mt = vm.new_table()
  let u_cl : @vm.ZClosure = {
    id: vm.fresh_id(),
    proto: unary_p,
    upvals: [],
    require_fn: vm.require_fn,
  }
  mt.raw_set_str("__unm", @vm.Value::Closure(u_cl))
  mt.raw_set_str("__bnot", @vm.Value::Closure(u_cl))
  mt.raw_set_str("__len", @vm.Value::Closure(u_cl))
  let o = vm.new_table()
  o.set_metatable(Some(mt))
  assert_true(vm.op_neg(@vm.Value::Table(o)) is Table(_))
  assert_true(vm.op_bnot(@vm.Value::Table(o)) is Table(_))
  assert_true(vm.op_len(@vm.Value::Table(o)) is Table(_))

  // Comparison metamethods coerce truthiness to Bool
  let eq_mt = vm.new_table()
  let yes_fn : @vm.ZNativeFn = {
    id: vm.fresh_id(),
    name: "yes",
    param_names: [@utf8.encode("a"), @utf8.encode("b")],
    has_rest: false,
    func: (_vm, _pos, _tbl) => @vm.Value::Num(0.0), // truthy!
  }
  eq_mt.raw_set_str("__eq", @vm.Value::NativeFn(yes_fn))
  eq_mt.raw_set_str("__lt", @vm.Value::NativeFn(yes_fn))
  eq_mt.raw_set_str("__le", @vm.Value::NativeFn(yes_fn))
  let a = vm.new_table()
  let b = vm.new_table()
  a.set_metatable(Some(eq_mt))
  b.set_metatable(Some(eq_mt))
  assert_true(vm.val_eq(@vm.Value::Table(a), @vm.Value::Table(b)))
  assert_true(vm.val_lt(@vm.Value::Table(a), @vm.Value::Table(b)))
  assert_true(vm.val_le(@vm.Value::Table(a), @vm.Value::Table(b)))

  // "2" == 2 is false
  assert_true(
    !vm.val_eq(@vm.Value::Str(@utf8.encode("2")), @vm.Value::Num(2.0)),
  )

  // Primitive types have no metatables & cannot be indexed
  let idx_err = try {
    let _ = vm.get_table(
      @vm.Value::Str(@utf8.encode("x")),
      @vm.Value::Str(@utf8.encode("upper")),
    )
    false
  } catch {
    @vm.ZuaErr(_) => true
  }
  assert_true(idx_err)
  assert_num(vm.op_len(@vm.Value::Str(@utf8.encode("abc"))), 3.0)
}

///|
test "table ops (push, spread, rest) and numeric for loops" {
  let vm = simple_vm([])
  let p = mk_proto(
    "tbl_for.zua",
    [],
    false,
    12,
    [
      @bytecode.ConstVal::Num(0.0), // 0
      @bytecode.ConstVal::Num(10.0), // 1
      @bytecode.ConstVal::Num(20.0), // 2
      @bytecode.ConstVal::Num(30.0), // 3
      @bytecode.ConstVal::Str(@utf8.encode("k")), // 4
      @bytecode.ConstVal::Str(@utf8.encode("v")), // 5
      @bytecode.ConstVal::KeyList([@utf8.encode("k")]), // 6
      @bytecode.ConstVal::Num(0.5), // 7
      @bytecode.ConstVal::Num(2.5), // 8
      @bytecode.ConstVal::Num(1.0), // 9
    ],
    [],
    [],
    [
      // r0 = {10, ...{[0]: 20, k: "v"}, 30}
      @bytecode.Op::NewTable(0),
      @bytecode.Op::LoadConst(1, 0), // cursor = 0
      @bytecode.Op::LoadConst(2, 1), // 10
      @bytecode.Op::TablePush(0, 1, 2),
      @bytecode.Op::NewTable(3),
      @bytecode.Op::LoadConst(4, 0),
      @bytecode.Op::LoadConst(5, 2),
      @bytecode.Op::RawSet(3, 4, 5), // [0]=20
      @bytecode.Op::LoadConst(4, 4),
      @bytecode.Op::LoadConst(5, 5),
      @bytecode.Op::RawSet(3, 4, 5), // k="v"
      @bytecode.Op::TableSpread(0, 1, 3),
      @bytecode.Op::LoadConst(2, 3), // 30
      @bytecode.Op::TablePush(0, 1, 2),
      // r2 = rest(r0, pos_count=1, consumed=["k"]) -> {20, 30}
      @bytecode.Op::TableRest(2, 0, 1, 6),
      @bytecode.Op::Len(3, 2), // #r2 == 2
      // fractional loop: for x = 0.5, 2.5, 0.5 do count += 1 end -> 4
      @bytecode.Op::LoadConst(4, 7), // idx = 0.5
      @bytecode.Op::LoadConst(5, 8), // stop = 2.5
      @bytecode.Op::LoadConst(6, 7), // step = 0.5
      @bytecode.Op::LoadConst(8, 0), // count = 0
      @bytecode.Op::LoadConst(9, 9), // 1
      @bytecode.Op::ForPrep(4, 24),
      @bytecode.Op::Add(8, 8, 9),
      @bytecode.Op::ForLoop(4, 22),
      @bytecode.Op::Len(5, 0), // #r0 == 3
      @bytecode.Op::NewTable(10),
      @bytecode.Op::LoadConst(11, 0),
      @bytecode.Op::TablePush(10, 11, 3),
      @bytecode.Op::TablePush(10, 11, 8),
      @bytecode.Op::TablePush(10, 11, 5),
      @bytecode.Op::Return(10),
    ],
  )
  match vm.run_proto(p) {
    Ok(Table(res)) => {
      assert_num(res.raw_get(@vm.Value::Num(0.0)), 2.0) // #rest
      assert_num(res.raw_get(@vm.Value::Num(1.0)), 4.0) // fractional loop count
      assert_num(res.raw_get(@vm.Value::Num(2.0)), 3.0) // #r0
    }
    Ok(v) => fail("expected table, got " + @vm.format_value(v))
    Err(e) => fail(e)
  }
}

///|
test "MarkIterClose registers table with __close and ignores plain table" {
  let vm = simple_vm([])
  let closed : Array[String] = []
  let mt = vm.new_table()
  let close_nf : @vm.ZNativeFn = {
    id: vm.fresh_id(),
    name: "iter_close",
    param_names: [@utf8.encode("o"), @utf8.encode("e")],
    has_rest: false,
    func: (_vm, _pos, _tbl) => {
      closed.push("closed")
      @vm.Value::Nil
    },
  }
  mt.raw_set_str("__close", @vm.Value::NativeFn(close_nf))
  let closable = vm.new_table()
  closable.set_metatable(Some(mt))
  let plain = vm.new_table()
  let p = mk_proto("iter_close.zua", ["a", "b"], false, 4, [], [], [], [
    @bytecode.Op::MarkIterClose(0),
    @bytecode.Op::MarkIterClose(1),
    @bytecode.Op::CloseTo(0),
    @bytecode.Op::ReturnNil,
  ])
  let cl : @vm.ZClosure = {
    id: vm.fresh_id(),
    proto: p,
    upvals: [],
    require_fn: vm.require_fn,
  }
  let _ = vm.call_sync(
    @vm.Value::Closure(cl),
    [@vm.Value::Table(closable), @vm.Value::Table(plain)],
    None,
  )
  assert_eq(closed, ["closed"])
}

///|
test "coroutine.wrap closes on error and re-raises" {
  let vm = simple_vm([])
  let closed : Array[String] = []
  let mt = vm.new_table()
  let close_nf : @vm.ZNativeFn = {
    id: vm.fresh_id(),
    name: "wrap_close",
    param_names: [@utf8.encode("o"), @utf8.encode("e")],
    has_rest: false,
    func: (_vm, pos, _tbl) => {
      closed.push(@vm.format_value(pos[1]))
      @vm.Value::Nil
    },
  }
  mt.raw_set_str("__close", @vm.Value::NativeFn(close_nf))
  let h = vm.new_table()
  h.set_metatable(Some(mt))

  let co_tbl = vm.std_libs["std.coroutine"]
  let wrap_fn = co_tbl.raw_get_str("wrap")
  let body_p = mk_proto(
    "wrap.zua",
    ["h"],
    false,
    6,
    [
      @bytecode.ConstVal::Str(@utf8.encode("std.coroutine")),
      @bytecode.ConstVal::Str(@utf8.encode("yield")),
      @bytecode.ConstVal::Str(@utf8.encode("started")),
      @bytecode.ConstVal::Str(@utf8.encode("boom")),
    ],
    [],
    [],
    [
      @bytecode.Op::MarkClose(0),
      @bytecode.Op::LoadBuiltin(1, @bytecode.BUILTIN_REQUIRE),
      @bytecode.Op::LoadConst(2, 0),
      @bytecode.Op::Call(1, 1, 1),
      @bytecode.Op::LoadConst(2, 1),
      @bytecode.Op::GetTable(1, 1, 2),
      @bytecode.Op::LoadConst(2, 2),
      @bytecode.Op::Call(1, 1, 1), // yield("started")
      @bytecode.Op::LoadBuiltin(1, @bytecode.BUILTIN_ERROR),
      @bytecode.Op::LoadConst(2, 3),
      @bytecode.Op::Call(1, 1, 1), // error("boom")
      @bytecode.Op::ReturnNil,
    ],
  )
  let body_cl : @vm.ZClosure = {
    id: vm.fresh_id(),
    proto: body_p,
    upvals: [],
    require_fn: vm.require_fn,
  }
  let wrapped = vm.call_sync(wrap_fn, [@vm.Value::Closure(body_cl)], None)
  assert_str(vm.call_sync(wrapped, [@vm.Value::Table(h)], None), "started")
  assert_eq(closed.length(), 0)
  let err_s = try {
    let _ = vm.call_sync(wrapped, [], None)
    ""
  } catch {
    @vm.ZuaErr(e) => @vm.format_value(e)
  }
  assert_eq(err_s, "boom")
  assert_eq(closed, ["boom"])
}

///|
test "JumpIfNotTable guards tables only" {
  let vm = simple_vm([])
  let p = mk_proto("jnt.zua", ["x"], false, 3, [], [], [], [
    @bytecode.Op::JumpIfNotTable(0, 3),
    @bytecode.Op::LoadBool(1, true),
    @bytecode.Op::Return(1),
    @bytecode.Op::LoadBool(1, false),
    @bytecode.Op::Return(1),
  ])
  let cl : @vm.ZClosure = {
    id: vm.fresh_id(),
    proto: p,
    upvals: [],
    require_fn: vm.require_fn,
  }
  let f = @vm.Value::Closure(cl)
  let dummy_fn : @vm.ZNativeFn = {
    id: vm.fresh_id(),
    name: "noop",
    param_names: [],
    has_rest: false,
    func: (_vm, _pos, _tbl) => @vm.Value::Nil,
  }
  let th = @vm.ZThread::new(vm.fresh_id(), None)
  let non_tables : Array[@vm.Value] = [
    @vm.Value::Nil,
    @vm.Value::Bool(false),
    @vm.Value::Bool(true),
    @vm.Value::Num(0.0),
    @vm.Value::Str(@utf8.encode("hi")),
    f,
    @vm.Value::NativeFn(dummy_fn),
    @vm.Value::Thread(th),
  ]
  for v in non_tables {
    assert_bool(vm.call_sync(f, [v], None), false)
  }
  let tbl = vm.new_table()
  assert_bool(vm.call_sync(f, [@vm.Value::Table(tbl)], None), true)
}
