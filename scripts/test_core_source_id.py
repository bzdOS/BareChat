#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for native/core_source_id.cmake (runs the real cmake script on temp trees).

Run: python3 scripts/test_core_source_id.py
"""
from __future__ import annotations

import hashlib
import os
import random
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

CMAKE = Path(__file__).resolve().parent.parent / "native" / "core_source_id.cmake"
FILES = {
    "native/barechat_core/Cargo.toml": b"[package]\nname='x'\n",
    "native/barechat_core/src/lib.rs": b"fn a(){}\r\nfn b(){}\n",
    "native/ffi-core/src/lib.rs": b"// ffi\n",
    "native/vendor/foo-1.0/src/lib.rs": b"pub fn f(){}\n",
    "native/vendor/foo-1.0/.hidden": b"dot\n",
}


def make(root: Path, order=None, files=None):
    files = files or FILES
    names = list(files)
    if order is not None:
        random.Random(order).shuffle(names)
    for n in names:
        p = root / n
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(files[n])


def sid(root: Path) -> str:
    r = subprocess.run(["cmake", f"-DROOT={root}", "-P", str(CMAKE)],
                       capture_output=True, text=True, timeout=60)
    assert r.returncode == 0, r.stderr
    m = re.fullmatch(r"core-source-id ([0-9a-f]{64})\n", r.stdout)
    assert m, f"stdout is not exactly one id line: {r.stdout!r}"
    return m.group(1)


def git(root: Path, *a):
    subprocess.run(["git", "-C", str(root), "-c", "user.name=t", "-c", "user.email=t@t", *a],
                   check=True, capture_output=True)


class SourceId(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.a = Path(self.tmp.name) / "a"
        self.b = Path(self.tmp.name) / "some other dir" / "b"

    def test_same_tree_different_dirs_same_id(self):
        make(self.a)
        make(self.b)
        self.assertEqual(sid(self.a), sid(self.b))

    def test_matches_independent_algorithm(self):
        make(self.a)
        lines = "".join(f"{p}\t{hashlib.sha256(FILES[p]).hexdigest()}\n"
                        for p in sorted(FILES, key=lambda s: s.encode()))
        self.assertEqual(sid(self.a), hashlib.sha256(lines.encode()).hexdigest())

    def test_vendor_byte_change_changes_id(self):
        make(self.a)
        before = sid(self.a)
        f = self.a / "native/vendor/foo-1.0/src/lib.rs"
        f.write_bytes(b"pub fn g(){}\n")
        self.assertNotEqual(before, sid(self.a))

    def test_line_ending_is_content(self):
        make(self.a)
        before = sid(self.a)
        f = self.a / "native/ffi-core/src/lib.rs"
        f.write_bytes(b"// ffi\r\n")
        self.assertNotEqual(before, sid(self.a))

    def test_new_and_renamed_files_change_id(self):
        make(self.a)
        before = sid(self.a)
        (self.a / "native/vendor/foo-1.0/extra.rs").write_bytes(b"")
        self.assertNotEqual(before, sid(self.a))

    def test_target_dirs_and_junk_do_not_matter(self):
        make(self.a)
        before = sid(self.a)
        for rel in ("native/barechat_core/target/debug/x.so",
                    "native/vendor/foo-1.0/target/y",
                    "native/barechat_core/src/lib.rs.orig",
                    "native/vendor/.DS_Store"):
            p = self.a / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(b"junk")
        self.assertEqual(before, sid(self.a))

    def test_files_outside_source_dirs_do_not_matter(self):
        make(self.a)
        before = sid(self.a)
        (self.a / "lib").mkdir()
        (self.a / "lib/main.dart").write_bytes(b"x")
        self.assertEqual(before, sid(self.a))

    def test_semicolon_in_path_is_refused(self):
        for rel in ("native/vendor/foo-1.0/a;b.rs", "native/vendor/semi;dir/x.rs"):
            with self.subTest(rel=rel):
                self.a = Path(self.tmp.name) / ("t" + str(abs(hash(rel))))
                make(self.a)
                p = self.a / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(b"x")
                r = subprocess.run(["cmake", f"-DROOT={self.a}", "-P", str(CMAKE)],
                                   capture_output=True, text=True, timeout=60)
                self.assertNotEqual(r.returncode, 0)
                self.assertIn("unsupported path", r.stderr)
                self.assertNotIn("core-source-id ", r.stdout)

    def test_git_checkout_hashes_only_tracked_files(self):
        make(self.a)
        git(self.a, "init", "-q")
        git(self.a, "add", "-A")
        git(self.a, "commit", "-qm", "x")
        before = sid(self.a)
        extra = self.a / "native/vendor/untracked-dir/src/lib.rs"
        extra.parent.mkdir(parents=True)
        extra.write_bytes(b"x\n")
        (self.a / "native/vendor/foo-1.0/loose.rs").write_bytes(b"y\n")
        self.assertEqual(before, sid(self.a))
        (self.a / "native/vendor/foo-1.0/src/lib.rs").write_bytes(b"pub fn g(){}\n")
        self.assertNotEqual(before, sid(self.a))

    def test_creation_order_does_not_matter(self):
        make(self.a, order=1)
        make(self.b, order=2)
        self.assertEqual(sid(self.a), sid(self.b))


if __name__ == "__main__":
    unittest.main()
