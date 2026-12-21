///|
fn tok(kind : @token.TokenKind, line~ : Int32 = 1) -> @token.Token {
  { kind, line, }
}

///|
fn nm(name : String, line~ : Int32 = 1) -> @token.Token {
  tok(@token.TokenKind::Name(name), line~)
}

///|
fn nv(v : Double, line~ : Int32 = 1) -> @token.Token {
  tok(@token.TokenKind::Num(v), line~)
}

///|
fn sv(s : String, line~ : Int32 = 1) -> @token.Token {
  tok(@token.TokenKind::Str(@utf8.encode(s)), line~)
}

///|
fn expect_err(tokens : Array[@token.Token]) -> String {
  try {
    let _ = @parser.parse(tokens)
    abort("expected ParseError, but parsing succeeded")
  } catch {
    @ast.ParseError::ParseError(_, msg) => msg
  }
}

///|
test "empty chunk and literals" {
  let empty = @parser.parse([tok(Eof)])
  assert_eq(empty.stmts.length(), 0)

  let b = @parser.parse([tok(Return), nv(42.0), tok(Semi), tok(Eof)])
  assert_eq(b.stmts.length(), 1)
  match b.stmts[0] {
    Return(Some(Num(42.0, 1)), 1) => ()
    _ => abort("expected Return 42")
  }

  let lits : Array[(@token.Token, @ast.Expr)] = [
    (tok(Nil), @ast.Expr::Nil(1)),
    (tok(True), @ast.Expr::Bool(true, 1)),
    (tok(False), @ast.Expr::Bool(false, 1)),
    (nv(42.0), @ast.Expr::Num(42.0, 1)),
    (nv(3.5), @ast.Expr::Num(3.5, 1)),
    (sv("hi"), @ast.Expr::Str(@utf8.encode("hi"), 1)),
  ]
  for pair in lits {
    let (lit_tok, expected_expr) = pair
    let blk = @parser.parse([tok(Return), lit_tok, tok(Eof)])
    match blk.stmts[0] {
      Return(Some(e), 1) => assert_eq(e, expected_expr)
      _ => abort("expected Return")
    }
  }

  let bare = @parser.parse([tok(Return), tok(Eof)])
  match bare.stmts[0] {
    Return(None, 1) => ()
    _ => abort("expected bare Return")
  }
}

///|
test "binary precedence and associativity" {
  // return a or b and c == d | e ~ f & g << h .. i .. j + k * l ^ m ^ n
  let b = @parser.parse([
    tok(Return),
    nm("a"),
    tok(Or),
    nm("b"),
    tok(And),
    nm("c"),
    tok(EqEq),
    nm("d"),
    tok(Pipe),
    nm("e"),
    tok(Tilde),
    nm("f"),
    tok(Amp),
    nm("g"),
    tok(LtLt),
    nm("h"),
    tok(DotDot),
    nm("i"),
    tok(DotDot),
    nm("j"),
    tok(Plus),
    nm("k"),
    tok(Star),
    nm("l"),
    tok(Caret),
    nm("m"),
    tok(Caret),
    nm("n"),
    tok(Eof),
  ])
  let expr = match b.stmts[0] {
    Return(Some(e), _) => e
    _ => abort("expected single return expr")
  }
  fn n(s : String) -> @ast.Expr {
    @ast.Expr::Name({ name: s, line: 1, })
  }
  fn bin(op : @ast.BinOp, l : @ast.Expr, r : @ast.Expr) -> @ast.Expr {
    @ast.Expr::Binary(op, l, r, 1)
  }
  let pow = bin(Pow, n("l"), bin(Pow, n("m"), n("n")))
  let mul = bin(Mul, n("k"), pow)
  let add = bin(Add, n("j"), mul)
  let cat = bin(Concat, n("h"), bin(Concat, n("i"), add))
  let shl = bin(Shl, n("g"), cat)
  let band = bin(BAnd, n("f"), shl)
  let bxor = bin(BXor, n("e"), band)
  let bor = bin(BOr, n("d"), bxor)
  let eq = bin(Eq, n("c"), bor)
  let land = bin(And, n("b"), eq)
  let expected = bin(Or, n("a"), land)
  assert_eq(expr, expected)
}

