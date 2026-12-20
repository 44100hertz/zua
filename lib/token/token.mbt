///|
/// Lexical token kinds for Zua.
#derive(Eq, @debug.Debug)
pub(all) enum TokenKind {
  // Literals & identifiers
  Name(String)
  Num(Double)
  Str(Bytes)

  // Keywords
  And
  Break
  Const
  Continue
  Do
  Else
  ElseIf
  End
  False
  Fn
  For
  If
  In
  Local
  Nil
  Not
  Or
  Repeat
  Return
  Then
  True
  Until
  While

  // Multi-char operators
  DotDotDot // ...
  DotDotEq // ..=
  SlashSlashEq // //=
  LtLtEq // <<=
  GtGtEq // >>=
  FatArrow // =>
  EqEq // ==
  BangEq // !=
  LtEq // <=
  GtEq // >=
  LtLt // <<
  GtGt // >>
  SlashSlash // //
  DotDot // ..
  PlusEq // +=
  MinusEq // -=
  StarEq // *=
  SlashEq // /=
  PercentEq // %=
  CaretEq // ^=
  AmpEq // &=
  PipeEq // |=
  QuestionDot // ?.
  QuestionLBracket // ?[

  // Single-char operators & punctuation
  Plus // +
  Minus // -
  Star // *
  Slash // /
  Percent // %
  Caret // ^
  Hash // #
  Amp // &
  Tilde // ~
  Pipe // |
  Lt // <
  Gt // >
  Assign // =
  LParen // (
  RParen // )
  LBrace // {
  RBrace // }
  LBracket // [
  RBracket // ]
  Semi // ;
  Colon // :
  Comma // ,
  Dot // .
  At // @

  // End of input
  Eof
}

///|
/// A lexed token with its 1-based source line.
#derive(Eq, @debug.Debug)
pub(all) struct Token {
  kind : TokenKind
  line : Int32
}

///|
/// Lexer error with 1-based line number.
#derive(Eq, @debug.Debug)
pub(all) suberror LexError {
  LexError(Int32, String)
}
