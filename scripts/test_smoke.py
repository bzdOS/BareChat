#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/smoke.sh --dry: touched-file listing and which steps are planned (no tools run)."""
import os, subprocess, tempfile, unittest

SH = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'smoke.sh')


def dry(diff):
    with tempfile.NamedTemporaryFile('w', suffix='.diff', delete=False) as f:
        f.write(diff)
    try:
        return subprocess.run(['bash', SH, f.name, '--dry'], capture_output=True, text=True)
    finally:
        os.unlink(f.name)


def hunk(p):
    return f'--- a/{p}\n+++ b/{p}\n@@ -1 +1 @@\n-a\n+b\n'


class T(unittest.TestCase):
    def test_dart_only_plans_analyze_not_cargo(self):
        r = dry(hunk('lib/a.dart') + hunk('test/a_test.dart'))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('plan: dart analyze', r.stdout)
        self.assertNotIn('cargo', r.stdout)
        self.assertIn('native=0', r.stdout)

    def test_native_plans_cargo(self):
        r = dry(hunk('native/barechat_core/src/lib.rs'))
        self.assertIn('plan: cargo test -p barechat_core --lib', r.stdout)
        self.assertNotIn('dart analyze', r.stdout)

    def test_new_file_and_dev_null(self):
        r = dry('--- /dev/null\n+++ b/scripts/x.py\n@@ -0,0 +1 @@\n+a\n')
        self.assertIn('  scripts/x.py', r.stdout)
        self.assertNotIn('/dev/null', r.stdout)

    def test_empty_patch_is_usage_error(self):
        self.assertEqual(dry('').returncode, 2)


if __name__ == '__main__':
    unittest.main()
