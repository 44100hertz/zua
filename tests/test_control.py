"""Black-box control-flow cases. No Lua installation or interpreter internals needed."""
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]


class Control(unittest.TestCase):
    def run_zua(self, source, *options):
        return subprocess.run([ROOT / 'zua', *options, '-e', source], cwd=ROOT,
                              text=True, capture_output=True, timeout=5)

    def expect(self, source, expected, *options):
        result = self.run_zua(source, *options)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, expected + ('\n' if expected else ''))

    def rejects(self, *codes):
        for code in codes:
            with self.subTest(code=code):
                result = self.run_zua(code, '--check')
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(':1:', result.stderr)

    def test_results_through_if_do(self):
        self.expect('''
            const choose = fn(c, x, y)
                => if c then => x else => y end
            end
            const block = fn()
                => @out: do
                    if choose(true, 5, 6) then break @out 7, nil, 9 end
                end
            end
            const normal = fn()
                => @done: do => "ok", false end
            end
            const a, b, c = block()
            => choose(true, 1, 2), choose(false, 1, 2), a, b, c, normal()
        ''', '1\t2\t7\tnil\t9\tok\tfalse')

    def test_statement_discard(self):
        self.expect('''
            local calls = 0
            const bump = fn()
                calls += 1
                => 100
            end
            const via_call = fn()
                bump()
            end
            const via_if = fn()
                if true then => 1, 2 end
            end
            const via_do = fn()
                do => 3, 4 end
            end
            const keep = fn()
                => 5, 6
            end
            => #{via_call()}, #{via_if()}, #{via_do()}, #{keep()}, calls
        ''', '0\t0\t0\t2\t1')

    def test_exit_abandons_arguments(self):
        self.expect('''
            local log = ""
            const mark = fn(s)
                log ..= s
                => s
            end
            const call = fn(x, y)
                log ..= "F"
                => x, y
            end
            const g = fn(c)
                => call(mark("A"), if c then return "early" end)
            end
            => g(true), g(false), log
        ''', 'early\tA\tAAF')

    def test_labeled_continue(self):
        self.expect('''
            local s = ""
            @outer: for i = 0, 3 do
                for j = 0, 2 do
                    if j == 1 then continue @outer end
                    if #s > 0 then s ..= " " end
                    s ..= tostring(i * 10 + j)
                end
            end
            => s
        ''', '0 10 20')

    def test_repeat_test_scope(self):
        self.expect('''
            local n, s = 0, ""
            repeat
                n += 1
                local x = n * 2
                if n == 2 then continue end
                s ..= tostring(x) .. ","
            until x >= 4
            const greedy = repeat break 1 until true and false
            const parens = (repeat break 1 until true) and false
            => n, s, greedy, parens
        ''', '2\t2,\t1\tfalse')
        self.expect('''
            local log = ""
            const handle = setmetatable({}, {__close: fn(obj, err) log ..= "C" end})
            const probe = fn() log ..= "T" return true end
            repeat
                const close _ = handle
            until probe()
            => log
        ''', 'TC')
        self.rejects('repeat if true then continue end local x = 1 until x > 0')

    def test_generic_iterator_close(self):
        self.expect('''
            local closes, errs = 0, ""
            const gen = fn(limit)
                local i = 0
                const h = setmetatable({}, {__close: fn(obj, err)
                    closes += 1
                    errs ..= tostring(err)
                end})
                return fn()
                    i += 1
                    if i <= limit then return i, i * 10 end
                    return nil
                end, h
            end
            local s = ""
            for a, b in gen(2) do
                s ..= tostring(a) .. ":" .. tostring(b) .. ","
            end
            for a, b in gen(5) do
                s ..= tostring(a) .. ","
                if a == 2 then break end
            end
            => s, closes, errs
        ''', '1:10,2:20,1,2,\t2\tnilnil')

    def test_invalid_jumps(self):
        self.rejects(
            'for i = 0, 1 do const f = fn() break end end',
            '@a: for i = 0, 1 do const f = fn() break @a end end',
            '@a: for i = 0, 1 do const f = fn() continue @a end end',
            '@a: do continue @a end',
            'while true do break @missing end',
            '@a: while true do @a: do end end',
            '@a: for i = 0, 1 do @a: for j = 0, 1 do end end',
        )
        self.expect('''
            @a: for i = 0, 1 do break @a end
            @a: for i = 0, 1 do break @a end
            => "ok"
        ''', 'ok')

    def test_fractional_bounds(self):
        self.expect('''
            local a, b, c, d = 0, 0, 0, 0
            for x = 0.5, 2.5, 0.5 do a += 1 end
            for x = 2.5, 0.5, -0.5 do b += 1 end
            for x = 0.5, 2.5 do c += 1 end
            for x = 1.5, 1.5, 0.5 do d += 1 end
            => a, b, c, d
        ''', '4\t4\t2\t0')


if __name__ == '__main__':
    unittest.main()
