from pathlib import Path
import tempfile
import textwrap
import unittest

from harness import ZuaCase


class Modules(ZuaCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)

    def write_module(self, filename, source):
        path = self.tmp / filename
        path.write_text(textwrap.dedent(source).strip() + '\n', encoding='utf-8')
        return path

    def test_authorized_module_and_dependency(self):
        helper = self.write_module('helper.zua', 'return 7')
        lib = self.write_module('lib.zua', '''
            const base = require("helper")
            return {value: base + 35, label: "ok"}
        ''')
        result = self.run_zua('''
            const {:print} = require("std.io")
            const {:value, :label} = require("lib")
            print(value, label)
        ''', '--module', f'lib={lib}', '--module', f'helper={helper}')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, '42\tok\n')
        self.assertEqual(result.stderr, '')

    def test_denied_module(self):
        path = self.write_module('secret.zua', 'return "leaked"')

        denied = self.run_zua('return require("secret")')
        self.assertEqual(denied.returncode, 1)
        self.assertEqual(denied.stdout, '')
        self.assertIn('module not authorized: secret', denied.stderr)

        # A file authorized under one name is not reachable under another,
        # even after it has already been loaded and cached.
        cached = self.run_zua('''
            const value = require("public")
            => require("secret")
        ''', '--module', f'public={path}')
        self.assertEqual(cached.returncode, 1)
        self.assertEqual(cached.stdout, '')
        self.assertIn('module not authorized: secret', cached.stderr)

    def test_shared_frozen_exports_via_two_names(self):
        path = self.write_module('shared.zua', '''
            local count = 0
            return {tag: "t", bump: fn() count += 1 => count end}
        ''')
        result = self.run_zua('''
            const {:print} = require("std.io")
            const first = require("first")
            const second = require("second")
            first.bump()
            const {ok, err} = pcall(fn() first.tag = "changed" end)
            print(second.bump(), first == second, ok, err, second.tag)
        ''', '--module', f'first={path}', '--module', f'second={path}')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout,
                         '2\ttrue\tfalse\tcannot modify immutable table\tt\n')
        self.assertEqual(result.stderr, '')

    def test_reload_reads_the_file_again(self):
        path = self.write_module('live.zua', 'local n = 0 return fn() n += 1 => n end')
        result = self.run_zua('''
            const {:print} = require("std.io")
            const old = require("live")
            old()
            const cached = require("live")()
            const new = require("live", reload: true)
            print(cached, new(), require("live") == new, old())
        ''', '--module', f'live={path}')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, '2\t1\ttrue\t3\n')

    def test_zero_false_and_table_results_are_cached(self):
        state = self.write_module('state.zua', 'local n = 0 return {add: fn(by) n += by end, get: fn() => n end}')
        zero = self.write_module('zero.zua', '''
            const state = require("state")
            state.add(1)
        ''')
        false = self.write_module('false.zua', '''
            const state = require("state")
            state.add(10)
            return false
        ''')
        multi = self.write_module('multi.zua', '''
            const state = require("state")
            state.add(100)
            return {1, nil, 3}
        ''')
        result = self.run_zua('''
            const {:print} = require("std.io")
            const state = require("state")
            const z = require("zero")
            const z2 = require("zero")
            const f1 = require("false")
            const f2 = require("false")
            const {a, b, c} = require("multi")
            const {d, e, g} = require("multi")
            print(z == nil, z2 == nil, f1, f2, type(f1),
                  a, b == nil, c, d, e == nil, g, state.get())
        ''', '--module', f'state={state}', '--module', f'zero={zero}',
             '--module', f'false={false}', '--module', f'multi={multi}')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout,
                         'true\ttrue\tfalse\tfalse\tboolean\t1\ttrue\t3\t1\ttrue\t3\t111\n')
        self.assertEqual(result.stderr, '')

    def test_cycle_fails(self):
        a = self.write_module('a.zua', 'return require("b")')
        b = self.write_module('b.zua', 'return require("a")')
        result = self.run_zua('return require("a")',
                              '--module', f'a={a}', '--module', f'b={b}')
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, '')
        self.assertIn('cyclic import: a', result.stderr)

    def test_retry_after_failure(self):
        state = self.write_module('state.zua', 'local n = 0 return {add: fn(by) n += by end, get: fn() => n end}')
        flaky = self.write_module('flaky.zua', '''
            const state = require("state")
            state.add(1)
            if state.get() == 1 then error("first load fails") end
            return {"ok", state.get()}
        ''')
        result = self.run_zua('''
            const {:print} = require("std.io")
            const state = require("state")
            const {ok1, err1} = pcall(fn() => require("flaky") end)
            const after_failure = state.get()
            const {ok2, r2} = pcall(fn() => require("flaky") end)
            const {value, attempt} = r2
            const {ok3, r3} = pcall(fn() => require("flaky") end)
            const {value2} = r3
            print(ok1, err1, after_failure, ok2, value, attempt, ok3, value2)
        ''', '--module', f'state={state}', '--module', f'flaky={flaky}')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout,
                         'false\tfirst load fails\t1\ttrue\tok\t2\ttrue\tok\n')
        self.assertEqual(result.stderr, '')

    def test_check_does_not_load_module(self):
        guarded = self.write_module('guarded.zua', 'error("must not load")')
        source = 'const value = require("guarded")\n=> value'

        checked = self.run_zua(source, '--check', '--module', f'guarded={guarded}')
        self.assertEqual(checked.returncode, 0, checked.stderr)
        self.assertEqual(checked.stdout, '')
        self.assertEqual(checked.stderr, '')

        ran = self.run_zua(source, '--module', f'guarded={guarded}')
        self.assertEqual(ran.returncode, 1)
        self.assertEqual(ran.stdout, '')
        self.assertIn('must not load', ran.stderr)


if __name__ == '__main__':
    unittest.main()
