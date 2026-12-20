///|
/// Maximum metamethod indirection depth for `__index`, `__newindex`, and `__call`.
const MAX_TAG_LOOP : Int32 = 200

///|
/// Look up a raw metamethod on a Value. Primitive types have NO metatables.
pub fn get_metamethod(v : Value, name : String) -> Value {
  match v {
    Table(t) =>
      match t.metatable {
        Some(mt) => mt.raw_get_str(name)
        None => Value::Nil
      }
    _ => Value::Nil
  }
}

///|
/// Look up a binary metamethod on `a`, then `b`.
fn get_bin_metamethod(a : Value, b : Value, name : String) -> Value {
  match get_metamethod(a, name) {
    Nil => get_metamethod(b, name)
    mm => mm
  }
}

///|
/// Exact numeric `<` between Int64 and Double with no rounding errors.
pub fn lt_int_float(i : Int64, f : Double) -> Bool {
  if f.is_nan() {
    false
  } else if f >= MAX_INT64_BOUND_DBL {
    true
  } else if f < MIN_INT64_DBL {
    false
  } else {
    let fl = f.floor()
    let fi = fl.to_int64()
    if fl == f {
      i < fi
    } else {
      i <= fi
    }
  }
}

///|
/// Exact numeric `<` between Double and Int64 with no rounding errors.
pub fn lt_float_int(f : Double, i : Int64) -> Bool {
  if f.is_nan() {
    false
  } else if f < MIN_INT64_DBL {
    true
  } else if f >= MAX_INT64_BOUND_DBL {
    false
  } else {
    let cl = f.ceil()
    let fi = cl.to_int64()
    if cl == f {
      fi < i
    } else {
      fi <= i
    }
  }
}

///|
/// Exact numeric `==` between Int64 and Double.
pub fn eq_int_float(i : Int64, f : Double) -> Bool {
  match float_to_int64_exact(f) {
    Some(fi) => fi == i
    None => false
  }
}

///|
/// Exact numeric `<` between two numeric Values (Int/Float).
pub fn num_lt(a : Value, b : Value) -> Bool {
  match (a, b) {
    (Int(ia), Int(ib)) => ia < ib
    (Float(fa), Float(fb)) => fa < fb
    (Int(ia), Float(fb)) => lt_int_float(ia, fb)
    (Float(fa), Int(ib)) => lt_float_int(fa, ib)
    _ => false
  }
}

///|
/// Exact numeric `<=` between two numeric Values (Int/Float).
pub fn num_le(a : Value, b : Value) -> Bool {
  match (a, b) {
    (Int(ia), Int(ib)) => ia <= ib
    (Float(fa), Float(fb)) => fa <= fb
    (Int(ia), Float(fb)) => !fb.is_nan() && !lt_float_int(fb, ia)
    (Float(fa), Int(ib)) => !fa.is_nan() && !lt_int_float(ib, fa)
    _ => false
  }
}

