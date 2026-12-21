import unittest

from harness import ZuaCase


class StringModule(ZuaCase):
    def test_authorized_and_scalar_length(self):
        self.expect('''
            const {:print} = require("std.io")
            const str = require("std.string")
            print(#"aé😀", str.byteLength("aé😀"))
        ''', '3\t7')

    def test_scalar_and_byte_round_trips(self):
        self.expect('''
            const {:print} = require("std.io")
            const str = require("std.string")
            const s = "aé😀"
            const r = str.find(s, "😀")
            const b = str.byteFind(s, "😀")
            print(str.slice(s, r[0], r[1]) == "😀",
                  str.byteSlice(s, b[0], b[1]) == "😀")
        ''', 'true\ttrue')


if __name__ == '__main__':
    unittest.main()
