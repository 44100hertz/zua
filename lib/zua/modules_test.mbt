///|
test "print honors __tostring like tostring" {
  let src =
    #|const {:print} = require("std.io")
    #|print(setmetatable({}, {__tostring: fn(s) => "custom" end}), nil, 1)
  assert_eq(eval_zua(src), Ok("custom\tnil\t1"))
}

///|
test "standard modules are frozen" {
  let src =
    #|const math = require("std.math")
    #|const r = pcall(fn() math.floor = nil end)
    #|=> r[1]
  assert_eq(eval_zua(src), Ok("cannot modify immutable table"))
}

///|
test "module tables are frozen, but closures keep private state" {
  let counter =
    #|local n = 0
    #|return {limits: {max: 3}, bump: fn() n += 1 => n end}
  let src =
    #|const a = require("counter")
    #|const b = require("counter")
    #|a.bump()
    #|const shared = b.bump()
    #|const top = pcall(fn() a.extra = 1 end)
    #|const nested = pcall(fn() a.limits.max = 9 end)
    #|=> a == b and shared == 2 and not top[0] and not nested[0]
  assert_eq(eval_zua(src, modules={ "counter": counter }), Ok("true"))
}

///|
test "require reload replaces the cached result, and keeps it on failure" {
  let mut version = 1
  let resolve = fn(name : String) -> @vm.ModuleTarget {
    if name == "app" {
      @vm.ModuleTarget::Authorized("app.zua", fn() {
        let v = version
        version += 1
        if v == 3 {
          "error(\"broken edit\")"
        } else {
          "return {v: \{v}}"
        }
      })
    } else {
      @vm.ModuleTarget::Std(name)
    }
  }
  let src =
    #|const first = require("app")
    #|const same = require("app") == first
    #|const second = require("app", reload: true)
    #|const {ok, err} = pcall(require, "app", reload: true)
    #|const still = require("app")
    #|const fourth = require("app", reload: true)
    #|=> same and first.v == 1 and second.v == 2 and require("app") == fourth
    #|   and not ok and err == "broken edit" and still == second and fourth.v == 4
  match @zua.run("<test>", src, fn(_line) { () }, resolve) {
    Ok(v) => assert_eq(@zua.format_result(v), Some("true"))
    Err(e) => fail(e.render())
  }
}

///|
test "errors carry a structured location" {
  let run = fn(src : String) {
    @zua.run("main.zua", src, fn(_line) { () }, fn(name) { Denied(name) })
  }
  guard run("\n\nlocal = 1") is Err(syntax) else { fail("expected an error") }
  assert_eq((syntax.source, syntax.line), ("main.zua", 3))
  guard run("\nerror(\"x\")") is Err(runtime) else { fail("expected an error") }
  assert_eq(
    (runtime.source, runtime.line, runtime.message),
    ("main.zua", 2, "x"),
  )
}