///|
/// Convert a numeric Value (Int/Float) to Double.
fn num_to_double(v : Value) -> Double? {
  match v {
    Int(i) => Some(i.to_double())
    Float(f) => Some(f)
    _ => None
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
/// Lua floor integer division. Caller must ensure `b != 0L`.
fn int_idiv(a : Int64, b : Int64) -> Int64 {
  if b == -1L {
    // Handles INT64_MIN // -1 == INT64_MIN in two's complement
    0L - a
  } else {
    let q = a / b
    let r = a % b
    if r != 0L && (a < 0L) != (b < 0L) {
      q - 1L
    } else {
      q
    }
  }
}

///|
/// Lua floor integer modulo. Caller must ensure `b != 0L`.
fn int_mod(a : Int64, b : Int64) -> Int64 {
  if b == -1L {
    0L
  } else {
    let r = a % b
    if r != 0L && (a < 0L) != (b < 0L) {
      r + b
    } else {
      r
    }
  }
}

///|
/// Lua float modulo (`luaV_modf`).
fn float_mod(a : Double, b : Double) -> Double {
  let m = a % b
  if m * b < 0.0 {
    m + b
  } else {
    m
  }
}

///|
/// Logical left shift matching Lua 5.3+ (negative shift shifts right; |shift| >= 64 -> 0).
fn shift_left(a : Int64, b : Int64) -> Int64 {
  if b < 0L {
    if b <= -64L {
      0L
    } else {
      let s = (0L - b).to_int()
      (a.reinterpret_as_uint64() >> s).reinterpret_as_int64()
    }
  } else if b >= 64L {
    0L
  } else {
    a << b.to_int()
  }
}

///|
/// Logical right shift matching Lua 5.3+ (negative shift shifts left; |shift| >= 64 -> 0).
fn shift_right(a : Int64, b : Int64) -> Int64 {
  if b == @int64.MIN_VALUE {
    0L
  } else {
    shift_left(a, 0L - b)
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
/// Invoke a unary metamethod with exactly 1 operand synchronously.
/// Yielding across a metamethod is disallowed via `call_sync`.
fn VM::call_unary_mm(
  self : VM,
  mm : Value,
  operand : Value,
) -> Value raise ZuaErr {
  let res = self.call_sync(mm, [operand], None)
  if res.length() > 0 {
    res[0]
  } else {
    Value::Nil
  }
}

///|
/// Invoke a binary metamethod with 2 operands synchronously.
fn VM::call_bin_mm(
  self : VM,
  mm : Value,
  a : Value,
  b : Value,
) -> Value raise ZuaErr {
  let res = self.call_sync(mm, [a, b], None)
  if res.length() > 0 {
    res[0]
  } else {
    Value::Nil
  }
}

///|
/// Invoke `__close(obj, err)` synchronously (no yielding).
pub fn VM::call_close_metamethod(
  self : VM,
  obj : Value,
  err : Value,
) -> Unit raise ZuaErr {
  match get_metamethod(obj, "__close") {
    Nil => ()
    mm => {
      let _ = self.call_sync(mm, [obj, err], None)
    }
  }
}

///|
/// Perform `a + b` with no string/number coercion.
pub fn VM::op_add(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Int(ia), Int(ib)) => Value::Int(ia + ib)
    _ =>
      match (num_to_double(a), num_to_double(b)) {
        (Some(fa), Some(fb)) => Value::Float(fa + fb)
        _ =>
          match get_bin_metamethod(a, b, "__add") {
            Nil =>
              raise err_str(
                "attempt to perform arithmetic on a " +
                type_name(a) +
                " value and a " +
                type_name(b) +
                " value",
              )
            mm => self.call_bin_mm(mm, a, b)
          }
      }
  }
}

///|
/// Perform `a - b` with no string/number coercion.
pub fn VM::op_sub(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Int(ia), Int(ib)) => Value::Int(ia - ib)
    _ =>
      match (num_to_double(a), num_to_double(b)) {
        (Some(fa), Some(fb)) => Value::Float(fa - fb)
        _ =>
          match get_bin_metamethod(a, b, "__sub") {
            Nil =>
              raise err_str(
                "attempt to perform arithmetic on a " +
                type_name(a) +
                " value and a " +
                type_name(b) +
                " value",
              )
            mm => self.call_bin_mm(mm, a, b)
          }
      }
  }
}

///|
/// Perform `a * b` with no string/number coercion.
pub fn VM::op_mul(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Int(ia), Int(ib)) => Value::Int(ia * ib)
    _ =>
      match (num_to_double(a), num_to_double(b)) {
        (Some(fa), Some(fb)) => Value::Float(fa * fb)
        _ =>
          match get_bin_metamethod(a, b, "__mul") {
            Nil =>
              raise err_str(
                "attempt to perform arithmetic on a " +
                type_name(a) +
                " value and a " +
                type_name(b) +
                " value",
              )
            mm => self.call_bin_mm(mm, a, b)
          }
      }
  }
}

///|
/// Perform `a / b` (always produces Float when both operands are numbers).
pub fn VM::op_div(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (num_to_double(a), num_to_double(b)) {
    (Some(fa), Some(fb)) => Value::Float(fa / fb)
    _ =>
      match get_bin_metamethod(a, b, "__div") {
        Nil =>
          raise err_str(
            "attempt to perform arithmetic on a " +
            type_name(a) +
            " value and a " +
            type_name(b) +
            " value",
          )
        mm => self.call_bin_mm(mm, a, b)
      }
  }
}

