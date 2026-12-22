///|
/// Maximum metamethod indirection depth for `__index`, `__newindex`, and `__call`.
const MAX_TAG_LOOP : Int32 = 200

///|
/// Look up a raw metamethod on a Value. Primitive types have NO metatables.
pub fn get_metamethod(v : Value, name : Bytes) -> Value {
  match v {
    Table(t) =>
      match t.metatable {
        Some(mt) => mt.raw_get_bytes(name)
        None => Value::Nil
      }
    _ => Value::Nil
  }
}

///|
/// Look up a binary metamethod on `a`, then `b`.
fn get_bin_metamethod(a : Value, b : Value, name : Bytes) -> Value {
  match get_metamethod(a, name) {
    Nil => get_metamethod(b, name)
    mm => mm
  }
}

///|
/// Compare two Bytes lexicographically (unsigned byte order).
fn bytes_cmp(a : Bytes, b : Bytes) -> Int32 {
  let la = a.length()
  let lb = b.length()
  let lim = if la < lb { la } else { lb }
  for i = 0; i < lim; i = i + 1 {
    let ba = a[i].to_int()
    let bb = b[i].to_int()
    if ba < bb {
      return -1
    } else if ba > bb {
      return 1
    }
  }
  if la < lb {
    -1
  } else if la > lb {
    1
  } else {
    0
  }
}

///|
/// Lua floor modulo on IEEE 754 Doubles.
fn float_mod(a : Double, b : Double) -> Double {
  let m = a % b
  if m == 0.0 {
    0.0
  } else if m * b < 0.0 {
    m + b
  } else {
    m
  }
}

///|
/// Concatenate two Bytes values.
fn concat_bytes(a : Bytes, b : Bytes) -> Bytes {
  let buf = @buffer.Buffer(capacity=a.length() + b.length())
  buf.write_bytesview(a[:])
  buf.write_bytesview(b[:])
  buf.to_bytes()
}

///|
/// Invoke `__close(obj, err)` synchronously (no yielding).
pub fn VM::call_close_metamethod(
  self : VM,
  obj : Value,
  err : Value,
) -> Unit raise ZuaErr {
  match get_metamethod(obj, b"__close") {
    Nil => ()
    mm => {
      let _ = self.call_sync(mm, [obj, err], None)
    }
  }
}

///|
/// Apply a binary metamethod, or report that `a` and `b` do not support `verb`.
fn VM::binary_metamethod(
  self : VM,
  a : Value,
  b : Value,
  event : Bytes,
  verb : String,
) -> Value raise ZuaErr {
  match get_bin_metamethod(a, b, event) {
    Nil =>
      raise err_str(
        "attempt to \{verb} a \{type_name(a)} value and a \{type_name(b)} value",
      )
    mm => self.call_sync(mm, [a, b], None)
  }
}

///|
/// `a + b`, with no string coercion.
pub fn VM::op_add(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(x + y)
    _ => self.binary_metamethod(a, b, b"__add", "perform arithmetic on")
  }
}

///|
/// `a - b`
pub fn VM::op_sub(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(x - y)
    _ => self.binary_metamethod(a, b, b"__sub", "perform arithmetic on")
  }
}

///|
/// `a * b`
pub fn VM::op_mul(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(x * y)
    _ => self.binary_metamethod(a, b, b"__mul", "perform arithmetic on")
  }
}

///|
/// `a / b`
pub fn VM::op_div(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(x / y)
    _ => self.binary_metamethod(a, b, b"__div", "perform arithmetic on")
  }
}

///|
/// `a // b` (floor division)
pub fn VM::op_idiv(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num((x / y).floor())
    _ => self.binary_metamethod(a, b, b"__idiv", "perform arithmetic on")
  }
}

///|
/// `a % b` (floor modulo)
pub fn VM::op_mod(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(float_mod(x, y))
    _ => self.binary_metamethod(a, b, b"__mod", "perform arithmetic on")
  }
}

///|
/// `a ^ b`
pub fn VM::op_pow(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(@math.pow(x, y))
    _ => self.binary_metamethod(a, b, b"__pow", "perform arithmetic on")
  }
}

///|
/// `a .. b`, with no number coercion.
pub fn VM::op_concat(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Str(x), Str(y)) => Value::Str(concat_bytes(x, y))
    _ => self.binary_metamethod(a, b, b"__concat", "concatenate")
  }
}

///|
/// Apply a 32-bit signed operation to two numbers.
fn int32_op(x : Double, y : Double, f : (Int32, Int32) -> Int32) -> Double {
  f(double_to_int32(x), double_to_int32(y)).to_double()
}

///|
/// `a & b`
pub fn VM::op_band(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(int32_op(x, y, fn(i, j) { i & j }))
    _ => self.binary_metamethod(a, b, b"__band", "perform bitwise operation on")
  }
}

///|
/// `a | b`
pub fn VM::op_bor(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(int32_op(x, y, fn(i, j) { i | j }))
    _ => self.binary_metamethod(a, b, b"__bor", "perform bitwise operation on")
  }
}

///|
/// `a ~ b`
pub fn VM::op_bxor(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(int32_op(x, y, fn(i, j) { i ^ j }))
    _ => self.binary_metamethod(a, b, b"__bxor", "perform bitwise operation on")
  }
}

///|
/// `a << b`
pub fn VM::op_shl(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(int32_op(x, y, fn(i, j) { i << (j & 31) }))
    _ => self.binary_metamethod(a, b, b"__shl", "perform bitwise operation on")
  }
}

///|
/// `a >> b` (arithmetic shift)
pub fn VM::op_shr(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Num(x), Num(y)) => Value::Num(int32_op(x, y, fn(i, j) { i >> (j & 31) }))
    _ => self.binary_metamethod(a, b, b"__shr", "perform bitwise operation on")
  }
}

