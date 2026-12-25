#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The guard over preference writes: a write without a line and a line without
a write are both red."""
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import check_prefs_writes as guard  # noqa: E402


class PrefsWrites(unittest.TestCase):
    def tree(self, extra=''):
        root = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(__import__('shutil').rmtree, root)
        for rel, keys in guard.ALLOWED.items():
            path = root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('// SharedPreferences\n' + ''.join(
                f'p.setString({k}, v);\n' for k in keys), encoding='utf-8')
        if extra:
            (root / 'lib' / 'new.dart').write_text(
                '// SharedPreferences\n' + extra, encoding='utf-8')
        return root

    def test_the_listed_writes_pass(self):
        self.assertEqual(guard.main(['--root', str(self.tree())]), 0)

    def test_a_new_write_is_red(self):
        for write in ("p.setString('draft_text', v);",
                      "prefs.setStringList(\n  'kept_$id',\n  v,\n);"):
            self.assertEqual(guard.main(['--root', str(self.tree(write))]), 1)

    def test_a_line_that_writes_nothing_is_red(self):
        root = self.tree()
        next(iter(sorted((root / 'lib').rglob('*.dart')))).unlink()
        self.assertEqual(guard.main(['--root', str(root)]), 1)


if __name__ == '__main__':
    unittest.main()
