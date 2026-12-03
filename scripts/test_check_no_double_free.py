#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/check_no_double_free.py: a real double free is flagged, a method whose
string literal holds an unbalanced brace does not swallow the next method (false positive)."""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('cndf', os.path.join(HERE, 'check_no_double_free.py'))
cndf = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cndf)

REAL = """class A {
  String bad() {
    final ptr = _x();
    final s = _fromUtf8(ptr);
    malloc.free(ptr);
    return s;
  }
}
"""

# Method one holds '{"error"' (one open brace in a string); the next method frees its own pointer.
LITERAL = """class A {
  String one() {
    final s = _fromUtf8(_poll());
    if (s.startsWith('{"error"')) { return s; }
    return s;
  }

  void two() {
    final ptr = _toUtf8('x');
    malloc.free(ptr);
    _fromUtf8(ptr);
  }
}
"""


class T(unittest.TestCase):
    def test_real_double_free_flagged(self):
        e = cndf.scan(REAL)
        self.assertEqual(len(e), 1, e)
        self.assertIn("['ptr']", e[0])

    def test_unbalanced_brace_in_literal_does_not_merge_methods(self):
        # method `two` really does free and read the same ptr, so it IS flagged, once, at its own line
        e = cndf.scan(LITERAL)
        self.assertEqual(len(e), 1, e)
        self.assertIn('line 8:', e[0])

    def test_literal_alone_is_clean(self):
        src = LITERAL.split('  void two')[0] + '}\n'
        self.assertEqual(cndf.scan(src), [])

    def test_shipped_template_clean(self):
        with open(os.path.join(HERE, 'ffi_overrides.tpl.dart')) as f:
            self.assertEqual(cndf.scan(f.read()), [])


if __name__ == '__main__':
    unittest.main()