///|
/// Perform `a // b` (Lua floor division; preserves Int when both operands are Int).
pub fn VM::op_idiv(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Int(ia), Int(ib)) =>
      if ib == 0L {
        raise err_str("attempt to divide by zero")
      } else {
        Value::Int(int_idiv(ia, ib))
      }
    _ =>
      match (num_to_double(a), num_to_double(b)) {
        (Some(fa), Some(fb)) => Value::Float((fa / fb).floor())
        _ =>
          match get_bin_metamethod(a, b, "__idiv") {
            Nil =>
              raise err_str(
                "attempt to perform arithmetic on a " +
                type_name(a) +
                " value and a " +
                type_name(b) +
                " value",
              )
            mm => self.call_bin_mm(mm, a, b)
          }
      }
  }
}

///|
/// Perform `a % b` (Lua floor modulo; preserves Int when both operands are Int).
pub fn VM::op_mod(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Int(ia), Int(ib)) =>
      if ib == 0L {
        raise err_str("attempt to perform 'n%0'")
      } else {
        Value::Int(int_mod(ia, ib))
      }
    _ =>
      match (num_to_double(a), num_to_double(b)) {
        (Some(fa), Some(fb)) => Value::Float(float_mod(fa, fb))
        _ =>
          match get_bin_metamethod(a, b, "__mod") {
            Nil =>
              raise err_str(
                "attempt to perform arithmetic on a " +
                type_name(a) +
                " value and a " +
                type_name(b) +
                " value",
              )
            mm => self.call_bin_mm(mm, a, b)
          }
      }
  }
}

///|
/// Perform `a ^ b` (always produces Float when both operands are numbers).
pub fn VM::op_pow(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (num_to_double(a), num_to_double(b)) {
    (Some(fa), Some(fb)) => Value::Float(@math.pow(fa, fb))
    _ =>
      match get_bin_metamethod(a, b, "__pow") {
        Nil =>
          raise err_str(
            "attempt to perform arithmetic on a " +
            type_name(a) +
            " value and a " +
            type_name(b) +
            " value",
          )
        mm => self.call_bin_mm(mm, a, b)
      }
  }
}

///|
/// Perform `a .. b` (NO number-to-string coercion).
pub fn VM::op_concat(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  match (a, b) {
    (Str(sa), Str(sb)) => Value::Str(concat_bytes(sa, sb))
    _ =>
      match get_bin_metamethod(a, b, "__concat") {
        Nil =>
          raise err_str(
            "attempt to concatenate a " +
            type_name(a) +
            " value and a " +
            type_name(b) +
            " value",
          )
        mm => self.call_bin_mm(mm, a, b)
      }
  }
}

///|
/// Perform binary bitwise op with `__band`/`__bor`/`__bxor`/`__shl`/`__shr` fallback.
fn VM::op_bitwise(
  self : VM,
  a : Value,
  b : Value,
  mm_name : String,
  f : (Int64, Int64) -> Int64,
) -> Value raise ZuaErr {
  match (to_bitwise_int(a), to_bitwise_int(b)) {
    (Some(ia), Some(ib)) => Value::Int(f(ia, ib))
    _ =>
      match get_bin_metamethod(a, b, mm_name) {
        Nil =>
          raise err_str(
            "attempt to perform bitwise operation on a " +
            type_name(a) +
            " value and a " +
            type_name(b) +
            " value",
          )
        mm => self.call_bin_mm(mm, a, b)
      }
  }
}

///|
pub fn VM::op_band(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  self.op_bitwise(a, b, "__band", fn(x, y) { x & y })
}

///|
pub fn VM::op_bor(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  self.op_bitwise(a, b, "__bor", fn(x, y) { x | y })
}

///|
pub fn VM::op_bxor(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  self.op_bitwise(a, b, "__bxor", fn(x, y) { x ^ y })
}

///|
pub fn VM::op_shl(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  self.op_bitwise(a, b, "__shl", shift_left)
}

///|
pub fn VM::op_shr(self : VM, a : Value, b : Value) -> Value raise ZuaErr {
  self.op_bitwise(a, b, "__shr", shift_right)
}

