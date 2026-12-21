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
test "arbitrary leftovers rejected before defaults, including on native paths" {
  let src =
    #|local hits = 0
    #|const bump = fn() hits += 1 => 42 end
    #|const f = fn(x = bump()) => x end
    #|const {:floor, :min} = require("std.math")
    #|const {:create, :resume} = require("std.coroutine")
    #|const bad = fn(r) => not r[0] and r[1] == "unexpected argument false" end
    #|=> bad(pcall(f, [false]: 1)) and bad(resume(create(f), [false]: 1))
    #|   and bad(pcall(floor, 5, [false]: 1)) and bad(pcall(min, 5, [false]: 1))
    #|   and hits == 0
  assert_eq(eval_zua(src), Ok("true"))
}
