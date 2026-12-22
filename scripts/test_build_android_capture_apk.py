#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fixture tests for the Android build recipes' shared behaviour.

The recipes (build-android-capture-apk.sh, build-android-release.sh) are run
for real, copied into a temporary git tree, with fake `flutter`, `df`, `nice`
and `ionice` first on PATH. Nothing is ever built. The properties:

hook-cache guard
* a hook record whose file is gone is deleted, a healthy one stays;
* removing an empty install dir also removes the record that pointed into it;
* --guard-only touches nothing healthy, never calls flutter (no pub get) and
  needs neither FLUTTER_ROOT nor ANDROID_HOME, and works in a task worktree;
* the full build path keeps healthy staging and drops only corrupt staging with its records;
* a CMake cache whose source dir vanished or that was configured elsewhere is dropped.

build-output retention
* store: after delivery only android-latest (and android-release-latest) and
  the candidate named by BARECHAT_CANDIDATE_SHA remain among android-*; the
  rest is deleted and reported, non-android entries are never touched; the
  candidate shares bytes with latest (hardlinks); repeated builds on new
  commits do not grow the store; the remote gets the same rule;
* a task worktree is refused unless BARECHAT_ALLOW_WORKTREE_BUILD=1;
* too little free space (BARECHAT_MIN_FREE_GB, default 25) stops the build;
* build/ pruning: non-release rust targets and duplicate apks go;
* heavy steps run under `nice -n 19 ionice -c3`.

