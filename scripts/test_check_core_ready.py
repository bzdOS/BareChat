#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/check-core-ready.sh (real script, temp git repo, temp store).

Run: python3 scripts/test_check_core_ready.py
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
SCRIPT = REPO / "scripts" / "check-core-ready.sh"
TARGETS = ["x86_64-unknown-linux-gnu", "x86_64-pc-windows-gnu", "aarch64-linux-android",
           "armv7-linux-androideabi", "x86_64-linux-android"]
LIBDATA = b"fake core library\n"


def git(root, *a):
    return subprocess.run(["git", "-C", str(root), "-c", "user.name=t", "-c", "user.email=t@t", *a],
                          check=True, capture_output=True, text=True).stdout.strip()


def libname(t):
    return "barechat_core.dll" if "windows" in t else "libbarechat_core.so"


class CheckCoreReady(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.repo = self.tmp / "repo"
        for rel, data in (("native/barechat_core/src/lib.rs", b"v1\n"),
                          ("native/ffi-core/src/lib.rs", b"ffi\n"),
                          ("native/vendor/v/src/lib.rs", b"vendor\n")):
            p = self.repo / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(data)
        shutil.copy(REPO / "native/core_source_id.cmake", self.repo / "native/core_source_id.cmake")
        git(self.repo, "init", "-q")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", "x")
        self.rev = git(self.repo, "rev-parse", "HEAD")
        self.store = self.tmp / "store"
        self.id = self.compute_id()
        for t in TARGETS:
            self.publish(t, self.id)

    def run_check(self, rev=None):
        env = dict(os.environ, BARECHAT_CORE_STORE=str(self.store))
        # the script reads revisions from the repo it lives in, so run a copy inside the temp repo
        sc = self.repo / "scripts" / "check-core-ready.sh"
        sc.parent.mkdir(exist_ok=True)
        shutil.copy(SCRIPT, sc)
        sc.chmod(0o755)
        return subprocess.run([str(sc), rev or self.rev], capture_output=True, text=True, env=env, timeout=120)

    def compute_id(self):
        # id of the sources via the real cmake script over the committed tree
        r = subprocess.run(["cmake", f"-DROOT={self.repo}", "-P", str(self.repo / "native/core_source_id.cmake")],
                           capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.split()[1]

    def publish(self, t, sid, data=LIBDATA):
        d = self.store / "core" / t / sid
        d.mkdir(parents=True, exist_ok=True)
        (d / libname(t)).write_bytes(data)
        (d / "MANIFEST").write_text(f"# provenance\nsource_id={sid}\nrust_target={t}\n"
                                    f"file={libname(t)}\nsha256={hashlib.sha256(data).hexdigest()}\n")

    def test_green(self):
        r = self.run_check()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(r.stdout, f"OK {self.id}\n")

    def test_missing_manifest_is_red_and_named(self):
        (self.store / "core" / "aarch64-linux-android" / self.id / "MANIFEST").unlink()
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("missing aarch64-linux-android: MANIFEST", r.stdout)
        self.assertIn("scripts/build-core.sh aarch64-linux-android", r.stdout)
        self.assertNotIn("missing x86_64-unknown-linux-gnu", r.stdout)

    def test_missing_library_is_red(self):
        (self.store / "core" / "x86_64-pc-windows-gnu" / self.id / "barechat_core.dll").unlink()
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("missing x86_64-pc-windows-gnu: barechat_core.dll", r.stdout)

    def test_corrupted_sha_is_red(self):
        (self.store / "core" / "x86_64-linux-android" / self.id / "libbarechat_core.so").write_bytes(b"tampered\n")
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("missing x86_64-linux-android: sha256 mismatch", r.stdout)

    def test_wrong_id_is_red_for_every_target(self):
        shutil.rmtree(self.store)
        for t in TARGETS:
            self.publish(t, "0" * 64)
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        for t in TARGETS:
            self.assertIn(f"missing {t}: MANIFEST", r.stdout)

    def test_bad_revision_is_usage_error(self):
        r = self.run_check("no-such-rev")
        self.assertEqual(r.returncode, 2)


if __name__ == "__main__":
    unittest.main()
