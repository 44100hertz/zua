///|
fn ident(name : String, line~ : Int32 = 1) -> @ast.Ident {
  { name, line, }
}

///|
fn block(stmts : Array[@ast.Stmt], line~ : Int32 = 1) -> @ast.Block {
  { stmts, line, }
}

///|
fn check_proto_invariants(proto : @bytecode.Proto) -> Unit raise {
  assert_eq(proto.lines.length(), proto.code.length())
  assert_true(proto.code.length() >= 1)
  assert_eq(proto.code[proto.code.length() - 1], @bytecode.Op::ReturnNil)
  for child in proto.protos {
    check_proto_invariants(child)
  }
}

///|
fn compile_expect_err(chunk : @ast.Block, substr : String) -> Unit raise {
  try {
    let _ = @compiler.compile(chunk, "test.zua")
    fail("expected SyntaxError containing: " + substr)
  } catch {
    @diagnostic.SyntaxError(_, msg) => assert_true(msg.contains(substr))
    _ => fail("unexpected error type")
  }
}

///|
fn has_op(code : Array[@bytecode.Op], pred : (@bytecode.Op) -> Bool) -> Bool {
  for op in code {
    if pred(op) {
      return true
    }
  }
  false
}

///|
fn count_op(code : Array[@bytecode.Op], pred : (@bytecode.Op) -> Bool) -> Int32 {
  let mut c = 0
  for op in code {
    if pred(op) {
      c = c + 1
    }
  }
  c
}

///|
test "builtins emit LoadBuiltin and cannot be rebound or assigned" {
  let names = ["require", "error", "type", "tostring", "pcall", "setmetatable"]
  let expected_ids = [
    @bytecode.BUILTIN_REQUIRE,
    @bytecode.BUILTIN_ERROR,
    @bytecode.BUILTIN_TYPE,
    @bytecode.BUILTIN_TOSTRING,
    @bytecode.BUILTIN_PCALL,
    @bytecode.BUILTIN_SETMETATABLE,
  ]
  for i = 0; i < names.length(); i = i + 1 {
    let chunk = block([Return(Some(Name(ident(names[i]))), 1)])
    let proto = @compiler.compile(chunk, "builtins.zua")
    check_proto_invariants(proto)
    assert_true(
      has_op(proto.code, fn(op) {
        match op {
          LoadBuiltin(_, id) => id == expected_ids[i]
          _ => false
        }
      }),
    )
    // Rebinding rejected
    compile_expect_err(
      block([Decl(Const, Name(ident(names[i])), Num(1.0, 1), 1)]),
      "cannot rebind",
    )
    // Assigning rejected
    compile_expect_err(
      block([Assign(Name(ident(names[i])), Num(1.0, 1), 1)]),
      "cannot assign to",
    )
  }
  // Builtin name as table key is allowed
  let tbl_chunk = block([
    Return(Some(Table([Named("type", Num(1.0, 1), 1)], 1)), 1),
  ])
  let proto = @compiler.compile(tbl_chunk, "tbl.zua")
  check_proto_invariants(proto)
}

