#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scripts/check_gen.py fails when rust_sdk_backend.dart differs from what
gen_ffi.py makes of ffi_spec.yaml, and passes when they agree.

Each test runs check_gen.py inside a private copy of the files the generator
reads, so the real tree is never touched. The failing cases are the
falsification of the checker: a broken type mapping, a hand edit of the
generated file and a spec change that was not regenerated.
"""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _copy_tree():
    d = tempfile.mkdtemp()
    shutil.copytree(os.path.join(ROOT, 'scripts'), os.path.join(d, 'scripts'),
                    ignore=shutil.ignore_patterns('__pycache__'))
    shutil.copy(os.path.join(ROOT, 'ffi_spec.yaml'), d)
    shutil.copytree(os.path.join(ROOT, 'lib/barechat/domain'),
                    os.path.join(d, 'lib/barechat/domain'))
    os.makedirs(os.path.join(d, 'lib/barechat/backend'))
    shutil.copy(os.path.join(ROOT, 'lib/barechat/backend/rust_sdk_backend.dart'),
                os.path.join(d, 'lib/barechat/backend'))
    os.makedirs(os.path.join(d, 'native/barechat_core/src'))
    for n in os.listdir(os.path.join(ROOT, 'native/barechat_core/src')):
        if n.endswith('.rs'):
            shutil.copy(os.path.join(ROOT, 'native/barechat_core/src', n),
                        os.path.join(d, 'native/barechat_core/src'))
    return d


def _run(d):
    return subprocess.run([sys.executable, os.path.join(d, 'scripts/check_gen.py')],
                          capture_output=True, text=True, cwd=d)


def _edit(path, old, new):
    with open(path, encoding='utf-8') as f:
        s = f.read()
    assert old in s, old
    with open(path, 'w', encoding='utf-8') as f:
        f.write(s.replace(old, new, 1))


class CheckGen(unittest.TestCase):
    def setUp(self):
        self.d = _copy_tree()
        self.addCleanup(shutil.rmtree, self.d, True)

    def test_clean_tree_passes(self):
        r = _run(self.d)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn('OK: generated backend and error-kind enum match', r.stdout)

    def test_broken_type_mapping_fails(self):
        _edit(os.path.join(self.d, 'scripts/gen_ffi.py'),
              ", 'f64': 'Double', ", ", ")
        r = _run(self.d)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('codegen failed', r.stdout)
        self.assertIn("KeyError: 'f64'", r.stdout)

    def test_hand_edited_generated_file_fails(self):
        _edit(os.path.join(self.d, 'lib/barechat/backend/rust_sdk_backend.dart'),
              'class RustSdkBackend', '// hand edit\nclass RustSdkBackend')
        r = _run(self.d)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('DRIFT', r.stdout)

    def test_spec_changed_without_regenerating_fails(self):
        _edit(os.path.join(self.d, 'ffi_spec.yaml'),
              '  - name: barechat_invite_story_viewer\n',
              '  - name: barechat_zz_new_fn\n    params: [{name: handle, type: pointer}]\n'
              '    ret: i32\n  - name: barechat_invite_story_viewer\n')
        r = _run(self.d)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('DRIFT', r.stdout)

    def test_room_key_in_spec_not_emitted_by_core_fails(self):
        _edit(os.path.join(self.d, 'ffi_spec.yaml'),
              '  - prev_batch\n', '  - prev_batch\n  - zz_never_emitted\n')
        r = _run(self.d)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('zz_never_emitted', r.stdout)

    def test_literal_room_key_in_from_json_fails(self):
        _edit(os.path.join(self.d, 'lib/barechat/domain/models.dart'),
              'json[RoomJsonKeys.name]', "json['name']")
        r = _run(self.d)
        self.assertNotEqual(r.returncode, 0)

    def test_stale_room_keys_file_fails(self):
        _edit(os.path.join(self.d, 'lib/barechat/domain/room_json_keys.dart'),
              "static const id = 'id';", "static const id = 'idx';")
        r = _run(self.d)
        self.assertNotEqual(r.returncode, 0)


if __name__ == '__main__':
    unittest.main()
