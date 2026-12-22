///|
/// Lexer state operating over `\n`-normalized Unicode scalar values.
priv struct Lexer {
  chars : Array[Char]
  len : Int32
  mut pos : Int32
  mut line : Int32
}

///|
fn normalize_chars(source : String) -> Array[Char] {
  let raw = source.to_array()
  let out : Array[Char] = Array(capacity=raw.length())
  let mut i = 0
  let n = raw.length()
  while i < n {
    let c = raw[i]
    if c == '\r' {
      out.push('\n')
      if i + 1 < n && raw[i + 1] == '\n' {
        i += 2
      } else {
        i += 1
      }
    } else {
      out.push(c)
      i += 1
    }
  }
  out
}

///|
fn Lexer::new(source : String) -> Lexer {
  let chars = normalize_chars(source)
  { chars, len: chars.length(), pos: 0, line: 1, }
}

///|
fn Lexer::is_eof(self : Lexer) -> Bool {
  self.pos >= self.len
}

///|
fn Lexer::peek(self : Lexer) -> Char {
  self.chars[self.pos]
}

///|
fn Lexer::peek_at(self : Lexer, offset : Int32) -> Char? {
  let idx = self.pos + offset
  if idx < self.len {
    Some(self.chars[idx])
  } else {
    None
  }
}

///|
fn Lexer::advance(self : Lexer) -> Char {
  let c = self.chars[self.pos]
  self.pos += 1
  c
}

///|
fn Lexer::slice_string(self : Lexer, start : Int32, end : Int32) -> String {
  let sb = StringBuilder(capacity=end - start)
  let mut i = start
  while i < end {
    sb.write_char(self.chars[i])
    i += 1
  }
  sb.to_string()
}

///|
fn is_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\u{0B}' || c == '\u{0C}'
}

