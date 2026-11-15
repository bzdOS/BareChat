#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for tool/ci/prepare_core_lib.sh on temporary trees with a stub store and
a stub cargo (no real build).

Run: python3 scripts/test_prepare_core_lib.py
"""
from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TARGET = "x86_64-unknown-linux-gnu"
LIB = b"store core library\n"
STUB_CARGO = """#!/bin/sh
echo "cargo $*" >> "$STUB_LOG"
mkdir -p target/debug
echo built-from-source > target/debug/libbarechat_core.so
"""


class PrepareCoreLib(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.root = self.tmp / "work" / "repo"
        for rel in ("tool/ci/prepare_core_lib.sh", "native/core_source_id.cmake",
                    "native/core_prebuilt.cmake"):
            (self.root / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REPO / rel, self.root / rel)
        self.src = self.root / "native/barechat_core/src/lib.rs"
        self.src.parent.mkdir(parents=True)
        self.src.write_bytes(b"v1\n")
        for rel in ("native/ffi-core/src/lib.rs", "native/vendor/v/src/lib.rs"):
            (self.root / rel).parent.mkdir(parents=True, exist_ok=True)
            (self.root / rel).write_bytes(b"x\n")
        self.store = self.tmp / "store"
        self.sid = self.source_id()
        self.bundle = self.store / "core" / TARGET / self.sid
        self.bundle.mkdir(parents=True)
        (self.bundle / "libbarechat_core.so").write_bytes(LIB)
        (self.bundle / "MANIFEST").write_text(
            "# BareChat core library — provenance\n"
            f"source_id={self.sid}\nfile=libbarechat_core.so\n"
            f"sha256={hashlib.sha256(LIB).hexdigest()}\n")
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        (self.bin / "cargo").write_text(STUB_CARGO)
        (self.bin / "cargo").chmod(0o755)
        self.log = self.tmp / "cargo.log"
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("BARECHAT_", "STUB_"))}
        self.env.update(PATH=f"{self.bin}:{os.environ['PATH']}", HOME=str(self.tmp / "home"),
                        BARECHAT_CORE_STORE=str(self.store), STUB_LOG=str(self.log))
        self.lib = self.root / "native/barechat_core/target/debug/libbarechat_core.so"

    def source_id(self):
        r = subprocess.run(["cmake", f"-DROOT={self.root}", "-P",
                            str(self.root / "native/core_source_id.cmake")],
                           capture_output=True, text=True, timeout=60)
        return r.stdout.split()[1]

    def run_script(self, **env):
        e = dict(self.env)
        e.update(env)
        return subprocess.run(["bash", str(self.root / "tool/ci/prepare_core_lib.sh")],
                              cwd=self.root, env=e, capture_output=True, text=True, timeout=120)

    def test_match_links_store_library_and_prints_line(self):
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        sha = hashlib.sha256(LIB).hexdigest()
        self.assertIn(f"core-prebuilt {TARGET} {self.sid} {sha}", r.stdout)
        self.assertTrue(self.lib.is_symlink(), "must be a link, not a 100 MB copy")
        self.assertEqual(os.path.realpath(self.lib), os.path.realpath(self.bundle / "libbarechat_core.so"))
        self.assertEqual(self.lib.read_bytes(), LIB)
        self.assertFalse(self.log.exists(), "cargo must not run in store mode")
        self.assertFalse((self.root / "native/barechat_core/target/release").exists())

    def test_changed_source_is_refused_with_command(self):
        self.src.write_bytes(b"v2\n")
        r = self.run_script()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(f"scripts/build-core.sh {TARGET}", r.stderr)
        self.assertFalse(self.lib.exists())
        self.assertFalse(self.log.exists(), "no silent fallback to cargo")

    def test_stale_existing_library_is_not_reused(self):
        self.lib.parent.mkdir(parents=True)
        self.lib.write_bytes(b"stale library from an earlier build\n")
        self.src.write_bytes(b"v2\n")
        r = self.run_script()
        self.assertNotEqual(r.returncode, 0)
        self.assertNotIn("already present", r.stdout)
        self.assertFalse(self.log.exists())

    def test_existing_regular_file_is_replaced_by_link_on_match(self):
        self.lib.parent.mkdir(parents=True)
        self.lib.write_bytes(b"stale\n")
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(self.lib.is_symlink())
        self.assertEqual(self.lib.read_bytes(), LIB)

    def test_from_source_flag_runs_cargo(self):
        r = self.run_script(BARECHAT_CORE_BUILD_FROM_SOURCE="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("cargo build", self.log.read_text())
        self.assertEqual(self.lib.read_text(), "built-from-source\n")

    def test_from_source_does_not_write_through_store_link(self):
        self.assertEqual(self.run_script().returncode, 0)
        r = self.run_script(BARECHAT_CORE_BUILD_FROM_SOURCE="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((self.bundle / "libbarechat_core.so").read_bytes(), LIB)

    def test_from_source_always_runs_cargo_even_if_library_exists(self):
        self.lib.parent.mkdir(parents=True)
        self.lib.write_bytes(b"old\n")
        self.assertEqual(self.run_script(BARECHAT_CORE_BUILD_FROM_SOURCE="1").returncode, 0)
        self.assertIn("cargo build", self.log.read_text())

    def test_flag_other_than_1_means_store_mode(self):
        r = self.run_script(BARECHAT_CORE_BUILD_FROM_SOURCE="0")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(self.log.exists())


if __name__ == "__main__":
    unittest.main()