///|
test "scoping errors: unknown, const assign, duplicates, wildcards" {
  // Unknown name
  compile_expect_err(
    block([Return(Some(Name(ident("missing"))), 3)]),
    "unknown name",
  )
  // Assign to const
  compile_expect_err(
    block([
      Decl(Const, Name(ident("x")), Num(1.0, 1), 1),
      Assign(Name(ident("x")), Num(2.0, 2), 2),
    ]),
    "cannot assign to",
  )
  // Duplicate binding in single destructuring decl
  compile_expect_err(
    block([
      Decl(
        Local,
        Pattern({
          fields: [
            { key: Pos(0), target: Name(ident("a")), default: None, line: 1, },
            { key: Pos(1), target: Name(ident("a")), default: None, line: 1, },
          ],
          rest: None,
          pos_count: 2,
          line: 1,
        }),
        Table([Positional(Num(1.0, 1), 1), Positional(Num(2.0, 1), 1)], 1),
        1,
      ),
    ]),
    "duplicate binding",
  )
  // Reading _ wildcard
  compile_expect_err(
    block([Return(Some(Name(ident("_"))), 1)]),
    "unknown name _",
  )
  // _ as fn param
  compile_expect_err(
    block([
      Return(
        Some(
          Fn({
            params: [{ name: ident("_"), default: None, }],
            rest: None,
            body: block([]),
            line: 1,
          }),
        ),
        1,
      ),
    ]),
    "expected a binding name",
  )
  // _ as rest param
  compile_expect_err(
    block([
      Return(
        Some(
          Fn({ params: [], rest: Some(ident("_")), body: block([]), line: 1, }),
        ),
        1,
      ),
    ]),
    "expected a binding name",
  )
  // const rec _
  compile_expect_err(
    block([
      Decl(
        ConstRec,
        Name(ident("_")),
        Fn({ params: [], rest: None, body: block([]), line: 1, }),
        1,
      ),
    ]),
    "expected a binding name",
  )
  // Multiple _ wildcards allowed in destructuring decl & assign & close
  let ok = @compiler.compile(
    block([
      Decl(
        Local,
        Pattern({
          fields: [
            { key: Pos(0), target: Name(ident("_")), default: None, line: 1, },
            { key: Pos(1), target: Name(ident("_")), default: None, line: 1, },
          ],
          rest: None,
          pos_count: 2,
          line: 1,
        }),
        Table([Positional(Num(1.0, 1), 1), Positional(Num(2.0, 1), 1)], 1),
        1,
      ),
      Assign(
        Pattern({
          fields: [
            { key: Pos(0), target: Name(ident("_")), default: None, line: 2, },
            { key: Pos(1), target: Name(ident("_")), default: None, line: 2, },
          ],
          rest: None,
          pos_count: 2,
          line: 2,
        }),
        Table([Positional(Num(3.0, 2), 2), Positional(Num(4.0, 2), 2)], 2),
        2,
      ),
      Decl(ConstClose, Name(ident("_")), Nil(3), 3),
    ]),
    "wild.zua",
  )
  check_proto_invariants(ok)
}

///|
test "function params, UTF-8 names, defaults, and rest slot" {
  let fn_expr : @ast.Expr = Fn({
    params: [
      { name: ident("x"), default: None, },
      { name: ident("y"), default: Some(Name(ident("x"))), },
    ],
    rest: Some(ident("rest")),
    body: block([
      Assign(Name(ident("x")), Num(9.0, 2), 2),
      Return(
        Some(
          Table(
            [
              Positional(Name(ident("y")), 3),
              Positional(Name(ident("rest")), 3),
            ],
            3,
          ),
        ),
        3,
      ),
    ]),
    line: 1,
  })
  let proto = @compiler.compile(block([Return(Some(fn_expr), 1)]), "params.zua")
  check_proto_invariants(proto)
  let fp = proto.protos[0]
  assert_eq(fp.param_names.length(), 2)
  assert_eq(fp.param_names[0], b"x")
  assert_eq(fp.param_names[1], b"y")
  assert_true(fp.has_rest)
  assert_true(fp.max_regs >= 3)
  assert_true(
    has_op(fp.code, fn(op) {
      match op {
        JumpIfNotNil(1, _) => true
        _ => false
      }
    }),
  )
}

