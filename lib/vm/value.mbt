///|
/// Runtime value error carrying any Zua Value (no file:line prefix added at raise time).
pub(all) suberror ZuaErr {
  ZuaErr(Value)
}

///|
/// Create a ZuaErr from a UTF-8 string message.
pub fn err_str(msg : String) -> ZuaErr {
  ZuaErr(Value::Str(@utf8.encode(msg)))
}

///|
/// Runtime representation of a Zua value.
pub(all) enum Value {
  Nil
  Bool(Bool)
  Int(Int64)
  Float(Double)
  Str(Bytes)
  Table(ZTable)
  Closure(ZClosure)
  NativeFn(ZNativeFn)
  Thread(ZThread)
}

///|
/// Normalized hashable key for ZTable.
/// Finite exact-integer Floats within Int64 range are normalized to `Int`.
/// Reference types use their unique Int64 `id` for WasmGC-safe identity hashing.
#derive(Eq, Hash)
pub(all) enum TableKey {
  Int(Int64)
  Float(Double)
  Bool(Bool)
  Str(Bytes)
  Table(Int64)
  Closure(Int64)
  NativeFn(Int64)
  Thread(Int64)
}

///|
/// Maximum index where a table eagerly grows its dense 0-based array part.
const MAX_ARRAY_LEN : Int32 = 1048576

///|
/// Maximum span allowed for `std.table.unpack`.
pub const MAX_UNPACK : Int64 = 1048576L

///|
/// Minimum exact Double representing -2^63 (`Int64::MIN_VALUE`).
const MIN_INT64_DBL : Double = -9223372036854775808.0

///|
/// Smallest Double >= 2^63 (strict upper bound for Int64 values).
const MAX_INT64_BOUND_DBL : Double = 9223372036854775808.0

///|
/// Convert a Double to Int64 iff it is finite, integral, and in exact Int64 range.
/// `-0.0` normalizes to `0L`.
pub fn float_to_int64_exact(f : Double) -> Int64? {
  if f.is_nan() || f.is_inf() {
    return None
  }
  if f.floor() != f {
    return None
  }
  if f < MIN_INT64_DBL || f >= MAX_INT64_BOUND_DBL {
    return None
  }
  let i = f.to_int64()
  Some(i)
}

///|
/// Convert a Value to a bitwise Int64 (Int or exact-integer Float).
pub fn to_bitwise_int(v : Value) -> Int64? {
  match v {
    Int(i) => Some(i)
    Float(f) => float_to_int64_exact(f)
    _ => None
  }
}

///|
/// Convert a Value to a normalized TableKey, or None for Nil and NaN.
pub fn value_to_key(v : Value) -> TableKey? {
  match v {
    Nil => None
    Bool(b) => Some(TableKey::Bool(b))
    Int(i) => Some(TableKey::Int(i))
    Float(f) =>
      if f.is_nan() {
        None
      } else {
        match float_to_int64_exact(f) {
          Some(i) => Some(TableKey::Int(i))
          None => Some(TableKey::Float(f))
        }
      }
    Str(s) => Some(TableKey::Str(s))
    Table(t) => Some(TableKey::Table(t.id))
    Closure(c) => Some(TableKey::Closure(c.id))
    NativeFn(n) => Some(TableKey::NativeFn(n.id))
    Thread(th) => Some(TableKey::Thread(th.id))
  }
}

///|
/// Reconstruct a Value for a TableKey (reference keys are looked up via `key_vals`).
fn key_to_value(k : TableKey, key_vals : Map[TableKey, Value]) -> Value {
  match k {
    Int(i) => Value::Int(i)
    Float(f) => Value::Float(f)
    Bool(b) => Value::Bool(b)
    Str(s) => Value::Str(s)
    _ =>
      match key_vals.get(k) {
        Some(v) => v
        None => Value::Nil
      }
  }
}

///|
/// Mutable zero-based sparse table with bounded dense array part and exact cached raw span.
pub(all) struct ZTable {
  id : Int64
  mut metatable : ZTable?
  arr : Array[Value]
  hash : Map[TableKey, Value]
  /// Stores original reference Value for non-primitive TableKeys so raw_entries() preserves them.
  ref_keys : Map[TableKey, Value]
  mut has_max_pos : Bool
  mut max_pos_key : Int64
  mut span_dirty : Bool
}

