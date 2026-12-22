///|
fn kinds(
  source : String,
) -> Array[@token.TokenKind] raise @diagnostic.SyntaxError {
  let toks = @lexer.lex(source)
  let out : Array[@token.TokenKind] = []
  for t in toks {
    out.push(t.kind)
  }
  out
}

///|
fn assert_lex_error(
  source : String,
  expected_line : Int32,
  expected_substr : String,
) -> Unit raise {
  let result : Result[Array[@token.Token], @diagnostic.SyntaxError] = Ok(
    @lexer.lex(source),
  ) catch {
    e => Err(e)
  }
  match result {
    Ok(toks) =>
      fail(
        "expected LexError for " +
        source.escape() +
        ", got " +
        toks.length().to_string() +
        " tokens",
      )
    Err(@diagnostic.SyntaxError(line, msg)) => {
      assert_eq(line, expected_line)
      if !msg.contains(expected_substr) {
        fail(
          "expected error containing '" +
          expected_substr +
          "', got '" +
          msg +
          "'",
        )
      }
    }
  }
}

///|
test "empty and whitespace" {
  assert_eq(@lexer.lex(""), [{ kind: Eof, line: 1, }])
  assert_eq(@lexer.lex("   \t\u{0B}\u{0C}  "), [{ kind: Eof, line: 1, }])
  assert_eq(@lexer.lex("\n\r\n\r"), [{ kind: Eof, line: 4, }])
}

///|
test "all 23 keywords and non-keyword identifiers" {
  let src = "and break const continue do else elseif end false fn for if in local nil not or repeat return then true until while"
  assert_eq(kinds(src), [
    And,
    Break,
    Const,
    Continue,
    Do,
    Else,
    ElseIf,
    End,
    False,
    Fn,
    For,
    If,
    In,
    Local,
    Nil,
    Not,
    Or,
    Repeat,
    Return,
    Then,
    True,
    Until,
    While,
    Eof,
  ])
  let idents = "rec close _ require error pcall and1 IF _foo_2"
  assert_eq(kinds(idents), [
    Name("rec"),
    Name("close"),
    Name("_"),
    Name("require"),
    Name("error"),
    Name("pcall"),
    Name("and1"),
    Name("IF"),
    Name("_foo_2"),
    Eof,
  ])
}

///|
test "all operators and punctuation longest match" {
  let src = "... ..= //= <<= >>= => == != <= >= << >> // .. += -= *= /= %= ^= &= |= ?. ?[ + - * / % ^ # & ~ | < > = ( ) { } [ ] ; : , . @"
  assert_eq(kinds(src), [
    DotDotDot,
    DotDotEq,
    SlashSlashEq,
    LtLtEq,
    GtGtEq,
    FatArrow,
    EqEq,
    BangEq,
    LtEq,
    GtEq,
    LtLt,
    GtGt,
    SlashSlash,
    DotDot,
    PlusEq,
    MinusEq,
    StarEq,
    SlashEq,
    PercentEq,
    CaretEq,
    AmpEq,
    PipeEq,
    QuestionDot,
    QuestionLBracket,
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    Caret,
    Hash,
    Amp,
    Tilde,
    Pipe,
    Lt,
    Gt,
    Assign,
    LParen,
    RParen,
    LBrace,
    RBrace,
    LBracket,
    RBracket,
    Semi,
    Colon,
    Comma,
    Dot,
    At,
    Eof,
  ])
  // Adjacent without spaces
  assert_eq(kinds("a..=b...c..d//=//e<<=f<<g>>=h>>i?.j?[k]"), [
    Name("a"),
    DotDotEq,
    Name("b"),
    DotDotDot,
    Name("c"),
    DotDot,
    Name("d"),
    SlashSlashEq,
    SlashSlash,
    Name("e"),
    LtLtEq,
    Name("f"),
    LtLt,
    Name("g"),
    GtGtEq,
    Name("h"),
    GtGt,
    Name("i"),
    QuestionDot,
    Name("j"),
    QuestionLBracket,
    Name("k"),
    RBracket,
    Eof,
  ])
  // Forbidden ~= and unexpected characters
  assert_lex_error("a ~= b", 1, "use '!=' instead of '~='")
  assert_lex_error("\na\n~=", 3, "use '!=' instead of '~='")
  assert_lex_error("!", 1, "unexpected character")
  assert_lex_error("$", 1, "unexpected character")
  assert_lex_error("?", 1, "unexpected character")
  assert_lex_error("?x", 1, "unexpected character")
  assert_lex_error("é", 1, "unexpected character")
}

