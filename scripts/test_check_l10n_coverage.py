# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for check_l10n_coverage.py's ru rule, run on a scratch lib/l10n tree.

Run: python3 scripts/test_check_l10n_coverage.py
"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get('L10N_SCRIPT', os.path.join(HERE, 'check_l10n_coverage.py'))
GEN = ("static const List<Locale> supportedLocales = <Locale>[\n"
       "  Locale('ru'),\n];\n")


class RuRule(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.allow = os.path.join(self.dir, 'allow.txt')
        open(self.allow, 'w').write('# none\n')
        with open(os.path.join(self.dir, 'l10n.dart'), 'w') as f:
            f.write(GEN)
        self.write('en', {'a': 'A', 'b': 'B'})
        self.write('ru', {'a': 'А', 'b': 'Б'})

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, loc, data):
        with open(os.path.join(self.dir, f'intl_{loc}.arb'), 'w', encoding='utf-8') as f:
            json.dump(data, f, ensure_ascii=False)

    def run_check(self):
        env = dict(os.environ, L10N_DIR=self.dir, L10N_RU_ALLOW=self.allow)
        return subprocess.run([sys.executable, SCRIPT], env=env,
                              capture_output=True, text=True)

    def test_complete_ru_passes(self):
        r = self.run_check()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_missing_ru_key_fails(self):
        self.write('ru', {'a': 'А'})
        r = self.run_check()
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn('ru: key b ', r.stdout)

    def test_allowlisted_key_passes(self):
        self.write('ru', {'a': 'А'})
        open(self.allow, 'w').write('b  # not translated yet\n')
        r = self.run_check()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_new_en_ru_pair_needs_no_file_edit(self):
        self.write('en', {'a': 'A', 'b': 'B', 'c': 'C'})
        self.write('ru', {'a': 'А', 'b': 'Б', 'c': 'Ц'})
        r = self.run_check()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == '__main__':
    unittest.main()
