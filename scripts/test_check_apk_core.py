#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Behaviour tests for check_apk_core.py on tiny zip files.

Run: python3 scripts/test_check_apk_core.py
"""
import os
import subprocess
import sys
import tempfile
import unittest
import zipfile

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'check_apk_core.py')


class CheckApkCoreTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.d = self._tmp.name

    def tearDown(self):
        self._tmp.cleanup()

    def apk(self, name, entries):
        p = os.path.join(self.d, name)
        with zipfile.ZipFile(p, 'w') as z:
            for e in entries:
                z.writestr(e, b'x')
        return p

    def run_check(self, *apks):
        return subprocess.run([sys.executable, SCRIPT, *apks], capture_output=True, text=True)

    def test_apk_with_core_and_snapshot_is_ok(self):
        a = self.apk('app-x86_64-release.apk',
                     ['classes.dex', 'lib/x86_64/libbarechat_core.so', 'lib/x86_64/libapp.so'])
        r = self.run_check(a)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('OK ' + a + ' lib/x86_64/libbarechat_core.so', r.stdout)
        self.assertIn('OK ' + a + ' lib/x86_64/libapp.so', r.stdout)

    def test_apk_without_core_fails_and_is_named(self):
        a = self.apk('app-x86_64-release.apk',
                     ['classes.dex', 'lib/x86_64/libflutter.so', 'lib/x86_64/libapp.so'])
        r = self.run_check(a)
        self.assertEqual(r.returncode, 1)
        self.assertIn('MISSING ' + a + ' lib/x86_64/libbarechat_core.so', r.stdout)

    def test_apk_without_dart_snapshot_fails_and_is_named(self):
        # 12.12, 29de3697: Gradle said "Built", the APK carried the core but not libapp.so,
        # and the app died at start with "VM snapshot invalid"
        a = self.apk('app-arm64-v8a-release.apk',
                     ['classes.dex', 'lib/arm64-v8a/libflutter.so', 'lib/arm64-v8a/libbarechat_core.so'])
        r = self.run_check(a)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn('MISSING ' + a + ' lib/arm64-v8a/libapp.so', r.stdout)
        self.assertIn('OK ' + a + ' lib/arm64-v8a/libbarechat_core.so', r.stdout)

    def test_snapshot_of_another_abi_does_not_count(self):
        a = self.apk('app-arm64-v8a-release.apk',
                     ['lib/arm64-v8a/libbarechat_core.so', 'lib/x86_64/libapp.so'])
        r = self.run_check(a)
        self.assertEqual(r.returncode, 1)
        self.assertIn('MISSING ' + a + ' lib/arm64-v8a/libapp.so', r.stdout)

    def test_unsplit_release_apk_needs_core_and_snapshot_in_some_abi(self):
        ok = self.apk('app-release.apk',
                      ['lib/arm64-v8a/libbarechat_core.so', 'lib/arm64-v8a/libapp.so'])
        self.assertEqual(self.run_check(ok).returncode, 0)
        sub = os.path.join(self.d, 'u')
        os.makedirs(sub)
        bad = os.path.join(sub, 'app-release.apk')
        with zipfile.ZipFile(bad, 'w') as z:
            z.writestr('lib/arm64-v8a/libbarechat_core.so', b'x')
        r = self.run_check(bad)
        self.assertEqual(r.returncode, 1)
        self.assertIn('MISSING ' + bad + ' lib/<abi>/libapp.so', r.stdout)

    def test_debug_apk_is_not_asked_for_the_snapshot(self):
        # a debug build runs from a kernel blob in assets, it has no libapp.so
        a = self.apk('app-debug.apk', ['lib/x86_64/libbarechat_core.so'])
        r = self.run_check(a)
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertNotIn('libapp.so', r.stdout)

    def test_arm64_needs_its_own_abi_dir(self):
        good = self.apk('app-arm64-v8a-release.apk',
                        ['lib/arm64-v8a/libbarechat_core.so', 'lib/arm64-v8a/libapp.so'])
        wrong = self.apk('app-arm64-v8a-release2.apk', [])  # name not split-style: needs any core
        self.assertEqual(self.run_check(good).returncode, 0)
        other = os.path.join(self.d, 'sub')
        os.makedirs(other)
        bad = os.path.join(other, 'app-arm64-v8a-release.apk')
        with zipfile.ZipFile(bad, 'w') as z:
            z.writestr('lib/x86_64/libbarechat_core.so', b'x')  # core of the wrong ABI
        r = self.run_check(bad)
        self.assertEqual(r.returncode, 1)
        self.assertIn('lib/arm64-v8a/libbarechat_core.so', r.stdout)
        self.assertEqual(self.run_check(wrong).returncode, 1)

    def test_one_bad_among_good_fails_and_lists_all(self):
        g = self.apk('app-x86_64-release.apk',
                     ['lib/x86_64/libbarechat_core.so', 'lib/x86_64/libapp.so'])
        sub = os.path.join(self.d, 's')
        os.makedirs(sub)
        b = os.path.join(sub, 'app-arm64-v8a-release.apk')
        zipfile.ZipFile(b, 'w').close()
        r = self.run_check(g, b)
        self.assertEqual(r.returncode, 1)
        self.assertIn('OK ' + g, r.stdout)
        self.assertIn('MISSING ' + b, r.stdout)

    def test_not_a_zip_and_missing_file_and_no_args_fail(self):
        t = os.path.join(self.d, 'app-x86_64-release.apk')
        open(t, 'w').write('text')
        self.assertEqual(self.run_check(t).returncode, 1)
        self.assertEqual(self.run_check(os.path.join(self.d, 'nope.apk')).returncode, 1)
        self.assertEqual(self.run_check().returncode, 1)


if __name__ == '__main__':
    unittest.main()
