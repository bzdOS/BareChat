#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fixture tests for check_16kb_alignment.py's handling of split-per-abi APKs.

`flutter build apk --release --split-per-abi` writes app-armeabi-v7a-release.apk
holding only 32-bit libraries. That file is legitimately outside the 16 KB
rule and must be skipped explicitly, while everything that merely resembles
it must still be an error:

* the skip happens (positive) and the other artifacts are still measured;
* a universal APK, an AAB, a 64-bit-named split, or a 32-bit-named APK that
  also carries a 64-bit directory with no usable .so is NOT skipped;
* a misaligned 64-bit .so next to a skipped split is still a failure;
* a set made only of skipped splits is an error, not a vacuous pass.

The ELF files are minimal hand-built ELF64 images with one LOAD header, read
by the real `readelf` the checker uses.

Run: python3 scripts/test_check_16kb_alignment.py
"""
import contextlib
import io
import os
import struct
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_16kb_alignment as chk  # noqa: E402


def elf(align: int) -> bytes:
    ehdr = (b'\x7fELF' + bytes([2, 1, 1, 0]) + bytes(8)
            + struct.pack('<HHIQQQIHHHHHH', 3, 183, 1, 0, 64, 0, 0,
                          64, 56, 1, 64, 0, 0))
    phdr = struct.pack('<IIQQQQQQ', 1, 5, 0, 0, 0, 0x100, 0x100, align)
    return ehdr + phdr + bytes(0x100)


def make_apk(path, entries):
    with zipfile.ZipFile(path, 'w') as zf:
        zf.writestr('classes.dex', b'dex')
        for name, data in entries.items():
            zf.writestr(name, data)


def run(paths):
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = chk.main(['--no-provenance'] + paths)
    return rc, buf.getvalue()


class SplitApkTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.d = self._tmp.name

    def tearDown(self):
        self._tmp.cleanup()

    def p(self, name):
        return os.path.join(self.d, name)

    def good64(self, name, abi='arm64-v8a', align=0x4000):
        make_apk(self.p(name), {f'lib/{abi}/libapp.so': elf(align)})
        return self.p(name)

    def v7a(self, name='app-armeabi-v7a-release.apk'):
        make_apk(self.p(name), {'lib/armeabi-v7a/libapp.so': elf(0x1000)})
        return self.p(name)

    def test_split_set_skips_32bit_and_measures_rest(self):
        rc, out = run([self.v7a(), self.good64('app-arm64-v8a-release.apk'),
                       self.good64('app-x86_64-release.apk', 'x86_64')])
        self.assertEqual(rc, 0, out)
        self.assertIn('skipped: 32-bit-only split, not subject to the 16 KB '
                      'rule', out)
        self.assertIn('inspected 2 64-bit .so entries', out)

    def test_misaligned_64bit_still_fails_next_to_skipped_split(self):
        rc, out = run([self.v7a(),
                       self.good64('app-arm64-v8a-release.apk', align=0x1000)])
        self.assertEqual(rc, 1, out)

    def test_only_skipped_splits_is_an_error(self):
        rc, out = run([self.v7a()])
        self.assertEqual(rc, 2, out)

    def test_universal_apk_without_64bit_so_is_error(self):
        make_apk(self.p('app-release.apk'),
                 {'lib/armeabi-v7a/libapp.so': elf(0x1000)})
        rc, out = run([self.p('app-release.apk')])
        self.assertEqual(rc, 2, out)
        self.assertIn('found zero .so files under a 64-bit ABI', out)

    def test_64bit_split_without_so_is_error(self):
        make_apk(self.p('app-arm64-v8a-release.apk'), {})
        rc, out = run([self.p('app-arm64-v8a-release.apk')])
        self.assertEqual(rc, 2, out)

    def test_aab_without_64bit_so_is_error(self):
        make_apk(self.p('app-release.aab'),
                 {'base/lib/armeabi-v7a/libapp.so': elf(0x1000)})
        rc, out = run([self.p('app-release.aab')])
        self.assertEqual(rc, 2, out)

    def test_32bit_named_apk_with_64bit_dir_is_not_skipped(self):
        # Name says 32-bit, content has a 64-bit library: it must be measured.
        make_apk(self.p('app-armeabi-v7a-release.apk'),
                 {'lib/arm64-v8a/libapp.so': elf(0x1000)})
        rc, out = run([self.p('app-armeabi-v7a-release.apk')])
        self.assertEqual(rc, 1, out)

    def test_missing_explicit_artifact_is_error(self):
        rc, out = run([self.p('nope.apk')])
        self.assertEqual(rc, 2, out)


if __name__ == '__main__':
    unittest.main()