///|
test "unary operators and power precedence" {
  // return {-x ^ 2, 2 ^ -3, not a and b, #t + 1, ~x & y}
  let b = @parser.parse([
    tok(Return),
    tok(LBrace),
    tok(Minus),
    nm("x"),
    tok(Caret),
    nv(2.0),
    tok(Comma),
    nv(2.0),
    tok(Caret),
    tok(Minus),
    nv(3.0),
    tok(Comma),
    tok(Not),
    nm("a"),
    tok(And),
    nm("b"),
    tok(Comma),
    tok(Hash),
    nm("t"),
    tok(Plus),
    nv(1.0),
    tok(Comma),
    tok(Tilde),
    nm("x"),
    tok(Amp),
    nm("y"),
    tok(RBrace),
    tok(Eof),
  ])
  match b.stmts[0] {
    Return(
      Some(
        Table(
          [
            Positional(e0, _),
            Positional(e1, _),
            Positional(e2, _),
            Positional(e3, _),
            Positional(e4, _),
          ],
          _,
        ),
      ),
      _,
    ) => {
      // -x ^ 2 == -(x ^ 2)
      assert_eq(
        e0,
        @ast.Expr::Unary(
          Neg,
          @ast.Expr::Binary(
            Pow,
            @ast.Expr::Name({ name: "x", line: 1, }),
            @ast.Expr::Num(2.0, 1),
            1,
          ),
          1,
        ),
      )
      // 2 ^ -3 == 2 ^ (-3)
      assert_eq(
        e1,
        @ast.Expr::Binary(
          Pow,
          @ast.Expr::Num(2.0, 1),
          @ast.Expr::Unary(Neg, @ast.Expr::Num(3.0, 1), 1),
          1,
        ),
      )
      // not a and b == (not a) and b
      assert_eq(
        e2,
        @ast.Expr::Binary(
          And,
          @ast.Expr::Unary(Not, @ast.Expr::Name({ name: "a", line: 1, }), 1),
          @ast.Expr::Name({ name: "b", line: 1, }),
          1,
        ),
      )
      // #t + 1 == (#t) + 1
      assert_eq(
        e3,
        @ast.Expr::Binary(
          Add,
          @ast.Expr::Unary(Len, @ast.Expr::Name({ name: "t", line: 1, }), 1),
          @ast.Expr::Num(1.0, 1),
          1,
        ),
      )
      // ~x & y == (~x) & y
      assert_eq(
        e4,
        @ast.Expr::Binary(
          BAnd,
          @ast.Expr::Unary(BNot, @ast.Expr::Name({ name: "x", line: 1, }), 1),
          @ast.Expr::Name({ name: "y", line: 1, }),
          1,
        ),
      )
    }
    _ => abort("expected Return with table of 5 exprs")
  }
}

///|
test "remaining binary operators" {
  // return {a != b, a < b, a <= b, a > b, a >= b, a >> b, a - b, a / b, a // b, a % b}
  let b = @parser.parse([
    tok(Return),
    tok(LBrace),
    nm("a"),
    tok(BangEq),
    nm("b"),
    tok(Comma),
    nm("a"),
    tok(Lt),
    nm("b"),
    tok(Comma),
    nm("a"),
    tok(LtEq),
    nm("b"),
    tok(Comma),
    nm("a"),
    tok(Gt),
    nm("b"),
    tok(Comma),
    nm("a"),
    tok(GtEq),
    nm("b"),
    tok(Comma),
    nm("a"),
    tok(GtGt),
    nm("b"),
    tok(Comma),
    nm("a"),
    tok(Minus),
    nm("b"),
    tok(Comma),
    nm("a"),
    tok(Slash),
    nm("b"),
    tok(Comma),
    nm("a"),
    tok(SlashSlash),
    nm("b"),
    tok(Comma),
    nm("a"),
    tok(Percent),
    nm("b"),
    tok(RBrace),
    tok(Eof),
  ])
  match b.stmts[0] {
    Return(Some(Table(vs, _)), _) => {
      assert_eq(vs.length(), 10)
      let ops : Array[@ast.BinOp] = [
        Ne,
        Lt,
        Le,
        Gt,
        Ge,
        Shr,
        Sub,
        Div,
        IDiv,
        Mod,
      ]
      for i = 0; i < ops.length(); i = i + 1 {
        match vs[i] {
          Positional(Binary(op, _, _, _), _) => assert_eq(op, ops[i])
          _ => abort("expected Positional Binary")
        }
      }
    }
    _ => abort("expected Return Table")
  }
}

