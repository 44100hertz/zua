import unittest

from harness import ROOT, ZuaCase


class Zua(ZuaCase):
    def test_readme(self):
        code = (ROOT / 'README.md').read_text().split('## Example')[1]
        snippet = code.split('```lua')[1].split('```')[0]
        self.expect(snippet, 'first above ten\t1\t13', '--module', 'app=tests/app.zua')

    def test_find(self):
        self.expect('''
            const {:print} = require("std.io")
            const find = fn(items, limit = 10)
                => for i = 0, #items do
                    if items[i] > limit then break {i, items[i]} end
                end
            end
            const t = {4, 13, 21}
            const {i, v} = find(t)
            const {i2, v2} = find(limit: 15, items: t)
            print(i, v, find(t, 30), i2, v2)
        ''', '1\t13\tnil\t2\t21')

    def test_recursion(self):
        self.expect('''
            const rec sum = fn(n, acc = 0)
                => if n == 0 then => acc else => sum(n - 1, acc + n) end
            end
            => sum(100000)
        ''', '5000050000')

    def test_tables(self):
        self.expect('''
            const {:print} = require("std.io")
            const f = fn() => nil end
            const a = {1, [0]: 2, ...{nil, false}, 4}
            const b = {[0]: 9, f()}
            const c = {[0]: 9, (f())}
            const d = {f(), 5}
            print(#b, #c, #d, #a, a[0], a[1], a[2], a[3])
        ''', '0\t0\t2\t4\t2\tnil\tfalse\t4')

    def test_sparse(self):
        self.expect('''
            const {:print} = require("std.io")
            const f = fn(x, ...args) => {x, #args, args.tag} end
            const t = {[1000000000]: 7, tag: "ok"}
            const {x, n, tag} = f(3, ...t)
            print(x, n, tag)
        ''', '3\t1000000001\tok')

    def test_binding(self):
        self.expect('''
            const {:print} = require("std.io")
            local hits = 0
            const bump = fn()
                hits += 1
                return hits
            end
            const pair = fn(a = bump(), b = a) => {a, b} end
            const {ok} = pcall(fn() pair(b: 3, bad: 4) end)
            const {p1, p2} = pair(a: false)
            const {q1, q2} = pair(a: 4, ...{a: nil}, a: 5)
            print(ok, hits, p1, p2, q1, q2)
        ''', 'false\t0\tfalse\tfalse\t5\t5')

    def test_patterns(self):
        self.expect('''
            const {:print} = require("std.io")
            const {a, :tag, b = a, child: {:v}, ...t} = {
                7, [4]: 8, tag: "hi", child: {v: false},
            }
            print(a, b, tag, v, #t, t[2], t.tag == nil)
        ''', '7\t7\thi\tfalse\t3\t8\ttrue')

    def test_assignment(self):
        self.expect('''
            const {:print} = require("std.io")
            local key = 0
            local calls = ""
            const t = setmetatable({}, {
                __newindex: fn(t, k, v) calls ..= tostring(k) end,
            })
            const f = fn()
                key = 2
                return {4, 5}
            end
            {t[key], t[1]} = f()
            local a = 1
            local b = 2
            {a, b} = {b, a}
            print(calls, a, b)
        ''', '10\t2\t1')

    def test_control(self):
        self.expect('''
            local s = 0
            const x = @outer: do
                for n = 5, 0, -1 do
                    if n == 4 then continue end
                    if n == 2 then break @outer s end
                    s += n
                end
            end
            => x
        ''', '8')

    def test_cleanup(self):
        self.expect('''
            local n = 0
            const mt = {__close: fn(x, err) n += x.n end}
            for i = 0, 3 do
                const close _ = setmetatable({:n}, mt)
                n += 1
            end
            => n
        ''', '7')

    def test_hooks(self):
        self.expect('''
            const {:print} = require("std.io")
            const obj = setmetatable({5}, {
                __len: fn(x) => "length" end,
                __call: fn(self, x) => self[0] + x end,
                __index: fn(x, k) => 10 end,
            })
            const {a, b} = obj
            print(#obj, obj(x: 8), a, b, #{...obj})
        ''', 'length\t13\t5\t10\t1')

    def test_rejected(self):
        cases = [
            'return print',
            'local x',
            'const x = 1 x += 1',
            'error = 2',
            'local a, b = 1, 2',
            'const a, b = 1, 2',
            'local a = 1 local b = 2 a, b = b, a',
            'return 1, 2',
            '=> 1, 2',
            'do break 1, 2 end',
            'const {a, a} = {1, 2}',
            'return ...t',
            'local rec f = fn() end',
            'break',
            'continue',
            'return 1 ~= 2',
            'const f = fn(_) end',
            'return 1; return 2',
            'error"bad"',
            'function foo() end',
            'return {x = 1}',
            'return _ENV',
            'local a = {} a?.b = 1',
            'local a = {} a?.b.c = 1',
            'local a = {} a?.b += 1',
            'local a = {} a?[0] = 1',
            'local a = {} {a?.b} = {1}',
        ]
        for code in cases:
            with self.subTest(code=code):
                r = self.run_zua(code, '--check')
                self.assertEqual(r.returncode, 1, r.stderr)
                self.assertIn(':1:', r.stderr)

    def test_failures(self):
        cases = [
            'return "2" + 2',
            'return "foo" .. 1',
            'for i = 1, 2, 0 do end',
            '(fn(x) end)(1, x: 2)',
            'require("os")',
            'require("std.table")',
            'const close f = 1',
        ]
        for code in cases:
            with self.subTest(code=code):
                self.assertEqual(self.run_zua(code).returncode, 1)


if __name__ == '__main__':
    unittest.main()
