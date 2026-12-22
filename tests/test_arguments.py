import unittest

from harness import ZuaCase


class Arguments(ZuaCase):
    def test_rest_preserves_arbitrary_argument_keys(self):
        self.expect('''
            const {:print} = require("std.io")
            const {:create, :resume} = require("std.coroutine")
            const id = fn(...args) => args end
            const key_tbl = {}
            const key_fn = fn() end
            const key_co = create(fn() end)
            const t = {
                [0]: "zero", [3]: "three", ["name"]: "str",
                [false]: "bool", [-1]: "neg", [1.5]: "frac",
                [key_tbl]: "tab", [key_fn]: "fun", [key_co]: "thr",
            }
            const r = id(...t)
            const c = id(
                [0]: "zero", [3]: "three", ["name"]: "str",
                [false]: "bool", [-1]: "neg", [1.5]: "frac",
                [key_tbl]: "tab", [key_fn]: "fun", [key_co]: "thr",
            )
            print(r[0], r[3], r.name, r[false], r[-1], r[1.5],
                  r[key_tbl], r[key_fn], r[key_co])
            print(c[0], c[3], c.name, c[false], c[-1], c[1.5],
                  c[key_tbl], c[key_fn], c[key_co])
            const p = pcall(id, ...t)
            const co = create(id)
            const cr = resume(co, ...t)
            print(p[1][false], p[1][key_co], cr[1][-1], cr[1][key_fn])
        ''', 'zero\tthree\tstr\tbool\tneg\tfrac\ttab\tfun\tthr\n'
             'zero\tthree\tstr\tbool\tneg\tfrac\ttab\tfun\tthr\n'
             'bool\tthr\tneg\tfun')

    def test_leftover_arguments_are_ignored(self):
        self.expect('''
            const {:print} = require("std.io")
            const math = require("std.math")
            const f = fn(a = 42) => a end
            print(f(1, 2), f([false]: 1), f([-1]: 1), f(b: 1),
                  math.floor(1.5, [false]: 1))
            print("only", [false]: 1, label: 2)
        ''', '1\t42\t42\t42\t1\nonly')


if __name__ == '__main__':
    unittest.main()
