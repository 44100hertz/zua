///|
/// Regression tests for the call path: captures, tail calls to native
/// functions, and recursion limits.

///|
test "break closes captures made on an earlier inner iteration" {
  let labeled_do =
    #|local f = nil
    #|@out: do
    #|  local x = 1
    #|  for i = 0, 2 do
    #|    if i == 1 then break @out end
    #|    f = fn() => x end
    #|  end
    #|end
    #|const a = 7 const b = 8 const c = 9
    #|=> f()
  assert_eq(eval_zua(labeled_do), Ok("1"))
  let nested_while =
    #|local f = nil
    #|@outer: while true do
    #|  local x = 1
    #|  local i = 0
    #|  while true do
    #|    if i == 1 then break @outer end
    #|    f = fn() => x end
    #|    i += 1
    #|  end
    #|end
    #|const a = 7 const b = 8 const c = 9
    #|=> f()
  assert_eq(eval_zua(nested_while), Ok("1"))
}

///|
test "continue in repeat closes captures from the abandoned scopes" {
  let src =
    #|const fs = {}
    #|local n = 0
    #|@again: repeat
    #|  n += 1
    #|  do
    #|    local x = n * 10
    #|    for i = 0, 2 do
    #|      if i == 1 then continue @again end
    #|      fs[n] = fn() => x end
    #|    end
    #|  end
    #|until n >= 3
    #|const a = 7 const b = 8 const c = 9 const d = 10
    #|=> tostring(fs[1]()) .. "," .. tostring(fs[2]()) .. "," .. tostring(fs[3]())
  assert_eq(eval_zua(src), Ok("10,20,30"))
}

///|
test "native tail call errors stay inside their metamethod" {
  let main_thread =
    #|const t = setmetatable({}, {__add: fn(a, b) => error("boom") end})
    #|const r = pcall(fn() => (t + 1) == 0 end)
    #|=> r[1]
  assert_eq(eval_zua(main_thread), Ok("boom"))
  let coroutine =
    #|const {:create, :resume, :yield} = require("std.coroutine")
    #|const t = setmetatable({}, {__add: fn(a, b) => error("boom") end})
    #|const co = create(fn()
    #|  const r = pcall(fn() const x = t + 1 end)
    #|  yield(r[1])
    #|  => "done"
    #|end)
    #|=> resume(co)[1] .. " " .. resume(co)[1]
  assert_eq(eval_zua(coroutine), Ok("boom done"))
}

///|
test "native functions and pcall in tail position" {
  let src =
    #|const {:wrap, :yield} = require("std.coroutine")
    #|const text = fn(v) => tostring(v) end
    #|const safe = fn(f, ...args) => pcall(f, ...args) end
    #|const nested = safe(safe, text, 5)
    #|const co = wrap(fn(x) => yield(x) end)
    #|const guarded = wrap(fn() => pcall(yield, 1) end)
    #|guarded()
    #|const g = guarded(2)
    #|=> nested[0] and nested[1][0] and nested[1][1] == "5"
    #|   and co(3) == 3 and co(4) == 4 and g[0] and g[1] == 2
    #|   and safe(error, "bad")[1] == "bad"
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "an error in tail position reports its own line" {
  let src =
    #|const check = fn(v)
    #|  return error("negative")
    #|end
    #|
    #|check(-1)
  assert_eq(eval_zua(src), Err("<test>:2: negative"))
}

///|
test "later operands cannot disturb earlier ones" {
  let src =
    #|local a = 1
    #|const sum = a + (do a = 5 => a end)
    #|local b = 1
    #|b += (do b = 10 => 1 end)
    #|const t = {[1]: "one", [2]: "two"}
    #|local k = 1
    #|const picked = t[(do k = 2 => k end)] .. t[k]
    #|local u = t
    #|const kept = u[(do u = {} => 1 end)]
    #|const chain = 1 - 2 - 3 and 10 or 20
    #|=> sum == 6 and b == 2 and picked == "twotwo" and kept == "one" and chain == 10
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "runaway recursion is a catchable error" {
  let deep =
    #|const rec f = fn(n) => 1 + f(n) end
    #|const first = pcall(f, 1)[1]
    #|const second = pcall(f, 1)[1]
    #|const t = setmetatable({}, {__index: fn(s, k) => k end})
    #|=> first == "stack overflow" and second == first and t.ok == "ok"
  assert_eq(eval_zua(deep), Ok("true"))
  let metamethod =
    #|const mt = {}
    #|const t = setmetatable({}, mt)
    #|mt.__index = fn(s, k) const v = s[k] => v end
    #|=> pcall(fn() => t.x end)[1]
  assert_eq(eval_zua(metamethod), Ok("stack overflow"))
  let coroutines =
    #|const {:create, :resume} = require("std.coroutine")
    #|const rec nest = fn()
    #|  const r = resume(create(nest))
    #|  => if r[0] then => r[1] else => r[1] end
    #|end
    #|=> nest()
  assert_eq(eval_zua(coroutines), Ok("stack overflow"))
}

///|
test "close handles run in order while unwinding deep frames" {
  let src =
    #|local log = ""
    #|const handle = fn(n)
    #|  => setmetatable({}, {__close: fn(o, e) log ..= n .. ":" .. tostring(e) .. ";" end})
    #|end
    #|const rec down = fn(n)
    #|  const close h = handle(tostring(n))
    #|  if n == 0 then error("e") end
    #|  const r = down(n - 1)
    #|  => r
    #|end
    #|const r = pcall(down, 2)
    #|=> log .. r[1]
  assert_eq(eval_zua(src), Ok("0:e;1:e;2:e;e"))
}

///|
test "source nesting is limited, but operator chains are not" {
  let parens = "=> " + "(".repeat(5000) + "1" + ")".repeat(5000)
  assert_eq(eval_zua(parens), Err("<test>:1: too many nested syntax levels"))
  let calls = "const f = nil f" + "()".repeat(5000)
  assert_eq(eval_zua(calls), Err("<test>:1: too many nested syntax levels"))
  assert_eq(eval_zua("=> 1" + " + 1".repeat(5000)), Ok("5001"))
}
