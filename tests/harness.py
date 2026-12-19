"""Shared black-box CLI helpers for zua test cases."""
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ZuaCase(unittest.TestCase):
    def run_zua(self, source, *options):
        return subprocess.run([ROOT / 'zua', *options, '-e', source], cwd=ROOT,
                              text=True, capture_output=True, timeout=5)

    def expect(self, source, expected, *options):
        result = self.run_zua(source, *options)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, expected + ('\n' if expected else ''))
