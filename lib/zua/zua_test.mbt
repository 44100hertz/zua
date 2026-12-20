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
        if name == "std.io" ||
          name == "std.table" ||
          name == "std.math" ||
          name == "std.coroutine" {
          @vm.ModuleTarget::Std(name)
        } else {
          @vm.ModuleTarget::Denied(name)
        }
    }
  }
  match @zua.run("<test>", source, fn(line) { printed.push(line) }, resolve) {
    Err(e) => Err(e)
    Ok(vals) => {
      match @zua.format_results(vals) {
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
    #|const rec sum = fn(n, acc = 0)
    #|  => if n == 0 then => acc else => sum(n - 1, acc + n) end
    #|end
    #|const find = fn(items, limit = 10)
    #|  => for i = 0, #items do
    #|    if items[i] > limit then break i, items[i] end
    #|  end
    #|end
    #|const i, v = find({4, 13, 21}, limit: 10)
    #|=> sum(10000), i, v
  assert_eq(eval_zua(src), Ok("50005000\t1\t13"))
}

///|
test "end-to-end coroutines, close unwinding, and yield inside pcall" {
  let src =
    #|const {:create, :resume, :yield, :close, :status} = require("std.coroutine")
    #|local log = ""
    #|const mt = {__close: fn(o, e) log ..= o.n .. ":" .. tostring(e) .. ";" end}
    #|const co = create(fn()
    #|  const close a = setmetatable({n: "a"}, mt)
    #|  const ok, v = pcall(fn()
    #|    const x = yield("step1")
    #|    => x + 1
    #|  end)
    #|  => ok, v
    #|end)
    #|const ok1, y1 = resume(co)
    #|const ok2, r_ok, r_v = resume(co, 41)
    #|=> ok1, y1, ok2, r_ok, r_v, status(co), log
  assert_eq(eval_zua(src), Ok("true\tstep1\ttrue\ttrue\t42\tdead\ta:nil;"))
}

///|
test "end-to-end modules, patterns, and sparse tables" {
  let mods : Map[String, String] = Map([
    ("app", "return {samples: {4, 13, 21}, label: \"ok\"}"),
  ])
  let src =
    #|const {:samples, :label} = require("app")
    #|const {first, ...tail} = samples
    #|const sparse = {[1000000000]: 9, ...tail}
    #|=> first, #tail, tail[0], #sparse, label
  assert_eq(eval_zua(src, modules=mods), Ok("4\t2\t13\t1000000001\tok"))
}

///|
test "back-pressure: yield across synchronous metamethod raises clean error" {
  let src =
    #|const {:create, :resume, :yield} = require("std.coroutine")
    #|const o = setmetatable({}, {__add: fn(a, b) yield(1) => 2 end})
    #|const co = create(fn() => o + 1 end)
    #|const ok, err = resume(co)
    #|=> ok, type(err)
  assert_eq(eval_zua(src), Ok("false\tstring"))
}
