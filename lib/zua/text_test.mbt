///|
test "std.string scalar length counts Unicode scalars" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|print(#"é", #"e\u{301}", #"😀", #"漢字", #"👨‍👩‍👧‍👦",
    #|      #"a\0b", #"", #("a" .. "é" .. "😀"))
  assert_eq(eval_zua(src), Ok("1\t2\t1\t2\t7\t3\t0\t3"))
}

///|
test "std.string scalar slice defaults, bounds, and round trips" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|const s = "aé😀"
    #|print(str.slice(s), str.slice(s, 1), str.slice(s, 1, 2),
    #|      str.slice(s, 2, 3), str.slice(s, 2, 2) == "",
    #|      str.slice(s, stop: 2), str.slice(s: "hello", start: 1, stop: 3))
    #|const whole = str.slice(s, 0, #s)
    #|print(whole == s, #whole, str.slice(s, 0, 1) == "a",
    #|      str.slice(s, 1, 2) == "é", str.slice(s, 2, 3) == "😀")
  assert_eq(
    eval_zua(src),
    Ok("aé😀\té😀\té\t😀\ttrue\taé\tel\ntrue\t3\ttrue\ttrue\ttrue"),
  )
}

///|
test "std.string scalar slice rejects invalid bounds" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|const fails = fn(f)
    #|  const {ok} = pcall(f)
    #|  => not ok
    #|end
    #|const s = "aé😀"
    #|print(fails(fn() str.slice(s, -1) end),
    #|      fails(fn() str.slice(s, 0, 4) end),
    #|      fails(fn() str.slice(s, 3, 2) end),
    #|      fails(fn() str.slice(s, 0.5) end),
    #|      fails(fn() str.slice(s, 0, 1.5) end),
    #|      not fails(fn() str.slice(s, 1.0, 2.0) end))
  assert_eq(eval_zua(src), Ok("true	true	true	true	true	true"))
}

///|
test "std.string scalar find returns positional start/stop or nil" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|const s = "aé😀"
    #|const r = str.find(s, "😀")
    #|const e = str.find(s, "é")
    #|const pair = str.find(s, "é😀")
    #|print(r[0], r[1], r.start == nil, str.slice(s, r[0], r[1]) == "😀",
    #|      e[0], e[1], str.slice(s, e[0], e[1]) == "é",
    #|      pair[0], pair[1], str.slice(s, pair[0], pair[1]) == "é😀")
    #|print(str.find(s, "x") == nil, str.find("aaa", "aa")[0],
    #|      str.find("aaa", "aa", 1)[0], str.find("aaa", "aa", 1)[1],
    #|      str.find("aaa", "aa", 2) == nil,
    #|      str.find("abc", "b", start: 2) == nil,
    #|      str.find("abc", "b", start: 1)[0])
    #|const empty0 = str.find("abc", "")
    #|const empty3 = str.find("abc", "", 3)
    #|const emptyOnly = str.find("", "")
    #|print(empty0[0], empty0[1], empty3[0], empty3[1],
    #|      emptyOnly[0], emptyOnly[1], #str.slice("abc", 0, #"abc") == 3)
  assert_eq(
    eval_zua(src),
    Ok(
      "2\t3\ttrue\ttrue\t1\t2\ttrue\t1\t3\ttrue\n" +
      "true\t0\t1\t3\ttrue\ttrue\t1\n" +
      "0\t0\t3\t3\t0\t0\ttrue",
    ),
  )
}

///|
test "std.string scalar find rejects invalid search start" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|const fails = fn(f)
    #|  const {ok} = pcall(f)
    #|  => not ok
    #|end
    #|print(fails(fn() str.find("abc", "a", -1) end),
    #|      fails(fn() str.find("abc", "", 4) end),
    #|      fails(fn() str.find("abc", "a", 0.5) end),
    #|      fails(fn() str.find("aé😀", "a", 5) end),
    #|      not fails(fn() str.find("aé😀", "a", 3) end))
  assert_eq(eval_zua(src), Ok("true\ttrue\ttrue\ttrue\ttrue"))
}

