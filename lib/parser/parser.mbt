///|
/// Recursive-descent parser for Zua.
priv struct Parser {
  tokens : Array[@token.Token]
  mut pos : Int32
  /// Current nesting of statements, expressions and patterns.
  mut depth : Int32
  brace_suffix : Map[Int32, Bool]
}

///|
/// Nesting limit, matching Lua's. It bounds native recursion in the parser and
/// in everything that later walks the tree.
const MAX_NESTING : Int32 = 200

///|
/// Parse one nested construct, failing cleanly when nesting is too deep.
/// Errors abort the whole parse, so `depth` needs no restoring on failure.
fn[T] Parser::nested(
  self : Parser,
  parse : () -> T raise @diagnostic.SyntaxError,
) -> T raise @diagnostic.SyntaxError {
  self.depth += 1
  if self.depth > MAX_NESTING {
    fail(self.line(), "too many nested syntax levels")
  }
  let result = parse()
  self.depth -= 1
  result
}

///|
fn[T] fail(line : Int32, msg : String) -> T raise @diagnostic.SyntaxError {
  raise @diagnostic.SyntaxError(line, msg)
}

///|
fn kind_name(kind : @token.TokenKind) -> String {
  match kind {
    Name(_) => "name"
    Num(_) => "number"
    Str(_) => "string"
    And => "and"
    Break => "break"
    Const => "const"
    Continue => "continue"
    Do => "do"
    Else => "else"
    ElseIf => "elseif"
    End => "end"
    False => "false"
    Fn => "fn"
    For => "for"
    If => "if"
    In => "in"
    Local => "local"
    Nil => "nil"
    Not => "not"
    Or => "or"
    Repeat => "repeat"
    Return => "return"
    Then => "then"
    True => "true"
    Until => "until"
    While => "while"
    DotDotDot => "..."
    DotDotEq => "..="
    SlashSlashEq => "//="
    LtLtEq => "<<="
    GtGtEq => ">>="
    FatArrow => "=>"
    EqEq => "=="
    BangEq => "!="
    LtEq => "<="
    GtEq => ">="
    LtLt => "<<"
    GtGt => ">>"
    SlashSlash => "//"
    DotDot => ".."
    PlusEq => "+="
    MinusEq => "-="
    StarEq => "*="
    SlashEq => "/="
    PercentEq => "%="
    CaretEq => "^="
    AmpEq => "&="
    PipeEq => "|="
    QuestionDot => "?."
    QuestionLBracket => "?["
    Plus => "+"
    Minus => "-"
    Star => "*"
    Slash => "/"
    Percent => "%"
    Caret => "^"
    Hash => "#"
    Amp => "&"
    Tilde => "~"
    Pipe => "|"
    Lt => "<"
    Gt => ">"
    Assign => "="
    LParen => "("
    RParen => ")"
    LBrace => "{"
    RBrace => "}"
    LBracket => "["
    RBracket => "]"
    Semi => ";"
    Colon => ":"
    Comma => ","
    Dot => "."
    At => "@"
    Eof => "eof"
  }
}

///|
fn Parser::peek_token(self : Parser, offset~ : Int32 = 0) -> @token.Token {
  let idx = self.pos + offset
  if idx < self.tokens.length() {
    self.tokens[idx]
  } else {
    let line = if self.tokens.length() > 0 {
      self.tokens[self.tokens.length() - 1].line
    } else {
      1
    }
    { kind: @token.TokenKind::Eof, line, }
  }
}

///|
fn Parser::peek(self : Parser, offset~ : Int32 = 0) -> @token.TokenKind {
  self.peek_token(offset~).kind
}

///|
fn Parser::line(self : Parser) -> Int32 {
  self.peek_token().line
}

///|
fn Parser::advance(self : Parser) -> @token.Token {
  let tok = self.peek_token()
  if self.pos < self.tokens.length() {
    self.pos += 1
  }
  tok
}

///|
fn Parser::take(self : Parser, kind : @token.TokenKind) -> Bool {
  if self.peek() == kind {
    ignore(self.advance())
    true
  } else {
    false
  }
}

///|
fn Parser::need(
  self : Parser,
  kind : @token.TokenKind,
) -> Unit raise @diagnostic.SyntaxError {
  if !self.take(kind) {
    let tok = self.peek_token()
    fail(tok.line, "expected \{kind_name(kind)}, got \{kind_name(tok.kind)}")
  }
}

