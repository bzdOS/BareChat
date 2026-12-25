#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""check_pref_key_literals.py: the real tree is clean; each defect it targets
fails on a scratch tree built from a few small files."""
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check_pref_key_literals as c  # noqa: E402

REPO = Path(__file__).resolve().parent.parent
SETTINGS = 'lib/barechat/generated/settings.g.dart'
PREFS = 'lib/barechat/app/settings_keys.dart'


class CheckPrefKeyLiterals(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        for rel in (SETTINGS, PREFS):
            (self.tmp / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REPO / rel, self.tmp / rel)

    def put(self, rel, text):
        p = self.tmp / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text, encoding='utf-8')

    def test_real_tree_is_clean(self):
        self.assertEqual(c.check(REPO), [])

    def test_clean_scratch(self):
        self.put('lib/a.dart', "void f(){ app.boolOf(SettingKeys.compactMode); }\n")
        self.assertEqual(c.check(self.tmp), [])

    def test_literal_bool_key(self):
        self.put('lib/a.dart', "void f(){ app.boolOf('compactMode'); }\n")
        self.assertIn("a.dart:1: literal settings key 'compactMode'", '\n'.join(c.check(self.tmp)))

    def test_literal_key_on_next_line(self):
        self.put('test/t.dart', "void f(){ app.setDouble(\n  'fontSize', 1); }\n")
        self.assertIn("literal settings key 'fontSize'", '\n'.join(c.check(self.tmp)))

    def test_literal_case_label(self):
        self.put('lib/a.dart', "String f(String k){ switch(k){ case 'oledMode': return ''; } return ''; }\n")
        self.assertIn("literal settings key 'oledMode'", '\n'.join(c.check(self.tmp)))

    def test_literal_pref_key(self):
        self.put('lib/a.dart', "void f(p){ p.getString('app_locale'); }\n")
        self.assertIn("literal pref key 'app_locale'", '\n'.join(c.check(self.tmp)))

    def test_allow_listed_file_is_skipped(self):
        self.put('lib/widgets/theme_builder.dart', "const k = 'theme_mode';\n")
        self.assertEqual(c.check(self.tmp), [])

    def test_rows_are_read_in_both_shapes(self):
        consts = ("  static const String hideRead = 'hideRead';\n"
                  "  static const String oledMode =\n      'oledMode';\n")
        shapes = {
            'generator': "  BcSettingRow(key: 'hideRead', type: 'bool', label: 'a', icon: 'b'),\n"
                         "  BcSettingRow(key: 'oledMode', type: 'bool', label: 'a', icon: 'b'),\n",
            'formatted': "  BcSettingRow(\n    key: 'hideRead',\n    type: 'bool',\n  ),\n"
                         "  BcSettingRow(\n    key: 'oledMode',\n    type: 'bool',\n  ),\n",
        }
        for name, rows in shapes.items():
            with self.subTest(name):
                self.put(SETTINGS, 'const List<BcSettingRow> kSettings = [\n' + rows +
                         '];\nabstract final class SettingKeys {\n' + consts + '}\n')
                got, _ = c.settings_keys(self.tmp)
                self.assertEqual(got, ['hideRead', 'oledMode'])
                self.assertEqual(c.check(self.tmp), [])

    def test_stale_generated_constants(self):
        p = self.tmp / SETTINGS
        s = p.read_text(encoding='utf-8')
        self.assertIn("  static const String hideRead = 'hideRead';\n", s)
        p.write_text(s.replace("  static const String hideRead = 'hideRead';\n", ''), encoding='utf-8')
        self.assertIn('SettingKeys does not match', '\n'.join(c.check(self.tmp)))


if __name__ == '__main__':
    unittest.main()
