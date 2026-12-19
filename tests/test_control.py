"""Black-box control-flow cases. No Lua installation or interpreter internals needed."""
import unittest

from harness import ZuaCase


class Control(ZuaCase):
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

    def test_coroutine_resume_yield_close_failed_resume(self):
        self.expect('''
            const {:create, :resume, :yield, :close, :status} = require("std.coroutine")
            local log = ""
            const mt = {__close: fn(obj, err)
                log ..= obj.name .. ":" .. tostring(err) .. ";"
            end}
            const res = fn(name) => setmetatable({:name}, mt) end
            const co = create(fn(a)
                const x = yield(a + 1)
                const y = yield(x * 2)
                => y + 3
            end)
            local r1, v1 = resume(co, 4)
            local r2, v2 = resume(co, 10)
            local r3, v3 = resume(co, 7)
            local r4, v4 = resume(co, 99)
            const s = create(fn()
                const close h = res("s")
                yield("pause")
            end)
            local s1, sv = resume(s)
            local sc, sce = close(s)
            const bad = create(fn()
                const close a = res("a")
                const close b = res("b")
                error("failure")
            end)
            local b1, be = resume(bad)
            const before_close = log
            local bc, bce = close(bad)
            local b2, be2 = resume(bad)
            => r1, v1, r2, v2, r3, v3, r4, v4, status(co),
               s1, sv, sc, sce, status(s),
               b1, be, before_close, bc, bce, b2, be2, log
        ''', 'true\t5\ttrue\t20\ttrue\t10\tfalse\tcannot resume dead coroutine\tdead\t'
             'true\tpause\ttrue\tnil\tdead\tfalse\tfailure\ts:nil;\tfalse\tfailure\tfalse\t'
             'cannot resume dead coroutine\ts:nil;b:failure;a:failure;')

    def test_coroutine_wrap_closes_on_error(self):
        self.expect('''
            const {:wrap, :yield} = require("std.coroutine")
            local log = ""
            const mt = {__close: fn(obj, err)
                log ..= obj.name .. ":" .. tostring(err) .. ";"
            end}
            const res = fn(name) => setmetatable({:name}, mt) end
            const w = wrap(fn()
                const close a = res("a")
                const close b = res("b")
                yield("started")
                error("wrapped")
            end)
            local ok1, v1 = pcall(w)
            local ok2, err2 = pcall(w)
            local ok3 = pcall(w)
            => ok1, v1, ok2, type(err2), ok3, log
        ''', 'true\tstarted\tfalse\tstring\tfalse\tb:wrapped;a:wrapped;')

    def test_reverse_closure_on_exits(self):
        self.expect('''
            local log = ""
            const mt = {__close: fn(obj, err)
                log ..= obj.name .. ":" .. tostring(err) .. ";"
            end}
            const res = fn(name) => setmetatable({:name}, mt) end
            const normal = fn()
                const close a = res("a")
                const close b = res("b")
                do
                    const close c = res("c")
                end
                const close d = res("d")
                => "normal"
            end
            const early = fn()
                const close a = res("a")
                do
                    const close b = res("b")
                    return "early"
                end
            end
            @outer: for i = 0, 2 do
                const close x = res("x" .. tostring(i))
                if i == 0 then continue @outer end
                do
                    const close y = res("y" .. tostring(i))
                    if i == 1 then break @outer end
                end
            end
            const ok, err = pcall(fn()
                const close a = res("a")
                do
                    const close b = res("b")
                    error("bad")
                end
            end)
            => normal(), early(), ok, err, log
        ''', 'normal\tearly\tfalse\tbad\t'
             'x0:nil;y1:nil;x1:nil;b:bad;a:bad;c:nil;d:nil;b:nil;a:nil;b:nil;a:nil;')


if __name__ == '__main__':
    unittest.main()
