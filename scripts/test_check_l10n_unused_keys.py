#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Falsifies check_l10n_unused_keys.py in both directions on a synthetic tree."""
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_l10n_unused_keys as c  # noqa: E402


def make(root, keys, dart, allow=(), extra=None):
    os.makedirs(os.path.join(root, 'lib', 'l10n'))
    os.makedirs(os.path.join(root, 'lib', 'ui'))
    with open(os.path.join(root, 'lib', 'l10n', 'intl_en.arb'), 'w') as f:
        json.dump({**{k: 'x' for k in keys}, '@@locale': 'en', '@used': {}}, f)
    with open(os.path.join(root, 'lib', 'ui', 'a.dart'), 'w') as f:
        f.write(dart)
    # a generated getter must NOT count as a use
    with open(os.path.join(root, 'lib', 'l10n', 'l10n_en.dart'), 'w') as f:
        f.write('String get dead => "x";')
    for rel, text in (extra or {}).items():
        full = os.path.join(root, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, 'w') as f:
            f.write(text)
    al = os.path.join(root, 'allow.txt')
    with open(al, 'w') as f:
        f.write('# c\n' + '\n'.join(allow))
    return al


class T(unittest.TestCase):
    def run_check(self, keys, dart, allow=(), extra=None):
        with tempfile.TemporaryDirectory() as d:
            al = make(d, keys, dart, allow, extra)
            return c.check(d, al)

    def test_clean(self):
        self.assertEqual(self.run_check(['used'], 'x(L10n.of(c).used);'), [])

    def test_unused_flagged(self):
        r = self.run_check(['used', 'dead'], 'x(l10n.used);')
        self.assertEqual(len(r), 1)
        self.assertIn('dead', r[0])

    def test_allowlisted_ok(self):
        self.assertEqual(self.run_check(['dead'], '', ['dead']), [])

    def test_allowlist_rot(self):
        self.assertEqual(len(self.run_check(['used'], 'l10n.used;', ['used'])), 1)
        self.assertEqual(len(self.run_check(['used'], 'l10n.used;', ['gone'])), 1)

    def test_test_dir_member_access_counts(self):
        extra = {'test/a_test.dart': 'expect(L10nEn().keyA, 1);'}
        self.assertEqual(self.run_check(['keyA'], '', extra=extra), [])

    def test_test_dir_bare_word_and_comment_do_not_count(self):
        extra = {'test/a_test.dart': 'var keyA = 1; // keyA\nf(keyA: 2);'}
        self.assertEqual(len(self.run_check(['keyA'], '', extra=extra)), 1)

    def test_tool_python_string_literal_counts(self):
        extra = {'tool/s/gate.py': 'REMOVED_KEYS = ["keyA", "keyB"]'}
        self.assertEqual(self.run_check(['keyA', 'keyB'], '', extra=extra), [])

    def test_tool_python_bare_word_does_not_count(self):
        extra = {'tool/s/gate.py': '# keyA is mentioned here\nkeyA = 1'}
        self.assertEqual(len(self.run_check(['keyA'], '', extra=extra)), 1)


if __name__ == '__main__':
    unittest.main()