///|
test "std.string chars yields scalar strings with independent cursors" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|const out = {}
    #|local n = 0
    #|for ch in str.chars("aé😀") do
    #|  out[n] = ch
    #|  n += 1
    #|end
    #|print(n, out[0], out[1], out[2], #out[0], #out[1], #out[2])
    #|const it1 = str.chars("ab")
    #|const it2 = str.chars("ab")
    #|print(it1(), it2(), it1(), it2(), it1() == nil, it2() == nil,
    #|      it1() == nil)
    #|const empty = str.chars("")
    #|print(empty() == nil, empty() == nil)
    #|local count = 0
    #|for ch in str.chars("x\0é") do
    #|  if (count == 0 and ch == "x") or (count == 1 and ch == "\0") or (count == 2 and ch == "é") then count += 1 end
    #|end
    #|print(count)
  assert_eq(
    eval_zua(src),
    Ok(
      "3\ta\té\t😀\t1\t1\t1\n" +
      "a\ta\tb\tb\ttrue\ttrue\ttrue\n" +
      "true\ttrue\n" +
      "3",
    ),
  )
}

///|
test "std.string byte length and byte access" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|const s = "aé😀"
    #|print(str.byteLength(s), str.byteLength(""), str.byteLength("\0"),
    #|      str.byte(s, 0), str.byte(s, 1), str.byte(s, 2),
    #|      str.byte(s, 6), str.byte(s, 7) == nil, str.byte(s, -1) == nil,
    #|      str.byte("", 0) == nil, str.byte("\0", 0) == 0)
    #|const fails = fn(f)
    #|  const {ok} = pcall(f)
    #|  => not ok
    #|end
    #|print(fails(fn() str.byte(s, 0.5) end),
    #|      fails(fn() str.byte(s, "0") end),
    #|      fails(fn() str.byte(s) end))
  assert_eq(
    eval_zua(src),
    Ok(
      "7\t0\t1\t97\t195\t169\t128\ttrue\ttrue\ttrue\ttrue\n" +
      "true\ttrue\ttrue",
    ),
  )
}

///|
test "std.string byte slice boundaries and split-scalar rejection" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|const s = "aé😀"
    #|print(str.byteSlice(s), str.byteSlice(s, 0, 1) == "a",
    #|      str.byteSlice(s, 1, 3) == "é", str.byteSlice(s, 3, 7) == "😀",
    #|      str.byteSlice(s, 1, 1) == "", str.byteSlice(s, 7, 7) == "",
    #|      str.byteSlice(s, stop: 3) == "aé",
    #|      str.byteSlice(s: s, start: 3, stop: 7) == "😀")
    #|const fails = fn(f)
    #|  const {ok} = pcall(f)
    #|  => not ok
    #|end
    #|print(fails(fn() str.byteSlice("é", 0, 1) end),
    #|      fails(fn() str.byteSlice("é", 1, 2) end),
    #|      fails(fn() str.byteSlice("é", 1, 1) end),
    #|      fails(fn() str.byteSlice("é", 0, 3) end),
    #|      fails(fn() str.byteSlice(s, -1) end),
    #|      fails(fn() str.byteSlice(s, 4, 3) end),
    #|      fails(fn() str.byteSlice(s, 0, 7.5) end))
  assert_eq(
    eval_zua(src),
    Ok(
      "aé😀\ttrue\ttrue\ttrue\ttrue\ttrue\ttrue\ttrue\n" +
      "true\ttrue\ttrue\ttrue\ttrue\ttrue\ttrue",
    ),
  )
}

