#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests of scripts/ffi_snapshot.py. Run: python3 -m pytest scripts/test_ffi_snapshot.py"""
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SNAP = os.path.join(HERE, "ffi_snapshot.py")

# START_TEST_FFI_SNAPSHOT
# purpose: The snapshot check is green on an untouched tree, red on a changed signature,
#   a removed symbol or an added symbol, and green again after regeneration; moving a
#   symbol to another file is invisible.
# END_TEST_FFI_SNAPSHOT

LIB = '''
#[unsafe(no_mangle)]
pub extern "C" fn barechat_a(h: *mut X, s: *const c_char) -> *mut c_char {
    1
}

/// doc
#[no_mangle]
pub extern "C" fn barechat_b(
    h: *mut X,
    n: i32,
) -> i32 {
    2
}

// #[no_mangle] in a comment is ignored
fn helper() {}
'''


def run(src, out, *extra):
    return subprocess.run([sys.executable, SNAP, "--src", src, "--out", out, "--spec", "", *extra],
                          capture_output=True, text=True)


class T(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.src = os.path.join(self.d.name, "src")
        os.mkdir(self.src)
        self.lib = os.path.join(self.src, "lib.rs")
        self.out = os.path.join(self.d.name, "snap.txt")
        self.write(LIB)
        self.assertEqual(run(self.src, self.out).returncode, 0)

    def tearDown(self):
        self.d.cleanup()

    def write(self, text, name="lib.rs"):
        with open(os.path.join(self.src, name), "w") as f:
            f.write(text)

    def check(self):
        return run(self.src, self.out, "--check")

    def test_snapshot_content(self):
        s = open(self.out).read()
        self.assertIn('pub extern "C" fn barechat_b(h: *mut X, n: i32) -> i32', s)
        self.assertIn("[rust] 2", s)

    def test_green_untouched(self):
        r = self.check()
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("ffi-snapshot: OK (rust 2", r.stdout)

    def test_red_signature_change_then_green_after_regen(self):
        self.write(LIB.replace("n: i32,", "n: i64,"))
        r = self.check()
        self.assertEqual(r.returncode, 1)
        self.assertIn("ffi-snapshot: FAIL", r.stdout)
        self.assertEqual(run(self.src, self.out).returncode, 0)
        self.assertEqual(self.check().returncode, 0)

    def test_red_removed_symbol(self):
        self.write(LIB.replace("barechat_a(", "barechat_a_internal(").replace("#[unsafe(no_mangle)]", ""))
        self.assertEqual(self.check().returncode, 1)

    def test_red_added_symbol(self):
        self.write(LIB + '\n#[no_mangle]\npub extern "C" fn barechat_c() {}\n')
        self.assertEqual(self.check().returncode, 1)

    def test_move_to_other_file_is_invisible(self):
        a, b = LIB.split("/// doc")
        self.write(a)
        self.write("/// doc" + b, "rooms.rs")
        r = self.check()
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_dart_spec_change_is_red(self):
        spec = os.path.join(self.d.name, "spec.yaml")
        open(spec, "w").write("functions:\n  - name: f\n    params:\n      - {name: h, type: pointer}\n    ret: string\n")
        subprocess.run([sys.executable, SNAP, "--src", self.src, "--out", self.out, "--spec", spec], check=True)
        chk = lambda: subprocess.run([sys.executable, SNAP, "--src", self.src, "--out", self.out, "--spec", spec, "--check"],
                                     capture_output=True, text=True)
        self.assertEqual(chk().returncode, 0)
        open(spec, "w").write("functions:\n  - name: f\n    params:\n      - {name: h, type: string}\n    ret: string\n")
        self.assertEqual(chk().returncode, 1)


if __name__ == "__main__":
    unittest.main()