///|
fn Parser::parse_name(
  self : Parser,
) -> @ast.Ident raise @diagnostic.SyntaxError {
  let tok = self.peek_token()
  match tok.kind {
    Name(name) => {
      ignore(self.advance())
      { name, line: tok.line, }
    }
    _ => fail(tok.line, "expected name, got \{kind_name(tok.kind)}")
  }
}

///|
fn utf8_str_expr(name : String, line : Int32) -> @ast.Expr {
  @ast.Expr::Str(@utf8.encode(name), line)
}

///|
/// Spelling for a field name or field suffix; reserved words are allowed
/// here even though they cannot be used as binding names.
fn field_name(kind : @token.TokenKind) -> String? {
  match kind {
    Name(name) => Some(name)
    And
    | Break
    | Const
    | Continue
    | Do
    | Else
    | ElseIf
    | End
    | False
    | Fn
    | For
    | If
    | In
    | Local
    | Nil
    | Not
    | Or
    | Repeat
    | Return
    | Then
    | True
    | Until
    | While => Some(kind_name(kind))
    _ => None
  }
}

///|
/// Consume the shared keyed-field prefix only when the colon is present.
fn Parser::take_field_key(self : Parser) -> String? {
  if self.peek(offset=1) == Colon && field_name(self.peek()) is Some(name) {
    self.pos += 2
    return Some(name)
  }
  None
}

///|
fn Parser::parse_field_name(
  self : Parser,
) -> @ast.Ident raise @diagnostic.SyntaxError {
  let tok = self.peek_token()
  match field_name(tok.kind) {
    Some(name) => {
      ignore(self.advance())
      { name, line: tok.line, }
    }
    None => fail(tok.line, "expected field name, got \{kind_name(tok.kind)}")
  }
}

///|
fn bin_op_info(kind : @token.TokenKind) -> (@ast.BinOp, Int32, Bool)? {
  match kind {
    Or => Some((Or, 1, false))
    And => Some((And, 2, false))
    Lt => Some((Lt, 3, false))
    Gt => Some((Gt, 3, false))
    LtEq => Some((Le, 3, false))
    GtEq => Some((Ge, 3, false))
    EqEq => Some((Eq, 3, false))
    BangEq => Some((Ne, 3, false))
    Pipe => Some((BOr, 4, false))
    Tilde => Some((BXor, 5, false))
    Amp => Some((BAnd, 6, false))
    LtLt => Some((Shl, 7, false))
    GtGt => Some((Shr, 7, false))
    DotDot => Some((Concat, 8, true))
    Plus => Some((Add, 9, false))
    Minus => Some((Sub, 9, false))
    Star => Some((Mul, 10, false))
    Slash => Some((Div, 10, false))
    SlashSlash => Some((IDiv, 10, false))
    Percent => Some((Mod, 10, false))
    Caret => Some((Pow, 12, true))
    _ => None
  }
}

///|
fn update_op(kind : @token.TokenKind) -> @ast.BinOp? {
  match kind {
    PlusEq => Some(Add)
    MinusEq => Some(Sub)
    StarEq => Some(Mul)
    SlashEq => Some(Div)
    SlashSlashEq => Some(IDiv)
    PercentEq => Some(Mod)
    CaretEq => Some(Pow)
    DotDotEq => Some(Concat)
    AmpEq => Some(BAnd)
    PipeEq => Some(BOr)
    LtLtEq => Some(Shl)
    GtGtEq => Some(Shr)
    _ => None
  }
}

///|
fn is_body_end(kind : @token.TokenKind) -> Bool {
  match kind {
    End | Else | ElseIf | Until | Eof => true
    _ => false
  }
}

///|
fn is_exit_stmt(stmt : @ast.Stmt) -> Bool {
  match stmt {
    Return(_, _) | Break(_, _, _) | Continue(_, _) | Yield(_, _) => true
    _ => false
  }
}

///|
fn expr_to_target(e : @ast.Expr) -> @ast.Target raise @diagnostic.SyntaxError {
  match e {
    Name(id) => @ast.Target::Name(id)
    Index(base, key, line) => @ast.Target::Index(base, key, line)
    _ => fail(e.line(), "invalid destination")
  }
}