///|
test "tables, args, paren preservation, dot index utf8" {
  // return {[0]: 9, :tag, name: f(), ...t, (g()), a.b,}
  let b = @parser.parse([
    tok(Return),
    tok(LBrace),
    tok(LBracket),
    nv(0.0),
    tok(RBracket),
    tok(Colon),
    nv(9.0),
    tok(Comma),
    tok(Colon),
    nm("tag"),
    tok(Comma),
    nm("name"),
    tok(Colon),
    nm("f"),
    tok(LParen),
    tok(RParen),
    tok(Comma),
    tok(DotDotDot),
    nm("t"),
    tok(Comma),
    tok(LParen),
    nm("g"),
    tok(LParen),
    tok(RParen),
    tok(RParen),
    tok(Comma),
    nm("a"),
    tok(Dot),
    nm("b"),
    tok(Comma),
    tok(RBrace),
    tok(Eof),
  ])
  match b.stmts[0] {
    Return(Some(Table(fields, _)), _) => {
      assert_eq(fields.length(), 6)
      assert_eq(
        fields[0],
        @ast.Field::Computed(@ast.Expr::Num(0.0, 1), @ast.Expr::Num(9.0, 1), 1),
      )
      assert_eq(
        fields[1],
        @ast.Field::Named("tag", @ast.Expr::Name({ name: "tag", line: 1, }), 1),
      )
      assert_eq(
        fields[2],
        @ast.Field::Named(
          "name",
          @ast.Expr::Call(@ast.Expr::Name({ name: "f", line: 1, }), [], 1),
          1,
        ),
      )
      assert_eq(
        fields[3],
        @ast.Field::Spread(@ast.Expr::Name({ name: "t", line: 1, }), 1),
      )
      assert_eq(
        fields[4],
        @ast.Field::Positional(
          @ast.Expr::Paren(
            @ast.Expr::Call(@ast.Expr::Name({ name: "g", line: 1, }), [], 1),
            1,
          ),
          1,
        ),
      )
      assert_eq(
        fields[5],
        @ast.Field::Positional(
          @ast.Expr::Index(
            @ast.Expr::Name({ name: "a", line: 1, }),
            @ast.Expr::Str(@utf8.encode("b"), 1),
            1,
          ),
          1,
        ),
      )
    }
    _ => abort("expected Table")
  }
}

///|
test "declarations and contextual modifiers" {
  // const rec sum = fn(n, acc = 0, ...rest,) => acc end
  // const close h = res
  // const rec = 1
  // const close = api.close
  // local a = 1
  let b = @parser.parse([
    tok(Const, line=1),
    nm("rec", line=1),
    nm("sum", line=1),
    tok(Assign, line=1),
    tok(Fn, line=1),
    tok(LParen, line=1),
    nm("n", line=1),
    tok(Comma, line=1),
    nm("acc", line=1),
    tok(Assign, line=1),
    nv(0.0, line=1),
    tok(Comma, line=1),
    tok(DotDotDot, line=1),
    nm("rest", line=1),
    tok(Comma, line=1),
    tok(RParen, line=1),
    tok(FatArrow, line=1),
    nm("acc", line=1),
    tok(End, line=1),
    tok(Const, line=2),
    nm("close", line=2),
    nm("h", line=2),
    tok(Assign, line=2),
    nm("res", line=2),
    tok(Const, line=3),
    nm("rec", line=3),
    tok(Assign, line=3),
    nv(1.0, line=3),
    tok(Const, line=4),
    nm("close", line=4),
    tok(Assign, line=4),
    nm("api", line=4),
    tok(Dot, line=4),
    nm("close", line=4),
    tok(Local, line=5),
    nm("a", line=5),
    tok(Assign, line=5),
    nv(1.0, line=5),
    tok(Eof, line=5),
  ])
  assert_eq(b.stmts.length(), 5)
  match b.stmts[0] {
    Decl(ConstRec, Name(id), Fn(f), 1) => {
      assert_eq(id.name, "sum")
      assert_eq(f.params.length(), 2)
      assert_eq(f.params[0].name.name, "n")
      assert_eq(f.params[0].default, None)
      assert_eq(f.params[1].name.name, "acc")
      assert_eq(f.params[1].default, Some(@ast.Expr::Num(0.0, 1)))
      assert_eq(f.rest, Some({ name: "rest", line: 1, }))
      match f.body.stmts {
        [Yield(Name(y), 1)] => assert_eq(y.name, "acc")
        _ => abort("expected Yield acc")
      }
    }
    _ => abort("expected ConstRec")
  }
  match b.stmts[1] {
    Decl(ConstClose, Name(id), Name(v), 2) => {
      assert_eq(id.name, "h")
      assert_eq(v.name, "res")
    }
    _ => abort("expected ConstClose")
  }
  match b.stmts[2] {
    Decl(Const, Name(id), Num(1.0, 3), 3) => assert_eq(id.name, "rec")
    _ => abort("expected ordinary Const rec")
  }
  match b.stmts[3] {
    Decl(Const, Name(id), Index(Name(api), Str(k, 4), 4), 4) => {
      assert_eq(id.name, "close")
      assert_eq(api.name, "api")
      assert_eq(k, @utf8.encode("close"))
    }
    _ => abort("expected ordinary Const close")
  }
  match b.stmts[4] {
    Decl(Local, Name(a), Num(1.0, 5), 5) => assert_eq(a.name, "a")
    _ => abort("expected Local")
  }
}

