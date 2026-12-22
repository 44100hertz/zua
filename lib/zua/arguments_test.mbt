///|
test "mixed raw keys survive nested call, coroutine and protected forwarding" {
  let src =
    #|const {:create, :resume, :wrap} = require("std.coroutine")
    #|const collect = fn(...args) => args end
    #|const key = {}
    #|const thread = create(collect)
    #|const t = {[5]: 7, tag: 8, [false]: 9, [-2]: 10, [1.5]: 11,
    #|           [key]: 12, [collect]: 13, [thread]: false}
    #|const check = fn(r)
    #|  => r != t and r[5] == 7 and #r == 6 and r.tag == 8 and r[false] == 9
    #|     and r[-2] == 10 and r[1.5] == 11 and r[key] == 12
    #|     and r[collect] == 13 and r[thread] == false
    #|end
    #|const obj = setmetatable({}, {__call: fn(self, ...args) => args end})
    #|=> check(pcall(collect, ...t)[1]) and check(resume(thread, ...t)[1])
    #|   and check(wrap(collect)(...t)) and check(obj(...t))
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "leftover arguments are ignored, including on native paths" {
  let src =
    #|const f = fn(x = 42) => x end
    #|const {:floor, :min} = require("std.math")
    #|const {:create, :resume} = require("std.coroutine")
    #|const good = fn(r, want) => r[0] and r[1] == want end
    #|=> f(1, 2, 3) == 1 and f(...{1, 2}, other: 3) == 1 and f(other: 3) == 42
    #|   and good(pcall(f, 7, [false]: 1), 7)
    #|   and good(resume(create(f), [-1]: 1), 42)
    #|   and floor(5.5, 6, digits: 2) == 5 and min(5, 3, [false]: 1) == 3
  assert_eq(eval_zua(src), Ok("true"))
}

///|
test "binding a parameter by position and by name is still an error" {
  let src =
    #|const f = fn(x) => x end
    #|=> pcall(fn() => f(1, x: 2) end)[1]
  assert_eq(eval_zua(src), Ok("multiple values for x"))
}
