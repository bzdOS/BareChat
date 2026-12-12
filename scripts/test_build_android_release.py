#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fixture tests for build-android-release.sh (fake flutter, nothing built).

* order: guard, split-per-abi apk, 16 KB check, delivery; the app bundle is
  built only with --with-aab (then guard again between the two builds);
* the stage journal gets one line per stage, also for a failing stage;
* an APK without lib/<abi>/libbarechat_core.so stops the recipe (exit 6)
  before delivery;
* a failing 16 KB check, and one that says SKIPPED (nothing measured), stop
  the recipe and deliver nothing;
* BASE.txt: full commit sha, both build commands, signing mode (release key or
  DEBUG, by android/key.properties; key contents never printed), sha256 of
  every delivered file;
* the shared properties (store retention keeping the capture recipe's entries,
  worktree refusal, free space, heavy steps under nice/ionice) hold here too.

Run: python3 scripts/test_build_android_release.py
"""
import hashlib
import os
import unittest

from test_build_android_capture_apk import FAKE_FLUTTER, TreeCase, write_exec


ALL3 = 'android-arm,android-arm64,android-x64'


class ReleaseTest(TreeCase):
    script_name = 'build-android-release.sh'

    def setUp(self):
        super().setUp()
        # the default target list builds all three ABIs, like real flutter
        write_exec(os.path.join(self.bin, 'flutter'), FAKE_FLUTTER.replace(
            'for abi in arm64-v8a x86_64; do', 'for abi in arm64-v8a x86_64 armeabi-v7a; do'))

    def apk_call(self):
        return [l for l in self.flutter_calls().splitlines() if l.startswith('build apk')][0]

    def test_release_default_carries_all_three_abis(self):
        self.commit()
        r = self.run_script(env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('--target-platform ' + ALL3 + ' ', self.apk_call())

    def test_target_platform_switch_narrows_to_one(self):
        self.commit()
        r = self.run_script(env_extra=self.env(BARECHAT_ANDROID_TARGET_PLATFORMS='android-x64'))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('--target-platform android-x64 ', self.apk_call())
        self.assertNotIn('android-arm', self.apk_call())

    def test_bad_target_platform_value_refused(self):
        self.commit()
        r = self.run_script(env_extra=self.env(BARECHAT_ANDROID_TARGET_PLATFORMS='x; rm'))
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertEqual(self.flutter_calls().count('build apk'), 0)

    def env(self, **kw):
        e = {'BARECHAT_BUNDLE_STORE': self.store, 'BARECHAT_BUILD_ID': 'rid'}
        e.update(kw)
        return e

    def test_default_builds_only_split_apks(self):
        self.commit()
        r = self.run_script(env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = self.flutter_calls().splitlines()
        self.assertEqual([l for l in lines if l.startswith(('pub', 'build', 'check'))],
                         ['pub get',
                          'build apk --release --split-per-abi --target-platform ' + ALL3 + ' --dart-define=BARECHAT_BUILD_ID=rid',
                          'check_16kb_alignment ran'])
        d = os.path.join(self.store, 'android-release-latest')
        self.assertFalse(any(f.endswith('.aab') for f in os.listdir(d)))
        self.assertIn('not built', self.base_txt())

    def test_unknown_argument_refused(self):
        self.commit()
        r = self.run_script('--bogus', env_extra=self.env())
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertEqual(self.flutter_calls(), '')

    def test_stage_journal_lines_and_failure_still_logged(self):
        self.commit()
        r = self.run_script('--with-aab', env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        j = os.path.join(self.root, '.buildlogs', 'android-stages.log')
        with open(j) as fh:
            names = [l.split()[0] for l in fh.read().splitlines()]
        self.assertEqual(names, ['stage=pub_get', 'stage=core_prepare',
                                 'stage=appbundle', 'stage=core_prepare',
                                 'stage=apk_split_per_abi', 'stage=check_16kb', 'stage=check_apk_core',
                                 'stage=deliver'])
        os.remove(j)
        r = self.run_script(env_extra=self.env(FAKE_16KB_RC='1'))
        self.assertNotEqual(r.returncode, 0)
        with open(j) as fh:
            self.assertIn('stage=check_16kb', fh.read())

    def test_order_and_second_guard_between_builds(self):
        self.commit()
        r = self.run_script('--with-aab', env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = self.flutter_calls().splitlines()
        want = ['pub get',
                'build appbundle --release --dart-define=BARECHAT_BUILD_ID=rid',
                'build apk --release --split-per-abi --target-platform ' + ALL3 + ' --dart-define=BARECHAT_BUILD_ID=rid',
                'staging_at_apk=0',
                'check_16kb_alignment ran']
        self.assertEqual([l for l in lines if l.startswith(
            ('pub', 'build', 'staging', 'check'))], want)
        # the appbundle step left an empty install dir behind; it was gone by
        # the time the apk build started (staging_at_apk=0 above) because the
        # guard ran in between.
        self.assertIn('guard: 1 stale target(s) invalidated before the split APKs',
                      r.stderr)

    def test_unset_store_fails_loudly(self):
        self.commit()
        r = self.run_script(env_extra={'BARECHAT_BUNDLE_STORE': '', 'BARECHAT_BUILD_ID': 'rid'})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('BARECHAT_BUNDLE_STORE', r.stderr)

    def test_failing_16kb_check_stops_and_delivers_nothing(self):
        self.commit()
        r = self.run_script(env_extra=self.env(
            FAKE_16KB_RC='1', FAKE_16KB_SAY='check_16kb_alignment: FAIL'))
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse(os.path.exists(self.store))

    def test_skipped_16kb_check_is_not_a_pass(self):
        self.commit()
        r = self.run_script(env_extra=self.env(
            FAKE_16KB_SAY='check_16kb_alignment: SKIPPED - nothing measured'))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('SKIPPED', r.stderr)
        self.assertFalse(os.path.exists(self.store))

    def test_core_less_apk_stops_before_delivery(self):
        self.commit()
        r = self.run_script(env_extra=self.env(FAKE_NO_CORE='1'))
        self.assertEqual(r.returncode, 6, r.stderr)
        self.assertIn('MISSING', r.stderr)
        self.assertIn('app-x86_64-release.apk', r.stderr)
        self.assertIn('lib/x86_64/libbarechat_core.so', r.stderr)
        self.assertFalse(os.path.exists(self.store))
        with open(os.path.join(self.root, '.buildlogs', 'android-stages.log')) as fh:
            self.assertIn('stage=check_apk_core', fh.read())

    def test_apk_without_dart_snapshot_stops_before_delivery(self):
        # 12.12, 29de3697: the APKs of two ABIs left Gradle with the core but without
        # lib/<abi>/libapp.so; the build log said "Built", the app died at start
        self.commit()
        r = self.run_script(env_extra=self.env(FAKE_NO_APP='1'))
        self.assertEqual(r.returncode, 6, r.stderr)
        self.assertIn('MISSING', r.stderr)
        self.assertIn('app-x86_64-release.apk lib/x86_64/libapp.so', r.stderr)
        self.assertFalse(os.path.exists(self.store))

    def marker_path(self):
        return os.path.join(self.root, 'build', 'app', 'intermediates', 'flutter', 'release',
                            '.last_build_id')

    def test_build_id_marker_of_an_earlier_build_is_dropped_before_the_build(self):
        # The tree had been built under another spelling of its path (one directory
        # reached through a bind mount). Flutter then deletes the snapshot it has
        # just written (the fake does the same when it meets the marker).
        self.commit()
        os.makedirs(os.path.dirname(self.marker_path()))
        open(self.marker_path(), 'w').write('0123456789abcdef0123456789abcdef')
        r = self.run_script(env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.flutter_calls()
        self.assertIn('marker_at_apk=0', calls)
        self.assertNotIn('marker_at_apk=1', calls)
        self.assertIn('1 Flutter build-id marker(s) dropped before the build', r.stderr)

    def test_every_build_leaves_a_marker_and_the_next_one_does_not_meet_it(self):
        self.commit()
        for _ in range(2):
            r = self.run_script(env_extra=self.env())
            self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.flutter_calls()
        self.assertEqual(calls.count('marker_at_apk=0'), 2, calls)
        self.assertNotIn('marker_at_apk=1', calls)
        self.assertTrue(os.path.exists(self.marker_path()), 'the build itself writes its marker')

    def test_with_aab_neither_build_meets_a_marker(self):
        self.commit()
        os.makedirs(os.path.dirname(self.marker_path()))
        open(self.marker_path(), 'w').write('0123456789abcdef0123456789abcdef')
        r = self.run_script('--with-aab', env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.flutter_calls()
        self.assertIn('marker_at_aab=0', calls)
        self.assertIn('marker_at_apk=0', calls)
        self.assertNotIn('marker_at_aab=1', calls)
        self.assertNotIn('marker_at_apk=1', calls)

    def test_apks_with_core_are_delivered(self):
        self.commit()
        r = self.run_script(env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('OK ', r.stderr)
        d = os.path.join(self.store, 'android-release-latest')
        self.assertTrue(os.path.isfile(os.path.join(d, 'app-x86_64-release.apk')))

    def base_txt(self, name='android-release-latest'):
        return open(os.path.join(self.store, name, 'BASE.txt')).read()

    def test_base_txt_contents_debug_signing(self):
        self.commit()
        full = self.git('rev-parse', 'HEAD')
        r = self.run_script('--with-aab', env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        base = self.base_txt()
        self.assertIn('commit: ' + full, base)
        self.assertIn('flutter build appbundle --release', base)
        self.assertIn('flutter build apk --release --split-per-abi', base)
        self.assertIn('signing: DEBUG key', base)
        d = os.path.join(self.store, 'android-release-latest')
        files = sorted(f for f in os.listdir(d) if f != 'BASE.txt')
        self.assertEqual(files, ['app-arm64-v8a-release.apk', 'app-armeabi-v7a-release.apk',
                                 'app-release.aab', 'app-x86_64-release.apk'])
        for f in files:
            digest = hashlib.sha256(open(os.path.join(d, f), 'rb').read()).hexdigest()
            self.assertIn('artifact: %s bytes=' % f, base)
            self.assertIn('sha256=' + digest, base)

    def test_base_txt_release_signing_never_prints_key_contents(self):
        self.commit()
        os.makedirs(os.path.join(self.root, 'android'))
        open(os.path.join(self.root, 'android', 'key.properties'), 'w').write(
            'storePassword=TOPSECRETVALUE\n')
        r = self.run_script(env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        base = self.base_txt()
        self.assertIn('signing: release key', base)
        self.assertNotIn('DEBUG', base)
        self.assertNotIn('TOPSECRETVALUE', base + r.stderr)

    # shared properties, release flavour ------------------------------------
    def test_a_store_keeps_latest_candidate_and_capture_entries(self):
        short = self.commit()
        self.seed_store(self.store)
        os.makedirs(os.path.join(self.store, 'android-latest'))
        r = self.run_script('--with-aab', env_extra=self.env(BARECHAT_CANDIDATE_SHA=short))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.android_entries(), sorted([
            'android-latest', 'android-release-latest',
            'android-%s-release' % short]))
        self.assertTrue(os.path.isfile(os.path.join(self.store, 'README')))
        self.assertTrue(os.path.isdir(os.path.join(self.store, 'linux-keepme')))
        a = os.stat(os.path.join(self.store, 'android-release-latest', 'app-release.aab'))
        b = os.stat(os.path.join(self.store, 'android-%s-release' % short,
                                 'app-release.aab'))
        self.assertEqual(a.st_ino, b.st_ino)

    def test_a_store_does_not_grow_over_repeated_builds(self):
        for i in range(3):
            short = self.commit('c%d' % i)
            r = self.run_script(env_extra=self.env(BARECHAT_CANDIDATE_SHA=short))
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(len(self.android_entries()), 2, self.android_entries())

    def test_b_worktree_refused(self):
        wt, script = self.make_worktree()
        r = self.run_script(script=script, cwd=wt)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('здесь worktree задачи', r.stderr)
        self.assertEqual(self.flutter_calls(), '')

    def test_b_worktree_with_marker_builds(self):
        wt, script = self.make_worktree()
        open(os.path.join(wt, '.barechat-build-tree'), 'w').close()
        r = self.run_script(script=script, cwd=wt, env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('build apk', self.flutter_calls())

    def test_c_low_space_stops(self):
        self.commit()
        r = self.run_script(env_extra={'FAKE_DF_KB': str(3 * 1048576)})
        self.assertEqual(r.returncode, 4, r.stderr)
        self.assertIn('only 3 GB free', r.stderr)
        self.assertEqual(self.flutter_calls(), '')

    def test_d_prunes_foreign_rust_target_and_duplicate_apks(self):
        self.commit()
        rb = os.path.join(self.root, 'build', 'rust_builder', 'build')
        for t in ('i686-linux-android', 'aarch64-linux-android'):
            os.makedirs(os.path.join(rb, t))
        r = self.run_script(env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(os.path.join(rb, 'i686-linux-android')))
        self.assertTrue(os.path.isdir(os.path.join(rb, 'aarch64-linux-android')))
        out = os.path.join(self.root, 'build', 'app', 'outputs')
        self.assertFalse(os.path.exists(
            os.path.join(out, 'apk', 'release', 'app-arm64-v8a-release.apk')))
        self.assertTrue(os.path.isfile(
            os.path.join(out, 'flutter-apk', 'app-arm64-v8a-release.apk')))

    def test_heavy_steps_under_nice_ionice(self):
        self.commit()
        r = self.run_script('--with-aab', env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        prio = open(self.prio).read().splitlines()
        wrapped = [l for l in prio if l.startswith('nice -n 19 ionice -c3 flutter build')]
        self.assertEqual(len(wrapped), 2, prio)


if __name__ == '__main__':
    unittest.main()
