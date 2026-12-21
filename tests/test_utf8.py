import subprocess
import tempfile
from pathlib import Path

from harness import ROOT, ZuaCase


class Utf8(ZuaCase):
    def test_invalid_utf8_source(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'bad.zua'
            path.write_bytes(b'return "\xff"')
            for args in [
                ['--check', '-'],
                [path],
                ['--module', f'bad={path}', '-e', 'return require("bad")'],
            ]:
                with self.subTest(args=args):
                    result = subprocess.run(
                        [ROOT / 'zua', *args], input=path.read_bytes(),
                        capture_output=True, timeout=5,
                    )
                    self.assertEqual(result.returncode, 1)
                    self.assertIn(b'invalid UTF-8', result.stderr)
