#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for native/core_prebuilt.cmake (cmake -P on temp trees) and a TEXT-level
check of the three build files that use it.

The static checks read source text; they do not run gradle or a Flutter build.

Run: python3 scripts/test_core_prebuilt.py
"""
from __future__ import annotations

import hashlib
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml  # PyYAML; scripts/check_ffi_symbols.py needs it too

REPO = Path(__file__).resolve().parent.parent
TARGET = "x86_64-unknown-linux-gnu"
LIB = b"fake core library\n"


def flat(text):
    """cmake wraps long error lines; compare on single-spaced text."""
    return " ".join(text.split())


def cmake_p(script, **defs):
    args = ["cmake"] + [f"-D{k}={v}" for k, v in defs.items()] + ["-P", str(script)]
    return subprocess.run(args, capture_output=True, text=True, timeout=60)


class Base(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.root = self.tmp / "repo"
        for rel in ("native/core_source_id.cmake", "native/core_prebuilt.cmake"):
            (self.root / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REPO / rel, self.root / rel)
        for rel, data in (("native/barechat_core/src/lib.rs", b"v1\n"),
                          ("native/ffi-core/src/lib.rs", b"ffi\n"),
                          ("native/vendor/v/src/lib.rs", b"vendor\n")):
            p = self.root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(data)
        self.store = self.tmp / "store"
        self.dest = self.tmp / "dest"
        self.sid = self.source_id()
        self.bundle = self.store / "core" / TARGET / self.sid
        self.publish(self.sid, LIB)

    def source_id(self):
        r = cmake_p(self.root / "native/core_source_id.cmake", ROOT=self.root)
        return r.stdout.split()[1]

    def publish(self, sid, data, link=True, manifest_sha=None, manifest=True):
        tdir = self.store / "core" / TARGET
        b = tdir / sid
        b.mkdir(parents=True, exist_ok=True)
        (b / "libbarechat_core.so").write_bytes(data)
        sha = manifest_sha or hashlib.sha256(data).hexdigest()
        if manifest:
            (b / "MANIFEST").write_text(
                "# BareChat core library — provenance\n"
                f"source_id={sid}\nrust_target={TARGET}\nfile=libbarechat_core.so\nsha256={sha}\n")
        latest = tdir / "latest"
        if latest.is_symlink() or latest.exists():
            latest.unlink()
        if link:
            latest.symlink_to(sid)
        else:
            latest.write_text(sid + "\n")


class Prebuilt(Base):
    def run_check(self):
        return cmake_p(self.root / "native/core_prebuilt.cmake", ROOT=self.root,
                       STORE=self.store, TARGET=TARGET, DEST=self.dest)

    def test_match_copies_and_prints_line(self):
        r = self.run_check()
        self.assertEqual(r.returncode, 0, r.stderr)
        sha = hashlib.sha256(LIB).hexdigest()
        self.assertEqual(r.stdout, f"core-prebuilt {TARGET} {self.sid} {sha}\n")
        self.assertEqual((self.dest / "libbarechat_core.so").read_bytes(), LIB)

    def set_source(self, text):
        (self.root / "native/barechat_core/src/lib.rs").write_bytes(text)
        return self.source_id()

    def test_latest_as_plain_file_is_reported_not_used(self):
        # latest does not select the bundle any more; for an id with no bundle
        # the error still says what latest points at, also when it is a file.
        self.publish(self.sid, LIB, link=False)
        self.assertFalse((self.store / "core" / TARGET / "latest").is_symlink())
        self.assertEqual(self.run_check().returncode, 0)
        other = self.set_source(b"other source\n")
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(f"latest points at: {self.sid}", flat(r.stderr))
        self.assertIn(other, r.stderr)

    def test_two_ids_coexist_each_build_takes_its_own(self):
        # master = A (latest), branch = B (candidate); sources decide, not latest.
        a = self.sid
        b = self.set_source(b"branch source\n")
        self.assertNotEqual(a, b)
        lib_b = b"branch core\n"
        tdir = self.store / "core" / TARGET
        latest_a = os.readlink(tdir / "latest")
        self.publish(b, lib_b)  # publish() repoints latest at B ...
        (tdir / "latest").unlink()
        (tdir / "latest").symlink_to(a)  # ... put it back: latest=A, B only by id
        (tdir / "candidate").symlink_to(b)
        self.assertEqual(latest_a, a)
        # sources = B -> B although latest says A
        r = self.run_check()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((self.dest / "libbarechat_core.so").read_bytes(), lib_b)
        self.assertEqual(r.stdout.split()[2], b)
        # sources = A -> A
        shutil.rmtree(self.dest)
        self.assertEqual(self.set_source(b"v1\n"), a)
        r = self.run_check()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((self.dest / "libbarechat_core.so").read_bytes(), LIB)
        self.assertEqual(r.stdout.split()[2], a)
        # sources = C -> refused, mentions C, the command and where latest points
        shutil.rmtree(self.dest)
        c = self.set_source(b"third source\n")
        self.assertNotIn(c, (a, b))
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(f"no prebuilt core for source_id {c}", flat(r.stderr))
        self.assertIn(f"scripts/build-core.sh {TARGET} [--candidate]", flat(r.stderr))
        self.assertIn(f"latest points at: {a}", flat(r.stderr))
        self.assertFalse(self.dest.exists())

    def test_manifest_with_foreign_source_id_is_refused(self):
        m = self.bundle / "MANIFEST"
        m.write_text(m.read_text().replace(f"source_id={self.sid}", "source_id=" + "0" * 64))
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("does not match the sources", r.stderr)
        self.assertFalse((self.dest / "libbarechat_core.so").exists())

    def test_changed_source_byte_fails_with_both_ids(self):
        (self.root / "native/vendor/v/src/lib.rs").write_bytes(b"vendoR\n")
        now = self.source_id()
        self.assertNotEqual(now, self.sid)
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(now, r.stderr)
        self.assertIn(self.sid, r.stderr)
        self.assertIn(f"scripts/build-core.sh {TARGET}", r.stderr)
        self.assertFalse((self.dest / "libbarechat_core.so").exists())
        self.assertNotIn("core-prebuilt ", r.stdout)

    def test_no_manifest_fails_with_command(self):
        (self.bundle / "MANIFEST").unlink()
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("MANIFEST", r.stderr)
        self.assertIn(f"scripts/build-core.sh {TARGET}", r.stderr)
        self.assertFalse(self.dest.exists())

    def test_no_store_at_all_fails_with_command(self):
        shutil.rmtree(self.store)
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(f"scripts/build-core.sh {TARGET}", r.stderr)

    def test_replaced_library_fails_on_sha(self):
        (self.bundle / "libbarechat_core.so").write_bytes(b"tampered\n")
        r = self.run_check()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("sha256", r.stderr)
        self.assertFalse((self.dest / "libbarechat_core.so").exists())

    def test_relative_script_path_still_runs_check(self):
        r = subprocess.run(["cmake", f"-DROOT={self.root}", f"-DSTORE={self.store}",
                            f"-DTARGET={TARGET}", f"-DDEST={self.dest}",
                            "-P", "native/core_prebuilt.cmake"],
                           cwd=self.root, capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("core-prebuilt ", r.stdout)


class IncludeMode(Base):
    """barechat_core_prebuilt() from a CMakeLists: the check is a BUILD step."""

    def configure(self):
        proj = self.tmp / "proj"
        proj.mkdir(exist_ok=True)
        (proj / "CMakeLists.txt").write_text(
            "cmake_minimum_required(VERSION 3.17)\nproject(t NONE)\n"
            f'include("{self.root}/native/core_prebuilt.cmake")\n'
            f'barechat_core_prebuilt(core ROOT "{self.root}" STORE "{self.store}"\n'
            f'  RUST_TARGET {TARGET} DEST "{self.tmp}/out")\n')
        r = subprocess.run(["cmake", "-S", str(proj), "-B", str(self.tmp / "bld")],
                           capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)

    def build(self):
        return subprocess.run(["cmake", "--build", str(self.tmp / "bld")],
                              capture_output=True, text=True, timeout=60)

    def test_source_change_after_configure_fails_the_build(self):
        self.configure()
        r = self.build()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual((self.tmp / "out/libbarechat_core.so").read_bytes(), LIB)
        (self.root / "native/barechat_core/src/lib.rs").write_bytes(b"v2\n")
        r = self.build()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("no prebuilt core for source_id", r.stdout + r.stderr)


def block_before_else(text: str, marker: str) -> str:
    """Text of the `if(... marker ...)` branch, up to its top-level else()."""
    start = text.index(marker)
    ends = [i for i in (text.find("\nelse()", start), text.find("\n} else {", start)) if i >= 0]
    end = min(ends)
    return text[start:end]


class StaticBuildFiles(unittest.TestCase):
    """TEXT checks only: nothing here runs cmake configure, gradle or flutter."""

    def test_cmakelists_cargo_only_under_flag(self):
        for rel in ("linux/CMakeLists.txt", "windows/CMakeLists.txt"):
            with self.subTest(rel=rel):
                text = (REPO / rel).read_text()
                lines = [l for l in text.splitlines()
                         if re.search(r"COMMAND\s+cargo\s+build", l)]
                self.assertEqual(len(lines), 1)
                guarded = block_before_else(
                    text, 'if("$ENV{BARECHAT_CORE_BUILD_FROM_SOURCE}" STREQUAL "1")')
                self.assertIn(lines[0], guarded)
                after = text[text.index(guarded) + len(guarded):]
                self.assertNotRegex(after, r"COMMAND\s+cargo")
                self.assertIn("barechat_core_prebuilt(barechat_core_rust", after)

    def test_gradle_plugin_only_under_flag(self):
        text = (REPO / "android/rust_builder/build.gradle").read_text()
        applies = [l for l in text.splitlines() if "cargokit/gradle/plugin.gradle" in l
                   and l.strip().startswith("apply")]
        self.assertEqual(len(applies), 1)
        guarded = block_before_else(
            text, 'if (System.getenv("BARECHAT_CORE_BUILD_FROM_SOURCE") == "1")')
        self.assertIn(applies[0], guarded)
        self.assertIn("core_prebuilt.cmake", text.split("} else {", 1)[1])


def strings(node):
    if isinstance(node, str):
        yield node
    elif isinstance(node, dict):
        for v in node.values():
            yield from strings(v)
    elif isinstance(node, list):
        for v in node:
            yield from strings(v)


class CiEnv(unittest.TestCase):
    """Every CI job that runs a Flutter build/drive/integration test must see
    BARECHAT_CORE_BUILD_FROM_SOURCE=1: CI has no shared core store. Parsed with
    yaml, looking at the job's steps text, not at job names."""

    FILES = ("build.yml", "release.yaml", "integrate.yaml")
    # `tool/linux/build.sh` is the release Linux recipe: it calls `flutter build linux`
    # itself, so a job that runs it is a Flutter build too.
    USES_FLUTTER = re.compile(r"flutter\S*\s+(build|drive)\b|integration_test|tool/linux/build\.sh")

    def jobs(self):
        for f in self.FILES:
            doc = yaml.safe_load((REPO / ".github/workflows" / f).read_text())
            wf_env = doc.get("env") or {}
            for name, job in doc["jobs"].items():
                text = "\n".join(strings(job.get("steps", [])))
                yield f, name, bool(self.USES_FLUTTER.search(text)), {**wf_env, **(job.get("env") or {})}

    def test_flutter_jobs_build_core_from_source(self):
        flutter_jobs = []
        for f, name, uses, env in self.jobs():
            if uses:
                flutter_jobs.append((f, name))
                with self.subTest(job=f"{f}:{name}"):
                    self.assertEqual(str(env.get("BARECHAT_CORE_BUILD_FROM_SOURCE")), "1")
        # not vacuous: the detector must actually find the known jobs
        names = {n for _, n in flutter_jobs}
        for known in ("build", "build_apk", "build_linux", "build_windows", "deploy_playstore",
                      "build_debug_apk", "build_debug_linux", "integration_test"):
            self.assertIn(known, names)