///|
test "patterns in declarations and destructuring assignments" {
  // const {a, :tag, b = a, child: {:v}, ...t} = obj
  // {x, y: t.z, ...u[0]} = src
  let b = @parser.parse([
    tok(Const),
    tok(LBrace),
    nm("a"),
    tok(Comma),
    tok(Colon),
    nm("tag"),
    tok(Comma),
    nm("b"),
    tok(Assign),
    nm("a"),
    tok(Comma),
    nm("child"),
    tok(Colon),
    tok(LBrace),
    tok(Colon),
    nm("v"),
    tok(RBrace),
    tok(Comma),
    tok(DotDotDot),
    nm("t"),
    tok(RBrace),
    tok(Assign),
    nm("obj"),
    tok(LBrace, line=2),
    nm("x", line=2),
    tok(Comma, line=2),
    nm("y", line=2),
    tok(Colon, line=2),
    nm("t", line=2),
    tok(Dot, line=2),
    nm("z", line=2),
    tok(Comma, line=2),
    tok(DotDotDot, line=2),
    nm("u", line=2),
    tok(LBracket, line=2),
    nv(0.0, line=2),
    tok(RBracket, line=2),
    tok(RBrace, line=2),
    tok(Assign, line=2),
    nm("src", line=2),
    tok(Eof, line=2),
  ])
  assert_eq(b.stmts.length(), 2)
  match b.stmts[0] {
    Decl(Const, Pattern(p), Name(obj), 1) => {
      assert_eq(obj.name, "obj")
      assert_eq(p.pos_count, 2)
      assert_eq(p.fields.length(), 4)
      assert_eq(p.fields[0].key, @ast.PatKey::Pos(0))
      assert_eq(p.fields[1].key, @ast.PatKey::Named("tag"))
      assert_eq(p.fields[2].key, @ast.PatKey::Pos(1))
      assert_eq(
        p.fields[2].default,
        Some(@ast.Expr::Name({ name: "a", line: 1, })),
      )
      assert_eq(p.fields[3].key, @ast.PatKey::Named("child"))
      assert_eq(p.rest, Some(@ast.Target::Name({ name: "t", line: 1, })))
    }
    _ => abort("expected Decl Pattern")
  }
  match b.stmts[1] {
    Assign(Pattern(p), Name(src), 2) => {
      assert_eq(src.name, "src")
      assert_eq(p.pos_count, 1)
      assert_eq(p.fields.length(), 2)
      assert_eq(
        p.fields[1].target,
        @ast.Target::Index(
          @ast.Expr::Name({ name: "t", line: 2, }),
          @ast.Expr::Str(@utf8.encode("z"), 2),
          2,
        ),
      )
      assert_eq(
        p.rest,
        Some(
          @ast.Target::Index(
            @ast.Expr::Name({ name: "u", line: 2, }),
            @ast.Expr::Num(0.0, 2),
            2,
          ),
        ),
      )
    }
    _ => abort("expected Assign Pattern")
  }
}

///|
test "all update operators and call statements" {
  let pairs : Array[(@token.TokenKind, @ast.UpdateOp)] = [
    (PlusEq, Add),
    (MinusEq, Sub),
    (StarEq, Mul),
    (SlashEq, Div),
    (SlashSlashEq, IDiv),
    (PercentEq, Mod),
    (CaretEq, Pow),
    (DotDotEq, Concat),
    (AmpEq, BAnd),
    (PipeEq, BOr),
    (LtLtEq, Shl),
    (GtGtEq, Shr),
  ]
  for pair in pairs {
    let (tk, expected_op) = pair
    let b = @parser.parse([nm("x"), tok(tk), nv(1.0), tok(Eof)])
    match b.stmts {
      [Update(Name(id), op, Num(1.0, 1), 1)] => {
        assert_eq(id.name, "x")
        assert_eq(op, expected_op)
      }
      _ => abort("expected Update")
    }
  }
  // (fn() end)()
  let c = @parser.parse([
    tok(LParen),
    tok(Fn),
    tok(LParen),
    tok(RParen),
    tok(End),
    tok(RParen),
    tok(LParen),
    tok(RParen),
    tok(Eof),
  ])
  match c.stmts {
    [Call(Paren(Fn(_), 1), [], 1)] => ()
    _ => abort("expected Call on paren fn")
  }
}