///|
test "comments and line tracking" {
  let src =
    #|x -- line comment
    #|y --[[ single line block ]] z
    #|--[[ multi
    #|line
    #|comment ]]
    #|w --[=[ inner ]] still comment ]=] v
    #|u --[=not long comment
    #|t -- trailing comment without newline
  assert_eq(@lexer.lex(src), [
    { kind: Name("x"), line: 1, },
    { kind: Name("y"), line: 2, },
    { kind: Name("z"), line: 2, },
    { kind: Name("w"), line: 6, },
    { kind: Name("v"), line: 6, },
    { kind: Name("u"), line: 7, },
    { kind: Name("t"), line: 8, },
    { kind: Eof, line: 8, },
  ])
  assert_lex_error(
    "a\n--[[\nunfinished", 2, "unfinished long string or comment",
  )
  assert_lex_error("a\n--[=[wrong]==", 2, "unfinished long string or comment")
}

///|
test "line normalization crlf and cr" {
  assert_eq(@lexer.lex("a\r\nb\rc\nd\r\n"), [
    { kind: Name("a"), line: 1, },
    { kind: Name("b"), line: 2, },
    { kind: Name("c"), line: 3, },
    { kind: Name("d"), line: 4, },
    { kind: Eof, line: 5, },
  ])
  // Leading CRLF inside long string stripped as single newline
  assert_eq(@lexer.lex("[[\r\nhello\r\nworld]] x"), [
    { kind: Str(b"hello\nworld"), line: 1, },
    { kind: Name("x"), line: 3, },
    { kind: Eof, line: 3, },
  ])
}

///|
test "long bracket strings" {
  assert_eq(kinds("[[hello]]"), [Str(b"hello"), Eof])
  assert_eq(kinds("[[\nhello]]"), [Str(b"hello"), Eof])
  assert_eq(kinds("[[\n\nhello]]"), [Str(b"\nhello"), Eof])
  assert_eq(kinds("[=[a]]b]=]"), [Str(b"a]]b"), Eof])
  assert_eq(kinds("[==[x]=]y]==]"), [Str(b"x]=]y"), Eof])
  assert_eq(kinds("[[\\n\\t]]"), [Str(b"\\n\\t"), Eof])
  assert_eq(kinds("[=foo=]"), [
    LBracket,
    Assign,
    Name("foo"),
    Assign,
    RBracket,
    Eof,
  ])
  assert_eq(@lexer.lex("a\n[[\nline1\nline2]]\nb"), [
    { kind: Name("a"), line: 1, },
    { kind: Str(b"line1\nline2"), line: 2, },
    { kind: Name("b"), line: 5, },
    { kind: Eof, line: 5, },
  ])
  assert_lex_error("\n[=[abc", 2, "unfinished long string or comment")
  assert_lex_error("[==[abc]=]", 1, "unfinished long string or comment")
}