///|
/// Create an empty ZTable with the given unique object ID.
pub fn ZTable::new(id : Int64) -> ZTable {
  {
    id,
    metatable: None,
    arr: [],
    hash: {},
    ref_keys: {},
    has_max_pos: false,
    max_pos_key: 0L,
    span_dirty: false,
  }
}

///|
/// Raw get bypassing metamethods.
pub fn ZTable::raw_get(self : ZTable, key : Value) -> Value {
  match value_to_key(key) {
    None => Value::Nil
    Some(TableKey::Int(k)) =>
      if k >= 0L && k < self.arr.length().to_int64() {
        self.arr[k.to_int()]
      } else {
        match self.hash.get(TableKey::Int(k)) {
          Some(v) => v
          None => Value::Nil
        }
      }
    Some(tk) =>
      match self.hash.get(tk) {
        Some(v) => v
        None => Value::Nil
      }
  }
}

///|
/// Raw get by UTF-8 string key bypassing metamethods.
pub fn ZTable::raw_get_str(self : ZTable, name : String) -> Value {
  let b = @utf8.encode(name)
  match self.hash.get(TableKey::Str(b)) {
    Some(v) => v
    None => Value::Nil
  }
}

///|
/// Raw set by UTF-8 string key bypassing metamethods.
pub fn ZTable::raw_set_str(
  self : ZTable,
  name : String,
  val : Value,
) -> Unit raise ZuaErr {
  self.raw_set(Value::Str(@utf8.encode(name)), val)
}

///|
/// Recompute cached max non-negative Int64 key.
fn ZTable::recompute_max_pos(self : ZTable) -> Unit {
  let mut found = false
  let mut max_k = 0L
  for i = self.arr.length() - 1; i >= 0; i = i - 1 {
    match self.arr[i] {
      Nil => ()
      _ => {
        found = true
        max_k = i.to_int64()
        break
      }
    }
  }
  self.hash.each(fn(k, _v) {
    match k {
      TableKey::Int(ki) =>
        if ki >= 0L && (!found || ki > max_k) {
          found = true
          max_k = ki
        }
      _ => ()
    }
  })
  self.has_max_pos = found
  self.max_pos_key = max_k
  self.span_dirty = false
}

///|
/// Exact raw span: `1 + max stored non-negative Int64 key`, or `0` if none.
/// Raises `"table span overflow"` if `Int64::MAX_VALUE` is stored.
pub fn ZTable::raw_span(self : ZTable) -> Int64 raise ZuaErr {
  if self.span_dirty {
    self.recompute_max_pos()
  }
  if !self.has_max_pos {
    0L
  } else if self.max_pos_key == @int64.MAX_VALUE {
    raise err_str("table span overflow")
  } else {
    self.max_pos_key + 1L
  }
}