///|
test "control constructs, labels, greedy until, break labelref vs labeldef" {
  // const x = repeat break 1 until true and false
  let r = @parser.parse([
    tok(Const),
    nm("x"),
    tok(Assign),
    tok(Repeat),
    tok(Break),
    nv(1.0),
    tok(Until),
    tok(True),
    tok(And),
    tok(False),
    tok(Eof),
  ])
  match r.stmts {
    [Decl(Const, _, Control(Repeat(None, body, cond, _)), _)] => {
      match body.stmts {
        [Break(None, Some(Num(1.0, _)), _)] => ()
        _ => abort("expected Break 1")
      }
      assert_eq(
        cond,
        @ast.Expr::Binary(
          And,
          @ast.Expr::Bool(true, 1),
          @ast.Expr::Bool(false, 1),
          1,
        ),
      )
    }
    _ => abort("expected Repeat")
  }

  // @outer: do for n = 5, 0, -1 do if n == 4 then continue elseif n == 2 then break @outer n else break @lbl: do break 1 end end end end
  let b = @parser.parse([
    tok(At),
    nm("outer"),
    tok(Colon),
    tok(Do),
    tok(For),
    nm("n"),
    tok(Assign),
    nv(5.0),
    tok(Comma),
    nv(0.0),
    tok(Comma),
    tok(Minus),
    nv(1.0),
    tok(Do),
    tok(If),
    nm("n"),
    tok(EqEq),
    nv(4.0),
    tok(Then),
    tok(Continue),
    tok(ElseIf),
    nm("n"),
    tok(EqEq),
    nv(2.0),
    tok(Then),
    tok(Break),
    tok(At),
    nm("outer"),
    nm("n"),
    tok(Else),
    tok(Break),
    tok(At),
    nm("lbl"),
    tok(Colon),
    tok(Do),
    tok(Break),
    nv(1.0),
    tok(End),
    tok(End),
    tok(End),
    tok(End),
    tok(Eof),
  ])
  match b.stmts {
    [Control(Do(Some("outer"), outer_body, _))] =>
      match outer_body.stmts {
        [Control(ForNum(None, id, _, _, Some(_), for_body, _))] => {
          assert_eq(id.name, "n")
          match for_body.stmts {
            [Control(If(branches, Some(else_body), _))] => {
              assert_eq(branches.length(), 2)
              match branches[0].body.stmts {
                [Continue(None, _)] => ()
                _ => abort("expected Continue")
              }
              match branches[1].body.stmts {
                [Break(Some("outer"), Some(Name(v)), _)] =>
                  assert_eq(v.name, "n")
                _ => abort("expected Break @outer n")
              }
              match else_body.stmts {
                [Break(None, Some(Control(Do(Some("lbl"), _, _))), _)] => ()
                _ => abort("expected Break with labeled do expr")
              }
            }
            _ => abort("expected If")
          }
        }
        _ => abort("expected ForNum")
      }
    _ => abort("expected labeled Do")
  }

  // @w: while cond do for {a, b} in iter do continue @w end end
  let w = @parser.parse([
    tok(At),
    nm("w"),
    tok(Colon),
    tok(While),
    nm("cond"),
    tok(Do),
    tok(For),
    tok(LBrace),
    nm("a"),
    tok(Comma),
    nm("b"),
    tok(RBrace),
    tok(In),
    nm("iter"),
    tok(Do),
    tok(Continue),
    tok(At),
    nm("w"),
    tok(End),
    tok(End),
    tok(Eof),
  ])
  match w.stmts {
    [Control(While(Some("w"), Name(_), wb, _))] =>
      match wb.stmts {
        [Control(ForIn(None, Pattern(p), Name(_), fb, _))] => {
          assert_eq(p.pos_count, 2)
          match fb.stmts {
            [Continue(Some("w"), _)] => ()
            _ => abort("expected Continue @w")
          }
        }
        _ => abort("expected ForIn")
      }
    _ => abort("expected labeled While")
  }
}

///|
test "return expr across newline and greedy suffix" {
  // return\n 1
  let r = @parser.parse([tok(Return, line=1), nv(1.0, line=2), tok(Eof, line=2)])
  match r.stmts {
    [Return(Some(Num(1.0, 2)), 1)] => ()
    _ => abort("expected Return 1 across newline")
  }
  // x = f\n (g)()
  let g = @parser.parse([
    nm("x", line=1),
    tok(Assign, line=1),
    nm("f", line=1),
    tok(LParen, line=2),
    nm("g", line=2),
    tok(RParen, line=2),
    tok(LParen, line=2),
    tok(RParen, line=2),
    tok(Eof, line=2),
  ])
  match g.stmts {
    [
      Assign(
        Name(_),
        Call(Call(Name(f), [Positional(Name(g_id), 2)], 2), [], 2),
        1,
      ),
    ] => {
      assert_eq(f.name, "f")
      assert_eq(g_id.name, "g")
    }
    _ => abort("expected greedy suffix f(g)()")
  }
}

