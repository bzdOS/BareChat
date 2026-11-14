#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fixture tests for build-android-capture-apk.sh's hook-cache guard.

The webcrypto build hook keeps two things: the staged library under
.dart_tool/hooks_runner/shared/webcrypto/build/<hash>/install/ and a record of
the finished build, .dart_tool/hooks_runner/webcrypto/<hash>/output.json,
whose assets[].encoding.file names the staged library. Deleting the staging
without its record makes the next build fail with "install_code_assets
failed ... No such file". These tests run the real script, copied into a
temporary tree with an artificial .dart_tool, and check that:

* a record whose file is gone is deleted, a record whose file exists stays;
* removing an empty install dir also removes the record that pointed into it;
* --guard-only touches nothing healthy, never calls flutter (no pub get) and
  needs neither FLUTTER_ROOT nor ANDROID_HOME;
* the full build path drops the staging it deletes together with its records.

Run: python3 scripts/test_build_android_capture_apk.py
"""
import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                      'build-android-capture-apk.sh')


class GuardTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = os.path.realpath(self._tmp.name)
        os.makedirs(os.path.join(self.root, 'scripts'))
        shutil.copy(SCRIPT, os.path.join(self.root, 'scripts'))
        self.script = os.path.join(self.root, 'scripts', os.path.basename(SCRIPT))
        self.hooks = os.path.join(self.root, '.dart_tool', 'hooks_runner')
        # A fake flutter that records every call, to prove what was run.
        self.bin = os.path.join(self.root, 'fakebin')
        os.makedirs(self.bin)
        self.calls = os.path.join(self.root, 'flutter-calls.txt')
        fl = os.path.join(self.bin, 'flutter')
        with open(fl, 'w') as fh:
            fh.write(f'#!/bin/sh\necho "$@" >> "{self.calls}"\n')
        os.chmod(fl, os.stat(fl).st_mode | stat.S_IXUSR)

    def tearDown(self):
        self._tmp.cleanup()

    def staging(self, h, with_so=True):
        d = os.path.join(self.hooks, 'shared', 'webcrypto', 'build', h, 'install')
        os.makedirs(d)
        so = os.path.join(d, 'libwebcrypto.so')
        if with_so:
            open(so, 'w').write('so')
        return so

    def record(self, h, so):
        d = os.path.join(self.hooks, 'webcrypto', h)
        os.makedirs(d)
        with open(os.path.join(d, 'output.json'), 'w') as fh:
            json.dump({'assets': [{'type': 'code_assets/code',
                                   'encoding': {'file': so}}]}, fh)
        return d

    def run_script(self, *args, env_extra=None, bare=True):
        env = {'PATH': os.environ['PATH'], 'HOME': self.root}
        if not bare:
            env.update(FLUTTER_ROOT=self.bin, ANDROID_HOME=self.root,
                       BARECHAT_BUILD_ID='test')
        env.update(env_extra or {})
        # Output goes to files, not pipes: the script's heartbeat subshell
        # leaves a `sleep 60` that inherits a pipe and would stall the read.
        out = os.path.join(self.root, 'out.txt')
        err = os.path.join(self.root, 'err.txt')
        with open(out, 'w') as fo, open(err, 'w') as fe:
            p = subprocess.run(['bash', self.script, *args], env=env,
                               stdout=fo, stderr=fe, cwd=self.root)
        with open(err) as fe:
            p.stderr = fe.read()
        return p

    def flutter_calls(self):
        return open(self.calls).read() if os.path.exists(self.calls) else ''

    def test_guard_only_drops_dangling_record_keeps_healthy(self):
        gone = self.record('dead', os.path.join(self.root, 'no', 'libwebcrypto.so'))
        live_so = self.staging('live')
        live = self.record('live', live_so)
        r = self.run_script('--guard-only')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(gone), r.stderr)
        self.assertTrue(os.path.isdir(live), r.stderr)
        self.assertTrue(os.path.exists(live_so))

    def test_guard_only_leaves_healthy_staging_and_runs_no_flutter(self):
        so = self.staging('h1')
        rec = self.record('h1', so)
        r = self.run_script('--guard-only')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(os.path.exists(so))
        self.assertTrue(os.path.isdir(rec))
        self.assertEqual(self.flutter_calls(), '')

    def test_empty_install_dir_is_dropped_with_its_record(self):
        so = self.staging('bad', with_so=False)
        rec = self.record('bad', so)
        r = self.run_script('--guard-only')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(os.path.dirname(os.path.dirname(so))))
        self.assertFalse(os.path.exists(rec), r.stderr)

    def test_unparseable_record_is_dropped(self):
        d = os.path.join(self.hooks, 'webcrypto', 'junk')
        os.makedirs(d)
        open(os.path.join(d, 'output.json'), 'w').write('{not json')
        self.assertEqual(self.run_script('--guard-only').returncode, 0)
        self.assertFalse(os.path.exists(d))

    def test_full_build_removes_staging_and_its_records(self):
        subprocess.run(['git', 'init', '-q'], cwd=self.root, check=True)
        subprocess.run(['git', '-c', 'user.name=t', '-c', 'user.email=t@t',
                        'commit', '-q', '--allow-empty', '-m', 'x'],
                       cwd=self.root, check=True)
        so = self.staging('h1')
        rec = self.record('h1', so)
        r = self.run_script(bare=False)
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.flutter_calls()
        self.assertIn('pub get', calls)
        self.assertIn('build apk', calls)
        self.assertFalse(os.path.exists(so))
        self.assertFalse(os.path.exists(rec), r.stderr)


if __name__ == '__main__':
    unittest.main()