def step_order(steps):
    """Indexes of the three steps that matter in a Windows release job: the
    Flutter build, the VC++ runtime copy, the packaging. None when absent."""
    def find(pattern):
        for i, step in enumerate(steps):
            if re.search(pattern, step.get("run", "") or ""):
                return i
        return None
    return (find(r"flutter\s+build\s+windows"),
            find(r"copy-vc-runtime\.ps1"),
            find(r"package\.ps1|Compress-Archive"))


def runtime_copied_between(steps):
    build, copy, package = step_order(steps)
    return None not in (build, copy, package) and build < copy < package


class WindowsRuntimeBundle(unittest.TestCase):
    """The Windows zip must carry the VC++ runtime: the copy has to sit after
    `flutter build windows` (it needs the Release directory) and before the
    packaging step (or the zip is made without it). Text-level, like CiEnv."""

    def steps(self):
        doc = yaml.safe_load((REPO / ".github/workflows/release.yaml").read_text())
        return doc["jobs"]["build_windows"]["steps"]

    def test_copy_step_between_build_and_packaging(self):
        self.assertTrue(runtime_copied_between(self.steps()))

    def test_detector_rejects_wrong_orders(self):
        # falsify the check itself, both ways it can be wrong
        steps = self.steps()
        build, copy, package = step_order(steps)
        swapped = list(steps)
        swapped[copy], swapped[package] = swapped[package], swapped[copy]
        self.assertFalse(runtime_copied_between(swapped))
        without = [s for i, s in enumerate(steps) if i != copy]
        self.assertFalse(runtime_copied_between(without))

    def test_build_recipe_copies_runtime_for_release_only(self):
        text = (REPO / "tool/windows/build.ps1").read_text()
        self.assertRegex(text, r'if \(\$Configuration -eq "Release"\) \{\s+\$copyRuntime = .*copy-vc-runtime\.ps1')


if __name__ == "__main__":
    unittest.main()