///|
test "rejected syntax cases" {
  // local x
  let _ = expect_err([tok(Local), nm("x"), tok(Eof)])
  // const x
  let _ = expect_err([tok(Const), nm("x"), tok(Eof)])
  // return ...t
  let _ = expect_err([tok(Return), tok(DotDotDot), nm("t"), tok(Eof)])
  // local rec f = fn() end
  let _ = expect_err([
    tok(Local),
    nm("rec"),
    nm("f"),
    tok(Assign),
    tok(Fn),
    tok(LParen),
    tok(RParen),
    tok(End),
    tok(Eof),
  ])
  // const rec f = 1
  let _ = expect_err([
    tok(Const),
    nm("rec"),
    nm("f"),
    tok(Assign),
    nv(1.0),
    tok(Eof),
  ])
  // const f = fn(_) end
  let _ = expect_err([
    tok(Const),
    nm("f"),
    tok(Assign),
    tok(Fn),
    tok(LParen),
    nm("_"),
    tok(RParen),
    tok(End),
    tok(Eof),
  ])
  // const f = fn(..._) end
  let _ = expect_err([
    tok(Const),
    nm("f"),
    tok(Assign),
    tok(Fn),
    tok(LParen),
    tok(DotDotDot),
    nm("_"),
    tok(RParen),
    tok(End),
    tok(Eof),
  ])
  // const f = fn(...a, b) end
  let _ = expect_err([
    tok(Const),
    nm("f"),
    tok(Assign),
    tok(Fn),
    tok(LParen),
    tok(DotDotDot),
    nm("a"),
    tok(Comma),
    nm("b"),
    tok(RParen),
    tok(End),
    tok(Eof),
  ])
  // return 1; return 2
  let _ = expect_err([
    tok(Return),
    nv(1.0),
    tok(Semi),
    tok(Return),
    nv(2.0),
    tok(Eof),
  ])
  // break; local x = 1
  let _ = expect_err([
    tok(Break),
    tok(Semi),
    tok(Local),
    nm("x"),
    tok(Assign),
    nv(1.0),
    tok(Eof),
  ])
  // continue; x = 1
  let _ = expect_err([
    tok(Continue),
    tok(Semi),
    nm("x"),
    tok(Assign),
    nv(1.0),
    tok(Eof),
  ])
  // => 1; => 2
  let _ = expect_err([
    tok(FatArrow),
    nv(1.0),
    tok(Semi),
    tok(FatArrow),
    nv(2.0),
    tok(Eof),
  ])
  // => (empty)
  let _ = expect_err([tok(FatArrow), tok(Eof)])
  // error"bad"
  let _ = expect_err([nm("error"), sv("bad"), tok(Eof)])
  // function foo() end
  let _ = expect_err([
    nm("function"),
    nm("foo"),
    tok(LParen),
    tok(RParen),
    tok(End),
    tok(Eof),
  ])
  // return {x = 1}
  let _ = expect_err([
    tok(Return),
    tok(LBrace),
    nm("x"),
    tok(Assign),
    nv(1.0),
    tok(RBrace),
    tok(Eof),
  ])
  // {a} += 1
  let _ = expect_err([
    tok(LBrace),
    nm("a"),
    tok(RBrace),
    tok(PlusEq),
    nv(1.0),
    tok(Eof),
  ])
  // _ += 1
  let _ = expect_err([nm("_"), tok(PlusEq), nv(1.0), tok(Eof)])
  // (a) = 1
  let _ = expect_err([
    tok(LParen),
    nm("a"),
    tok(RParen),
    tok(Assign),
    nv(1.0),
    tok(Eof),
  ])
  // f() = 1
  let _ = expect_err([
    nm("f"),
    tok(LParen),
    tok(RParen),
    tok(Assign),
    nv(1.0),
    tok(Eof),
  ])
  // for {a} = 1, 2 do end
  let _ = expect_err([
    tok(For),
    tok(LBrace),
    nm("a"),
    tok(RBrace),
    tok(Assign),
    nv(1.0),
    tok(Comma),
    nv(2.0),
    tok(Do),
    tok(End),
    tok(Eof),
  ])
  // for a, b = 1, 2 do end
  let _ = expect_err([
    tok(For),
    nm("a"),
    tok(Comma),
    nm("b"),
    tok(Assign),
    nv(1.0),
    tok(Comma),
    nv(2.0),
    tok(Do),
    tok(End),
    tok(Eof),
  ])
  // const {...a, b} = t
  let _ = expect_err([
    tok(Const),
    tok(LBrace),
    tok(DotDotDot),
    nm("a"),
    tok(Comma),
    nm("b"),
    tok(RBrace),
    tok(Assign),
    nm("t"),
    tok(Eof),
  ])
  // const {...{a}} = t
  let _ = expect_err([
    tok(Const),
    tok(LBrace),
    tok(DotDotDot),
    tok(LBrace),
    nm("a"),
    tok(RBrace),
    tok(RBrace),
    tok(Assign),
    nm("t"),
    tok(Eof),
  ])
  // const {...a = 1} = t
  let _ = expect_err([
    tok(Const),
    tok(LBrace),
    tok(DotDotDot),
    nm("a"),
    tok(Assign),
    nv(1.0),
    tok(RBrace),
    tok(Assign),
    nm("t"),
    tok(Eof),
  ])
  // @lbl: if true then end
  let _ = expect_err([
    tok(At),
    nm("lbl"),
    tok(Colon),
    tok(If),
    tok(True),
    tok(Then),
    tok(End),
    tok(Eof),
  ])
  // return 1;;
  let _ = expect_err([tok(Return), nv(1.0), tok(Semi), tok(Semi), tok(Eof)])
  // continue @lbl:
  let _ = expect_err([tok(Continue), tok(At), nm("lbl"), tok(Colon), tok(Eof)])
  // break @
  let _ = expect_err([tok(Break), tok(At), tok(Eof)])
  // 1 + 2 as statement
  let _ = expect_err([nv(1.0), tok(Plus), nv(2.0), tok(Eof)])
  // local a, b = 1, 2
  let _ = expect_err([
    tok(Local),
    nm("a"),
    tok(Comma),
    nm("b"),
    tok(Assign),
    nv(1.0),
    tok(Comma),
    nv(2.0),
    tok(Eof),
  ])
  // const a, b = 1, 2
  let _ = expect_err([
    tok(Const),
    nm("a"),
    tok(Comma),
    nm("b"),
    tok(Assign),
    nv(1.0),
    tok(Comma),
    nv(2.0),
    tok(Eof),
  ])
  // a, b = 1, 2
  let _ = expect_err([
    nm("a"),
    tok(Comma),
    nm("b"),
    tok(Assign),
    nv(1.0),
    tok(Comma),
    nv(2.0),
    tok(Eof),
  ])
  // for a, b in iter do end
  let _ = expect_err([
    tok(For),
    nm("a"),
    tok(Comma),
    nm("b"),
    tok(In),
    nm("iter"),
    tok(Do),
    tok(End),
    tok(Eof),
  ])
  // return 1, 2
  let _ = expect_err([tok(Return), nv(1.0), tok(Comma), nv(2.0), tok(Eof)])
  // => 1, 2
  let _ = expect_err([tok(FatArrow), nv(1.0), tok(Comma), nv(2.0), tok(Eof)])
  // break 1, 2
  let _ = expect_err([tok(Break), nv(1.0), tok(Comma), nv(2.0), tok(Eof)])
}