///|
test "upvalues: nested capture, const rec, CloseTo on scope exit" {
  // Multi-level capture: outer local x -> middle (pass-through) -> inner (read & write)
  let inner : @ast.Expr = Fn({
    params: [],
    rest: None,
    body: block([
      Assign(Name(ident("x")), Num(2.0, 3), 3),
      Return(Some(Name(ident("x"))), 3),
    ]),
    line: 3,
  })
  let middle : @ast.Expr = Fn({
    params: [],
    rest: None,
    body: block([Return(Some(inner), 2)]),
    line: 2,
  })
  let chunk = block([
    Control(
      Do(
        None,
        block([
          Decl(Local, Name(ident("x")), Num(1.0, 1), 1),
          Decl(Const, Name(ident("m")), middle, 2),
        ]),
        1,
      ),
    ),
  ])
  let proto = @compiler.compile(chunk, "upval.zua")
  check_proto_invariants(proto)
  // Middle captures x from stack; inner captures x from middle's upvalue 0
  let mp = proto.protos[0]
  let ip = mp.protos[0]
  assert_eq(mp.upvals.length(), 1)
  assert_true(mp.upvals[0].in_stack)
  assert_eq(mp.upvals[0].index, 0)
  assert_eq(ip.upvals.length(), 1)
  assert_true(!ip.upvals[0].in_stack)
  assert_eq(ip.upvals[0].index, 0)
  assert_true(
    has_op(ip.code, fn(op) {
      match op {
        SetUpval(0, _) => true
        _ => false
      }
    }),
  )
  // Enclosing do block emits CloseTo(0)
  assert_true(
    has_op(proto.code, fn(op) {
      match op {
        CloseTo(0) => true
        _ => false
      }
    }),
  )
  // const rec self-capture
  let rec_chunk = block([
    Decl(
      ConstRec,
      Name(ident("f")),
      Fn({
        params: [],
        rest: None,
        body: block([Return(Some(Call(Name(ident("f")), [], 2)), 2)]),
        line: 1,
      }),
      1,
    ),
    Return(Some(Name(ident("f"))), 3),
  ])
  let rp = @compiler.compile(rec_chunk, "rec.zua")
  check_proto_invariants(rp)
  assert_eq(rp.code[0], @bytecode.Op::LoadNil(0, 1))
  assert_eq(rp.code[1], @bytecode.Op::Closure(0, 0))
  assert_eq(rp.protos[0].upvals.length(), 1)
  assert_true(rp.protos[0].upvals[0].in_stack)
  assert_eq(rp.protos[0].upvals[0].index, 0)
  assert_true(
    has_op(rp.protos[0].code, fn(op) {
      match op {
        TailCall(_, 0) => true
        _ => false
      }
    }),
  )
}