///|
/// Unary `-v` (`__unm` receives 1 operand).
pub fn VM::op_neg(self : VM, v : Value) -> Value raise ZuaErr {
  match v {
    Num(f) => Value::Num(-f)
    _ =>
      match get_metamethod(v, b"__unm") {
        Nil =>
          raise err_str(
            "attempt to perform arithmetic on a " + type_name(v) + " value",
          )
        mm => self.call_sync(mm, [v], None)
      }
  }
}

///|
/// Unary `~v` (32-bit signed bitwise NOT; `__bnot` receives 1 operand).
pub fn VM::op_bnot(self : VM, v : Value) -> Value raise ZuaErr {
  match v {
    Num(f) => Value::Num(double_to_int32(f).lnot().to_double())
    _ =>
      match get_metamethod(v, b"__bnot") {
        Nil =>
          raise err_str(
            "attempt to perform bitwise operation on a " +
            type_name(v) +
            " value",
          )
        mm => self.call_sync(mm, [v], None)
      }
  }
}

///|
/// Unary `#v` (`__len` receives 1 operand).
pub fn VM::op_len(self : VM, v : Value) -> Value raise ZuaErr {
  match v {
    Str(b) => Value::Num(utf8_scalar_len(b).to_double())
    Table(t) =>
      match get_metamethod(v, b"__len") {
        Nil => Value::Num(t.raw_span().to_double())
        mm => self.call_sync(mm, [v], None)
      }
    _ => raise err_str("attempt to get length of a " + type_name(v) + " value")
  }
}

///|
/// Equality `a == b` (always returns Bool; `__eq` coerced by truthiness).
pub fn VM::val_eq(self : VM, a : Value, b : Value) -> Bool raise ZuaErr {
  match (a, b) {
    (Nil, Nil) => true
    (Bool(ba), Bool(bb)) => ba == bb
    (Num(fa), Num(fb)) => fa == fb
    (Str(sa), Str(sb)) => sa == sb
    (Closure(ca), Closure(cb)) => ca.id == cb.id
    (NativeFn(na), NativeFn(nb)) => na.id == nb.id
    (Thread(ta), Thread(tb)) => ta.id == tb.id
    (Table(ta), Table(tb)) =>
      if ta.id == tb.id {
        true
      } else {
        match get_bin_metamethod(a, b, b"__eq") {
          Nil => false
          mm => is_truthy(self.call_sync(mm, [a, b], None))
        }
      }
    _ => false
  }
}

///|
/// Strict less-than `a < b` (always returns Bool; `__lt` coerced by truthiness).
pub fn VM::val_lt(self : VM, a : Value, b : Value) -> Bool raise ZuaErr {
  match (a, b) {
    (Num(fa), Num(fb)) => fa < fb
    (Str(sa), Str(sb)) => bytes_cmp(sa, sb) < 0
    _ =>
      match get_bin_metamethod(a, b, b"__lt") {
        Nil =>
          raise err_str(
            "attempt to compare " + type_name(a) + " with " + type_name(b),
          )
        mm => is_truthy(self.call_sync(mm, [a, b], None))
      }
  }
}

///|
/// Less-or-equal `a <= b` (always returns Bool; `__le` coerced by truthiness).
pub fn VM::val_le(self : VM, a : Value, b : Value) -> Bool raise ZuaErr {
  match (a, b) {
    (Num(fa), Num(fb)) => fa <= fb
    (Str(sa), Str(sb)) => bytes_cmp(sa, sb) <= 0
    _ =>
      match get_bin_metamethod(a, b, b"__le") {
        Nil =>
          raise err_str(
            "attempt to compare " + type_name(a) + " with " + type_name(b),
          )
        mm => is_truthy(self.call_sync(mm, [a, b], None))
      }
  }
}

///|
/// Table lookup following `__index` chains or calling `__index(tbl, key)`.
/// Primitive types have NO metatables and raise an error immediately.
pub fn VM::get_table(self : VM, tbl : Value, key : Value) -> Value raise ZuaErr {
  let mut cur = tbl
  for _step = 0; _step < MAX_TAG_LOOP; _step = _step + 1 {
    match cur {
      Table(t) => {
        let v = t.raw_get(key)
        match v {
          Nil =>
            match get_metamethod(cur, b"__index") {
              Nil => return Value::Nil
              Table(_) as next_tbl => cur = next_tbl
              mm => return self.call_sync(mm, [cur, key], None)
            }
          _ => return v
        }
      }
      _ => raise err_str("attempt to index a " + type_name(cur) + " value")
    }
  }
  raise err_str("'__index' chain too long; possible loop")
}

///|
/// Table assignment following `__newindex` chains or calling `__newindex(tbl, key, val)`.
/// Primitive types have NO metatables and raise an error immediately.
pub fn VM::set_table(
  self : VM,
  tbl : Value,
  key : Value,
  val : Value,
) -> Unit raise ZuaErr {
  let mut cur = tbl
  for _step = 0; _step < MAX_TAG_LOOP; _step = _step + 1 {
    match cur {
      Table(t) => {
        t.require_mutable()
        let existing = t.raw_get(key)
        match existing {
          Nil =>
            match get_metamethod(cur, b"__newindex") {
              Nil => {
                t.raw_set(key, val)
                return
              }
              Table(_) as next_tbl => cur = next_tbl
              mm => {
                let _ = self.call_sync(mm, [cur, key, val], None)
                return
              }
            }
          _ => {
            t.raw_set(key, val)
            return
          }
        }
      }
      _ => raise err_str("attempt to index a " + type_name(cur) + " value")
    }
  }
  raise err_str("'__newindex' chain too long; possible loop")
}