///|
test "conditional indexing chains and optcall statements" {
  // return a?.b.c[k](x)?.d
  let b = @parser.parse([
    tok(Return),
    nm("a"),
    tok(QuestionDot),
    nm("b"),
    tok(Dot),
    nm("c"),
    tok(LBracket),
    nm("k"),
    tok(RBracket),
    tok(LParen),
    nm("x"),
    tok(RParen),
    tok(QuestionDot),
    nm("d"),
    tok(Eof),
  ])
  match b.stmts {
    [
      Return(
        Some(
          OptChain(
            Name(base),
            [
              OptIndex(Str(k_b, 1), 1),
              Index(Str(k_c, 1), 1),
              Index(Name(k_id), 1),
              Call([Positional(Name(x_id), 1)], 1),
              OptIndex(Str(k_d, 1), 1),
            ],
            1,
          ),
        ),
        1,
      ),
    ] => {
      assert_eq(base.name, "a")
      assert_eq(k_b, @utf8.encode("b"))
      assert_eq(k_c, @utf8.encode("c"))
      assert_eq(k_id.name, "k")
      assert_eq(x_id.name, "x")
      assert_eq(k_d, @utf8.encode("d"))
    }
    _ => abort("expected Return OptChain with 5 steps")
  }

  // return a?[k]
  let sq = @parser.parse([
    tok(Return),
    nm("a"),
    tok(QuestionLBracket),
    nm("k"),
    tok(RBracket),
    tok(Eof),
  ])
  match sq.stmts {
    [Return(Some(OptChain(Name(a), [OptIndex(Name(k), 1)], 1)), 1)] => {
      assert_eq(a.name, "a")
      assert_eq(k.name, "k")
    }
    _ => abort("expected Return OptChain ?[k]")
  }

  // return (a?.b).c — parens delimit the optional chain
  let p = @parser.parse([
    tok(Return),
    tok(LParen),
    nm("a"),
    tok(QuestionDot),
    nm("b"),
    tok(RParen),
    tok(Dot),
    nm("c"),
    tok(Eof),
  ])
  match p.stmts {
    [
      Return(
        Some(
          Index(
            Paren(OptChain(Name(a), [OptIndex(Str(k_b, 1), 1)], 1), 1),
            Str(k_c, 1),
            1,
          ),
        ),
        1,
      ),
    ] => {
      assert_eq(a.name, "a")
      assert_eq(k_b, @utf8.encode("b"))
      assert_eq(k_c, @utf8.encode("c"))
    }
    _ => abort("expected Index over Paren OptChain")
  }

  // a?.f(x) as statement -> OptCall
  let oc = @parser.parse([
    nm("a"),
    tok(QuestionDot),
    nm("f"),
    tok(LParen),
    nm("x"),
    tok(RParen),
    tok(Eof),
  ])
  match oc.stmts {
    [
      OptCall(
        Name(a),
        [OptIndex(Str(k_f, 1), 1), Call([Positional(Name(x), 1)], 1)],
        1,
      ),
    ] => {
      assert_eq(a.name, "a")
      assert_eq(k_f, @utf8.encode("f"))
      assert_eq(x.name, "x")
    }
    _ => abort("expected Stmt::OptCall")
  }

  // a.b?.c(x) as statement -> OptCall with Index base
  let oc2 = @parser.parse([
    nm("a"),
    tok(Dot),
    nm("b"),
    tok(QuestionDot),
    nm("c"),
    tok(LParen),
    nm("x"),
    tok(RParen),
    tok(Eof),
  ])
  match oc2.stmts {
    [
      OptCall(
        Index(Name(a), Str(k_b, 1), 1),
        [OptIndex(Str(k_c, 1), 1), Call([Positional(Name(x), 1)], 1)],
        1,
      ),
    ] => {
      assert_eq(a.name, "a")
      assert_eq(k_b, @utf8.encode("b"))
      assert_eq(k_c, @utf8.encode("c"))
      assert_eq(x.name, "x")
    }
    _ => abort("expected Stmt::OptCall with Index base")
  }

  // Rejected assignment / update targets with conditional indexing
  // a?.b = 1
  let _ = expect_err([
    nm("a"),
    tok(QuestionDot),
    nm("b"),
    tok(Assign),
    nv(1.0),
    tok(Eof),
  ])
  // a?[0] = 1
  let _ = expect_err([
    nm("a"),
    tok(QuestionLBracket),
    nv(0.0),
    tok(RBracket),
    tok(Assign),
    nv(1.0),
    tok(Eof),
  ])
  // a?.b.c = 1
  let _ = expect_err([
    nm("a"),
    tok(QuestionDot),
    nm("b"),
    tok(Dot),
    nm("c"),
    tok(Assign),
    nv(1.0),
    tok(Eof),
  ])
  // a?.b += 1
  let _ = expect_err([
    nm("a"),
    tok(QuestionDot),
    nm("b"),
    tok(PlusEq),
    nv(1.0),
    tok(Eof),
  ])
  // a?.b().c = 1
  let _ = expect_err([
    nm("a"),
    tok(QuestionDot),
    nm("b"),
    tok(LParen),
    tok(RParen),
    tok(Dot),
    nm("c"),
    tok(Assign),
    nv(1.0),
    tok(Eof),
  ])
  // {a?.b} = {1}
  let _ = expect_err([
    tok(LBrace),
    nm("a"),
    tok(QuestionDot),
    nm("b"),
    tok(RBrace),
    tok(Assign),
    tok(LBrace),
    nv(1.0),
    tok(RBrace),
    tok(Eof),
  ])
  // {...a?.b} = {1}
  let _ = expect_err([
    tok(LBrace),
    tok(DotDotDot),
    nm("a"),
    tok(QuestionDot),
    nm("b"),
    tok(RBrace),
    tok(Assign),
    tok(LBrace),
    nv(1.0),
    tok(RBrace),
    tok(Eof),
  ])
}

///|
test "immutable constructor with keyword fields and greedy suffixes" {
  let block = @parser.parse([
    tok(Return),
    tok(Const),
    tok(LBrace),
    tok(End),
    tok(Colon),
    nv(42.0),
    tok(RBrace),
    tok(Dot),
    tok(End),
    tok(LParen, line=2),
    tok(RParen, line=2),
    tok(Eof),
  ])
  match block.stmts {
    [
      Return(
        Some(
          Call(
            Index(
              ConstTable([Named("end", Num(42.0, _), _)], _),
              Str(key, _),
              _,
            ),
            [],
            2,
          ),
        ),
        _,
      ),
    ] => assert_eq(key, @utf8.encode("end"))
    _ => abort("expected call on immutable constructor field")
  }
}

///|
test "missing trailing Eof token still terminates" {
  let b = @parser.parse([tok(Local), nm("x"), tok(Assign), nv(1.0)])
  assert_eq(b.stmts.length(), 1)
}
