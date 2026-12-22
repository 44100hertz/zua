///|
fn eval_zua(
  source : String,
  modules~ : Map[String, String] = Map([]),
) -> Result[String, String] {
  let printed : Array[String] = []
  let resolve = fn(name : String) -> @vm.ModuleTarget {
    match modules.get(name) {
      Some(src) => @vm.ModuleTarget::Authorized(name + ".zua", fn() { src })
      None =>
        if @vm.is_std_module(name) {
          @vm.ModuleTarget::Std(name)
        } else {
          @vm.ModuleTarget::Denied(name)
        }
    }
  }
  match @zua.run("<test>", source, fn(line) { printed.push(line) }, resolve) {
    Err(e) => Err(e.render())
    Ok(val) => {
      match @zua.format_result(val) {
        Some(line) => printed.push(line)
        None => ()
      }
      let buf = StringBuilder()
      for i = 0; i < printed.length(); i = i + 1 {
        if i > 0 {
          buf.write_char('\n')
        }
        buf.write_string(printed[i])
      }
      Ok(buf.to_string())
    }
  }
}

///|
test "end-to-end control flow, tail recursion, and named args" {
  let src =
    #|const {:print} = require("std.io")
    #|const rec sum = fn(n, acc = 0)
    #|  => if n == 0 then => acc else => sum(n - 1, acc + n) end
    #|end
    #|const find = fn(items, limit = 10)
    #|  => for i = 0, #items do
    #|    if items[i] > limit then break {i, items[i]} end
    #|  end
    #|end
    #|const {i, v} = find({4, 13, 21}, limit: 10)
    #|print(sum(10000), i, v)
  assert_eq(eval_zua(src), Ok("50005000\t1\t13"))
}

///|
test "end-to-end coroutines, close unwinding, and yield inside pcall" {
  let src =
    #|const {:print} = require("std.io")
    #|const {:create, :resume, :yield, :status} = require("std.coroutine")
    #|local log = ""
    #|const mt = {__close: fn(o, e) log ..= o.n .. ":" .. tostring(e) .. ";" end}
    #|const co = create(fn()
    #|  const close a = setmetatable({n: "a"}, mt)
    #|  const {ok, v} = pcall(fn()
    #|    const x = yield("step1")
    #|    => x + 1
    #|  end)
    #|  => {ok, v}
    #|end)
    #|const {ok1, y1} = resume(co)
    #|const {ok2, r} = resume(co, 41)
    #|const {r_ok, r_v} = r
    #|print(ok1, y1, ok2, r_ok, r_v, status(co), log)
  assert_eq(eval_zua(src), Ok("true\tstep1\ttrue\ttrue\t42\tdead\ta:nil;"))
}

///|
test "end-to-end modules, patterns, and sparse tables" {
  let mods : Map[String, String] = Map([
    ("app", "return {samples: {4, 13, 21}, label: \"ok\"}"),
  ])
  let src =
    #|const {:print} = require("std.io")
    #|const {:samples, :label} = require("app")
    #|const {first, ...tail} = samples
    #|const sparse = {[1000000000]: 9, ...tail}
    #|print(first, #tail, tail[0], #sparse, label)
  assert_eq(eval_zua(src, modules=mods), Ok("4\t2\t13\t1000000001\tok"))
}

///|
test "back-pressure: yield across synchronous metamethod raises clean error" {
  let src =
    #|const {:print} = require("std.io")
    #|const {:create, :resume, :yield} = require("std.coroutine")
    #|const o = setmetatable({}, {__add: fn(a, b) yield(1) => 2 end})
    #|const co = create(fn() => o + 1 end)
    #|const {ok, err} = resume(co)
    #|print(ok, type(err))
  assert_eq(eval_zua(src), Ok("false\tstring"))
}

