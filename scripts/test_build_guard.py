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

import hashlib
import os
import stat
import subprocess
import tarfile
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


def make_old_bundle_dir(parent: Path, name: str, *, commit_line: bool = True,
                        dirs=("barechat", "lib", "data")) -> Path:
    """The older recipe wrote no provenance header: BASE.txt opens with its own
    text and names the commit, and the bundle holds the recipe's directories."""
    d = parent / name
    d.mkdir(parents=True)
    body = "BareChat Linux bundle\n"
    if commit_line:
        body += "commit: abc1234\n"
    (d / "BASE.txt").write_text(body, encoding="utf-8")
    for sub in dirs:
        (d / sub).mkdir()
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


class PruneOldFormat(unittest.TestCase):
    """The old recipe wrote BASE.txt without the provenance header; the commit line
    plus the bundle directories still identify a Linux bundle."""

    def test_old_format_linux_bundle_is_recognised(self):
        with tempfile.TemporaryDirectory() as t:
            s = Path(t)
            make_old_bundle_dir(s, "old1111")
            make_bundle_dir(s, "new2222")
            r = guard(f'bg_prune_store "{t}" new2222')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual({p.name for p in s.iterdir()}, {"new2222"})
            self.assertIn("удалено: old1111", r.stdout)

    def test_old_format_kept_name_survives(self):
        with tempfile.TemporaryDirectory() as t:
            s = Path(t)
            make_old_bundle_dir(s, "old1111")
            make_old_bundle_dir(s, "old2222")
            r = guard(f'bg_prune_store "{t}" old2222')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual({p.name for p in s.iterdir()}, {"old2222"})

    def test_old_format_signature_is_required(self):
        with tempfile.TemporaryDirectory() as t:
            s = Path(t)
            make_old_bundle_dir(s, "nocommit", commit_line=False)
            make_old_bundle_dir(s, "nodata", dirs=("barechat", "lib"))
            r = guard(f'bg_prune_store "{t}" keepme')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual({p.name for p in s.iterdir()}, {"nocommit", "nodata"})
            self.assertIn("оставлено: не бандл: nocommit", r.stdout)
            self.assertIn("оставлено: не бандл: nodata", r.stdout)

    def test_service_directories_are_never_touched(self):
        with tempfile.TemporaryDirectory() as t:
            s = Path(t)
            names = ("android-x", "android-y", "desktop-pkg", "devctl-1",
                     "debug-store", "check-store")
            for n in names:
                make_old_bundle_dir(s, n)
            r = guard(f'bg_prune_store "{t}" keepme')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual({p.name for p in s.iterdir()}, set(names))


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

    def full_sha(self):
        return subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.repo,
                              capture_output=True, text=True).stdout.strip()

    @staticmethod
    def entries(store: Path):
        return sorted(p.name for p in store.iterdir())

    def check_one_build(self, root: Path, sha: str):
        """`latest` is the only build here and its provenance is the given commit's."""
        base = (root / "latest" / "BASE.txt").read_text()
        self.assertIn(f"commit:  {sha}\n", base)
        self.assertRegex(base, r"built_at_utc: 20\d\d-\d\d-\d\dT\d\d:\d\d:\d\dZ")
        manifest = (root / "latest" / "MANIFEST.sha256").read_text()
        self.assertIn("./barechat", manifest)
        self.assertEqual(len(manifest.split()[0]), 64)

    def test_two_deliveries_leave_one_build_in_latest(self):
        (self.store / "eb956ffa").mkdir()
        (self.store / "eb956ffa" / "BASE.txt").write_text(HEADER + "\ncommit: old\n")
        self.deliver()
        first = self.full_sha()
        self.assertFalse((self.bundle / "stale-from-first").exists())
        (self.bundle / "only-in-first").write_text("1")
        self.deliver()
        self.assertTrue((self.store / "latest" / "only-in-first").exists())
        (self.bundle / "only-in-first").unlink()
        self.commit("two")
        second = self.full_sha()
        self.deliver()
        self.assertNotEqual(first, second)
        self.assertEqual(self.entries(self.store), ["android-notes.md", "eb956ffa", "latest"])
        self.assertFalse((self.store / "latest").is_symlink())
        self.assertFalse((self.store / "latest" / "only-in-first").exists())
        self.check_one_build(self.store, second)
        self.assertEqual((self.store / "android-notes.md").read_text(), "keep me")
        self.assertTrue((self.store / "eb956ffa" / "BASE.txt").is_file())

    def test_old_symlink_latest_is_replaced_target_stays(self):
        make_bundle_dir(self.store, "aaa1111")
        os.symlink("aaa1111", self.store / "latest")
        self.deliver()
        self.assertFalse((self.store / "latest").is_symlink())
        self.assertTrue((self.store / "aaa1111" / "BASE.txt").is_file())
        self.check_one_build(self.store, self.full_sha())

    def test_deb_goes_into_latest_with_its_sha256(self):
        deb = Path(self.tmp.name) / "x.deb"
        deb.write_bytes(b"deb")
        full = {k: v for k, v in os.environ.items() if not k.startswith("BARECHAT_")}
        full["BARECHAT_BUNDLE_STORE"] = str(self.store)
        r = subprocess.run(["bash", str(BUILD), "deliver-only", str(self.bundle), str(deb)],
                           cwd=self.repo, env=full, capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("barechat-linux-amd64.deb", (self.store / "latest" / "MANIFEST.sha256").read_text())

    def test_remote_gets_one_build_and_nothing_else_is_touched(self):
        fake = Path(self.tmp.name) / "fakessh"
        fake.write_text('#!/bin/sh\nshift\nexec sh -c "$*"\n')  # like ssh: drop the host, run the joined string in a shell
        fake.chmod(0o755)
        remote = Path(self.tmp.name) / "remote"
        remote.mkdir()
        (remote / "stray.apk").write_text("x")
        make_bundle_dir(remote, "old1234")
        env = {"BARECHAT_BUNDLE_REMOTE": f"somehost:{remote}", "BARECHAT_SSH": str(fake)}
        self.deliver(env)
        self.commit("two")
        self.deliver(env)
        self.assertEqual(self.entries(remote), ["latest", "old1234", "stray.apk"])
        self.check_one_build(remote, self.full_sha())


class CoreId(unittest.TestCase):
    """BASE.txt carries the core-id and core sha256; `verify` prints and checks them."""

    TARGET = "x86_64-unknown-linux-gnu"

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        t = Path(self.tmp.name)
        self.repo = t / "repo"
        for d in ("barechat_core", "ffi-core", "vendor"):
            (self.repo / "native" / d).mkdir(parents=True)
            (self.repo / "native" / d / "f.rs").write_text(d)
        for f in ("core_source_id.cmake", "core_prebuilt.cmake"):
            (self.repo / "native" / f).write_text((REPO / "native" / f).read_text())
        (self.repo / "pubspec.yaml").write_text("name: x\nversion: 1.0.0+1\n")
        git(self.repo, "init", "-q")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "one")
        out = subprocess.run(["cmake", f"-DROOT={self.repo}", "-P",
                              str(self.repo / "native" / "core_source_id.cmake")],
                             capture_output=True, text=True, check=True).stdout
        self.cid = out.split()[1]
        self.lib = b"fake core library"
        self.sha = hashlib.sha256(self.lib).hexdigest()
        self.core_store = t / "corestore"
        bdir = self.core_store / "core" / self.TARGET / self.cid
        bdir.mkdir(parents=True)
        (bdir / "libbarechat_core.so").write_bytes(self.lib)
        (bdir / "MANIFEST").write_text(
            f"source_id={self.cid}\nfile=libbarechat_core.so\nsha256={self.sha}\n")
        self.bundle = t / "bundle"
        (self.bundle / "lib").mkdir(parents=True)
        (self.bundle / "lib" / "libbarechat_core.so").write_bytes(self.lib)
        exe = self.bundle / "barechat"
        exe.write_text("#!/bin/sh\necho barechat 1.0.0\n")
        exe.chmod(0o755)
        self.out = t / "out"

    def run_build(self, *args, core_store=True):
        env = {k: v for k, v in os.environ.items() if not k.startswith("BARECHAT_")}
        env["BARECHAT_BUNDLE_STORE"] = str(self.out)
        if core_store:
            env["BARECHAT_CORE_STORE"] = str(self.core_store)
        return subprocess.run(["bash", str(BUILD), *args], cwd=self.repo, env=env,
                              capture_output=True, text=True, timeout=120)

    def deliver(self, **kw):
        r = self.run_build("deliver-only", str(self.bundle), **kw)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return (self.out / "latest")

    def test_core_id_and_sha_recorded_and_verify_prints_them(self):
        d = self.deliver()
        base = (d / "BASE.txt").read_text()
        self.assertIn(f"core-id={self.cid}\n", base)
        self.assertIn(f"core-sha256={self.sha}\n", base)
        r = self.run_build("verify", str(d))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn(f"core-id={self.cid}", r.stdout)

    def test_verify_fails_on_tampered_core_library(self):
        d = self.deliver()
        (d / "lib" / "libbarechat_core.so").write_bytes(b"tampered")
        r = self.run_build("verify", str(d))
        self.assertNotEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("does not match BASE.txt", r.stderr)

    def test_bundle_core_that_is_not_the_stored_one_is_not_delivered(self):
        (self.bundle / "lib" / "libbarechat_core.so").write_bytes(b"other")
        r = self.run_build("deliver-only", str(self.bundle))
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse((self.out / "latest" / "BASE.txt").exists())

    def test_no_store_records_none_and_verify_still_passes(self):
        d = self.deliver(core_store=False)
        base = (d / "BASE.txt").read_text()
        self.assertIn("core-id=none (built from source)\n", base)
        self.assertNotIn("core-sha256=", base)
        r = self.run_build("verify", str(d), core_store=False)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("core-id=none (built from source)", r.stdout)


