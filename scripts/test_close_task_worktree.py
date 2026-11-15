#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/close-task-worktree.sh, in a temporary origin + clone + worktree.

Run: python3 scripts/test_close_task_worktree.py
"""

from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "close-task-worktree.sh"
ENV = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
       "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}


def git(cwd, *args):
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True,
                          text=True, env=ENV).stdout


class Close(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        t = Path(self.tmp.name)
        origin = t / "origin.git"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True)
        self.main = t / "main"
        subprocess.run(["git", "clone", "-q", str(origin), str(self.main)], check=True,
                       capture_output=True)
        (self.main / ".gitignore").write_text("build/\n.dart_tool/\ntarget/\n.barechat-build-tree\n")
        (self.main / "a.txt").write_text("a")
        git(self.main, "add", ".")
        git(self.main, "commit", "-qm", "init")
        git(self.main, "push", "-q", "origin", "HEAD:main")
        git(self.main, "fetch", "-q", "origin")
        git(self.main, "branch", "-q", "--set-upstream-to=origin/main")
        self.wt = t / "wt"
        git(self.main, "worktree", "add", "-q", "-b", "task/x", str(self.wt), "origin/main")
        (self.wt / "build" / "linux").mkdir(parents=True)
        (self.wt / "build" / "linux" / "big.bin").write_bytes(b"0" * 100000)
        (self.wt / ".dart_tool").mkdir()
        (self.wt / "native" / "core" / "target").mkdir(parents=True)
        (self.wt / "native" / "core" / "target" / "o").write_text("x")

    def run_script(self, *args):
        return subprocess.run(["bash", str(SCRIPT), *args], capture_output=True, text=True,
                              timeout=60)

    def assertRefused(self, r, needle):
        self.assertNotEqual(r.returncode, 0, r.stdout)
        self.assertIn(needle, r.stderr)
        self.assertTrue((self.wt / "build").is_dir(), "refusal must not touch build/")
        self.assertTrue(self.wt.is_dir())

    def test_unpushed_commit(self):
        (self.wt / "b.txt").write_text("b")
        git(self.wt, "add", ".")
        git(self.wt, "commit", "-qm", "local")
        self.assertRefused(self.run_script(str(self.wt)), "unpushed")

    def test_dirty_tracked_file(self):
        (self.wt / "a.txt").write_text("changed")
        self.assertRefused(self.run_script(str(self.wt)), "uncommitted")

    def test_untracked_file_is_listed(self):
        (self.wt / "new_work.txt").write_text("w")
        r = self.run_script(str(self.wt))
        self.assertRefused(r, "new_work.txt")

    def test_build_tree_marker(self):
        (self.wt / ".barechat-build-tree").touch()
        self.assertRefused(self.run_script(str(self.wt)), "build tree")

    def test_main_checkout_and_non_repo(self):
        r = self.run_script(str(self.main))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("main checkout", r.stderr)
        with tempfile.TemporaryDirectory() as plain:
            self.assertNotEqual(self.run_script(plain).returncode, 0)

    def test_dry_run_changes_nothing(self):
        r = self.run_script("--dry-run", str(self.wt))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("would remove", r.stdout)
        self.assertTrue((self.wt / "build").is_dir())

    def test_clean_worktree_is_removed_with_build_dirs(self):
        r = self.run_script(str(self.wt))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("freed about", r.stdout)
        self.assertFalse(self.wt.exists())
        self.assertNotIn(str(self.wt), git(self.main, "worktree", "list"))


if __name__ == "__main__":
    unittest.main()
