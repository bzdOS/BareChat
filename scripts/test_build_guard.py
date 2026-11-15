#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/build_guard.sh and the deliver step of tool/linux/build.sh.

They run the real shell code (sourced, or `build.sh deliver-only`) in temporary
directories and a temporary git repo. No flutter, no cargo, no network.

Run: python3 scripts/test_build_guard.py
"""

from __future__ import annotations

import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
GUARD = REPO / "scripts" / "build_guard.sh"
BUILD = REPO / "tool" / "linux" / "build.sh"
HEADER = "# BareChat Linux bundle — provenance"


def guard(call: str, env: dict | None = None, cwd=None):
    full = dict(os.environ)
    for k in ("BARECHAT_MIN_FREE_GB", "BG_DF_OVERRIDE_GB", "BARECHAT_ALLOW_TASK_TREE_BUILD",
              "BARECHAT_CANDIDATE", "BARECHAT_BUNDLE_STORE", "BARECHAT_BUNDLE_REMOTE",
              "BARECHAT_SSH"):
        full.pop(k, None)
    full.update(env or {})
    return subprocess.run(["bash", "-c", f'. "{GUARD}"; {call}'], env=full, cwd=cwd,
                          capture_output=True, text=True, timeout=60)


def git(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True,
                   env={**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                        "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"})


def make_bundle_dir(parent: Path, name: str, header: str = HEADER) -> Path:
    d = parent / name
    d.mkdir(parents=True)
    (d / "BASE.txt").write_text(header + "\ncommit: x\n", encoding="utf-8")
    (d / "barechat").write_text("x")
    return d


class FreeSpace(unittest.TestCase):
    def test_refuses_below_threshold_and_names_the_numbers(self):
        with tempfile.TemporaryDirectory() as t:
            r = guard(f'bg_require_free_space "{t}"', {"BG_DF_OVERRIDE_GB": "10"})
            self.assertNotEqual(r.returncode, 0)
            self.assertIn("свободно 10 ГБ < порог 25 ГБ", r.stderr)
            self.assertIn("BARECHAT_MIN_FREE_GB", r.stderr)

    def test_passes_above_threshold(self):
        with tempfile.TemporaryDirectory() as t:
            r = guard(f'bg_require_free_space "{t}"', {"BG_DF_OVERRIDE_GB": "30"})
            self.assertEqual(r.returncode, 0, r.stderr)

    def test_threshold_from_env_and_argument(self):
        with tempfile.TemporaryDirectory() as t:
            env = {"BG_DF_OVERRIDE_GB": "30", "BARECHAT_MIN_FREE_GB": "40"}
            self.assertNotEqual(guard(f'bg_require_free_space "{t}"', env).returncode, 0)
            self.assertEqual(guard(f'bg_require_free_space "{t}" 5', env).returncode, 0)

    def test_real_df_is_the_default(self):
        with tempfile.TemporaryDirectory() as t:
            self.assertNotEqual(guard(f'bg_require_free_space "{t}" 999999999').returncode, 0)
            self.assertEqual(guard(f'bg_require_free_space "{t}" 0').returncode, 0)


class BuildTree(unittest.TestCase):
    def test_refuses_without_marker_then_accepts_marker_and_bypass(self):
        with tempfile.TemporaryDirectory() as t:
            r = guard(f'bg_require_build_tree "{t}"')
            self.assertNotEqual(r.returncode, 0)
            self.assertIn("worktree задачи", r.stderr)
            self.assertIn(f"touch {t}/.barechat-build-tree", r.stderr)
            r = guard(f'bg_require_build_tree "{t}"', {"BARECHAT_ALLOW_TASK_TREE_BUILD": "1"})
            self.assertEqual(r.returncode, 0)
            self.assertIn("ВНИМАНИЕ", r.stderr)
            (Path(t) / ".barechat-build-tree").touch()
            r = guard(f'bg_require_build_tree "{t}"')
            self.assertEqual(r.returncode, 0)
            self.assertEqual(r.stderr, "")


class Prune(unittest.TestCase):
    def test_keeps_only_listed_and_latest_and_spares_non_bundles(self):
        with tempfile.TemporaryDirectory() as t:
            s = Path(t)
            for n in ("aaa1111", "bbb2222", "ccc3333", "ddd4444"):
                make_bundle_dir(s, n)
            make_bundle_dir(s, "foreign", header="# something else")
            (s / "android-x").mkdir()
            (s / "android-x" / "note.txt").write_text("x")
            (s / "app.apk").write_text("x")
            (s / "notes.md").write_text("x")
            (s / "idx.tsv").write_text("x")
            (s / "latest").symlink_to("ccc3333")
            r = guard(f'bg_prune_store "{t}" ccc3333 bbb2222')
            self.assertEqual(r.returncode, 0, r.stderr)
            left = {p.name for p in s.iterdir()}
            # the marker rule; the point is that name does not protect or condemn.
            self.assertEqual(left, {"bbb2222", "ccc3333", "latest", "foreign", "android-x", "app.apk",
                                    "notes.md", "idx.tsv"})
            self.assertIn("оставлено: не бандл: foreign", r.stdout)
            self.assertIn("оставлено: не бандл: app.apk", r.stdout)

    def test_other_marker_and_header_are_parameters(self):
        with tempfile.TemporaryDirectory() as t:
            s = Path(t)
            d = s / "apk1"
            d.mkdir()
            (d / "APK.txt").write_text("# apk recipe\n")
            make_bundle_dir(s, "lin1")
            r = guard(f'bg_prune_store "{t}" keepme',
                      {"BG_BUNDLE_MARKER": "APK.txt", "BG_BUNDLE_HEADER": "# apk recipe"})
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual({p.name for p in s.iterdir()}, {"lin1"})

    def test_core_library_store_with_own_marker_and_latest_name(self):
        core_hdr = "# BareChat core library — provenance"
        with tempfile.TemporaryDirectory() as t:
            core = Path(t) / "core" / "x86_64"
            for n in ("c1", "c2", "c3"):
                d = core / n
                d.mkdir(parents=True)
                (d / "PROVENANCE").write_text(core_hdr + "\n")
            (core / "current").symlink_to("c3")
            linux = Path(t) / "linux"
            make_bundle_dir(linux, "lin1")  # sibling Linux bundle store
            env = {"BG_BUNDLE_MARKER": "PROVENANCE", "BG_BUNDLE_HEADER": core_hdr,
                   "BG_LATEST_NAME": "current"}
            r = guard(f'bg_prune_store "{core}" c2', env)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual({p.name for p in core.iterdir()}, {"c2", "current"})
            # a Linux bundle under the core rule is not a core artifact: untouched
            r = guard(f'bg_prune_store "{linux}" nothing', env)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertTrue((linux / "lin1").is_dir())
            # latest name parameter drives bg_set_latest too
            r = guard(f'bg_set_latest "{core}" c2', env)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(os.readlink(core / "current"), "c2")
            self.assertFalse((core / "latest").exists())

    def test_empty_arguments_are_refused_and_nothing_is_removed(self):
        with tempfile.TemporaryDirectory() as t:
            make_bundle_dir(Path(t), "aaa1111")
            for call in ('bg_prune_store ""', f'bg_prune_store "{t}"', f'bg_prune_store "{t}" ""',
                         f'bg_prune_store "{t}" a/b', f'bg_prune_store "{t}" ..'):
                self.assertNotEqual(guard(call).returncode, 0, call)
            self.assertTrue((Path(t) / "aaa1111").is_dir())


class Deliver(unittest.TestCase):
    """The real deliver() via `build.sh deliver-only`, two different commits in a row."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        t = Path(self.tmp.name)
        self.repo = t / "repo"
        self.repo.mkdir()
        git(self.repo, "init", "-q")
        (self.repo / "pubspec.yaml").write_text("name: x\nversion: 1.0.0+1\n")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "one")
        self.store = t / "store"
        self.store.mkdir()
        (self.store / "android-notes.md").write_text("keep me")
        self.bundle = t / "bundle"
        (self.bundle / "lib").mkdir(parents=True)
        exe = self.bundle / "barechat"
        exe.write_text("#!/bin/sh\necho barechat 1.0.0\n")
        exe.chmod(exe.stat().st_mode | stat.S_IXUSR)

    def sha(self):
        return subprocess.run(["git", "rev-parse", "--short", "HEAD"], cwd=self.repo,
                              capture_output=True, text=True).stdout.strip()

    def commit(self, msg):
        (self.repo / "f.txt").write_text(msg)
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", msg)

    def deliver(self, env=None):
        full = {k: v for k, v in os.environ.items() if not k.startswith("BARECHAT_")}
        full["BARECHAT_BUNDLE_STORE"] = str(self.store)
        full.update(env or {})
        r = subprocess.run(["bash", str(BUILD), "deliver-only", str(self.bundle)], cwd=self.repo,
                           env=full, capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r

    @staticmethod
    def bundles(store: Path):
        return sorted(p.name for p in store.iterdir()
                      if p.is_dir() and not p.is_symlink() and (p / "BASE.txt").is_file())

    def test_two_deliveries_do_not_grow_the_store(self):
        self.deliver()
        first = self.sha()
        self.commit("two")
        self.deliver()
        second = self.sha()
        self.commit("three")
        self.deliver()
        third = self.sha()
        self.assertEqual(self.bundles(self.store), [third])
        self.assertEqual(os.readlink(self.store / "latest"), third)
        self.assertEqual(len({first, second, third}), 3)
        self.assertEqual((self.store / "android-notes.md").read_text(), "keep me")

    def test_candidate_survives_full_or_short(self):
        self.deliver()
        first = self.sha()
        self.commit("two")
        full = subprocess.run(["git", "rev-parse", "HEAD~1"], cwd=self.repo,
                              capture_output=True, text=True).stdout.strip()
        self.deliver({"BARECHAT_CANDIDATE": full})
        second = self.sha()
        self.assertEqual(self.bundles(self.store), sorted([first, second]))
        self.commit("three")
        self.deliver({"BARECHAT_CANDIDATE": second})
        self.assertEqual(self.bundles(self.store), sorted([second, self.sha()]))
        self.assertEqual(os.readlink(self.store / "latest"), self.sha())

    def test_remote_side_is_pruned_with_the_same_rule(self):
        fake = Path(self.tmp.name) / "fakessh"
        fake.write_text('#!/bin/sh\nshift\nexec sh -c "$*"\n')  # like ssh: drop the host, run the joined string in a shell
        fake.chmod(0o755)
        remote = Path(self.tmp.name) / "remote"
        remote.mkdir()
        (remote / "stray.apk").write_text("x")
        make_bundle_dir(remote, "old1234")
        make_bundle_dir(remote, "other", header="# not ours")
        env = {"BARECHAT_BUNDLE_REMOTE": f"somehost:{remote}", "BARECHAT_SSH": str(fake)}
        self.deliver(env)
        s1 = self.sha()
        self.commit("two")
        self.deliver(env)
        s2 = self.sha()
        self.assertEqual(self.bundles(remote), sorted([s2, "other"]))  # "other" has a foreign header: not ours
        self.assertTrue((remote / "other").is_dir())
        self.assertTrue((remote / "stray.apk").is_file())
        self.assertEqual(os.readlink(remote / "latest"), s2)
        self.assertNotEqual(s1, s2)


class RecipeCallsGuards(unittest.TestCase):
    """The real `build.sh build` must call the guards BEFORE flutter (fake flutter on PATH)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        t = Path(self.tmp.name)
        self.tree = t / "tree"
        self.tree.mkdir()
        self.flag = t / "flutter-called"
        fakebin = t / "bin"
        fakebin.mkdir()
        fl = fakebin / "flutter"
        fl.write_text(f'#!/bin/sh\ntouch "{self.flag}"\nexit 0\n')
        fl.chmod(0o755)
        self.fakebin = fakebin

    def build(self, extra_env=None):
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("BARECHAT_") and not k.startswith("BG_")}
        env["PATH"] = f"{self.fakebin}:{env['PATH']}"
        env["PUB_CACHE"] = str(Path(self.tmp.name) / "pub")
        env.update(extra_env or {})
        return subprocess.run(["bash", str(BUILD), "build"], cwd=self.tree, env=env,
                              capture_output=True, text=True, timeout=120)

    def test_refuses_without_marker_and_flutter_not_called(self):
        r = self.build({"BG_DF_OVERRIDE_GB": "999"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(".barechat-build-tree", r.stderr)
        self.assertFalse(self.flag.exists(), "flutter must not run in a non-build tree")

    def test_refuses_below_space_threshold_and_flutter_not_called(self):
        (self.tree / ".barechat-build-tree").touch()
        r = self.build({"BG_DF_OVERRIDE_GB": "3"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("порог 25 ГБ", r.stderr)
        self.assertFalse(self.flag.exists(), "flutter must not run without free space")

    def test_flutter_runs_with_marker_and_space(self):
        (self.tree / ".barechat-build-tree").touch()
        self.build({"BG_DF_OVERRIDE_GB": "999"})  # later stage may fail: only the call matters
        self.assertTrue(self.flag.exists(), "flutter should have been called")


if __name__ == "__main__":
    unittest.main()