///|
/// Raw set bypassing metamethods. Rejects Nil and NaN keys.
pub fn ZTable::raw_set(
  self : ZTable,
  key : Value,
  val : Value,
) -> Unit raise ZuaErr {
  let tk = match value_to_key(key) {
    Some(k) => k
    None =>
      match key {
        Nil => raise err_str("table index is nil")
        _ => raise err_str("table index is NaN")
      }
  }
  let is_nil = match val {
    Nil => true
    _ => false
  }
  match tk {
    TableKey::Int(k) =>
      if k >= 0L && k < self.arr.length().to_int64() {
        let idx = k.to_int()
        self.arr[idx] = val
        if is_nil {
          // Trim trailing nils from dense array part
          while self.arr.length() > 0 {
            match self.arr[self.arr.length() - 1] {
              Nil => {
                let _ = self.arr.pop()
              }
              _ => break
            }
          }
          if !self.span_dirty && self.has_max_pos && k == self.max_pos_key {
            self.span_dirty = true
          }
        } else if !self.span_dirty &&
          (!self.has_max_pos || k > self.max_pos_key) {
          self.has_max_pos = true
          self.max_pos_key = k
        }
      } else if is_nil {
        let _ = self.hash.remove(tk)
        if k >= 0L &&
          !self.span_dirty &&
          self.has_max_pos &&
          k == self.max_pos_key {
          self.span_dirty = true
        }
      } else if k >= 0L &&
        k < MAX_ARRAY_LEN.to_int64() &&
        (k < 64L || k.to_int() <= self.arr.length() * 2 + 16) {
        let target = k.to_int()
        let old_len = self.arr.length()
        for i = old_len; i < target; i = i + 1 {
          let ik = TableKey::Int(i.to_int64())
          match self.hash.get(ik) {
            Some(existing) => {
              self.arr.push(existing)
              self.hash.remove(ik)
            }
            None => self.arr.push(Value::Nil)
          }
        }
        self.hash.remove(tk)
        self.arr.push(val)
        if !self.span_dirty && (!self.has_max_pos || k > self.max_pos_key) {
          self.has_max_pos = true
          self.max_pos_key = k
        }
      } else {
        self.hash[tk] = val
        if k >= 0L &&
          !self.span_dirty &&
          (!self.has_max_pos || k > self.max_pos_key) {
          self.has_max_pos = true
          self.max_pos_key = k
        }
      }
    _ =>
      if is_nil {
        self.hash.remove(tk)
        self.ref_keys.remove(tk)
      } else {
        self.hash[tk] = val
        match tk {
          TableKey::Table(_)
          | TableKey::Closure(_)
          | TableKey::NativeFn(_)
          | TableKey::Thread(_) => self.ref_keys[tk] = key
          _ => ()
        }
      }
  }
}

///|
/// Snapshot of all stored raw entries as `(key, value)` pairs.
pub fn ZTable::raw_entries(self : ZTable) -> Array[(Value, Value)] {
  let out : Array[(Value, Value)] = []
  for i = 0; i < self.arr.length(); i = i + 1 {
    match self.arr[i] {
      Nil => ()
      v => out.push((Value::Int(i.to_int64()), v))
    }
  }
  self.hash.each(fn(k, v) { out.push((key_to_value(k, self.ref_keys), v)) })
  out
}

///|
/// State of a mutable upvalue cell.
pub(all) enum UpvalState {
  Open(ZThread, Int32)
  Closed(Value)
}

///|
/// Mutable upvalue cell shared across closures capturing the same local slot.
pub(all) struct Upval {
  mut state : UpvalState
}

///|
/// Compiled Zua closure instance.
pub(all) struct ZClosure {
  id : Int64
  proto : @bytecode.Proto
  upvals : Array[Upval]
  require_fn : Value
}

///|
/// Native function callable from Zua.
pub(all) struct ZNativeFn {
  id : Int64
  name : String
  param_names : Array[Bytes]
  has_rest : Bool
  func : (VM, Array[Value], ZTable?) -> Array[Value] raise ZuaErr
}

///|
/// Coroutine execution status (matching Lua 5.5).
pub(all) enum ThreadStatus {
  Suspended
  Running
  Normal
  Dead
}

///|
/// Single call frame on a thread's stack.
pub(all) struct CallFrame {
  closure : ZClosure?
  mut pc : Int32
  base : Int32
  ret_base : Int32
  nresults : Int32 // -1 = MULTRET
  is_pcall : Bool
  is_root : Bool
  tbc_slots : Array[Int32] // absolute stack indices of registered close handles
  max_top : Int32
}

///|
/// Stackful coroutine thread.
pub(all) struct ZThread {
  id : Int64
  mut status : ThreadStatus
  stack : Array[Value]
  frames : Array[CallFrame]
  open_upvals : Array[Upval]
  mut multi_top : Int32
  mut pending_err : Value?
  mut init_fn : Value?
  /// Saved yield resumption target when suspended.
  mut yield_ret_base : Int32
  mut yield_nresults : Int32
  mut yield_wrap_pcall : Bool
  mut yield_is_root : Bool
}