///|
fn Parser::parse_fields(
  self : Parser,
  stop : @token.TokenKind,
) -> Array[@ast.Field] raise @diagnostic.SyntaxError {
  let items : Array[@ast.Field] = []
  while self.peek() != stop {
    let field_line = self.line()
    if self.take(DotDotDot) {
      let val = self.parse_expr()
      items.push(@ast.Field::Spread(val, field_line))
    } else if self.take(Colon) {
      let id = self.parse_name()
      items.push(@ast.Field::Named(id.name, @ast.Expr::Name(id), field_line))
    } else if self.take(LBracket) {
      let key = self.parse_expr()
      self.need(RBracket)
      self.need(Colon)
      let val = self.parse_expr()
      items.push(@ast.Field::Computed(key, val, field_line))
    } else {
      match self.take_field_key() {
        Some(key_name) => {
          let val = self.parse_expr()
          items.push(@ast.Field::Named(key_name, val, field_line))
        }
        None => {
          let val = self.parse_expr()
          items.push(@ast.Field::Positional(val, field_line))
        }
      }
    }
    if !self.take(Comma) {
      break
    }
  }
  self.need(stop)
  items
}

///|
/// Parse one suffix loop after an atom (field/index access, optional chain
/// steps and calls).
fn Parser::parse_suffixes(
  self : Parser,
  atom : @ast.Expr,
) -> @ast.Expr raise @diagnostic.SyntaxError {
  let mut expr = atom
  let mut opt_steps : Array[@ast.ChainStep]? = None
  let mut opt_line : Int32 = expr.line()
  for count = 1; ; count = count + 1 {
    let line = self.line()
    if count > MAX_NESTING {
      // Each suffix wraps the previous expression in another tree level.
      fail(line, "too many nested syntax levels")
    }
    if self.take(Dot) {
      let field = self.parse_field_name()
      let key = utf8_str_expr(field.name, field.line)
      match opt_steps {
        Some(steps) => steps.push(@ast.ChainStep::Index(key, line))
        None => expr = @ast.Expr::Index(expr, key, line)
      }
    } else if self.take(LBracket) {
      let key = self.parse_expr()
      self.need(RBracket)
      match opt_steps {
        Some(steps) => steps.push(@ast.ChainStep::Index(key, line))
        None => expr = @ast.Expr::Index(expr, key, line)
      }
    } else if self.take(QuestionDot) {
      let field = self.parse_field_name()
      let step = @ast.ChainStep::OptIndex(
        utf8_str_expr(field.name, field.line),
        line,
      )
      match opt_steps {
        Some(steps) => steps.push(step)
        None => {
          opt_line = line
          opt_steps = Some([step])
        }
      }
    } else if self.take(QuestionLBracket) {
      let key = self.parse_expr()
      self.need(RBracket)
      let step = @ast.ChainStep::OptIndex(key, line)
      match opt_steps {
        Some(steps) => steps.push(step)
        None => {
          opt_line = line
          opt_steps = Some([step])
        }
      }
    } else if self.take(LParen) {
      let args = self.parse_fields(RParen)
      match opt_steps {
        Some(steps) => steps.push(@ast.ChainStep::Call(args, line))
        None => expr = @ast.Expr::Call(expr, args, line)
      }
    } else {
      break
    }
  }
  match opt_steps {
    Some(steps) => @ast.Expr::OptChain(expr, steps, opt_line)
    None => expr
  }
}

///|
fn Parser::parse_target(
  self : Parser,
  is_dest : Bool,
) -> @ast.Target raise @diagnostic.SyntaxError {
  let start_line = self.line()
  if self.peek() != LBrace || (is_dest && self.brace_has_suffix(self.pos)) {
    if !is_dest {
      return @ast.Target::Name(self.parse_name())
    }
    return expr_to_target(self.parse_primary())
  }
  self.need(LBrace)
  let fields : Array[@ast.PatField] = []
  let mut rest : @ast.Target? = None
  let mut pos_count = 0
  while self.peek() != RBrace {
    let field_line = self.line()
    if self.take(DotDotDot) {
      let r = if is_dest {
        self.nested(() => self.parse_target(true))
      } else {
        @ast.Target::Name(self.parse_name())
      }
      rest = Some(r)
      ignore(self.take(Comma))
      break
    }
    let (key, tgt) : (@ast.PatKey, @ast.Target) = if self.take(Colon) {
      let id = self.parse_name()
      (@ast.PatKey::Named(id.name), @ast.Target::Name(id))
    } else {
      match self.take_field_key() {
        Some(key_name) =>
          (
            @ast.PatKey::Named(key_name),
            self.nested(() => self.parse_target(is_dest)),
          )
        None => {
          let k = @ast.PatKey::Pos(pos_count)
          pos_count += 1
          (k, self.nested(() => self.parse_target(is_dest)))
        }
      }
    }
    let default = if self.take(Assign) { Some(self.parse_expr()) } else { None }
    fields.push({ key, target: tgt, default, line: field_line, })
    if !self.take(Comma) {
      break
    }
  }
  self.need(RBrace)
  @ast.Target::Pattern({ fields, rest, pos_count, line: start_line, })
}

