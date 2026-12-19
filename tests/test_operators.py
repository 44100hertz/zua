"""Black-box operator cases. No Lua installation or interpreter internals needed."""
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]


class Operators(unittest.TestCase):
    def run_zua(self, source, *options):
        return subprocess.run([ROOT / 'zua', *options, '-e', source], cwd=ROOT,
                              text=True, capture_output=True, timeout=5)

    def expect(self, source, expected, *options):
        result = self.run_zua(source, *options)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, expected + ('\n' if expected else ''))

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
            const yes = {__lt: fn(a, b) => "yes" end, __le: fn(a, b) => 0 end, __eq: fn(a, b) => 1 end}
            const no = {__lt: fn(a, b) => nil end, __le: fn(a, b) => false end, __eq: fn(a, b) => nil end}
            const a, b, c, d = setmetatable({}, yes), setmetatable({}, yes),
                               setmetatable({}, no), setmetatable({}, no)
            => a < b, a <= b, a > b, a >= b, a == b,
               c < d, c <= d, c == d, "2" == 2
        ''', 'true\ttrue\ttrue\ttrue\ttrue\tfalse\tfalse\tfalse\tfalse')
    def test_not_equal(self):
        self.expect('''
            local calls = 0
            const mt = {__eq: fn(a, b) calls += 1 => a.tag == b.tag and "eq" end}
            const a = setmetatable({tag: "x"}, mt)
            const b = setmetatable({tag: "x"}, mt)
            const c = setmetatable({tag: "y"}, mt)
            => a != b, a != c, 1 != 1, 1 != 2, calls, type(a != b)
        ''', 'false\ttrue\tfalse\ttrue\t2\tboolean')

    def test_short_circuit(self):
        self.expect('''
            local n = 0
            const b = fn(v) n += 1 => v end
            const r1, r2 = b(false) and b("bad"), b(0) or b("bad")
            const r3, r4 = b("") and "text", b(nil) or b("ok")
            const r5, r6 = b({}) and "truthy", b(false) or b(false)
            => r1, r2, r3, r4, r5, r6, n
        ''', 'false\t0\ttext\tok\ttruthy\tfalse\t8')
    def test_updates_and_computed_key(self):
        self.expect('''
            local events, bases, reads, writes, last = "", 0, 0, 0, nil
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
            => events, bases, reads, writes, last, n, s, q
        ''', 'bkrvw\t1\t1\t1\ta=15\t30\tabcd\t2.5')
    def test_call_named_forwarding(self):
        self.expect('''
            const o = setmetatable({tag: "T"}, {
                __call: fn(self, x, y = 5, ...rest) => self.tag, x, y, rest.z, #rest end,
            })
            const t1, x1, y1, z1, n1 = o(x: 2, z: 9)
            const t2, x2, y2, z2, n2 = o(3, y: 4)
            => t1, x1, y1, z1, n1, t2, x2, y2, z2, n2, (pcall(o, self: 1))
        ''', 'T\t2\t5\t9\t0\tT\t3\t4\tnil\t0\tfalse')
    def test_no_primitive_metatables(self):
        self.expect('''
            => pcall(setmetatable, 1, {}), pcall(setmetatable, "x", {}),
               pcall(setmetatable, true, {}), pcall(setmetatable, nil, {}),
               pcall(fn() return ("x").upper end),
               pcall(fn() return (1).foo end), #"abc"
        ''', 'false\tfalse\tfalse\tfalse\tfalse\tfalse\t3')


if __name__ == '__main__':
    unittest.main()