///|
/// Create a new ZThread.
pub fn ZThread::new(id : Int64, init_fn : Value?) -> ZThread {
  {
    id,
    status: ThreadStatus::Suspended,
    stack: [],
    frames: [],
    open_upvals: [],
    multi_top: 0,
    pending_err: None,
    init_fn,
    yield_ret_base: 0,
    yield_nresults: -1,
    yield_wrap_pcall: false,
    yield_is_root: false,
  }
}

///|
/// Ensure a thread's stack has at least `needed` slots, padding with Nil.
pub fn ZThread::ensure_stack(self : ZThread, needed : Int32) -> Unit {
  while self.stack.length() < needed {
    self.stack.push(Value::Nil)
  }
}

///|
/// Module resolution target returned by the Host.
pub(all) enum ModuleTarget {
  Authorized(String, () -> String raise ZuaErr)
  Std(String)
  Denied(String)
}

///|
/// Host environment callbacks for I/O, module authorization, and compilation.
pub(all) struct Host {
  print_line : (String) -> Unit
  resolve_module : (String) -> ModuleTarget
  compile_source : (String, String) -> @bytecode.Proto raise ZuaErr
}

///|
/// Truthiness rule: only Nil and Bool(false) are falsy.
pub fn is_truthy(v : Value) -> Bool {
  match v {
    Nil => false
    Bool(false) => false
    _ => true
  }
}

///|
/// Return the Zua type name for a Value.
pub fn type_name(v : Value) -> String {
  match v {
    Nil => "nil"
    Bool(_) => "boolean"
    Int(_) | Float(_) => "number"
    Str(_) => "string"
    Table(_) => "table"
    Closure(_) | NativeFn(_) => "function"
    Thread(_) => "thread"
  }
}

///|
/// Trim trailing Nil values from a result array in-place and return it.
pub fn trim_nils(vals : Array[Value]) -> Array[Value] {
  while vals.length() > 0 {
    match vals[vals.length() - 1] {
      Nil => {
        let _ = vals.pop()
      }
      _ => break
    }
  }
  vals
}

///|
/// Decode UTF-8 bytes to String lossily (invalid sequences become U+FFFD).
pub fn bytes_to_string_lossy(b : Bytes) -> String {
  @utf8.decode_lossy(b)
}

///|
/// Format an Int64 as lowercase hexadecimal without prefix.
fn int64_to_hex(n : Int64) -> String {
  if n == 0L {
    return "0"
  }
  let digits = "0123456789abcdef"
  let buf : Array[UInt16] = []
  let mut u = n.reinterpret_as_uint64()
  while u != 0UL {
    let idx = (u & 0xfUL).to_int()
    buf.push(digits[idx])
    u = u >> 4
  }
  let out = StringBuilder()
  for i = buf.length() - 1; i >= 0; i = i - 1 {
    out.write_char(buf[i].to_int().unsafe_to_char())
  }
  out.to_string()
}

///|
/// Format a Double matching Lua output (e.g. `1.0`, `2.5`, `inf`, `-inf`, `nan`).
fn format_float(f : Double) -> String {
  if f.is_nan() {
    "nan"
  } else if f.is_pos_inf() {
    "inf"
  } else if f.is_neg_inf() {
    "-inf"
  } else if f == 0.0 {
    if f.reinterpret_as_int64() < 0L {
      "-0.0"
    } else {
      "0.0"
    }
  } else {
    let s = f.to_string()
    let mut has_dot_or_exp = false
    for i = 0; i < s.length(); i = i + 1 {
      let c = s[i]
      if c == '.' || c == 'e' || c == 'E' {
        has_dot_or_exp = true
        break
      }
    }
    if has_dot_or_exp {
      s
    } else {
      s + ".0"
    }
  }
}

///|
/// Format a Zua Value as a display String.
pub fn format_value(v : Value) -> String {
  match v {
    Nil => "nil"
    Bool(true) => "true"
    Bool(false) => "false"
    Int(i) => i.to_string()
    Float(f) => format_float(f)
    Str(b) => bytes_to_string_lossy(b)
    Table(t) => "table: 0x" + int64_to_hex(t.id)
    Closure(c) => "function: 0x" + int64_to_hex(c.id)
    NativeFn(n) => "function: " + n.name
    Thread(th) => "thread: 0x" + int64_to_hex(th.id)
  }
}