Run: python3 scripts/test_build_android_capture_apk.py
"""
import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(SCRIPTS, 'build-android-capture-apk.sh')

# The fake behaves like real Flutter in the one respect that cost a tag run on
# 12.12 (29de3697): a build that finds .last_build_id in the output directory
# loses the Dart snapshot (libapp.so) it has just written, because the tree was
# reached under another spelling of its path (marker_at_*=1 in the call log
# says the marker was there); every build leaves its own marker behind.
FAKE_FLUTTER = r'''#!/bin/sh
echo "$@" >> "$FAKE_CALLS"
H=.dart_tool/hooks_runner/shared/webcrypto/build/poison
M=build/app/intermediates/flutter/release/.last_build_id
case "$*" in
  *"build apk --debug"*)
    mkdir -p build/app/outputs/apk/debug build/app/outputs/flutter-apk
    echo "debug-$BARECHAT_BUILD_ID" > build/app/outputs/apk/debug/app-debug.apk
    cp build/app/outputs/apk/debug/app-debug.apk build/app/outputs/flutter-apk/app-debug.apk ;;
  *"build appbundle"*)
    if [ -e "$M" ]; then echo "marker_at_aab=1" >> "$FAKE_CALLS"; else echo "marker_at_aab=0" >> "$FAKE_CALLS"; fi
    mkdir -p build/app/outputs/bundle/release "$(dirname "$M")"
    echo "aab-$BARECHAT_BUILD_ID" > build/app/outputs/bundle/release/app-release.aab
    echo "fake-build-id-aab" > "$M"
    mkdir -p "$H/install" ;;
  *"build apk --release"*)
    if [ -d "$H" ]; then echo "staging_at_apk=1" >> "$FAKE_CALLS"; else echo "staging_at_apk=0" >> "$FAKE_CALLS"; fi
    no_snapshot="${FAKE_NO_APP:-}"
    if [ -e "$M" ]; then echo "marker_at_apk=1" >> "$FAKE_CALLS"; no_snapshot=1; else echo "marker_at_apk=0" >> "$FAKE_CALLS"; fi
    mkdir -p build/app/outputs/apk/release build/app/outputs/flutter-apk "$(dirname "$M")"
    for abi in arm64-v8a x86_64; do
      python3 -c 'import sys,zipfile
z=zipfile.ZipFile(sys.argv[1],"w"); z.writestr("id.txt",sys.argv[2])
if not sys.argv[4]: z.writestr("lib/%s/libbarechat_core.so"%sys.argv[3],"core")
if not sys.argv[5]: z.writestr("lib/%s/libapp.so"%sys.argv[3],"snapshot")' \
        build/app/outputs/apk/release/app-$abi-release.apk "rel-$abi-$BARECHAT_BUILD_ID" "$abi" "${FAKE_NO_CORE:-}" "$no_snapshot"
      cp build/app/outputs/apk/release/app-$abi-release.apk build/app/outputs/flutter-apk/
    done
    echo "fake-build-id-apk" > "$M" ;;
esac
exit 0
'''

FAKE_DF = r'''#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "fake 999999999 1 ${FAKE_DF_KB:-104857600} 1% /"
'''

FAKE_PRIO = r'''#!/bin/sh
echo "%s $*" >> "$FAKE_PRIO_LOG"
shift %d
exec "$@"
'''

FAKE_16KB = r'''#!/usr/bin/env python3
import os, sys
with open(os.environ['FAKE_CALLS'], 'a') as fh:
    fh.write('check_16kb_alignment ran\n')
print(os.environ.get('FAKE_16KB_SAY', 'check_16kb_alignment: OK'))
sys.exit(int(os.environ.get('FAKE_16KB_RC', '0')))
'''


def write_exec(path, text):
    with open(path, 'w') as fh:
        fh.write(text)
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)


class TreeCase(unittest.TestCase):
    """A temporary git tree holding a copy of the recipes, plus fakes."""
    script_name = 'build-android-capture-apk.sh'

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        base = os.path.realpath(self._tmp.name)
        self.base = base
        self.root = os.path.join(base, 'tree')
        self.store = os.path.join(base, 'store')
        self.remote = os.path.join(base, 'remote')
        os.makedirs(os.path.join(self.root, 'scripts'))
        self.install_scripts(self.root)
        self.script = os.path.join(self.root, 'scripts', self.script_name)
        self.hooks = os.path.join(self.root, '.dart_tool', 'hooks_runner')
        self.bin = os.path.join(base, 'fakebin')      # fake flutter
        self.util = os.path.join(base, 'fakeutil')    # fake df/nice/ionice
        os.makedirs(self.bin)
        os.makedirs(self.util)
        self.calls = os.path.join(base, 'flutter-calls.txt')
        self.prio = os.path.join(base, 'prio.txt')
        write_exec(os.path.join(self.bin, 'flutter'), FAKE_FLUTTER)
        write_exec(os.path.join(self.util, 'df'), FAKE_DF)
        write_exec(os.path.join(self.util, 'nice'), FAKE_PRIO % ('nice', 2))
        write_exec(os.path.join(self.util, 'ionice'), FAKE_PRIO % ('ionice', 1))
        self.git('init', '-q')

    def install_scripts(self, tree):
        for name in ('build-android-capture-apk.sh', 'build-android-release.sh'):
            src = os.path.join(SCRIPTS, name)
            if os.path.exists(src):
                shutil.copy(src, os.path.join(tree, 'scripts'))
        shutil.copy(os.path.join(SCRIPTS, 'check_apk_core.py'),
                    os.path.join(tree, 'scripts'))
        shutil.copytree(os.path.join(SCRIPTS, 'lib'),
                        os.path.join(tree, 'scripts', 'lib'))
        write_exec(os.path.join(tree, 'scripts', 'check_16kb_alignment.py'),
                   FAKE_16KB)

    def tearDown(self):
        self._tmp.cleanup()

    def git(self, *args, cwd=None):
        return subprocess.run(
            ['git', '-c', 'user.name=t', '-c', 'user.email=t@t', *args],
            cwd=cwd or self.root, check=True, capture_output=True,
            text=True).stdout.strip()

    def commit(self, msg='x'):
        self.git('commit', '-q', '--allow-empty', '-m', msg)
        return self.git('rev-parse', '--short', 'HEAD')

    def run_script(self, *args, env_extra=None, bare=False, script=None,
                   cwd=None):
        env = {'PATH': self.util + ':' + os.environ['PATH'], 'HOME': self.root,
               'FAKE_CALLS': self.calls, 'FAKE_PRIO_LOG': self.prio}
        if not bare:
            env.update(FLUTTER_ROOT=self.bin, ANDROID_HOME=self.root)
        env.setdefault('BARECHAT_BUNDLE_STORE', self.store)
        env.update(env_extra or {})
        # Output goes to files, not pipes: the capture script's heartbeat
        # subshell leaves a `sleep 60` that inherits a pipe and would stall
        # the read.
        out = os.path.join(self.base, 'out.txt')
        err = os.path.join(self.base, 'err.txt')
        with open(out, 'w') as fo, open(err, 'w') as fe:
            p = subprocess.run(['bash', script or self.script, *args], env=env,
                               stdout=fo, stderr=fe, cwd=cwd or self.root)
        with open(err) as fe:
            p.stderr = fe.read()
        return p

    def flutter_calls(self):
        return open(self.calls).read() if os.path.exists(self.calls) else ''

    def android_entries(self, d=None):
        d = d or self.store
        return sorted(e for e in os.listdir(d) if e.startswith('android-'))

    def seed_store(self, d):
        for n in ('android-aaa1111', 'android-bbb2222-release',
                  'android-oldlatest'):
            os.makedirs(os.path.join(d, n))
            open(os.path.join(d, n, 'f'), 'w').write(n)
        os.makedirs(os.path.join(d, 'linux-keepme'))
        open(os.path.join(d, 'linux-keepme', 'f'), 'w').write('x')
        open(os.path.join(d, 'README'), 'w').write('x')

    def make_worktree(self):
        self.commit()
        wt = os.path.join(self.base, 'wt')
        self.git('worktree', 'add', '-q', '-b', 'task/x', wt)
        os.makedirs(os.path.join(wt, 'scripts'))
        self.install_scripts(wt)
        return wt, os.path.join(wt, 'scripts', self.script_name)


class GuardTest(TreeCase):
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

    def test_guard_only_drops_dangling_record_keeps_healthy(self):
        gone = self.record('dead', os.path.join(self.root, 'no', 'libwebcrypto.so'))
        live_so = self.staging('live')
        live = self.record('live', live_so)
        r = self.run_script('--guard-only', bare=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(gone), r.stderr)
        self.assertTrue(os.path.isdir(live), r.stderr)
        self.assertTrue(os.path.exists(live_so))

    def test_guard_only_leaves_healthy_staging_and_runs_no_flutter(self):
        so = self.staging('h1')
        rec = self.record('h1', so)
        r = self.run_script('--guard-only', bare=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(os.path.exists(so))
        self.assertTrue(os.path.isdir(rec))
        self.assertEqual(self.flutter_calls(), '')

    def test_empty_install_dir_is_dropped_with_its_record(self):
        so = self.staging('bad', with_so=False)
        rec = self.record('bad', so)
        r = self.run_script('--guard-only', bare=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(os.path.dirname(os.path.dirname(so))))
        self.assertFalse(os.path.exists(rec), r.stderr)

    def test_unparseable_record_is_dropped(self):
        d = os.path.join(self.hooks, 'webcrypto', 'junk')
        os.makedirs(d)
        open(os.path.join(d, 'output.json'), 'w').write('{not json')
        self.assertEqual(self.run_script('--guard-only', bare=True).returncode, 0)
        self.assertFalse(os.path.exists(d))

    def cache(self, h, home, cachedir=None):
        d = os.path.join(self.hooks, 'shared', 'webcrypto', 'build', h)
        os.makedirs(os.path.join(d, 'install'), exist_ok=True)
        open(os.path.join(d, 'install', 'libwebcrypto.so'), 'w').write('so')
        with open(os.path.join(d, 'CMakeCache.txt'), 'w') as fh:
            fh.write('CMAKE_CACHEFILE_DIR:INTERNAL=%s\n' % (cachedir or d))
            fh.write('CMAKE_HOME_DIRECTORY:INTERNAL=%s\n' % home)
        return d

    def test_matching_cmake_cache_is_kept(self):
        src = os.path.join(self.base, 'pubsrc')
        os.makedirs(src)
        d = self.cache('ok', src)
        r = self.run_script('--guard-only', bare=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(os.path.isdir(d), r.stderr)

    def test_cmake_cache_with_vanished_source_is_dropped(self):
        d = self.cache('nosrc', os.path.join(self.base, 'gone'))
        r = self.run_script('--guard-only', bare=True)
        self.assertFalse(os.path.exists(d), r.stderr)
        self.assertIn('source directory', r.stderr)

    def test_cmake_cache_configured_elsewhere_is_dropped(self):
        src = os.path.join(self.base, 'pubsrc')
        os.makedirs(src)
        d = self.cache('moved', src, cachedir='/elsewhere/build/moved')
        r = self.run_script('--guard-only', bare=True)
        self.assertFalse(os.path.exists(d), r.stderr)
        self.assertIn('configured in', r.stderr)

    def test_full_build_keeps_healthy_staging_and_drops_corrupt_one(self):
        self.commit()
        so = self.staging('h1')
        rec = self.record('h1', so)
        bad_so = self.staging('bad', with_so=False)
        bad_rec = self.record('bad', bad_so)
        r = self.run_script(env_extra={'BARECHAT_BUILD_ID': 'test'})
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.flutter_calls()
        self.assertIn('pub get', calls)
        self.assertIn('build apk', calls)
        self.assertTrue(os.path.exists(so), 'healthy staging must survive a build')
        self.assertTrue(os.path.isdir(rec), r.stderr)
        self.assertFalse(os.path.exists(bad_so))
        self.assertFalse(os.path.exists(bad_rec), r.stderr)

    def test_flutter_build_markers_of_every_mode_are_dropped_before_the_build(self):
        # Flutter deletes the last build's outputs by path string when it meets another
        # build id (12.12, 29de3697: the release snapshot); the debug build is exposed too
        self.commit()
        marks = []
        for mode in ('debug', 'release'):
            d = os.path.join(self.root, 'build', 'app', 'intermediates', 'flutter', mode)
            os.makedirs(d)
            m = os.path.join(d, '.last_build_id')
            open(m, 'w').write('0123456789abcdef0123456789abcdef')
            marks.append(m)
        keep = os.path.join(self.root, 'build', 'app', 'intermediates', 'flutter', 'release', 'app.so')
        open(keep, 'w').write('x')
        r = self.run_script(env_extra={'BARECHAT_BUILD_ID': 'test'})
        self.assertEqual(r.returncode, 0, r.stderr)
        for m in marks:
            self.assertFalse(os.path.exists(m), m)
        self.assertTrue(os.path.exists(keep), 'only the marker goes, never an output')
        self.assertIn('2 Flutter build-id marker(s) dropped before the build', r.stderr)

    def test_stage_journal_has_one_line_per_stage(self):
        self.commit()
        r = self.run_script(env_extra={'BARECHAT_BUILD_ID': 'test'})
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = open(os.path.join(self.root, '.buildlogs',
                                  'android-stages.log')).read().splitlines()
        names = [l.split()[0] for l in lines]
        self.assertEqual(names, ['stage=pub_get', 'stage=core_prepare',
                                 'stage=apk_debug_capture', 'stage=deliver'])
        for l in lines:
            self.assertRegex(l, r'^stage=\w+ started_at=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ duration_s=\d+$')


class RetentionTest(TreeCase):
    def env(self, **kw):
        e = {'BARECHAT_BUNDLE_STORE': self.store}
        e.update(kw)
        return e

    # (a) store retention ---------------------------------------------------
    def test_a_only_latest_remains_without_candidate_and_it_says_so(self):
        short = self.commit()
        self.seed_store(self.store)
        r = self.run_script(env_extra=self.env())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.android_entries(),
                         ['android-%s-capture' % short, 'android-latest'])
        for n in ('android-aaa1111', 'android-bbb2222-release',
                  'android-oldlatest'):
            self.assertIn('deleting ' + os.path.join(self.store, n), r.stderr)
        self.assertIn('BARECHAT_CANDIDATE_SHA not set', r.stderr)
        # foreign entries are never touched
        self.assertEqual(open(os.path.join(self.store, 'linux-keepme', 'f')).read(), 'x')
        self.assertTrue(os.path.isfile(os.path.join(self.store, 'README')))
        self.assertTrue(os.path.isfile(
            os.path.join(self.store, 'android-latest', 'app-debug.apk')))

    def test_a_candidate_kept_and_shares_bytes_with_latest(self):
        short = self.commit()
        self.seed_store(self.store)
        r = self.run_script(env_extra=self.env(BARECHAT_CANDIDATE_SHA=short))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.android_entries(),
                         ['android-' + short, 'android-%s-capture' % short,
                          'android-latest'])
        a = os.stat(os.path.join(self.store, 'android-latest', 'app-debug.apk'))
        b = os.stat(os.path.join(self.store, 'android-' + short, 'app-debug.apk'))
        self.assertEqual(a.st_ino, b.st_ino, 'candidate duplicates the bytes')

    def test_a_other_recipe_latest_and_candidate_survive(self):
        short = self.commit()
        for n in ('android-release-latest', 'android-%s-release' % short):
            os.makedirs(os.path.join(self.store, n))
        r = self.run_script(env_extra=self.env(BARECHAT_CANDIDATE_SHA=short))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.android_entries(), sorted([
            'android-latest', 'android-' + short, 'android-%s-capture' % short,
            'android-release-latest', 'android-%s-release' % short]))

    def test_a_kept_name_survives_a_keep_list_larger_than_a_pipe(self):
        """The retention must not depend on who of two piped processes ends
        first: with a keep list longer than the pipe buffer the writer is
        still writing when the match on the first name is already found."""
        os.makedirs(os.path.join(self.store, 'android-latest'))
        lib = os.path.join(SCRIPTS, 'lib', 'android_build_common.sh')
        r = subprocess.run(
            ['bash', '-c', 'set -euo pipefail; LOG_TAG=t; . "$1"; '
             'BARECHAT_CANDIDATE_SHA="$(head -c 100000 /dev/zero | tr "\\0" a)"; '
             'prune_store "$2" >/dev/null 2>&1', '_', lib, self.store],
            cwd=self.root, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        self.assertEqual(self.android_entries(), ['android-latest'])

    def test_a_store_does_not_grow_over_repeated_builds(self):
        sizes = []
        for i in range(3):
            short = self.commit('c%d' % i)
            r = self.run_script(env_extra=self.env(
                BARECHAT_CANDIDATE_SHA=short, BARECHAT_BUILD_ID='id%d' % i))
            self.assertEqual(r.returncode, 0, r.stderr)
            sizes.append(len(self.android_entries()))
            self.assertLessEqual(sizes[-1], 3, self.android_entries())
        self.assertEqual(sizes, [3, 3, 3])
        # latest holds the newest build, not the first
        self.assertEqual(
            open(os.path.join(self.store, 'android-latest', 'app-debug.apk')).read(),
            'debug-id2\n')

    def test_a_remote_gets_the_same_rule_and_foreign_stays(self):
        short = self.commit()
        self.seed_store(self.remote)
        r = self.run_script(env_extra=self.env(
            BARECHAT_CANDIDATE_SHA=short, BARECHAT_BUNDLE_REMOTE=self.remote))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.android_entries(self.remote),
                         ['android-' + short, 'android-%s-capture' % short,
                          'android-latest'])
        self.assertTrue(os.path.isfile(
            os.path.join(self.remote, 'linux-keepme', 'f')))
        self.assertTrue(os.path.isfile(os.path.join(self.remote, 'README')))

    # delivery of the capture directory ------------------------------------
    def test_unset_store_refuses_before_any_build(self):
        self.commit()
        p = self.run_script(env_extra={'BARECHAT_BUNDLE_STORE': ''})
        self.assertNotEqual(p.returncode, 0, p.stderr)
        self.assertIn('BARECHAT_BUNDLE_STORE is not set', p.stderr)
        self.assertEqual(self.flutter_calls(), '')
        self.assertFalse(os.path.exists(self.store))

    def test_delivers_named_capture_dir_with_base_txt(self):
        short = self.commit()
        r = self.run_script(env_extra=self.env(BARECHAT_BUILD_ID='bid'))
        self.assertEqual(r.returncode, 0, r.stderr)
        d = os.path.join(self.store, 'android-%s-capture' % short)
        self.assertTrue(os.path.isfile(os.path.join(d, 'app-debug.apk')))
        base = open(os.path.join(d, 'BASE.txt')).read()
        self.assertIn('commit: ' + self.git('rev-parse', 'HEAD'), base)
        self.assertIn('flutter build apk --debug -Pbarechat.screenCapture=true', base)
        self.assertIn('FLAG_SECURE removed', base)
        import hashlib
        h = hashlib.sha256(open(os.path.join(d, 'app-debug.apk'), 'rb').read()).hexdigest()
        self.assertIn('sha256: ' + h, base)

    # (b) worktree refusal --------------------------------------------------
    def test_b_worktree_is_refused_with_message(self):
        wt, script = self.make_worktree()
        r = self.run_script(script=script, cwd=wt)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('собирать только в основном дереве платформы; здесь worktree задачи',
                      r.stderr)
        self.assertEqual(self.flutter_calls(), '')

    def test_b_worktree_allowed_with_explicit_flag(self):
        wt, script = self.make_worktree()
        r = self.run_script(script=script, cwd=wt,
                            env_extra={'BARECHAT_ALLOW_WORKTREE_BUILD': '1'})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('build apk', self.flutter_calls())

    def test_b_worktree_with_marker_builds(self):
        wt, script = self.make_worktree()
        open(os.path.join(wt, '.barechat-build-tree'), 'w').close()
        r = self.run_script(script=script, cwd=wt)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('build apk', self.flutter_calls())

    def test_b_refusal_says_how_to_mark_the_build_tree(self):
        wt, script = self.make_worktree()
        r = self.run_script(script=script, cwd=wt)
        self.assertEqual(r.returncode, 3, r.stderr)
        self.assertIn('touch %s/.barechat-build-tree' % wt, r.stderr)

    def test_b_marker_in_another_tree_does_not_unlock_this_one(self):
        wt, script = self.make_worktree()
        open(os.path.join(self.root, '.barechat-build-tree'), 'w').close()
        r = self.run_script(script=script, cwd=wt)
        self.assertEqual(r.returncode, 3, r.stderr)

    def test_b_main_checkout_builds_without_marker(self):
        self.commit()
        self.assertFalse(os.path.exists(os.path.join(self.root, '.barechat-build-tree')))
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_b_guard_only_works_in_worktree_and_main_tree_builds(self):
        wt, script = self.make_worktree()
        r = self.run_script('--guard-only', bare=True, script=script, cwd=wt)
        self.assertEqual(r.returncode, 0, r.stderr)
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)

    # (c) free space --------------------------------------------------------
    def test_c_low_space_stops_with_numbers(self):
        self.commit()
        r = self.run_script(env_extra={'FAKE_DF_KB': str(10 * 1048576)})
        self.assertEqual(r.returncode, 4, r.stderr)
        self.assertIn('only 10 GB free', r.stderr)
        self.assertIn('at least 25 GB', r.stderr)
        self.assertEqual(self.flutter_calls(), '')

    def test_c_threshold_is_a_parameter(self):
        self.commit()
        ok = self.run_script(env_extra={'FAKE_DF_KB': str(10 * 1048576),
                                        'BARECHAT_MIN_FREE_GB': '5'})
        self.assertEqual(ok.returncode, 0, ok.stderr)
        bad = self.run_script(env_extra={'FAKE_DF_KB': str(30 * 1048576),
                                         'BARECHAT_MIN_FREE_GB': '40'})
        self.assertEqual(bad.returncode, 4, bad.stderr)
        self.assertIn('at least 40 GB', bad.stderr)

    # (d) build/ pruning ----------------------------------------------------
    def test_d_prunes_foreign_targets_and_duplicate_apks(self):
        self.commit()
        rb = os.path.join(self.root, 'build', 'rust_builder', 'build')
        for t in ('i686-linux-android', 'aarch64-linux-android',
                  'armv7-linux-androideabi', 'x86_64-linux-android',
                  'debug', 'cargokit'):
            os.makedirs(os.path.join(rb, t))
            open(os.path.join(rb, t, 'f'), 'w').write('x' * 2048)
        rel = os.path.join(self.root, 'build', 'app', 'outputs', 'apk', 'release')
        os.makedirs(rel)
        open(os.path.join(rel, 'app-arm64-v8a-release.apk'), 'w').write('r')
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(os.path.join(rb, 'i686-linux-android')))
        for t in ('aarch64-linux-android', 'armv7-linux-androideabi',
                  'x86_64-linux-android', 'debug', 'cargokit'):
            self.assertTrue(os.path.isdir(os.path.join(rb, t)), t)
        out = os.path.join(self.root, 'build', 'app', 'outputs')
        self.assertFalse(os.path.exists(os.path.join(out, 'apk', 'debug', 'app-debug.apk')))
        self.assertTrue(os.path.isfile(os.path.join(out, 'flutter-apk', 'app-debug.apk')))
        # the other variant's outputs are deliberately left alone
        self.assertTrue(os.path.isfile(os.path.join(rel, 'app-arm64-v8a-release.apk')))
        self.assertIn('removed non-release rust target', r.stderr)
        self.assertIn('i686-linux-android', r.stderr)
        self.assertIn('removed duplicate', r.stderr)

    # (e) heavy steps -------------------------------------------------------
    def test_heavy_steps_run_under_nice_and_ionice(self):
        self.commit()
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        prio = open(self.prio).read()
        self.assertIn('nice -n 19 ionice -c3 flutter build apk --debug', prio)
        builds = [l for l in self.flutter_calls().splitlines()
                  if l.startswith('build ')]
        wrapped = [l for l in prio.splitlines()
                   if l.startswith('nice -n 19 ionice -c3 flutter build')]
        self.assertGreaterEqual(len(builds), 1)
        self.assertEqual(len(builds), len(wrapped))


if __name__ == '__main__':
    unittest.main()