///|
/// Unary `-v` (`__unm` receives 1 operand).
pub fn VM::op_neg(self : VM, v : Value) -> Value raise ZuaErr {
  match v {
    Int(i) => Value::Int(0L - i)
    Float(f) => Value::Float(-f)
    _ =>
      match get_metamethod(v, "__unm") {
        Nil =>
          raise err_str(
            "attempt to perform arithmetic on a " + type_name(v) + " value",
          )
        mm => self.call_unary_mm(mm, v)
      }
  }
}

///|
/// Unary `~v` (`__bnot` receives 1 operand).
pub fn VM::op_bnot(self : VM, v : Value) -> Value raise ZuaErr {
  match to_bitwise_int(v) {
    Some(i) => Value::Int(i.lnot())
    None =>
      match get_metamethod(v, "__bnot") {
        Nil =>
          raise err_str(
            "attempt to perform bitwise operation on a " +
            type_name(v) +
            " value",
          )
        mm => self.call_unary_mm(mm, v)
      }
  }
}

///|
/// Unary `#v` (`__len` receives 1 operand).
pub fn VM::op_len(self : VM, v : Value) -> Value raise ZuaErr {
  match v {
    Str(b) => Value::Int(b.length().to_int64())
    Table(t) =>
      match get_metamethod(v, "__len") {
        Nil => Value::Int(t.raw_span())
        mm => self.call_unary_mm(mm, v)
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
    (Int(ia), Int(ib)) => ia == ib
    (Float(fa), Float(fb)) => fa == fb
    (Int(ia), Float(fb)) => eq_int_float(ia, fb)
    (Float(fa), Int(ib)) => eq_int_float(ib, fa)
    (Str(sa), Str(sb)) => sa == sb
    (Closure(ca), Closure(cb)) => ca.id == cb.id
    (NativeFn(na), NativeFn(nb)) => na.id == nb.id
    (Thread(ta), Thread(tb)) => ta.id == tb.id
    (Table(ta), Table(tb)) =>
      if ta.id == tb.id {
        true
      } else {
        match get_bin_metamethod(a, b, "__eq") {
          Nil => false
          mm => is_truthy(self.call_bin_mm(mm, a, b))
        }
      }
    _ => false
  }
}

///|
/// Strict less-than `a < b` (always returns Bool; `__lt` coerced by truthiness).
pub fn VM::val_lt(self : VM, a : Value, b : Value) -> Bool raise ZuaErr {
  match (a, b) {
    (Int(_), Int(_))
    | (Float(_), Float(_))
    | (Int(_), Float(_))
    | (Float(_), Int(_)) => num_lt(a, b)
    (Str(sa), Str(sb)) => bytes_cmp(sa, sb) < 0
    _ =>
      match get_bin_metamethod(a, b, "__lt") {
        Nil =>
          raise err_str(
            "attempt to compare " + type_name(a) + " with " + type_name(b),
          )
        mm => is_truthy(self.call_bin_mm(mm, a, b))
      }
  }
}

///|
/// Less-or-equal `a <= b` (always returns Bool; `__le` coerced by truthiness).
pub fn VM::val_le(self : VM, a : Value, b : Value) -> Bool raise ZuaErr {
  match (a, b) {
    (Int(_), Int(_))
    | (Float(_), Float(_))
    | (Int(_), Float(_))
    | (Float(_), Int(_)) => num_le(a, b)
    (Str(sa), Str(sb)) => bytes_cmp(sa, sb) <= 0
    _ =>
      match get_bin_metamethod(a, b, "__le") {
        Nil =>
          raise err_str(
            "attempt to compare " + type_name(a) + " with " + type_name(b),
          )
        mm => is_truthy(self.call_bin_mm(mm, a, b))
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
            match get_metamethod(cur, "__index") {
              Nil => return Value::Nil
              Table(_) as next_tbl => cur = next_tbl
              mm => {
                let res = self.call_sync(mm, [cur, key], None)
                return if res.length() > 0 { res[0] } else { Value::Nil }
              }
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
        let existing = t.raw_get(key)
        match existing {
          Nil =>
            match get_metamethod(cur, "__newindex") {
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