///|
test "single-valued control flow returns nil when no exit fires" {
  let src =
    #|const f = fn(b)
    #|  return if b then => 1 end
    #|end
    #|=> f(false) == nil and f(true) == 1
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "nil deletes entries but only positional syntax advances the cursor" {
  let src =
    #|const {:print} = require("std.io")
    #|const empty = {[2]: nil}
    #|const deleted = {[2]: false, [2]: nil}
    #|const direct = {nil, 42}
    #|const spread = {...{nil}, 42}
    #|print(#empty, #deleted, #direct, direct[1], #spread, spread[0])
    #|const {ok, value} = pcall(fn() end)
    #|print(ok, value)
  assert_eq(eval_zua(src), Ok("0\t0\t2\t42\t1\t42\ntrue\tnil"))
}

///|
test "pattern reads see __index but rest and spread copy only raw entries" {
  let src =
    #|local reads = 0
    #|const key = {}
    #|const t = setmetatable({[key]: false, [1000000000]: 7}, {
    #|  __index: fn(self, k) reads += 1 => 8 end,
    #|  __len: fn(self) => 0 end,
    #|})
    #|const {:virtual, ...rest} = t
    #|const copy = {...t}
    #|=> virtual == 8 and reads == 1 and rest.virtual == nil and copy.virtual == nil
    #|   and rest[key] == false and copy[key] == false and #copy == 1000000001
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "computed arguments and spread agree on fixed parameters and sparse rest" {
  let src =
    #|const f = fn(x, ...rest) => x == false and #rest == 3 and rest[2] == 7 and rest.tag == 9 end
    #|const name = "x"
    #|const args = {[name]: false, [3]: 7, tag: 9}
    #|=> f([name]: false, [3]: 7, tag: 9) and f(...args) and args[3] == 7
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "UTF-8 escape sequences agree with literals without normalizing keys" {
  let src =
    #|const composed = "é"
    #|const decomposed = "e\u{301}"
    #|const t = {[composed]: 1, [decomposed]: 2}
    #|=> t["\xC3\xA9"] == 1 and t["e" .. "\u{301}"] == 2 and "\u{1F600}" == "😀"
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "std.table is removed" {
  let src = "return require(\"std.table\")"
  match eval_zua(src) {
    Err(msg) => assert_true(msg.contains("module not authorized: std.table"))
    Ok(v) => fail("expected error, got: " + v)
  }
}

///|
test "unified double formatting, floor div/mod, 32-bit bitwise, and std.math" {
  let src =
    #|const {:print} = require("std.io")
    #|const math = require("std.math")
    #|print(tostring(1), tostring(1.0), tostring(-0.0), tostring(10/4),
    #|      tostring(1/0), tostring(-1/0), tostring(0/0))
    #|print(-7 // 3, -7 % 3, 1 // 0, 0 // 0, 1 % 0)
    #|print((-8) >> 1, (-1) >> 8, 3 << 32, 3.7 & 1, 0x80000000 | 0, ~0, ~(-1))
    #|print(0x80000000, 0x1fffffffffffff, math.mininteger, math.maxinteger,
    #|      math.type, math.tointeger)
  assert_eq(
    eval_zua(src),
    Ok(
      "1\t1\t0\t2.5\tinf\t-inf\tnan\n" +
      "-3\t2\tinf\tnan\tnan\n" +
      "-4\t-1\t3\t1\t-2147483648\t-1\t0\n" +
      "2147483648\t9007199254740991\t-9007199254740991\t9007199254740991\tnil\tnil",
    ),
  )
}

///|
test "conditional indexing short-circuit, table guard, __index, and tail call" {
  let src =
    #|const {:print} = require("std.io")
    #|local hits = 0
    #|const boom = fn() hits += 1 => "k" end
    #|const t = setmetatable({x: 10}, {__index: fn(o, k) => "mm:" .. k end})
    #|const s = {rec: fn(self, n, acc = 0)
    #|  => if n == 0 then => acc else => self?.rec(self, n - 1, acc + n) end
    #|end}
    #|const f = fn() end
    #|print((nil)?.b, (false)?.b, (true)?.b, (42)?.b, ("hi")?.b, f?.b,
    #|      (nil)?[boom()], (42)?.f(boom())?.g, hits,
    #|      ({})?.b?.c, t?.x, t?.y, t?[boom()], hits, s?.rec(s, 10000))
    #|const n = nil
    #|n?.f(boom())
    #|s?.rec(s, 0)
    #|print(hits)
  assert_eq(
    eval_zua(src),
    Ok(
      "nil\tnil\tnil\tnil\tnil\tnil\tnil\tnil\t0\tnil\t10\tmm:y\tmm:k\t1\t50005000\n1",
    ),
  )

  // ({})?.b.c errors because {} IS a table and .c is unconditional
  match eval_zua("return ({})?.b.c") {
    Err(msg) => assert_true(msg.contains("attempt to index a nil value"))
    Ok(v) => fail("expected error for ({})?.b.c, got: " + v)
  }

  // ((nil)?.b).c errors because parens delimit the optional chain
  match eval_zua("return ((nil)?.b).c") {
    Err(msg) => assert_true(msg.contains("attempt to index a nil value"))
    Ok(v) => fail("expected error for ((nil)?.b).c, got: " + v)
  }

  // a?.b = 1 is a parse error
  match eval_zua("local a = {} a?.b = 1") {
    Err(_) => ()
    Ok(v) => fail("expected parse error for a?.b = 1, got: " + v)
  }
}