class RecipeCallsGuards(unittest.TestCase):
    """The real `build.sh build` must call the guards BEFORE flutter (fake flutter on PATH)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        t = Path(self.tmp.name)
        self.tree = t / "tree"
        self.tree.mkdir()
        # `build` stamps the bundle from HEAD before it calls flutter, so the
        # tree under test must be a checkout: production runs build.sh from
        # the branch's worktree, and a bare directory has no HEAD for the
        # build id to name.
        subprocess.run(["git", "init", "-q", str(self.tree)], check=True)
        subprocess.run(["git", "-C", str(self.tree), "-c", "user.name=build-guard-test",
                        "-c", "user.email=build-guard-test@invalid",
                        "commit", "--allow-empty", "-q", "-m", "tree"], check=True)
        # The preflight requires a prebuilt-core store directory; without
        # BARECHAT_CORE_STORE it defaults to <tree>/../barechat-core/store. An
        # empty one satisfies the preflight, and core_check (which would run
        # native/core_prebuilt.cmake, absent from this bare tree) is skipped
        # because the variable is unset (build() strips every BARECHAT_*).
        (t / "barechat-core" / "store").mkdir(parents=True)
        self.flag = t / "flutter-called"
        fakebin = t / "bin"
        fakebin.mkdir()
        fl = fakebin / "flutter"
        fl.write_text(f'#!/bin/sh\ntouch "{self.flag}"\nexit 0\n')
        fl.chmod(0o755)
        self.fakebin = fakebin
        # The recipe seeds the pinned ONNX and WebRTC archives before it calls
        # flutter, and a missing archive is a hard failure. Fakes of both, each
        # with its own sha256, let the recipe reach the flutter call.
        onnx_tree = t / "onnxruntime-fake"
        inc = onnx_tree / "include"
        inc.mkdir(parents=True)
        (inc / "onnxruntime_cxx_api.h").write_text("/* fake */\n", encoding="utf-8")
        self.onnx_archive = t / "onnxruntime-fake.tgz"
        with tarfile.open(self.onnx_archive, "w:gz") as tf:
            tf.add(onnx_tree, arcname="onnxruntime-fake")
        self.onnx_sha = hashlib.sha256(self.onnx_archive.read_bytes()).hexdigest()
        self.webrtc_archive = t / "libwebrtc-fake.zip"
        self.webrtc_archive.write_bytes(b"fake webrtc archive")
        self.webrtc_sha = hashlib.sha256(self.webrtc_archive.read_bytes()).hexdigest()

    def build(self, extra_env=None):
        env = {k: v for k, v in os.environ.items()
               if not k.startswith("BARECHAT_") and not k.startswith("BG_")}
        env["PATH"] = f"{self.fakebin}:{env['PATH']}"
        env["PUB_CACHE"] = str(Path(self.tmp.name) / "pub")
        env["BARECHAT_ONNX_ARCHIVE"] = str(self.onnx_archive)
        env["BARECHAT_ONNX_SHA256"] = self.onnx_sha
        env["BARECHAT_WEBRTC_ARCHIVE"] = str(self.webrtc_archive)
        env["BARECHAT_WEBRTC_SHA256"] = self.webrtc_sha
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