///|
fn is_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
fn is_alpha(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

///|
fn is_ident_start(c : Char) -> Bool {
  is_alpha(c) || c == '_'
}

///|
fn is_ident_cont(c : Char) -> Bool {
  is_alpha(c) || is_digit(c) || c == '_'
}

///|
fn is_num_cont(c : Char) -> Bool {
  is_ident_cont(c) || c == '.'
}

///|
fn hex_value(c : Char) -> Int32? {
  if c >= '0' && c <= '9' {
    Some(c.to_int() - '0'.to_int())
  } else if c >= 'a' && c <= 'f' {
    Some(c.to_int() - 'a'.to_int() + 10)
  } else if c >= 'A' && c <= 'F' {
    Some(c.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn keyword_or_name(word : String) -> @token.TokenKind {
  match word {
    "and" => And
    "break" => Break
    "const" => Const
    "continue" => Continue
    "do" => Do
    "else" => Else
    "elseif" => ElseIf
    "end" => End
    "false" => False
    "fn" => Fn
    "for" => For
    "if" => If
    "in" => In
    "local" => Local
    "nil" => Nil
    "not" => Not
    "or" => Or
    "repeat" => Repeat
    "return" => Return
    "then" => Then
    "true" => True
    "until" => Until
    "while" => While
    _ => Name(word)
  }
}

///|
/// If `self.pos` starts a long-bracket opener `[=*[`, returns the number of
/// `=` signs without advancing. Otherwise returns `None`.
fn Lexer::match_long_open(self : Lexer) -> Int32? {
  if self.is_eof() || self.peek() != '[' {
    return None
  }
  let mut eq = 0
  let mut idx = self.pos + 1
  while idx < self.len && self.chars[idx] == '=' {
    eq += 1
    idx += 1
  }
  if idx < self.len && self.chars[idx] == '[' {
    Some(eq)
  } else {
    None
  }
}

///|
/// Consumes a long bracket string or comment starting at `self.pos` where
/// `match_long_open()` already returned `Some(eq)`.
/// Returns the raw inner content string (with a single immediately-following
/// newline stripped when `strip_leading_newline` is true).
fn Lexer::scan_long(
  self : Lexer,
  eq : Int32,
  strip_leading_newline : Bool,
) -> String raise @diagnostic.SyntaxError {
  let start_line = self.line
  // Skip opening `[` + `eq` `=` + `[`
  self.pos += eq + 2
  if strip_leading_newline && !self.is_eof() && self.peek() == '\n' {
    self.pos += 1
    self.line += 1
  }
  let content_start = self.pos
  while !self.is_eof() {
    let c = self.peek()
    if c == ']' {
      let mut matched = true
      let close_len = eq + 2
      if self.pos + close_len <= self.len {
        let mut k = 0
        while k < eq {
          if self.chars[self.pos + 1 + k] != '=' {
            matched = false
            break
          }
          k += 1
        }
        if matched && self.chars[self.pos + 1 + eq] == ']' {
          let content_end = self.pos
          self.pos += close_len
          return self.slice_string(content_start, content_end)
        }
      }
      self.pos += 1
    } else {
      if c == '\n' {
        self.line += 1
      }
      self.pos += 1
    }
  }
  raise @diagnostic.SyntaxError(start_line, "unfinished long string or comment")
}

///|
fn Lexer::scan_quoted_string(
  self : Lexer,
) -> Bytes raise @diagnostic.SyntaxError {
  let start_line = self.line
  let quote = self.advance()
  let buf = @buffer.Buffer()
  while !self.is_eof() {
    let c = self.advance()
    if c == quote {
      let bytes = buf.to_bytes()
      ignore(@utf8.decode(bytes)) catch {
        _ =>
          raise @diagnostic.SyntaxError(
            start_line, "invalid UTF-8 in string literal",
          )
      }
      return bytes
    }
    if c == '\n' {
      raise @diagnostic.SyntaxError(start_line, "unfinished string")
    }
    if c == '\\' {
      if self.is_eof() {
        raise @diagnostic.SyntaxError(start_line, "unfinished string")
      }
      let esc = self.advance()
      match esc {
        'a' => buf.write_byte(b'\x07')
        'b' => buf.write_byte(b'\x08')
        'f' => buf.write_byte(b'\x0C')
        'n' => buf.write_byte(b'\n')
        'r' => buf.write_byte(b'\r')
        't' => buf.write_byte(b'\t')
        'v' => buf.write_byte(b'\x0B')
        '\\' => buf.write_byte(b'\\')
        '"' => buf.write_byte(b'"')
        '\'' => buf.write_byte(b'\'')
        '\n' => {
          self.line += 1
          buf.write_byte(b'\n')
        }
        'z' =>
          while !self.is_eof() && is_ws(self.peek()) {
            if self.advance() == '\n' {
              self.line += 1
            }
          }
        'x' => {
          if self.pos + 2 > self.len {
            raise @diagnostic.SyntaxError(
              self.line,
              "hexadecimal digit expected",
            )
          }
          let h1 = match hex_value(self.advance()) {
            Some(v) => v
            None =>
              raise @diagnostic.SyntaxError(
                self.line,
                "hexadecimal digit expected",
              )
          }
          let h2 = match hex_value(self.advance()) {
            Some(v) => v
            None =>
              raise @diagnostic.SyntaxError(
                self.line,
                "hexadecimal digit expected",
              )
          }
          buf.write_byte(((h1 << 4) | h2).to_byte())
        }
        'u' => {
          if self.is_eof() || self.advance() != '{' {
            raise @diagnostic.SyntaxError(self.line, "missing '{'")
          }
          let mut code = 0
          let mut digits = 0
          let mut closed = false
          while !self.is_eof() {
            let ch = self.peek()
            if ch == '}' {
              self.pos += 1
              closed = true
              break
            }
            match hex_value(ch) {
              Some(v) => {
                self.pos += 1
                digits += 1
                code = (code << 4) | v
                if code > 0x10FFFF {
                  raise @diagnostic.SyntaxError(
                    self.line,
                    "UTF-8 value too large",
                  )
                }
              }
              None => raise @diagnostic.SyntaxError(self.line, "missing '}'")
            }
          }
          if !closed {
            raise @diagnostic.SyntaxError(start_line, "unfinished string")
          }
          if digits == 0 {
            raise @diagnostic.SyntaxError(
              self.line,
              "hexadecimal digit expected",
            )
          }
          if code >= 0xD800 && code <= 0xDFFF {
            raise @diagnostic.SyntaxError(self.line, "invalid UTF-8 code point")
          }
          match code.to_char() {
            Some(ch) => buf.write_char_utf8(ch)
            None =>
              raise @diagnostic.SyntaxError(
                self.line,
                "invalid UTF-8 code point",
              )
          }
        }
        '0'..<='9' => {
          let mut val = esc.to_int() - '0'.to_int()
          let mut count = 1
          while count < 3 && !self.is_eof() && is_digit(self.peek()) {
            val = val * 10 + (self.advance().to_int() - '0'.to_int())
            count += 1
          }
          if val > 255 {
            raise @diagnostic.SyntaxError(self.line, "decimal escape too large")
          }
          buf.write_byte(val.to_byte())
        }
        _ =>
          raise @diagnostic.SyntaxError(
            self.line,
            "invalid escape sequence '\\" + esc.to_string() + "'",
          )
      }
    } else {
      buf.write_char_utf8(c)
    }
  }
  raise @diagnostic.SyntaxError(start_line, "unfinished string")
}

///|
/// Parses a hexadecimal number literal (already known to start with `0x`/`0X`)
/// into an IEEE 754 `Double`.
fn parse_hex_number(
  raw : String,
  line : Int32,
) -> @token.TokenKind raise @diagnostic.SyntaxError {
  let chars = raw.to_array()
  let n = chars.length()
  let mut i = 2 // skip "0x" / "0X"
  if i >= n {
    raise @diagnostic.SyntaxError(line, "malformed number " + raw)
  }
  // Hex number: 0[xX] (H+ ['.' H*] | '.' H+) ([pP] [+-]? D+)?
  let int_digits : Array[Int32] = []
  let frac_digits : Array[Int32] = []
  while i < n {
    match hex_value(chars[i]) {
      Some(v) => {
        int_digits.push(v)
        i += 1
      }
      None => break
    }
  }
  if i < n && chars[i] == '.' {
    i += 1
    while i < n {
      match hex_value(chars[i]) {
        Some(v) => {
          frac_digits.push(v)
          i += 1
        }
        None => break
      }
    }
  }
  if int_digits.length() == 0 && frac_digits.length() == 0 {
    raise @diagnostic.SyntaxError(line, "malformed number " + raw)
  }
  let mut exp_val = 0
  if i < n && (chars[i] == 'p' || chars[i] == 'P') {
    i += 1
    let mut neg = false
    if i < n && (chars[i] == '+' || chars[i] == '-') {
      neg = chars[i] == '-'
      i += 1
    }
    let exp_start = i
    while i < n && is_digit(chars[i]) {
      let d = chars[i].to_int() - '0'.to_int()
      if exp_val < 100000 {
        exp_val = exp_val * 10 + d
      }
      i += 1
    }
    if i == exp_start {
      raise @diagnostic.SyntaxError(line, "malformed number " + raw)
    }
    if neg {
      exp_val = -exp_val
    }
  }
  if i != n {
    raise @diagnostic.SyntaxError(line, "malformed number " + raw)
  }
  Num(hex_digits_to_double(int_digits, frac_digits, exp_val))
}

///|
/// Converts parsed hex integer/fractional digits and binary exponent into an
/// IEEE 754 `Double` with exact round-to-nearest-even rounding.
fn hex_digits_to_double(
  int_digits : Array[Int32],
  frac_digits : Array[Int32],
  exp_val : Int32,
) -> Double {
  let int_len = int_digits.length()
  let frac_len = frac_digits.length()
  let mut found = false
  let mut msb_exp = 0
  let mut sig : UInt64 = 0UL
  let mut sig_bits = 0
  let mut round_bit = false
  let mut sticky = false
  let feed = fn(bit : Int32, bit_exp : Int32) {
    if !found {
      if bit == 1 {
        found = true
        msb_exp = bit_exp
        sig = 1UL
        sig_bits = 1
      }
    } else if sig_bits < 53 {
      sig = (sig << 1) | bit.to_uint64()
      sig_bits += 1
    } else if sig_bits == 53 {
      round_bit = bit == 1
      sig_bits = 54
    } else if bit == 1 {
      sticky = true
    }
  }
  let mut k = 0
  while k < int_len {
    let d = int_digits[k]
    let base_exp = (int_len - 1 - k) * 4
    let mut b = 3
    while b >= 0 {
      feed((d >> b) & 1, base_exp + b)
      b -= 1
    }
    k += 1
  }
  k = 0
  while k < frac_len {
    let d = frac_digits[k]
    let base_exp = -(k + 1) * 4
    let mut b = 3
    while b >= 0 {
      feed((d >> b) & 1, base_exp + b)
      b -= 1
    }
    k += 1
  }
  if !found {
    return 0.0
  }
  // Left-align sig to 53 bits (MSB at bit 52).
  if sig_bits < 53 {
    sig = sig << (53 - sig_bits)
  }
  let mut e = msb_exp + exp_val
  if e > 1023 {
    return 1.0 / 0.0
  }
  if e >= -1022 {
    if round_bit && (sticky || (sig & 1UL) == 1UL) {
      sig += 1UL
    }
    if sig == 1UL << 53 {
      sig = sig >> 1
      e += 1
    }
    if e > 1023 {
      return 1.0 / 0.0
    }
    let biased = (e + 1023).to_uint64()
    let frac = sig & 0x000F_FFFF_FFFF_FFFFUL
    return ((biased << 52) | frac).reinterpret_as_double()
  }
  // Subnormal or underflow
  let shift = -1022 - e
  if shift > 53 {
    return 0.0
  }
  let mut sub_sig : UInt64 = 0UL
  let mut sub_round = false
  let mut sub_sticky = round_bit || sticky
  if shift == 53 {
    // Bit 52 (the leading 1) lands in the round position; bits 0..51 are sticky.
    sub_round = true
    if (sig & 0x000F_FFFF_FFFF_FFFFUL) != 0UL {
      sub_sticky = true
    }
  } else {
    sub_sig = sig >> shift
    let round_mask = 1UL << (shift - 1)
    sub_round = (sig & round_mask) != 0UL
    if shift > 1 {
      let sticky_mask = round_mask - 1UL
      if (sig & sticky_mask) != 0UL {
        sub_sticky = true
      }
    }
  }
  if sub_round && (sub_sticky || (sub_sig & 1UL) == 1UL) {
    sub_sig += 1UL
  }
  sub_sig.reinterpret_as_double()
}

///|
/// Parses a decimal number literal (already known not to start with `0x`/`0X`).
fn parse_dec_number(
  raw : String,
  line : Int32,
) -> @token.TokenKind raise @diagnostic.SyntaxError {
  let chars = raw.to_array()
  let n = chars.length()
  let mut i = 0
  let mut int_digits = 0
  let mut first_nz = -1
  let mut sig_idx = 0
  while i < n && is_digit(chars[i]) {
    if first_nz < 0 && chars[i] != '0' {
      first_nz = sig_idx
    }
    sig_idx += 1
    int_digits += 1
    i += 1
  }
  let mut frac_digits = 0
  if i < n && chars[i] == '.' {
    i += 1
    while i < n && is_digit(chars[i]) {
      if first_nz < 0 && chars[i] != '0' {
        first_nz = sig_idx
      }
      sig_idx += 1
      frac_digits += 1
      i += 1
    }
  }
  if int_digits == 0 && frac_digits == 0 {
    raise @diagnostic.SyntaxError(line, "malformed number " + raw)
  }
  let mut exp_val = 0
  if i < n && (chars[i] == 'e' || chars[i] == 'E') {
    i += 1
    let mut neg = false
    if i < n && (chars[i] == '+' || chars[i] == '-') {
      neg = chars[i] == '-'
      i += 1
    }
    let exp_start = i
    while i < n && is_digit(chars[i]) {
      let d = chars[i].to_int() - '0'.to_int()
      if exp_val < 100000 {
        exp_val = exp_val * 10 + d
      }
      i += 1
    }
    if i == exp_start {
      raise @diagnostic.SyntaxError(line, "malformed number " + raw)
    }
    if neg {
      exp_val = -exp_val
    }
  }
  if i != n {
    raise @diagnostic.SyntaxError(line, "malformed number " + raw)
  }
  if first_nz < 0 {
    return Num(0.0)
  }
  let d = @string.parse_double(raw) catch {
    _ => {
      // Syntax is already strictly validated; overflow -> +inf, underflow -> 0.0.
      let effective_exp = int_digits - 1 - first_nz + exp_val
      if effective_exp > 0 {
        1.0 / 0.0
      } else {
        0.0
      }
    }
  }
  Num(d)
}

///|
fn Lexer::scan_number(
  self : Lexer,
) -> @token.TokenKind raise @diagnostic.SyntaxError {
  let start = self.pos
  let start_line = self.line
  let is_hex = self.peek() == '0' &&
    (match self.peek_at(1) {
      Some('x') | Some('X') => true
      _ => false
    })
  let is_exp = fn(c : Char) -> Bool {
    if is_hex {
      c == 'p' || c == 'P'
    } else {
      c == 'e' || c == 'E'
    }
  }
  while !self.is_eof() {
    let c = self.peek()
    if !is_num_cont(c) {
      break
    }
    if is_exp(c) {
      match self.peek_at(1) {
        Some('+') | Some('-') => self.pos += 1
        _ => ()
      }
    }
    self.pos += 1
  }
  let raw = self.slice_string(start, self.pos)
  if is_hex {
    parse_hex_number(raw, start_line)
  } else {
    parse_dec_number(raw, start_line)
  }
}

///|
fn Lexer::scan_operator(
  self : Lexer,
) -> @token.TokenKind raise @diagnostic.SyntaxError {
  let line = self.line
  let c0 = self.peek()
  let c1 = self.peek_at(1)
  let c2 = self.peek_at(2)
  // ~= is explicitly forbidden in Zua
  if c0 == '~' && c1 == Some('=') {
    raise @diagnostic.SyntaxError(line, "use '!=' instead of '~='")
  }
  // 3-char operators
  match (c0, c1, c2) {
    ('.', Some('.'), Some('.')) => {
      self.pos += 3
      return DotDotDot
    }
    ('.', Some('.'), Some('=')) => {
      self.pos += 3
      return DotDotEq
    }
    ('/', Some('/'), Some('=')) => {
      self.pos += 3
      return SlashSlashEq
    }
    ('<', Some('<'), Some('=')) => {
      self.pos += 3
      return LtLtEq
    }
    ('>', Some('>'), Some('=')) => {
      self.pos += 3
      return GtGtEq
    }
    _ => ()
  }
  // 2-char operators
  match (c0, c1) {
    ('=', Some('>')) => {
      self.pos += 2
      return FatArrow
    }
    ('=', Some('=')) => {
      self.pos += 2
      return EqEq
    }
    ('!', Some('=')) => {
      self.pos += 2
      return BangEq
    }
    ('<', Some('=')) => {
      self.pos += 2
      return LtEq
    }
    ('>', Some('=')) => {
      self.pos += 2
      return GtEq
    }
    ('<', Some('<')) => {
      self.pos += 2
      return LtLt
    }
    ('>', Some('>')) => {
      self.pos += 2
      return GtGt
    }
    ('/', Some('/')) => {
      self.pos += 2
      return SlashSlash
    }
    ('.', Some('.')) => {
      self.pos += 2
      return DotDot
    }
    ('+', Some('=')) => {
      self.pos += 2
      return PlusEq
    }
    ('-', Some('=')) => {
      self.pos += 2
      return MinusEq
    }
    ('*', Some('=')) => {
      self.pos += 2
      return StarEq
    }
    ('/', Some('=')) => {
      self.pos += 2
      return SlashEq
    }
    ('%', Some('=')) => {
      self.pos += 2
      return PercentEq
    }
    ('^', Some('=')) => {
      self.pos += 2
      return CaretEq
    }
    ('&', Some('=')) => {
      self.pos += 2
      return AmpEq
    }
    ('|', Some('=')) => {
      self.pos += 2
      return PipeEq
    }
    ('?', Some('.')) => {
      self.pos += 2
      return QuestionDot
    }
    ('?', Some('[')) => {
      self.pos += 2
      return QuestionLBracket
    }
    _ => ()
  }
  // Single-char operators & punctuation
  self.pos += 1
  match c0 {
    '+' => Plus
    '-' => Minus
    '*' => Star
    '/' => Slash
    '%' => Percent
    '^' => Caret
    '#' => Hash
    '&' => Amp
    '~' => Tilde
    '|' => Pipe
    '<' => Lt
    '>' => Gt
    '=' => Assign
    '(' => LParen
    ')' => RParen
    '{' => LBrace
    '}' => RBrace
    '[' => LBracket
    ']' => RBracket
    ';' => Semi
    ':' => Colon
    ',' => Comma
    '.' => Dot
    '@' => At
    _ =>
      raise @diagnostic.SyntaxError(
        line,
        "unexpected character '" + c0.to_string() + "'",
      )
  }
}

///|
/// Lexes Zua source text into a sequence of tokens terminated by `Eof`.
pub fn lex(
  source : String,
) -> Array[@token.Token] raise @diagnostic.SyntaxError {
  let lexer = Lexer::new(source)
  let tokens : Array[@token.Token] = []
  while !lexer.is_eof() {
    let c = lexer.peek()
    if is_ws(c) {
      if lexer.advance() == '\n' {
        lexer.line += 1
      }
      continue
    }
    let start_line = lexer.line
    // Comments
    if c == '-' && lexer.peek_at(1) == Some('-') {
      lexer.pos += 2
      match lexer.match_long_open() {
        Some(eq) => ignore(lexer.scan_long(eq, false))
        None =>
          while !lexer.is_eof() && lexer.peek() != '\n' {
            lexer.pos += 1
          }
      }
      continue
    }
    // Long-bracket strings
    if c == '[' {
      match lexer.match_long_open() {
        Some(eq) => {
          let content = lexer.scan_long(eq, true)
          tokens.push({ kind: Str(@utf8.encode(content)), line: start_line, })
          continue
        }
        None => ()
      }
    }
    // Quoted strings
    if c == '"' || c == '\'' {
      let bytes = lexer.scan_quoted_string()
      tokens.push({ kind: Str(bytes), line: start_line, })
      continue
    }
    // Identifiers & keywords
    if is_ident_start(c) {
      let start = lexer.pos
      while !lexer.is_eof() && is_ident_cont(lexer.peek()) {
        lexer.pos += 1
      }
      let word = lexer.slice_string(start, lexer.pos)
      tokens.push({ kind: keyword_or_name(word), line: start_line, })
      continue
    }
    // Numbers
    let starts_dot_digit = c == '.' &&
      (match lexer.peek_at(1) {
        Some(d) => is_digit(d)
        None => false
      })
    if is_digit(c) || starts_dot_digit {
      let kind = lexer.scan_number()
      tokens.push({ kind, line: start_line, })
      continue
    }
    // Operators, punctuation, and errors
    let kind = lexer.scan_operator()
    tokens.push({ kind, line: start_line, })
  }
  tokens.push({ kind: Eof, line: lexer.line, })
  tokens
}