///|
test "quoted strings and escapes" {
  assert_eq(kinds("\"\""), [Str(b""), Eof])
  assert_eq(kinds("''"), [Str(b""), Eof])
  assert_eq(kinds("\"hello\""), [Str(b"hello"), Eof])
  assert_eq(kinds("'world'"), [Str(b"world"), Eof])
  // Standard escapes
  let esc = "\"\\a\\b\\f\\n\\r\\t\\v\\\\\\\"\\'\""
  assert_eq(kinds(esc), [Str(b"\x07\x08\x0C\x0A\x0D\x09\x0B\x5C\x22\x27"), Eof])
  // Escaped newline and \z whitespace skip
  assert_eq(@lexer.lex("\"a\\\nb\" x"), [
    { kind: Str(b"a\nb"), line: 1, },
    { kind: Name("x"), line: 2, },
    { kind: Eof, line: 2, },
  ])
  assert_eq(@lexer.lex("\"a\\z   \n\t\n  b\" y"), [
    { kind: Str(b"ab"), line: 1, },
    { kind: Name("y"), line: 3, },
    { kind: Eof, line: 3, },
  ])
  // Byte escapes may form a scalar together; validate the completed literal.
  assert_eq(kinds("\"\\x00\\x0a\\x7F\\xC3\\xA9\""), [
    Str(b"\x00\x0A\x7F\xC3\xA9"),
    Eof,
  ])
  assert_eq(kinds("\"\\0\\65\\195\\169\\007\\65a\""), [
    Str(b"\x00\x41\xC3\xA9\x07\x41a"),
    Eof,
  ])
  for
    bad in ["\\x80", "\\xFF", "\\255", "\\xC3", "\\xC0\\xAF", "\\xED\\xA0\\x80"] {
    assert_lex_error("\"" + bad + "\"", 1, "invalid UTF-8 in string literal")
  }
  // Unicode escapes
  assert_eq(kinds("\"\\u{41}\\u{e9}\\u{4E2D}\\u{1F600}\""), [
    Str(b"A\xC3\xA9\xE4\xB8\xAD\xF0\x9F\x98\x80"),
    Eof,
  ])
  assert_eq(kinds("\"\\u{0000000000000041}\""), [Str(b"A"), Eof])
  // Raw non-ASCII UTF-8 characters
  assert_eq(kinds("\"héllo 🎉\""), [
    Str(b"h\xC3\xA9llo \xF0\x9F\x8E\x89"),
    Eof,
  ])
  // String errors
  assert_lex_error("\"abc", 1, "unfinished string")
  assert_lex_error("\"abc\ndef\"", 1, "unfinished string")
  assert_lex_error("'abc\\", 1, "unfinished string")
  assert_lex_error("\"\\x1\"", 1, "hexadecimal digit expected")
  assert_lex_error("\"\\xZZ\"", 1, "hexadecimal digit expected")
  assert_lex_error("\"\\256\"", 1, "decimal escape too large")
  assert_lex_error("\"\\999\"", 1, "decimal escape too large")
  assert_lex_error("\"\\u41\"", 1, "missing '{'")
  assert_lex_error("\"\\u{}\"", 1, "hexadecimal digit expected")
  assert_lex_error("\"\\u{41\"", 1, "missing '}'")
  assert_lex_error("\"\\u{41", 1, "unfinished string")
  assert_lex_error("\"\\u{110000}\"", 1, "UTF-8 value too large")
  assert_lex_error("\"\\u{100000000000000000041}\"", 1, "UTF-8 value too large")
  assert_lex_error("\"\\u{D800}\"", 1, "invalid UTF-8 code point")
  assert_lex_error("\"\\u{DFFF}\"", 1, "invalid UTF-8 code point")
  assert_lex_error("\"\\q\"", 1, "invalid escape sequence")
}

///|
test "decimal numbers" {
  assert_eq(kinds("0 42 007 1000000000 9007199254740991"), [
    Num(0.0),
    Num(42.0),
    Num(7.0),
    Num(1000000000.0),
    Num(9007199254740991.0),
    Eof,
  ])
  // Unified Double representation above 2^53 - 1 and for Int64 boundary
  assert_eq(kinds("9223372036854775807 9223372036854775808"), [
    Num(9223372036854775807.0),
    Num(9223372036854775808.0),
    Eof,
  ])
  assert_eq(kinds("0.5 .5 1. 1e5 1E+5 1.5e-2 .5e1"), [
    Num(0.5),
    Num(0.5),
    Num(1.0),
    Num(100000.0),
    Num(100000.0),
    Num(0.015),
    Num(5.0),
    Eof,
  ])
  // Very large integer parses as Double
  assert_eq(kinds("999999999999999999999999999999"), [
    Num(999999999999999999999999999999.0),
    Eof,
  ])
  // Very large exponent saturates to infinity; underflow/zero -> 0.0
  match kinds("1e400 1e-400 0e400") {
    [Num(a), Num(b), Num(c), Eof] => {
      assert_true(a.is_pos_inf())
      assert_eq(b, 0.0)
      assert_eq(c, 0.0)
    }
    _ => fail("expected [Num(+inf), Num(0.0), Num(0.0), Eof]")
  }
  // Test trailing dot specifically
  assert_eq(kinds("1."), [Num(1.0), Eof])
}