///|
fn Parser::parse_fn_lit(
  self : Parser,
) -> @ast.FnLit raise @diagnostic.SyntaxError {
  let line = self.line()
  self.need(Fn)
  self.need(LParen)
  let params : Array[@ast.Param] = []
  let mut rest : @ast.Ident? = None
  while self.peek() != RParen {
    if self.take(DotDotDot) {
      let id = self.parse_name()
      if id.name == "_" {
        fail(id.line, "parameter name cannot be '_'")
      }
      rest = Some(id)
      ignore(self.take(Comma))
      break
    }
    let id = self.parse_name()
    if id.name == "_" {
      fail(id.line, "parameter name cannot be '_'")
    }
    let default = if self.take(Assign) { Some(self.parse_expr()) } else { None }
    params.push({ name: id, default, })
    if !self.take(Comma) {
      break
    }
  }
  self.need(RParen)
  let body = self.parse_body()
  self.need(End)
  { params, rest, body, line, }
}

///|
fn Parser::parse_control(
  self : Parser,
) -> @ast.Control raise @diagnostic.SyntaxError {
  let start_line = self.line()
  if self.take(If) {
    let branches : Array[@ast.IfBranch] = []
    let mut branch_line = start_line
    while true {
      let cond = self.parse_expr()
      self.need(Then)
      let body = self.parse_body()
      branches.push({ cond, body, line: branch_line, })
      if self.peek() == ElseIf {
        branch_line = self.line()
        ignore(self.advance())
      } else {
        break
      }
    }
    let else_body = if self.take(Else) { Some(self.parse_body()) } else { None }
    self.need(End)
    return @ast.Control::If(branches, else_body, start_line)
  }

  let label : String? = if self.take(At) {
    let id = self.parse_name()
    self.need(Colon)
    Some(id.name)
  } else {
    None
  }

  if self.take(Repeat) {
    let body = self.parse_body()
    self.need(Until)
    let cond = self.parse_expr()
    @ast.Control::Repeat(label, body, cond, start_line)
  } else if self.take(While) {
    let cond = self.parse_expr()
    self.need(Do)
    let body = self.parse_body()
    self.need(End)
    @ast.Control::While(label, cond, body, start_line)
  } else if self.take(For) {
    let target = self.parse_target(false)
    if self.take(Assign) {
      let id = match target {
        Name(id) => id
        _ => fail(start_line, "expected loop variable")
      }
      let start = self.parse_expr()
      self.need(Comma)
      let stop = self.parse_expr()
      let step = if self.take(Comma) { Some(self.parse_expr()) } else { None }
      self.need(Do)
      let body = self.parse_body()
      self.need(End)
      @ast.Control::ForNum(label, id, start, stop, step, body, start_line)
    } else {
      self.need(In)
      let iter = self.parse_expr()
      self.need(Do)
      let body = self.parse_body()
      self.need(End)
      @ast.Control::ForIn(label, target, iter, body, start_line)
    }
  } else {
    self.need(Do)
    let body = self.parse_body()
    self.need(End)
    @ast.Control::Do(label, body, start_line)
  }
}

