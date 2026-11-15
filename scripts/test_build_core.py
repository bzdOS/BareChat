#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/build-core.sh with a stub cargo in PATH (no real build).

Each test makes a temporary git repo holding copies of the real recipe, the real
build_guard.sh and the real core_source_id.cmake, a tiny native/ tree, and a
stub check_ffi_symbols.py. The stub cargo writes a fake library whose content is
the crate source, so a different source gives a different library.

Run: python3 scripts/test_build_core.py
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
HEADER = "# BareChat core library — provenance"
TARGET = "x86_64-unknown-linux-gnu"

STUB_CARGO = r"""#!/bin/sh
echo "$@" >> "$STUB_LOG"
while [ $# -gt 0 ]; do case "$1" in --target) T="$2";; --manifest-path) M="$2";; esac; shift; done
case "$T" in *windows*) L=barechat_core.dll;; *) L=libbarechat_core.so;; esac
mkdir -p "$CARGO_TARGET_DIR/$T/release"
cat "$(dirname "$M")/src/lib.rs" > "$CARGO_TARGET_DIR/$T/release/$L"
"""


def run(cmd, cwd, env=None):
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=120)


def git(cwd, *a):
    r = subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a], cwd=cwd,
                       capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    return r.stdout.strip()


class BuildCore(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.repo = self.tmp / "work" / "repo"
        for rel in ("scripts/build-core.sh", "scripts/build_guard.sh", "native/core_source_id.cmake"):
            d = self.repo / rel
            d.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REPO / rel, d)
        self.write("native/barechat_core/src/lib.rs", "v1\n")
        self.write("native/barechat_core/Cargo.toml", "[package]\n")
        self.write("native/ffi-core/src/lib.rs", "ffi\n")
        self.write("native/vendor/v/src/lib.rs", "vendor\n")
        self.write("scripts/check_ffi_symbols.py",
                   "import os,sys\nsys.exit(int(os.environ.get('STUB_SYMCHECK_RC','0')))\n")
        self.write(".gitignore", ".barechat-build-tree\n")
        (self.repo / ".barechat-build-tree").write_text("")
        git(self.repo, "init", "-q")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "init")
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        for name, body in (("cargo", STUB_CARGO), ("rustc", "#!/bin/sh\necho 'rustc 9.9.9 (stub)'\n")):
            (self.bin / name).write_text(body)
            (self.bin / name).chmod(0o755)
        self.store = self.tmp / "store"
        self.log = self.tmp / "cargo.log"
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith(("BARECHAT_", "BG_", "STUB_"))}
        self.env.update(PATH=f"{self.bin}:{os.environ['PATH']}",
                        BARECHAT_CORE_STORE=str(self.store),
                        BARECHAT_CORE_TARGET_DIR=str(self.tmp / "tgt"),
                        STUB_LOG=str(self.log), BG_DF_OVERRIDE_GB="1000")

    def write(self, rel, text):
        p = self.repo / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)

    def commit(self, rel, text):
        self.write(rel, text)
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "change")

    def build(self, *args, env=None):
        e = dict(self.env)
        e.update(env or {})
        return run(["bash", str(self.repo / "scripts/build-core.sh"), TARGET, *args], self.repo, e)

    def tdir(self):
        return self.store / "core" / TARGET

    def ids(self):
        if not self.tdir().is_dir():
            return []
        return sorted(p.name for p in self.tdir().iterdir() if p.is_dir() and not p.is_symlink())

    def manifest(self, sid):
        lines = (self.tdir() / sid / "MANIFEST").read_text().splitlines()
        return lines[0], dict(l.split("=", 1) for l in lines[1:])

    # ---- refusals -------------------------------------------------------
    def test_refuses_outside_build_tree(self):
        (self.repo / ".barechat-build-tree").unlink()
        r = self.build()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("не является деревом сборки", r.stderr)
        self.assertFalse(self.log.exists(), "cargo must not run")

    def test_refuses_below_free_space_threshold(self):
        r = self.build(env={"BG_DF_OVERRIDE_GB": "3"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("< порог 25", r.stderr)
        self.assertFalse(self.log.exists())
        r = self.build(env={"BG_DF_OVERRIDE_GB": "3", "BARECHAT_MIN_FREE_GB": "2"})
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_refuses_dirty_tree_unless_allowed(self):
        self.write("native/vendor/v/src/lib.rs", "dirty\n")
        r = self.build()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("грязное", r.stderr)
        self.assertFalse(self.log.exists())
        r = self.build("--allow-dirty")
        self.assertEqual(r.returncode, 0, r.stderr)
        sid = self.ids()[0]
        self.assertTrue(self.manifest(sid)[1]["git_commit"].endswith("-dirty"))

    def test_refuses_ignored_file_in_source_tree(self):
        # An ignored file is invisible to `git status --porcelain` but is hashed.
        with open(self.repo / ".git/info/exclude", "a") as f:
            f.write("native/vendor/v/ignored.txt\n")
        self.assertEqual(git(self.repo, "status", "--porcelain"), "")
        self.write("native/vendor/v/ignored.txt", "x\n")
        self.assertEqual(git(self.repo, "status", "--porcelain"), "")
        r = self.build()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("игнорируемые", r.stderr)
        self.assertIn("ignored.txt", r.stderr)
        self.assertFalse(self.log.exists())
        self.assertEqual(self.build("--allow-dirty").returncode, 0)

    def test_ignored_target_dir_and_junk_are_fine(self):
        with open(self.repo / ".git/info/exclude", "a") as f:
            f.write("target/\n*.orig\n.DS_Store\n")
        self.write("native/barechat_core/target/debug/x", "x\n")
        self.write("native/vendor/v/a.orig", "x\n")
        self.write("native/vendor/.DS_Store", "x\n")
        r = self.build()
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_symbol_check_failure_publishes_nothing(self):
        r = self.build(env={"STUB_SYMCHECK_RC": "1"})
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.ids(), [])
        self.assertFalse((self.tdir() / "latest").exists())

    def test_unknown_android_target_refused(self):
        r = run(["bash", str(self.repo / "scripts/build-core.sh"), "riscv64-linux-android"],
                self.repo, self.env)
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse(self.log.exists())

    # ---- layout ---------------------------------------------------------
    def test_layout_manifest_and_sha(self):
        r = self.build()
        self.assertEqual(r.returncode, 0, r.stderr)
        (sid,) = self.ids()
        self.assertEqual(len(sid), 64)
        lib = self.tdir() / sid / "libbarechat_core.so"
        head, m = self.manifest(sid)
        self.assertEqual(head, HEADER)
        self.assertEqual(m["sha256"], hashlib.sha256(lib.read_bytes()).hexdigest())
        self.assertEqual(m["source_id"], sid)
        self.assertEqual(m["rust_target"], TARGET)
        self.assertEqual(m["file"], "libbarechat_core.so")
        self.assertEqual(m["git_commit"], git(self.repo, "rev-parse", "HEAD"))
        self.assertEqual(m["rustc"], "rustc 9.9.9 (stub)")
        self.assertRegex(m["built_at"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
        self.assertEqual(os.readlink(self.tdir() / "latest"), sid)
        self.assertFalse((self.tdir() / "candidate").exists())
        args = self.log.read_text()
        for flag in ("build --release --locked", f"--target {TARGET}"):
            self.assertIn(flag, args)

    def test_windows_library_name(self):
        r = run(["bash", str(self.repo / "scripts/build-core.sh"), "x86_64-pc-windows-msvc"],
                self.repo, self.env)
        self.assertEqual(r.returncode, 0, r.stderr)
        d = self.store / "core" / "x86_64-pc-windows-msvc"
        sid = os.readlink(d / "latest")
        self.assertTrue((d / sid / "barechat_core.dll").is_file())
        self.assertIn("не проверены", r.stdout)

    # ---- retention ------------------------------------------------------
    def test_retention_latest_and_candidate_only(self):
        self.assertEqual(self.build("--candidate").returncode, 0)
        (first,) = self.ids()
        self.commit("native/barechat_core/src/lib.rs", "v2\n")
        self.assertEqual(self.build().returncode, 0)
        second = os.readlink(self.tdir() / "latest")
        self.assertEqual(sorted([first, second]), self.ids())
        self.commit("native/barechat_core/src/lib.rs", "v3\n")
        r = self.build()
        self.assertEqual(r.returncode, 0, r.stderr)
        third = os.readlink(self.tdir() / "latest")
        self.assertEqual(len({first, second, third}), 3)
        self.assertEqual(sorted([first, third]), self.ids())
        self.assertEqual(os.readlink(self.tdir() / "candidate"), first)
        self.assertIn(f"удалено: {second}", r.stdout)
        self.assertFalse((self.tdir() / second).exists())

    def test_candidate_build_never_moves_latest(self):
        # master's core A is latest; a branch's core B built with --candidate
        # must not displace it, and nothing may be pruned.
        self.assertEqual(self.build().returncode, 0)
        a = os.readlink(self.tdir() / "latest")
        self.commit("native/barechat_core/src/lib.rs", "branch\n")
        r = self.build("--candidate")
        self.assertEqual(r.returncode, 0, r.stderr)
        b = os.readlink(self.tdir() / "candidate")
        self.assertNotEqual(a, b)
        self.assertEqual(os.readlink(self.tdir() / "latest"), a)
        self.assertEqual(sorted([a, b]), self.ids())
        self.assertNotIn("удалено: ", r.stdout)
        self.assertTrue((self.tdir() / a / "libbarechat_core.so").is_file())
        # a plain build C moves latest, keeps candidate B, prunes A
        self.commit("native/barechat_core/src/lib.rs", "master moved\n")
        r = self.build()
        self.assertEqual(r.returncode, 0, r.stderr)
        c = os.readlink(self.tdir() / "latest")
        self.assertEqual(len({a, b, c}), 3)
        self.assertEqual(os.readlink(self.tdir() / "candidate"), b)
        self.assertEqual(sorted([b, c]), self.ids())
        self.assertIn(f"удалено: {a}", r.stdout)

    def test_first_candidate_build_with_empty_store_also_sets_latest(self):
        self.assertEqual(self.build("--candidate").returncode, 0)
        (only,) = self.ids()
        self.assertEqual(os.readlink(self.tdir() / "latest"), only)
        self.assertEqual(os.readlink(self.tdir() / "candidate"), only)

    def test_without_candidate_only_latest_survives(self):
        for v in ("v2\n", "v3\n", "v4\n"):
            self.commit("native/barechat_core/src/lib.rs", v)
            self.assertEqual(self.build().returncode, 0)
        self.assertEqual(self.ids(), [os.readlink(self.tdir() / "latest")])

    def test_rebuild_same_source_is_idempotent(self):
        self.assertEqual(self.build().returncode, 0)
        self.assertEqual(self.build().returncode, 0)
        self.assertEqual(len(self.ids()), 1)

    def test_foreign_directories_are_not_deleted(self):
        (self.tdir() / "keepme").mkdir(parents=True)
        (self.tdir() / "keepme" / "MANIFEST").write_text("# other\n")
        self.assertEqual(self.build().returncode, 0)
        self.assertTrue((self.tdir() / "keepme").is_dir())


if __name__ == "__main__":
    unittest.main()
