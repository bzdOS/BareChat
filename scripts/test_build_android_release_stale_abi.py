#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""build-android-release.sh must have the 16 KB check judge only the APKs this
build produced (fake flutter and fake check, nothing built).

* a release APK of an ABI that is not being built, left in flutter-apk/ by an
  earlier build, is removed before the build and is not handed to the check;
* the check gets exactly the produced APKs by explicit path;
* a stale BUILT apk still reaches the real check_16kb_alignment.py, which
  keeps answering SKIPPED for it (the staleness rule is not weakened).

Run: python3 scripts/test_build_android_release_stale_abi.py
"""
import os
import subprocess
import sys
import time
import unittest

from test_build_android_capture_apk import (SCRIPTS, FAKE_FLUTTER, TreeCase,
                                            write_exec)

ARGS_CHECK = r'''#!/usr/bin/env python3
import os, sys
with open(os.environ['FAKE_CALLS'], 'a') as fh:
    fh.write('check args: ' + ' '.join(sys.argv[1:]) + '\n')
sys.exit(0)
'''

# Makes only the APKs of the requested --target-platform, like flutter.
ABI_FLUTTER = FAKE_FLUTTER.replace(
    '''    for abi in arm64-v8a x86_64; do''',
    '''    abis=""
    case "$*" in *android-x64*) abis="$abis x86_64";; esac
    case "$*" in *android-arm64*) abis="$abis arm64-v8a";; esac
    case "$*" in *android-arm,*|*android-arm\\ *) abis="$abis armeabi-v7a";; esac
    for abi in $abis; do''')


class StaleAbiTest(TreeCase):
    script_name = 'build-android-release.sh'

    def setUp(self):
        super().setUp()
        write_exec(os.path.join(self.root, 'scripts', 'check_16kb_alignment.py'),
                   ARGS_CHECK)
        write_exec(os.path.join(self.bin, 'flutter'), ABI_FLUTTER)
        self.apkdir = os.path.join(self.root, 'build', 'app', 'outputs', 'flutter-apk')
        os.makedirs(self.apkdir)

    def env(self, **kw):
        e = {'BARECHAT_BUNDLE_STORE': self.store, 'BARECHAT_BUILD_ID': 'rid'}
        e.update(kw)
        return e

    def test_unbuilt_abi_apk_is_removed_and_not_checked(self):
        self.commit()
        stale = os.path.join(self.apkdir, 'app-arm64-v8a-release.apk')
        with open(stale, 'w') as fh:
            fh.write('21.11 leftover')
        r = self.run_script(env_extra=self.env(BARECHAT_ANDROID_TARGET_PLATFORMS='android-x64'))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(stale))
        self.assertIn('check args: build/app/outputs/flutter-apk/app-x86_64-release.apk\n',
                      self.flutter_calls())
        self.assertNotIn('arm64', self.flutter_calls().split('check args:')[1])
        delivered = os.listdir(os.path.join(self.store, 'android-release-latest'))
        self.assertNotIn('app-arm64-v8a-release.apk', delivered)

    def test_missing_produced_apk_fails_the_check_stage(self):
        # the check is given a path that does not exist: real checker exits 2
        self.commit()
        write_exec(os.path.join(self.root, 'scripts', 'check_16kb_alignment.py'),
                   open(os.path.join(SCRIPTS, 'check_16kb_alignment.py')).read())
        with open(os.path.join(self.root, 'pubspec.lock'), 'w') as fh:
            fh.write('lock')
        write_exec(os.path.join(self.bin, 'flutter'), '#!/bin/sh\nexit 0\n')
        r = self.run_script(env_extra=self.env(BARECHAT_ANDROID_TARGET_PLATFORMS='android-arm'))
        self.assertNotEqual(r.returncode, 0, r.stderr)
        self.assertIn('not found', r.stderr)

    def test_stale_built_apk_still_skips_with_real_checker(self):
        self.commit()
        real = os.path.join(SCRIPTS, 'check_16kb_alignment.py')
        write_exec(os.path.join(self.root, 'scripts', 'check_16kb_alignment.py'),
                   open(real).read())
        gov = os.path.join(self.root, 'pubspec.lock')
        # the governing file is newer than the APK the fake flutter writes
        with open(gov, 'w') as fh:
            fh.write('lock')
        future = time.time() + 3600
        os.utime(gov, (future, future))
        r = self.run_script(env_extra=self.env(BARECHAT_ANDROID_TARGET_PLATFORMS='android-x64'))
        self.assertNotEqual(r.returncode, 0, r.stderr)
        self.assertIn('SKIPPED', r.stderr)
        self.assertIn('OLDER', r.stderr)


if __name__ == '__main__':
    unittest.main()