///|
fn Parser::parse_primary(
  self : Parser,
) -> @ast.Expr raise @diagnostic.SyntaxError {
  let tok = self.peek_token()
  match tok.kind {
    Not => {
      ignore(self.advance())
      return @ast.Expr::Unary(Not, self.parse_expr_prec(11), tok.line)
    }
    Hash => {
      ignore(self.advance())
      return @ast.Expr::Unary(Len, self.parse_expr_prec(11), tok.line)
    }
    Minus => {
      ignore(self.advance())
      return @ast.Expr::Unary(Neg, self.parse_expr_prec(11), tok.line)
    }
    Tilde => {
      ignore(self.advance())
      return @ast.Expr::Unary(BNot, self.parse_expr_prec(11), tok.line)
    }
    DotDotDot =>
      fail(
        tok.line,
        "spread is only valid in table constructors and call arguments",
      )
    _ => ()
  }
  let atom = match tok.kind {
    Nil => {
      ignore(self.advance())
      @ast.Expr::Nil(tok.line)
    }
    True => {
      ignore(self.advance())
      @ast.Expr::Bool(true, tok.line)
    }
    False => {
      ignore(self.advance())
      @ast.Expr::Bool(false, tok.line)
    }
    Num(v) => {
      ignore(self.advance())
      @ast.Expr::Num(v, tok.line)
    }
    Str(v) => {
      ignore(self.advance())
      @ast.Expr::Str(v, tok.line)
    }
    Fn => @ast.Expr::Fn(self.parse_fn_lit())
    Name(_) => @ast.Expr::Name(self.parse_name())
    LParen => {
      let line = self.line()
      ignore(self.advance())
      let inner = self.parse_expr()
      self.need(RParen)
      @ast.Expr::Paren(inner, line)
    }
    If | At | Do | For | While | Repeat =>
      @ast.Expr::Control(self.parse_control())
    LBrace => {
      ignore(self.advance())
      let fields = self.parse_fields(RBrace)
      @ast.Expr::Table(fields, tok.line)
    }
    Const => {
      ignore(self.advance())
      self.need(LBrace)
      let fields = self.parse_fields(RBrace)
      @ast.Expr::ConstTable(fields, tok.line)
    }
    _ => fail(tok.line, "expected expression, got \{kind_name(tok.kind)}")
  }
  self.parse_suffixes(atom)
}

///|
fn Parser::parse_expr_prec(
  self : Parser,
  min_prec : Int32,
) -> @ast.Expr raise @diagnostic.SyntaxError {
  let mut left = self.nested(() => self.parse_primary())
  while true {
    let tok = self.peek_token()
    match bin_op_info(tok.kind) {
      Some((op, prec, right_assoc)) if prec > min_prec => {
        ignore(self.advance())
        let next_min = if right_assoc { prec - 1 } else { prec }
        let right = self.nested(() => self.parse_expr_prec(next_min))
        left = @ast.Expr::Binary(op, left, right, tok.line)
      }
      _ => break
    }
  }
  left
}

///|
fn Parser::parse_expr(self : Parser) -> @ast.Expr raise @diagnostic.SyntaxError {
  self.parse_expr_prec(0)
}

///|
/// Classify an expression at statement start. Only calls, control constructs,
/// assignments and updates are statements; plain values are rejected.
fn Parser::parse_expr_stmt(
  self : Parser,
  first_expr : @ast.Expr,
  start_line : Int32,
) -> @ast.Stmt raise @diagnostic.SyntaxError {
  match first_expr {
    Call(base, fields, call_line) => @ast.Stmt::Call(base, fields, call_line)
    OptChain(base, steps, chain_line) if steps.length() > 0 &&
      (match steps[steps.length() - 1] {
        Call(_, _) => true
        _ => false
      }) => @ast.Stmt::OptCall(base, steps, chain_line)
    Control(ctrl) => @ast.Stmt::Control(ctrl)
    _ => {
      let target = expr_to_target(first_expr)
      match update_op(self.peek()) {
        Some(op) => {
          match target {
            Name(id) if id.name == "_" => fail(start_line, "invalid update")
            Pattern(_) => fail(start_line, "invalid update")
            _ => ()
          }
          ignore(self.advance())
          let val = self.parse_expr()
          @ast.Stmt::Update(target, op, val, start_line)
        }
        None => {
          self.need(Assign)
          let value = self.parse_expr()
          @ast.Stmt::Assign(target, value, start_line)
        }
      }
    }
  }
}