///|
test "tail calls: allowed in if branches, suppressed by const close" {
  // Tail call inside => if ... then => f() else => g() end
  let tc_if = block([
    Decl(Const, Name(ident("f")), Nil(1), 1),
    Decl(Const, Name(ident("g")), Nil(1), 1),
    Decl(Const, Name(ident("c")), Bool(true, 1), 1),
    Yield(
      Control(
        If(
          [
            {
              cond: Name(ident("c")),
              body: block([Yield(Call(Name(ident("f")), [], 2), 2)]),
              line: 2,
            },
          ],
          Some(block([Yield(Call(Name(ident("g")), [], 3), 3)])),
          2,
        ),
      ),
      2,
    ),
  ])
  let p1 = @compiler.compile(tc_if, "tc_if.zua")
  check_proto_invariants(p1)
  assert_eq(
    count_op(p1.code, fn(op) {
      match op {
        TailCall(_, 0) => true
        _ => false
      }
    }),
    2,
  )
  // Named tail call
  let tc_named = block([
    Decl(Const, Name(ident("f")), Nil(1), 1),
    Return(Some(Call(Name(ident("f")), [Named("a", Num(1.0, 1), 1)], 1)), 1),
  ])
  let p_named = @compiler.compile(tc_named, "tc_named.zua")
  check_proto_invariants(p_named)
  assert_true(
    has_op(p_named.code, fn(op) {
      match op {
        TailCallNamed(_, _) => true
        _ => false
      }
    }),
  )
  // return (f()) is pure grouping and still tail-calls in single-valued model
  let tc_paren = block([
    Decl(Const, Name(ident("f")), Nil(1), 1),
    Return(Some(Paren(Call(Name(ident("f")), [], 1), 1)), 1),
  ])
  let p2 = @compiler.compile(tc_paren, "paren.zua")
  check_proto_invariants(p2)
  assert_true(
    has_op(p2.code, fn(op) {
      match op {
        TailCall(_, 0) => true
        _ => false
      }
    }),
  )
  // const close disables TailCall and emits Call + Return (VM closes TBCs on Return)
  let no_tc_close = block([
    Decl(Const, Name(ident("f")), Nil(1), 1),
    Decl(ConstClose, Name(ident("h")), Nil(2), 2),
    Return(Some(Call(Name(ident("f")), [], 3)), 3),
  ])
  let p3 = @compiler.compile(no_tc_close, "close_tc.zua")
  check_proto_invariants(p3)
  assert_true(
    !has_op(p3.code, fn(op) {
      match op {
        TailCall(_, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(p3.code, fn(op) {
      match op {
        MarkClose(1) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(p3.code, fn(op) {
      match op {
        Call(_, 0, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(p3.code, fn(op) {
      match op {
        Return(_) => true
        _ => false
      }
    }),
  )
}

///|
test "const close with single-valued do block closes before return" {
  let do_blk = block([
    Decl(
      Const,
      Name(ident("a")),
      Control(
        Do(
          None,
          block([
            Decl(ConstClose, Name(ident("h")), Nil(2), 2),
            Yield(Num(42.0, 3), 3),
          ]),
          1,
        ),
      ),
      1,
    ),
  ])
  let p = @compiler.compile(do_blk, "do_close.zua")
  check_proto_invariants(p)
  let mut close_pc = -1
  let mut mark_pc = -1
  for i = 0; i < p.code.length(); i = i + 1 {
    match p.code[i] {
      MarkClose(_) => if mark_pc == -1 { mark_pc = i }
      CloseTo(_) => if close_pc == -1 { close_pc = i }
      _ => ()
    }
  }
  assert_true(mark_pc >= 0 && close_pc > mark_pc)
}

///|
test "repeat-until: close order and continue-over-local rejection" {
  // Valid repeat with const close: test_reg < body_base, CloseTo AFTER test before JumpIfFalse
  let ok_repeat = block([
    Control(
      Repeat(
        None,
        block([Decl(ConstClose, Name(ident("h")), Nil(2), 2)]),
        Name(ident("h")),
        1,
      ),
    ),
  ])
  let p = @compiler.compile(ok_repeat, "repeat.zua")
  check_proto_invariants(p)
  let mut close_pc = -1
  let mut jif_pc = -1
  let mut mark_reg = -1
  let mut jif_reg = -1
  for i = 0; i < p.code.length(); i = i + 1 {
    match p.code[i] {
      MarkClose(r) => mark_reg = r
      CloseTo(r) => {
        assert_eq(r, mark_reg)
        close_pc = i
      }
      JumpIfFalse(r, _) => {
        jif_reg = r
        jif_pc = i
      }
      _ => ()
    }
  }
  assert_true(jif_reg < mark_reg)
  assert_true(close_pc >= 0 && jif_pc == close_pc + 1)

  // Invalid: continue jumps over local x referenced in until test
  let bad_repeat = block([
    Control(
      Repeat(
        None,
        block([
          Control(
            If(
              [
                {
                  cond: Bool(true, 2),
                  body: block([Continue(None, 2)]),
                  line: 2,
                },
              ],
              None,
              2,
            ),
          ),
          Decl(Const, Name(ident("x")), Bool(true, 3), 3),
        ]),
        Name(ident("x")),
        1,
      ),
    ),
  ])
  compile_expect_err(bad_repeat, "continue jumps over local x")

  // Invalid: continue jumps over shadowing local x referenced in until test
  let bad_shadow = block([
    Control(
      Repeat(
        None,
        block([
          Decl(Const, Name(ident("x")), Bool(false, 2), 2),
          Control(
            If(
              [
                {
                  cond: Bool(true, 3),
                  body: block([Continue(None, 3)]),
                  line: 3,
                },
              ],
              None,
              3,
            ),
          ),
          Decl(Const, Name(ident("x")), Bool(true, 4), 4),
        ]),
        Name(ident("x")),
        1,
      ),
    ),
  ])
  compile_expect_err(bad_shadow, "continue jumps over local x")

  // Invalid: continue jumps over local x referenced inside a closure in until test
  let bad_closure = block([
    Control(
      Repeat(
        None,
        block([
          Control(
            If(
              [
                {
                  cond: Bool(true, 2),
                  body: block([Continue(None, 2)]),
                  line: 2,
                },
              ],
              None,
              2,
            ),
          ),
          Decl(Const, Name(ident("x")), Bool(true, 3), 3),
        ]),
        Call(
          Fn({
            params: [],
            rest: None,
            body: block([Return(Some(Name(ident("x"))), 4)]),
            line: 4,
          }),
          [],
          4,
        ),
        1,
      ),
    ),
  ])
  compile_expect_err(bad_closure, "continue jumps over local x")

  // Valid: continue jumps over y, while until test only references x declared before continue
  let ok_cont = block([
    Control(
      Repeat(
        None,
        block([
          Decl(Const, Name(ident("x")), Bool(true, 2), 2),
          Control(
            If(
              [
                {
                  cond: Bool(true, 3),
                  body: block([Continue(None, 3)]),
                  line: 3,
                },
              ],
              None,
              3,
            ),
          ),
          Decl(Const, Name(ident("y")), Bool(false, 4), 4),
        ]),
        Name(ident("x")),
        1,
      ),
    ),
  ])
  let ok_p = @compiler.compile(ok_cont, "repeat_ok.zua")
  check_proto_invariants(ok_p)
}

///|
test "numeric for and generic for loops" {
  // Numeric for capturing loop var emits CloseTo(b + 3) and ForLoop(b, body_pc)
  let fn_cap : @ast.Expr = Fn({
    params: [],
    rest: None,
    body: block([Return(Some(Name(ident("i"))), 2)]),
    line: 2,
  })
  let for_num = block([
    Control(
      ForNum(
        None,
        ident("i"),
        Num(0.0, 1),
        Num(5.0, 1),
        None,
        block([
          Decl(Const, Name(ident("f")), fn_cap, 2),
          Control(
            If(
              [
                {
                  cond: Bool(false, 3),
                  body: block([Break(None, None, 3)]),
                  line: 3,
                },
              ],
              None,
              3,
            ),
          ),
        ]),
        1,
      ),
    ),
  ])
  let p = @compiler.compile(for_num, "fornum.zua")
  check_proto_invariants(p)
  assert_true(
    has_op(p.code, fn(op) {
      match op {
        ForPrep(0, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(p.code, fn(op) {
      match op {
        ForLoop(0, _) => true
        _ => false
      }
    }),
  )
  // Both break and again_pc emit CloseTo(3)
  assert_eq(
    count_op(p.code, fn(op) {
      match op {
        CloseTo(3) => true
        _ => false
      }
    }),
    2,
  )

  // Generic for: single iterator reg, MarkIterClose, Call, JumpIfNil, CloseTo(iter_reg) on normal exit and break
  let for_in = block([
    Decl(Const, Name(ident("iter")), Nil(1), 1),
    Control(
      ForIn(
        None,
        Pattern({
          fields: [
            { key: Pos(0), target: Name(ident("k")), default: None, line: 2, },
            { key: Pos(1), target: Name(ident("v")), default: None, line: 2, },
          ],
          rest: None,
          pos_count: 2,
          line: 2,
        }),
        Name(ident("iter")),
        block([
          Control(
            If(
              [
                {
                  cond: Bool(false, 3),
                  body: block([Break(None, None, 3)]),
                  line: 3,
                },
              ],
              None,
              3,
            ),
          ),
        ]),
        2,
      ),
    ),
  ])
  let gp = @compiler.compile(for_in, "forin.zua")
  check_proto_invariants(gp)
  assert_true(
    has_op(gp.code, fn(op) {
      match op {
        MarkIterClose(1) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(gp.code, fn(op) {
      match op {
        Call(_, 0, _) => true
        _ => false
      }
    }),
  )
  // CloseTo(1) emitted for break AND normal exit
  assert_eq(
    count_op(gp.code, fn(op) {
      match op {
        CloseTo(1) => true
        _ => false
      }
    }),
    2,
  )
  // Duplicate generic for pattern targets rejected
  compile_expect_err(
    block([
      Decl(Const, Name(ident("iter")), Nil(1), 1),
      Control(
        ForIn(
          None,
          Pattern({
            fields: [
              { key: Pos(0), target: Name(ident("k")), default: None, line: 2, },
              { key: Pos(1), target: Name(ident("k")), default: None, line: 2, },
            ],
            rest: None,
            pos_count: 2,
            line: 2,
          }),
          Name(ident("iter")),
          block([]),
          2,
        ),
      ),
    ]),
    "duplicate binding",
  )
}

///|
test "labels: nested duplicate, sequential reuse, continue on do, cross-fn" {
  // Nested duplicate rejected
  compile_expect_err(
    block([
      Control(Do(Some("L"), block([Control(Do(Some("L"), block([]), 2))]), 1)),
    ]),
    "duplicate label",
  )
  // Sequential reuse allowed
  let seq = @compiler.compile(
    block([
      Control(Do(Some("L"), block([]), 1)),
      Control(Do(Some("L"), block([]), 2)),
    ]),
    "seq.zua",
  )
  check_proto_invariants(seq)
  // continue targeting do rejected
  compile_expect_err(
    block([Control(Do(Some("D"), block([Continue(Some("D"), 2)]), 1))]),
    "continue requires a loop",
  )
  // Unknown label rejected
  compile_expect_err(
    block([Break(Some("nope"), None, 1)]),
    "no target for break",
  )
  // Jump across fn boundary rejected
  compile_expect_err(
    block([
      Control(
        While(
          Some("W"),
          Bool(true, 1),
          block([
            Decl(
              Const,
              Name(ident("f")),
              Fn({
                params: [],
                rest: None,
                body: block([Break(Some("W"), None, 2)]),
                line: 2,
              }),
              2,
            ),
          ]),
          1,
        ),
      ),
    ]),
    "no target for break",
  )
}

///|
test "tables, assignments, duplicate destinations, TableRest, update, short-circuit" {
  // Table literal with Named, Computed, Spread, and trailing Call (single TablePush)
  let t1 = block([
    Decl(Const, Name(ident("f")), Nil(1), 1),
    Return(
      Some(
        Table(
          [
            Named("k", Num(1.0, 2), 2),
            Computed(Num(2.0, 2), Num(3.0, 2), 2),
            Spread(Table([], 2), 2),
            Positional(Call(Name(ident("f")), [], 2), 2),
          ],
          2,
        ),
      ),
      2,
    ),
  ])
  let p1 = @compiler.compile(t1, "tbl.zua")
  check_proto_invariants(p1)
  assert_true(
    has_op(p1.code, fn(op) {
      match op {
        RawSet(_, _, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(p1.code, fn(op) {
      match op {
        TableSpread(_, _, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(p1.code, fn(op) {
      match op {
        TablePush(_, _, _) => true
        _ => false
      }
    }),
  )

  // Duplicate destinations inside pattern: {:x, y: x} | {a.k, a.k}
  compile_expect_err(
    block([
      Decl(Local, Name(ident("x")), Num(1.0, 1), 1),
      Assign(
        Pattern({
          fields: [
            {
              key: Named("x"),
              target: Name(ident("x")),
              default: None,
              line: 2,
            },
            {
              key: Named("y"),
              target: Name(ident("x")),
              default: None,
              line: 2,
            },
          ],
          rest: None,
          pos_count: 0,
          line: 2,
        }),
        Table([], 2),
        2,
      ),
    ]),
    "duplicate destination",
  )
  compile_expect_err(
    block([
      Decl(Local, Name(ident("a")), Table([], 1), 1),
      Assign(
        Pattern({
          fields: [
            {
              key: Pos(0),
              target: Index(Name(ident("a")), Str(b"k", 2), 2),
              default: None,
              line: 2,
            },
            {
              key: Pos(1),
              target: Index(Name(ident("a")), Str(b"k", 2), 2),
              default: None,
              line: 2,
            },
          ],
          rest: None,
          pos_count: 2,
          line: 2,
        }),
        Table([], 2),
        2,
      ),
    ]),
    "duplicate destination",
  )
  // {a[0], a["0"]} allowed (different literal types)
  let ok_idx = @compiler.compile(
    block([
      Decl(Local, Name(ident("a")), Table([], 1), 1),
      Assign(
        Pattern({
          fields: [
            {
              key: Pos(0),
              target: Index(Name(ident("a")), Num(0.0, 2), 2),
              default: None,
              line: 2,
            },
            {
              key: Pos(1),
              target: Index(Name(ident("a")), Str(b"0", 2), 2),
              default: None,
              line: 2,
            },
          ],
          rest: None,
          pos_count: 2,
          line: 2,
        }),
        Table([Positional(Num(1.0, 2), 2), Positional(Num(2.0, 2), 2)], 2),
        2,
      ),
    ]),
    "idx_ok.zua",
  )
  check_proto_invariants(ok_idx)

  // {a[0.0], a[-0.0]} rejected (same normalized static key)
  compile_expect_err(
    block([
      Decl(Local, Name(ident("a")), Table([], 1), 1),
      Assign(
        Pattern({
          fields: [
            {
              key: Pos(0),
              target: Index(Name(ident("a")), Num(0.0, 2), 2),
              default: None,
              line: 2,
            },
            {
              key: Pos(1),
              target: Index(Name(ident("a")), Num(-0.0, 2), 2),
              default: None,
              line: 2,
            },
          ],
          rest: None,
          pos_count: 2,
          line: 2,
        }),
        Table([], 2),
        2,
      ),
    ]),
    "duplicate destination",
  )

  // R->L write order in destructuring assign: {a, b} = {1, 2} writes b (reg 1) before a (reg 0)
  let rev_assign = @compiler.compile(
    block([
      Decl(Local, Name(ident("a")), Num(0.0, 1), 1),
      Decl(Local, Name(ident("b")), Num(0.0, 1), 1),
      Assign(
        Pattern({
          fields: [
            { key: Pos(0), target: Name(ident("a")), default: None, line: 2, },
            { key: Pos(1), target: Name(ident("b")), default: None, line: 2, },
          ],
          rest: None,
          pos_count: 2,
          line: 2,
        }),
        Table([Positional(Num(1.0, 2), 2), Positional(Num(2.0, 2), 2)], 2),
        2,
      ),
    ]),
    "rev.zua",
  )
  check_proto_invariants(rev_assign)
  let mut move_a = -1
  let mut move_b = -1
  for i = 0; i < rev_assign.code.length(); i = i + 1 {
    match rev_assign.code[i] {
      Move(0, _) => move_a = i
      Move(1, _) => move_b = i
      _ => ()
    }
  }
  assert_true(move_b >= 0 && move_a > move_b)

  // TableRest records consumed named keys (including _)
  let rest_decl = @compiler.compile(
    block([
      Decl(Const, Name(ident("t")), Table([], 1), 1),
      Decl(
        Const,
        Pattern({
          fields: [
            { key: Pos(0), target: Name(ident("p0")), default: None, line: 2, },
            {
              key: Named("foo"),
              target: Name(ident("_")),
              default: None,
              line: 2,
            },
            {
              key: Named("bar"),
              target: Name(ident("b")),
              default: None,
              line: 2,
            },
          ],
          rest: Some(Name(ident("rest"))),
          pos_count: 1,
          line: 2,
        }),
        Name(ident("t")),
        2,
      ),
    ]),
    "rest.zua",
  )
  check_proto_invariants(rest_decl)
  let mut found_keylist = false
  for op in rest_decl.code {
    match op {
      TableRest(_, _, 1, kidx) =>
        match rest_decl.consts[kidx] {
          KeyList(keys) => {
            assert_eq(keys.length(), 2)
            assert_eq(keys[0], b"foo")
            assert_eq(keys[1], b"bar")
            found_keylist = true
          }
          _ => fail("expected KeyList constant")
        }
      _ => ()
    }
  }
  assert_true(found_keylist)

  // Compound update a[k] += 1: 1 GetTable, 1 Add, 1 SetTable
  let upd = @compiler.compile(
    block([
      Decl(Local, Name(ident("a")), Table([], 1), 1),
      Decl(Local, Name(ident("k")), Num(0.0, 1), 1),
      Update(Index(Name(ident("a")), Name(ident("k")), 2), Add, Num(1.0, 2), 2),
    ]),
    "upd.zua",
  )
  check_proto_invariants(upd)
  assert_eq(
    count_op(upd.code, fn(op) {
      match op {
        GetTable(_, _, _) => true
        _ => false
      }
    }),
    1,
  )
  assert_eq(
    count_op(upd.code, fn(op) {
      match op {
        Add(_, _, _) => true
        _ => false
      }
    }),
    1,
  )
  assert_eq(
    count_op(upd.code, fn(op) {
      match op {
        SetTable(_, _, _) => true
        _ => false
      }
    }),
    1,
  )

  // Short-circuit and / or
  let sc = @compiler.compile(
    block([
      Decl(Const, Name(ident("a")), Bool(true, 1), 1),
      Decl(Const, Name(ident("b")), Bool(false, 1), 1),
      Return(
        Some(
          Table(
            [
              Positional(Binary(And, Name(ident("a")), Name(ident("b")), 2), 2),
              Positional(Binary(Or, Name(ident("a")), Name(ident("b")), 2), 2),
            ],
            2,
          ),
        ),
        2,
      ),
    ]),
    "sc.zua",
  )
  check_proto_invariants(sc)
  assert_true(
    has_op(sc.code, fn(op) {
      match op {
        JumpIfFalse(_, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(sc.code, fn(op) {
      match op {
        JumpIfTrue(_, _) => true
        _ => false
      }
    }),
  )
}

///|
test "conditional indexing emits JumpIfNotTable, OptCall, and tail calls" {
  // return a?.b.c emits 1 JumpIfNotTable and 2 GetTable
  let p1 = @compiler.compile(
    block([
      Decl(Const, Name(ident("a")), Nil(1), 1),
      Return(
        Some(
          OptChain(
            Name(ident("a")),
            [OptIndex(Str(b"b", 2), 2), Index(Str(b"c", 2), 2)],
            2,
          ),
        ),
        2,
      ),
    ]),
    "opt_idx.zua",
  )
  check_proto_invariants(p1)
  assert_eq(
    count_op(p1.code, fn(op) {
      match op {
        JumpIfNotTable(_, _) => true
        _ => false
      }
    }),
    1,
  )
  assert_eq(
    count_op(p1.code, fn(op) {
      match op {
        GetTable(_, _, _) => true
        _ => false
      }
    }),
    2,
  )

  // a?.f(x) as OptCall statement emits JumpIfNotTable + Call (no TailCall)
  let p2 = @compiler.compile(
    block([
      Decl(Const, Name(ident("a")), Nil(1), 1),
      Decl(Const, Name(ident("x")), Num(1.0, 1), 1),
      OptCall(
        Name(ident("a")),
        [OptIndex(Str(b"f", 2), 2), Call([Positional(Name(ident("x")), 2)], 2)],
        2,
      ),
    ]),
    "opt_stmt.zua",
  )
  check_proto_invariants(p2)
  assert_eq(
    count_op(p2.code, fn(op) {
      match op {
        JumpIfNotTable(_, _) => true
        _ => false
      }
    }),
    1,
  )
  assert_true(
    has_op(p2.code, fn(op) {
      match op {
        Call(_, 1, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    !has_op(p2.code, fn(op) {
      match op {
        TailCall(_, _) => true
        _ => false
      }
    }),
  )

  // return a?.f(x) emits JumpIfNotTable + TailCall + ReturnNil
  let p3 = @compiler.compile(
    block([
      Decl(Const, Name(ident("a")), Nil(1), 1),
      Decl(Const, Name(ident("x")), Num(1.0, 1), 1),
      Return(
        Some(
          OptChain(
            Name(ident("a")),
            [
              OptIndex(Str(b"f", 2), 2),
              Call([Positional(Name(ident("x")), 2)], 2),
            ],
            2,
          ),
        ),
        2,
      ),
    ]),
    "opt_tail.zua",
  )
  check_proto_invariants(p3)
  assert_true(
    has_op(p3.code, fn(op) {
      match op {
        JumpIfNotTable(_, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(p3.code, fn(op) {
      match op {
        TailCall(_, 1) => true
        _ => false
      }
    }),
  )

  // return a?.f(k: 1) emits TailCallNamed
  let p4 = @compiler.compile(
    block([
      Decl(Const, Name(ident("a")), Nil(1), 1),
      Return(
        Some(
          OptChain(
            Name(ident("a")),
            [OptIndex(Str(b"f", 2), 2), Call([Named("k", Num(1.0, 2), 2)], 2)],
            2,
          ),
        ),
        2,
      ),
    ]),
    "opt_tail_named.zua",
  )
  check_proto_invariants(p4)
  assert_true(
    has_op(p4.code, fn(op) {
      match op {
        TailCallNamed(_, _) => true
        _ => false
      }
    }),
  )

  // const close suppresses TailCall for return a?.f()
  let p5 = @compiler.compile(
    block([
      Decl(Const, Name(ident("a")), Nil(1), 1),
      Decl(ConstClose, Name(ident("h")), Nil(2), 2),
      Return(
        Some(
          OptChain(
            Name(ident("a")),
            [OptIndex(Str(b"f", 3), 3), Call([], 3)],
            3,
          ),
        ),
        3,
      ),
    ]),
    "opt_close.zua",
  )
  check_proto_invariants(p5)
  assert_true(
    !has_op(p5.code, fn(op) {
      match op {
        TailCall(_, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(p5.code, fn(op) {
      match op {
        Call(_, 0, _) => true
        _ => false
      }
    }),
  )
  assert_true(
    has_op(p5.code, fn(op) {
      match op {
        Return(_) => true
        _ => false
      }
    }),
  )
}