///|
test "std.string byte find returns byte ranges and honors start" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|const s = "aé😀"
    #|const r = str.byteFind(s, "😀")
    #|const e = str.byteFind(s, "é")
    #|print(r[0], r[1], r.start == nil, str.byteSlice(s, r[0], r[1]) == "😀",
    #|      e[0], e[1], str.byteSlice(s, e[0], e[1]) == "é")
    #|print(str.byteFind(s, "x") == nil, str.byteFind(s, "😀", 3)[0],
    #|      str.byteFind(s, "😀", 4) == nil,
    #|      str.byteFind("aaa", "aa", 1)[0], str.byteFind("aaa", "aa", 1)[1],
    #|      str.byteFind("aaa", "aa", 2) == nil)
    #|const empty0 = str.byteFind("abc", "")
    #|const empty3 = str.byteFind("abc", "", 3)
    #|print(empty0[0], empty0[1], empty3[0], empty3[1],
    #|      str.byteFind("", "")[0], str.byteFind("", "")[1])
    #|const fails = fn(f)
    #|  const {ok} = pcall(f)
    #|  => not ok
    #|end
    #|print(fails(fn() str.byteFind("abc", "a", -1) end),
    #|      fails(fn() str.byteFind("abc", "", 4) end),
    #|      fails(fn() str.byteFind("abc", "a", 0.5) end))
  assert_eq(
    eval_zua(src),
    Ok(
      "3\t7\ttrue\ttrue\t1\t3\ttrue\n" +
      "true\t3\ttrue\t1\t3\ttrue\n" +
      "0\t0\t3\t3\t0\t0\n" +
      "true\ttrue\ttrue",
    ),
  )
}

///|
test "byte search starting inside a scalar produces sliceable ranges" {
  let src =
    #|const {:byteFind, :byteSlice} = require("std.string")
    #|const s = "é😀"
    #|const empty = byteFind(s, "", 1)
    #|=> empty[0] == 2 and byteSlice(s, ...empty) == "" and byteSlice(s, ...byteFind(s, "😀", 1)) == "😀"
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "std.string bytes iterator yields byte numbers with independent cursors" {
  let src =
    #|const {:print} = require("std.io")
    #|const str = require("std.string")
    #|const out = {}
    #|local n = 0
    #|for b in str.bytes("a\0é") do
    #|  out[n] = b
    #|  n += 1
    #|end
    #|print(n, out[0], out[1], out[2], out[3], out[1] == 0,
    #|      type(out[1]), out[2] == 195, out[3] == 169)
    #|const it1 = str.bytes("ab")
    #|const it2 = str.bytes("ab")
    #|print(it1(), it2(), it1(), it2(), it1() == nil, it2() == nil,
    #|      it1() == nil)
    #|const empty = str.bytes("")
    #|print(empty() == nil, empty() == nil)
  assert_eq(
    eval_zua(src),
    Ok(
      "4\t97\t0\t195\t169\ttrue\tnumber\ttrue\ttrue\n" +
      "97\t97\t98\t98\ttrue\ttrue\ttrue\n" +
      "true\ttrue",
    ),
  )
}

///|
test "std.string operations reject invalid UTF-8 host strings" {
  let host : @vm.Host = {
    print_line: fn(_s) { () },
    resolve_module: fn(_n) { @vm.ModuleTarget::Denied("denied") },
    compile_source: fn(_f, _s) raise @vm.ZuaErr { raise @vm.err_str("unused") },
  }
  let vm = @vm.VM::new(host)
  let bad = b"\xFF"
  let bad_truncated = b"\xC3"
  let bad_overlong = b"\xC0\xAF"
  let bad_surrogate = b"\xED\xA0\x80"
  let bad_too_large = b"\xF4\x90\x80\x80"
  let cases : Array[Bytes] = [
    bad, bad_truncated, bad_overlong, bad_surrogate, bad_too_large,
  ]
  for bytes in cases {
    let res : Result[@vm.Value, @vm.ZuaErr] = Ok(
      vm.op_len(@vm.Value::Str(bytes)),
    ) catch {
      e => Err(e)
    }
    assert_true(res is Err(_))
  }
  match vm.op_len(@vm.Value::Str(b"a\xC3\xA9\xF0\x9F\x98\x80")) {
    @vm.Value::Num(f) => assert_eq(f, 3.0)
    v => fail("expected scalar length 3, got " + @vm.format_value(v))
  }
}
