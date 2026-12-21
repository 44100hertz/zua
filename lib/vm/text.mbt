///|
/// Text positions count scalar values; byte positions count the original UTF-8
/// octets. Keep only a cursor, not an offset table proportional to the input.
/// Strings entering from Zua are validated at construction. The scalar decoder
/// also checks sequences supplied directly by a host via Value::Str.
fn utf8_error() -> ZuaErr {
  err_str("invalid UTF-8 string")
}

///|
fn is_utf8_continuation(byte : Byte) -> Bool {
  (byte.to_int() & 0xC0) == 0x80
}

///|
/// Return the byte offset immediately after the scalar starting at `i`.
/// Validates the scalar's UTF-8 encoding (rejects overlongs, surrogates, and
/// values above U+10FFFF as well as truncated or stray sequences).
fn utf8_scalar_end(b : BytesView, i : Int32) -> Int32 raise ZuaErr {
  let n = b.length()
  let c = b[i].to_int()
  if c < 0x80 {
    return i + 1
  }
  if c >= 0xC2 && c <= 0xDF {
    if i + 1 >= n || !is_utf8_continuation(b[i + 1]) {
      raise utf8_error()
    }
    return i + 2
  }
  if c >= 0xE0 && c <= 0xEF {
    if i + 2 >= n {
      raise utf8_error()
    }
    let b1 = b[i + 1].to_int()
    let first_ok = if c == 0xE0 {
      b1 >= 0xA0 && b1 <= 0xBF
    } else if c == 0xED {
      b1 >= 0x80 && b1 <= 0x9F
    } else {
      b1 >= 0x80 && b1 <= 0xBF
    }
    if !first_ok || !is_utf8_continuation(b[i + 2]) {
      raise utf8_error()
    }
    return i + 3
  }
  if c >= 0xF0 && c <= 0xF4 {
    if i + 3 >= n {
      raise utf8_error()
    }
    let b1 = b[i + 1].to_int()
    let first_ok = if c == 0xF0 {
      b1 >= 0x90 && b1 <= 0xBF
    } else if c == 0xF4 {
      b1 >= 0x80 && b1 <= 0x8F
    } else {
      b1 >= 0x80 && b1 <= 0xBF
    }
    if !first_ok ||
      !is_utf8_continuation(b[i + 2]) ||
      !is_utf8_continuation(b[i + 3]) {
      raise utf8_error()
    }
    return i + 4
  }
  raise utf8_error()
}

///|
/// Validate `b` and return its scalar count. Shared by `#s` and text APIs.
fn utf8_scalar_len(b : BytesView) -> Int32 raise ZuaErr {
  let n = b.length()
  let mut i = 0
  let mut count = 0
  while i < n {
    i = utf8_scalar_end(b, i)
    count += 1
  }
  count
}

///|
fn text_argument(value : Value, name : String) -> Bytes raise ZuaErr {
  match value {
    Str(s) => s
    _ => raise err_str(name + " expects a string")
  }
}

///|
fn text_integer(v : Value) -> Int64 raise ZuaErr {
  if v is Num(n) && double_to_safe_int(n) is Some(i) {
    return i
  }
  raise err_str("string index must be a safe integer")
}

///|
/// Translate an optional absolute index into a byte offset. For scalar slices,
/// resume scanning at the left boundary when looking up the right boundary.
fn text_position(
  s : Bytes,
  v : Value,
  by_byte : Bool,
  default : Int32,
  from_index~ : Int32 = 0,
  from_byte~ : Int32 = 0,
) -> Int32 raise ZuaErr {
  if v is Nil {
    return default
  }
  let n = text_integer(v)
  if n < from_index.to_int64() || n > s.length().to_int64() {
    raise err_str("string range out of bounds")
  }
  if by_byte {
    return n.to_int()
  }
  let mut pos = from_byte
  for i = from_index; i < n.to_int(); i = i + 1 {
    if pos == s.length() {
      raise err_str("string range out of bounds")
    }
    pos = utf8_scalar_end(s, pos)
  }
  pos
}

///|
fn VM::init_std_string(self : VM) -> Unit raise ZuaErr {
  let tbl = self.new_table()
  fn add(
    name : String,
    params : Array[String],
    f : (VM, Array[Value]) -> Value raise ZuaErr,
  ) -> Unit raise ZuaErr {
    tbl.raw_set_str(name, NativeFn(self.make_fixed_fn(name, params, f)))
  }
  add("byteLength", ["s"], (_vm, args) => {
    Num(text_argument(args[0], "byteLength").length().to_double())
  })
  add("byte", ["s", "index"], (_vm, args) => {
    let s = text_argument(args[0], "byte")
    let index = text_integer(args[1])
    if index < 0L || index >= s.length().to_int64() {
      Nil
    } else {
      Num(s[index.to_int()].to_int().to_double())
    }
  })
  for by_byte in [false, true] {
    let slice = if by_byte { "byteSlice" } else { "slice" }
    add(slice, ["s", "start", "stop"], (_vm, args) => {
      let s = text_argument(args[0], slice)
      let start = text_position(s, args[1], by_byte, 0)
      let from_index = if args[1] is Nil {
        0
      } else {
        text_integer(args[1]).to_int()
      }
      let stop = text_position(
        s,
        args[2],
        by_byte,
        s.length(),
        from_index~,
        from_byte=start,
      )
      if by_byte &&
        (
          (start < s.length() && is_utf8_continuation(s[start])) ||
          (stop < s.length() && is_utf8_continuation(s[stop]))
        ) {
        raise err_str("byte slice splits a UTF-8 scalar")
      }
      Str(
        if start == 0 && stop == s.length() {
          s
        } else {
          s[start:stop].to_owned()
        },
      )
    })
    let find = if by_byte { "byteFind" } else { "find" }
    add(find, ["s", "needle", "start"], (vm, args) => {
      let s = text_argument(args[0], find)
      let needle = text_argument(args[1], find)
      let start = text_position(s, args[2], by_byte, 0)
      // A nonempty UTF-8 needle cannot match a continuation byte. For an
      // empty needle also keep the result usable as a byteSlice range.
      let mut base = start
      while base < s.length() && is_utf8_continuation(s[base]) {
        base += 1
      }
      match s[base:].find(needle) {
        None => Nil
        Some(offset) => {
          let pos = base + offset
          let left = if by_byte { pos } else { utf8_scalar_len(s[:pos]) }
          let size = if by_byte {
            needle.length()
          } else {
            utf8_scalar_len(needle)
          }
          vm.make_pair(Num(left.to_double()), Num((left + size).to_double()))
        }
      }
    })
    let iter = if by_byte { "bytes" } else { "chars" }
    add(iter, ["s"], (vm, args) => {
      let s = text_argument(args[0], iter)
      let mut pos = 0
      NativeFn(
        vm.make_fixed_fn(iter + " iterator", [], (_vm, _) => {
          if pos == s.length() {
            return Nil
          }
          let start = pos
          if by_byte {
            pos += 1
            Num(s[start].to_int().to_double())
          } else {
            pos = utf8_scalar_end(s, start)
            Str(s[start:pos].to_owned())
          }
        }),
      )
    })
  }
  self.std_libs["std.string"] = tbl
}
