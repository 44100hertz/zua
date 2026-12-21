import unittest

from harness import ZuaCase


class Grammar(ZuaCase):
    def rejects(self, *codes):
        for code in codes:
            with self.subTest(code=code):
                result = self.run_zua(code, '--check')
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(':1:', result.stderr)

    def test_keyword_field_names(self):
        self.expect('''
            const {:print} = require("std.io")
            const t = {end: 10}
            const {end: stop} = t
            local out = 0
            {end: out} = {end: 7}
            const f = fn(...rest) => rest.end end
            local u = {end: 3}
            u.end = 5
            print(t.end, stop, out, f(end: 9), u?.end, {end: 11}.end)
        ''', '10\t10\t7\t9\t5\t11')

    def test_keyword_field_true_vs_computed_boolean(self):
        self.expect('''
            const {:print} = require("std.io")
            const t = {true: 1, [true]: 2}
            print(t.true, t[true], t["true"])
        ''', '1\t2\t1')

    def test_reject_keyword_bindings_and_guarded_keyword_fields(self):
        self.rejects(
            'const end = 10',
            'const f = fn(end) end',
            'const {:end} = {end: 10}',
            'return {:end}',
            'const {end} = {end: 10}',
            'const t = {end: 10}; t?.end = 1',
            'const t = {end: 10}; {end: t?.end} = t',
            '{end: 1}?.end = 2',
            'const f = fn() end; f?.end = 1',
        )

    def test_uniform_suffixes_on_atoms(self):
        self.expect('''
            const {:print} = require("std.io")
            const f = fn() => 7 end
            const x = fn(v) => v end(42)
            const y = if true then => {v: 1} else => {v: 2} end.v
            const z = do => f end()
            print(x, y, z, fn(a, b) => a + b end(2, 3))
        ''', '42\t1\t7\t5')

    def test_statements_starting_with_tables_control_and_fn(self):
        self.expect('''
            const {:print} = require("std.io")
            local hits = 0
            {f: fn() hits += 1 end}.f()
            if true then => fn() hits += 10 end else => fn() end end()
            fn() hits += 100 end()
            local t = {v: 0}
            {a: t}.a.v = 3
            if true then => t else => {} end.v += 4
            fn() => t end().v = 5
            print(hits, t.v)
        ''', '111\t5')

    def test_existing_patterns_control_labels_and_rec(self):
        self.expect('''
            const {:print} = require("std.io")
            local a = 0
            local b = 0
            {a, b} = {4, 5}
            const {a: ca} = {a: 6}
            const rec fact = fn(n)
                => if n <= 1 then => 1 else => n * fact(n - 1) end
            end
            const r = @out: do
                if true then break @out 8 end
                => 9
            end
            print(a, b, ca, fact(5), r)
        ''', '4\t5\t6\t120\t8')

    def test_greedy_suffixes_across_newlines_and_semicolon(self):
        self.expect('''
            const {:print} = require("std.io")
            local x = 0
            x = fn(v) => v end
            (42)
            const t = {f: fn() => 7 end}
            local y = 0
            y = t
            .f()
            local z = 1
            z = 1; (fn() z += 2 end)()
            print(x, y, z)
        ''', '42\t7\t3')

    def test_optional_chains_short_circuit_and_parentheses(self):
        self.expect('''
            const {:print} = require("std.io")
            local hits = 0
            const side = fn() hits += 1 => "k" end
            const f = fn() end
            const t = {a: {b: 8}, end: 4}
            print({a: {b: 5}}?.a?.b, ({a: 1})?.missing, {end: 4}?.end,
                  t?.a?.b, (nil)?.b, (false)?.b, ({})?.a?.b, f?.missing(side()),
                  ({a: {b: 9}}?.a).b, hits)
        ''', '5\tnil\t4\t8\tnil\tnil\tnil\tnil\t9\t0')

    def test_illegal_guarded_destinations(self):
        self.rejects(
            'const t = {a: 1}; t?.a = 2',
            'const t = {a: 1}; t?[0] = 2',
            'const t = {a: {b: 1}}; t?.a.b = 2',
            'const t = {a: 1}; t?.a += 1',
            '{a: 1}?.a = 2',
            'const f = fn() end; f?.end = 1',
            'const t = {a: 1}; {t?.a} = {2}',
        )

    def test_repeat_until_consumes_complete_test(self):
        self.expect('''
            const {:print} = require("std.io")
            local checked = 0
            local i = 0
            const mark = fn() checked += 1 => i >= 2 end
            repeat
                i += 1
            until {done: mark()}.done
            const greedy = repeat break 1 until {ok: true}.ok and false
            const parens = (repeat break 1 until true) and false
            print(i, checked, greedy, parens)
        ''', '2\t2\t1\tfalse')

    def test_string_suffix_parses_without_indexing(self):
        for code in ('return "abc".len', 'return "abc"[0]'):
            with self.subTest(code=code):
                checked = self.run_zua(code, '--check')
                self.assertEqual(checked.returncode, 0, checked.stderr)
                result = self.run_zua(code)
                self.assertEqual(result.returncode, 1)
                self.assertIn('attempt to index a string value', result.stderr)
        call_check = self.run_zua('"abc".upper()', '--check')
        self.assertEqual(call_check.returncode, 0, call_check.stderr)
        call_run = self.run_zua('"abc".upper()')
        self.assertEqual(call_run.returncode, 1)
        self.assertIn('attempt to index a string value', call_run.stderr)

    def test_numeric_token_boundaries_unchanged(self):
        self.expect('''
            const {:print} = require("std.io")
            print(1., 1.5, 0x1p2)
        ''', '1\t1.5\t4')
        for bad in ('return 1..2', 'return 123abc', 'return 1.foo', 'return 0x1g'):
            with self.subTest(code=bad):
                result = self.run_zua(bad, '--check')
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn('malformed number', result.stderr)

    def test_const_table_constructor_atom(self):
        self.expect('''
            const {:print} = require("std.io")
            const a = const {x: 1, end: 2}
            const b = const {nested: {v: 3}}.nested.v
            const f = fn(t) => t.x end
            const c = f(const {x: 9})
            print(a.x, a.end, b, c, const {k: 4}.k)
        ''', '1\t2\t3\t9\t4')

    def test_const_table_statement_distinction(self):
        self.expect('''
            const {:print} = require("std.io")
            const {a} = {1}
            local hit = 0
            const {f: fn() hit += 1 end}.f()
            local t = {v: 0}
            const {ok, err} = pcall(fn() const {a: {b: t}}.a.b.v = 6 end)
            print(a, hit, t.v, ok, err)
        ''', '1\t1\t0\tfalse\tcannot modify immutable table')

    def test_constructor_as_nested_assignment_base(self):
        self.expect('''
            const t = {}
            {{ref: t}.ref.x, {value: t.y}} = {7, {value: 9}}
            => t.x + t.y
        ''', '16')

    def test_reject_const_table_standalone_and_malformed_patterns(self):
        self.rejects(
            'const {a: 1}',
            'const {a: 1}.a',
            'const {a: 1} += 1',
            'const {a: 1} = {a: 1}',
            'const {a: 1}?.a = 2',
        )


if __name__ == '__main__':
    unittest.main()
