import unittest

from harness import ZuaCase


class Operators(ZuaCase):
    def test_unary_metamethod_operands(self):
        code = '''
            const mt = {
                __unm: fn(...a) => if #a == 1 then => a[0].tag else => "extra" end end,
                __bnot: fn(...a) => if #a == 1 then => a[0].tag else => "extra" end end,
                __len: fn(...a) => if #a == 1 then => a[0].tag else => "extra" end end,
            }
            const o = setmetatable({tag: "o"}, mt)
            => %so
        '''
        for op in ('-', '~', '#'):
            with self.subTest(op=op):
                self.expect(code % op, 'o')

    def test_boolean_comparisons(self):
        self.expect('''
            const {:print} = require("std.io")
            const yes = {__lt: fn(a, b) => "yes" end, __le: fn(a, b) => 0 end, __eq: fn(a, b) => 1 end}
            const no = {__lt: fn(a, b) => nil end, __le: fn(a, b) => false end, __eq: fn(a, b) => nil end}
            const a = setmetatable({}, yes)
            const b = setmetatable({}, yes)
            const c = setmetatable({}, no)
            const d = setmetatable({}, no)
            print(a < b, a <= b, a > b, a >= b, a == b,
                  c < d, c <= d, c == d, "2" == 2)
        ''', 'true\ttrue\ttrue\ttrue\ttrue\tfalse\tfalse\tfalse\tfalse')

    def test_not_equal(self):
        self.expect('''
            const {:print} = require("std.io")
            local calls = 0
            const mt = {__eq: fn(a, b) calls += 1 => a.tag == b.tag and "eq" end}
            const a = setmetatable({tag: "x"}, mt)
            const b = setmetatable({tag: "x"}, mt)
            const c = setmetatable({tag: "y"}, mt)
            print(a != b, a != c, 1 != 1, 1 != 2, calls, type(a != b))
        ''', 'false\ttrue\tfalse\ttrue\t2\tboolean')

    def test_short_circuit(self):
        self.expect('''
            const {:print} = require("std.io")
            local n = 0
            const b = fn(v) n += 1 => v end
            const r1 = b(false) and b("bad")
            const r2 = b(0) or b("bad")
            const r3 = b("") and "text"
            const r4 = b(nil) or b("ok")
            const r5 = b({}) and "truthy"
            const r6 = b(false) or b(false)
            print(r1, r2, r3, r4, r5, r6, n)
        ''', 'false\t0\ttext\tok\ttruthy\tfalse\t8')

    def test_updates_and_computed_key(self):
        self.expect('''
            const {:print} = require("std.io")
            local events = ""
            local bases = 0
            local reads = 0
            local writes = 0
            local last = nil
            const t = setmetatable({}, {
                __index: fn(t, k) events ..= "r"; reads += 1; => 10 end,
                __newindex: fn(t, k, v) events ..= "w"; writes += 1
                    last = tostring(k) .. "=" .. tostring(v) end,
            })
            const base = fn() events ..= "b"; bases += 1; => t end
            const key = fn() events ..= "k"; => "a" end
            const rhs = fn() events ..= "v"; => 5 end
            base()[key()] += rhs()
            local n = 6
            n += 4 n -= 3 n *= 3 n //= 2 n %= 7 n ^= 3
            n &= 10 n |= 5 n <<= 2 n >>= 1
            local s = "ab" s ..= "cd"
            local q = 10 q /= 4
            print(events, bases, reads, writes, last, n, s, q)
        ''', 'bkrvw\t1\t1\t1\ta=15\t30\tabcd\t2.5')

    def test_call_named_forwarding(self):
        self.expect('''
            const {:print} = require("std.io")
            const o = setmetatable({tag: "T"}, {
                __call: fn(self, x, y = 5, ...rest) => {self.tag, x, y, rest.z, #rest} end,
            })
            const {t1, x1, y1, z1, n1} = o(x: 2, z: 9)
            const {t2, x2, y2, z2, n2} = o(3, y: 4)
            const {ok} = pcall(o, self: 1)
            print(t1, x1, y1, z1, n1, t2, x2, y2, z2, n2, ok)
        ''', 'T\t2\t5\t9\t0\tT\t3\t4\tnil\t0\tfalse')

    def test_no_primitive_metatables(self):
        self.expect('''
            const {:print} = require("std.io")
            print(pcall(setmetatable, 1, {})[0], pcall(setmetatable, "x", {})[0],
                  pcall(setmetatable, true, {})[0], pcall(setmetatable, nil, {})[0],
                  pcall(fn() return ("x").upper end)[0],
                  pcall(fn() return (1).foo end)[0], #"abc")
        ''', 'false\tfalse\tfalse\tfalse\tfalse\tfalse\t3')


if __name__ == '__main__':
    unittest.main()