///|
test "hex numbers" {
  assert_eq(kinds("0x0 0xff 0X10 0x1a2b 0x80000000 0x1fffffffffffff"), [
    Num(0.0),
    Num(255.0),
    Num(16.0),
    Num((0x1a2b).to_double()),
    Num(2147483648.0),
    Num(9007199254740991.0),
    Eof,
  ])
  // No Int64 wrapping on large hex integers; parsed directly as IEEE 754 Double
  assert_eq(
    kinds("0xffffffffffffffff 0x10000000000000000 0x8000000000000000"),
    [
      Num(18446744073709551616.0),
      Num(18446744073709551616.0),
      Num(9223372036854775808.0),
      Eof,
    ],
  )
  // Hex floats
  assert_eq(kinds("0x0.0 0x1. 0x.8 0x1.8p2 0x1p-1 0x1p+4 0x1.fp3 0x.8p2"), [
    Num(0.0),
    Num(1.0),
    Num(0.5),
    Num(6.0),
    Num(0.5),
    Num(16.0),
    Num(15.5),
    Num(2.0),
    Eof,
  ])
  // Subnormal, underflow, overflow, and exact round-to-nearest-even
  assert_eq(kinds("0x1p-1074 0x1p-1075 0x1.0000000000001p-1075"), [
    Num(1UL.reinterpret_as_double()),
    Num(0.0),
    Num(1UL.reinterpret_as_double()),
    Eof,
  ])
  // Hex integer stops before '+' even when followed by 'e+'
  assert_eq(kinds("0x1e+2"), [Num(30.0), Plus, Num(2.0), Eof])
  // 0x1.00000000000008p0 is exact halfway between 1.0 and next double (even -> 1.0)
  // 0x1.00000000000018p0 is exact halfway above odd (even -> 1 + 2^-51)
  assert_eq(kinds("0x1.00000000000008p0 0x1.00000000000018p0"), [
    Num(1.0),
    Num(0x3FF0_0000_0000_0002UL.reinterpret_as_double()),
    Eof,
  ])
  match kinds("0x1p1024") {
    [Num(d), Eof] => assert_true(d.is_pos_inf())
    _ => fail("expected [Num(+inf), Eof]")
  }
}

///|
test "malformed numbers" {
  let bad = [
    "0x", "0x.", "0x1g", "0x1p", "0x1p+", "0x1p-", "0x1p1a", "0x.p1", "0xp1", "0x1.2.3",
    "1e", "1e+", "1e-", "1.2.3", "123abc", "1_0", "1..2",
  ]
  for s in bad {
    assert_lex_error(s, 1, "malformed number")
  }
}

///|
test "realistic zua snippet" {
  let src =
    #|const rec fib = fn(n)
    #|  if n <= 1 then => n end
    #|  => fib(n - 1) + fib(n - 2)
    #|end
    #|@outer: for {k, :v} in pairs do
    #|  if k != nil then break @outer v end
    #|end
  assert_eq(kinds(src), [
    Const,
    Name("rec"),
    Name("fib"),
    Assign,
    Fn,
    LParen,
    Name("n"),
    RParen,
    If,
    Name("n"),
    LtEq,
    Num(1.0),
    Then,
    FatArrow,
    Name("n"),
    End,
    FatArrow,
    Name("fib"),
    LParen,
    Name("n"),
    Minus,
    Num(1.0),
    RParen,
    Plus,
    Name("fib"),
    LParen,
    Name("n"),
    Minus,
    Num(2.0),
    RParen,
    End,
    At,
    Name("outer"),
    Colon,
    For,
    LBrace,
    Name("k"),
    Comma,
    Colon,
    Name("v"),
    RBrace,
    In,
    Name("pairs"),
    Do,
    If,
    Name("k"),
    BangEq,
    Nil,
    Then,
    Break,
    At,
    Name("outer"),
    Name("v"),
    End,
    End,
    Eof,
  ])
}