///|
/// A brace-led destination can be a pattern or an indexed constructor.
/// Cache nested pairs during lookahead so even deeply nested assignment
/// patterns need only one linear scan. No expression parsing or backtracking.
fn Parser::brace_has_suffix(self : Parser, start : Int32) -> Bool {
  if self.brace_suffix.get(start) is Some(found) {
    return found
  }
  let stack : Array[Int32] = []
  for i = start; i < self.tokens.length(); i = i + 1 {
    match self.tokens[i].kind {
      LBrace => stack.push(i)
      RBrace => {
        guard stack.pop() is Some(open) else { return false }
        let suffix = i + 1 < self.tokens.length() &&
          (match self.tokens[i + 1].kind {
            Dot | QuestionDot | LBracket | QuestionLBracket | LParen => true
            _ => false
          })
        self.brace_suffix[open] = suffix
        if open == start {
          return suffix
        }
      }
      Eof => break
      _ => ()
    }
  }
  false
}

///|
fn Parser::parse_stmt(self : Parser) -> @ast.Stmt raise @diagnostic.SyntaxError {
  let tok = self.peek_token()
  let start_line = tok.line
  match tok.kind {
    Return => {
      ignore(self.advance())
      let value = if !is_body_end(self.peek()) && self.peek() != Semi {
        Some(self.parse_expr())
      } else {
        None
      }
      @ast.Stmt::Return(value, start_line)
    }
    FatArrow => {
      ignore(self.advance())
      let value = self.parse_expr()
      @ast.Stmt::Yield(value, start_line)
    }
    Break => {
      ignore(self.advance())
      let label : String? = if self.peek() == At && self.peek(offset=2) != Colon {
        ignore(self.advance())
        Some(self.parse_name().name)
      } else {
        None
      }
      let value = if !is_body_end(self.peek()) && self.peek() != Semi {
        Some(self.parse_expr())
      } else {
        None
      }
      @ast.Stmt::Break(label, value, start_line)
    }
    Continue => {
      ignore(self.advance())
      let label : String? = if self.peek() == At && self.peek(offset=2) != Colon {
        ignore(self.advance())
        Some(self.parse_name().name)
      } else {
        None
      }
      @ast.Stmt::Continue(label, start_line)
    }
    Const if self.peek(offset=1) == LBrace &&
      self.brace_has_suffix(self.pos + 1) =>
      self.parse_expr_stmt(self.parse_primary(), start_line)
    Local | Const => {
      let is_const = tok.kind == Const
      ignore(self.advance())
      if is_const {
        match (self.peek(), self.peek(offset=1)) {
          (Name("rec"), Name(_)) => {
            ignore(self.advance())
            let id = self.parse_name()
            self.need(Assign)
            let fn_lit = self.parse_fn_lit()
            return @ast.Stmt::Decl(
              ConstRec,
              @ast.Target::Name(id),
              @ast.Expr::Fn(fn_lit),
              start_line,
            )
          }
          (Name("close"), Name(_)) => {
            ignore(self.advance())
            let id = self.parse_name()
            self.need(Assign)
            let val = self.parse_expr()
            return @ast.Stmt::Decl(
              ConstClose,
              @ast.Target::Name(id),
              val,
              start_line,
            )
          }
          _ => ()
        }
      }
      let target = self.parse_target(false)
      self.need(Assign)
      let value = self.parse_expr()
      let kind : @ast.DeclKind = if is_const { Const } else { Local }
      @ast.Stmt::Decl(kind, target, value, start_line)
    }
    LBrace if !self.brace_has_suffix(self.pos) => {
      let target = self.parse_target(true)
      self.need(Assign)
      let value = self.parse_expr()
      @ast.Stmt::Assign(target, value, start_line)
    }
    _ => self.parse_expr_stmt(self.parse_primary(), start_line)
  }
}

///|
fn Parser::parse_body(
  self : Parser,
) -> @ast.Block raise @diagnostic.SyntaxError {
  let line = self.line()
  let stmts : Array[@ast.Stmt] = []
  while !is_body_end(self.peek()) {
    let stmt = self.nested(() => self.parse_stmt())
    stmts.push(stmt)
    if self.peek() == Semi {
      ignore(self.advance())
    }
    if is_exit_stmt(stmt) {
      break
    }
  }
  { stmts, line, }
}

///|
/// Parse a Zua token stream into an AST block.
pub fn parse(
  tokens : Array[@token.Token],
) -> @ast.Block raise @diagnostic.SyntaxError {
  let parser = { tokens, pos: 0, depth: 0, brace_suffix: Map([]), }
  let chunk = parser.parse_body()
  if parser.peek() != Eof {
    let tok = parser.peek_token()
    fail(tok.line, "unexpected \{kind_name(tok.kind)}")
  }
  chunk
}
