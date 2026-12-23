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

import datetime
import hashlib
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

# START_TEST_BUILD_CORE
# purpose: Tests of scripts/build-core.sh with a stub cargo, rustc and NDK: refusals,
#   MANIFEST content, pins, per-target cargo dirs, store retention and cleanup.
# intent: Each rule of the recipe has a test that is red without the rule.
# context: Real cargo is never run; the stub cargo writes a fake library.
# END_TEST_BUILD_CORE

REPO = Path(__file__).resolve().parent.parent
HEADER = "# BareChat core library — provenance"
TARGET = "x86_64-unknown-linux-gnu"
PINNED = (REPO / "scripts/core-rustc-version").read_text().splitlines()[0]

STUB_CARGO = r"""#!/bin/sh
echo "$@" >> "$STUB_LOG"
P=release
while [ $# -gt 0 ]; do case "$1" in --profile=*) P="${1#--profile=}";; --target) T="$2";; --manifest-path) M="$2";; esac; shift; done
case "$T" in *windows*) L=barechat_core.dll;; *) L=libbarechat_core.so;; esac
mkdir -p "$CARGO_TARGET_DIR/$T/$P"
printf '%s' "${CARGO_ENCODED_RUSTFLAGS-}" > "$STUB_LOG.flags"
cat "$(dirname "$M")/src/lib.rs" > "$CARGO_TARGET_DIR/$T/$P/$L"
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
        for rel in ("scripts/build-core.sh", "scripts/build_guard.sh", "scripts/core-rustc-version", "scripts/core-ndk-version",
                    "scripts/core_remap_flags.sh", "scripts/core_shared_tree.sh", "native/core_source_id.cmake"):
            d = self.repo / rel
            d.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REPO / rel, d)
        self.write("native/barechat_core/src/lib.rs", "v1\n")
        self.write("native/barechat_core/Cargo.toml", "[package]\n")
        self.write("native/ffi-core/src/lib.rs", "ffi\n")
        self.write("native/vendor/v/src/lib.rs", "vendor\n")
        self.write("scripts/check_ffi_symbols.py",
                   "import os,sys\nsys.exit(int(os.environ.get('STUB_SYMCHECK_RC','0')))\n")
        self.write("scripts/check_core_lints.sh", "#!/bin/sh\nexit ${STUB_LINT_RC:-0}\n")
        (self.repo / "scripts/check_core_lints.sh").chmod(0o755)
        self.write(".gitignore", ".barechat-build-tree\n")
        (self.repo / ".barechat-build-tree").write_text("")
        git(self.repo, "init", "-q")
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "init")
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        for name, body in (("cargo", STUB_CARGO), ("rustc", f"#!/bin/sh\n[ \"$1 $2\" = '--print sysroot' ] && echo /stub/sysroot || echo '{PINNED}'\n")):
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
        return sorted(p.name for p in self.tdir().iterdir() if p.is_dir() and not p.is_symlink() and p.name != "pins")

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

    def test_lint_guard_failure_publishes_nothing(self):
        r = self.build(env={"STUB_LINT_RC": "1"})
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("check_core_lints.sh", r.stderr)
        self.assertEqual(self.ids(), [])
        self.assertFalse((self.tdir() / "latest").exists())

    def test_unknown_android_target_refused(self):
        r = run(["bash", str(self.repo / "scripts/build-core.sh"), "riscv64-linux-android"],
                self.repo, self.env)
        self.assertNotEqual(r.returncode, 0)
        self.assertFalse(self.log.exists())

    # ---- one cargo dir shared by several work trees ----------------------
    # purpose: A check profile gets the same rustflags in every tree, release still remaps the tree.
    def test_check_profile_flags_do_not_name_the_tree(self):
        flags = Path(str(self.log) + ".flags")
        r = self.build(env={"BARECHAT_CORE_PROFILE": "check-fast"})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn(str(self.repo.resolve()), flags.read_text())
        self.assertEqual(self.build().returncode, 0)
        self.assertIn(f"{self.repo.resolve()}=/barechat", flags.read_text())

    # purpose: After another tree used the dir, workspace members are rebuilt and registry units stay.
    def test_shared_dir_drops_member_fingerprints_of_another_tree(self):
        self.write("native/barechat_core/Cargo.toml", '[package]\nname = "barechat_core"\n')
        self.write("native/barechat_core/vendor/h/Cargo.toml", '[package]\nname = "hub"\n\n[[bin]]\nname = "tool"\n')
        ct = self.tmp / "tgt" / "by-target" / TARGET
        names = ("barechat_core", "hub", "hub-rooms", "tool", "serde")
        fps = [ct / sub / ".fingerprint" / f"{n}-0123456789abcdef"
               for sub in ("check-fast", f"{TARGET}/check-fast") for n in names]

        def build_and_list():
            for f in fps:
                f.mkdir(parents=True, exist_ok=True)
            r = self.build("--allow-dirty", env={"BARECHAT_CORE_PROFILE": "check-fast"})
            self.assertEqual(r.returncode, 0, r.stderr)
            return sorted({f.name.rsplit("-", 1)[0] for f in fps if not f.exists()})

        self.assertEqual(build_and_list(), ["barechat_core", "hub"])  # dir of unknown origin
        self.assertEqual(build_and_list(), [])                        # same tree again
        (ct / ".tree-check-fast").write_text("/another/tree\n")
        self.assertEqual(build_and_list(), ["barechat_core", "hub"])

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
        self.assertEqual(m["rustc"], PINNED)
        self.assertRegex(m["built_at"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
        self.assertEqual(os.readlink(self.tdir() / "latest"), sid)
        self.assertFalse((self.tdir() / "candidate").exists())
        args = self.log.read_text()
        for flag in ("build --release --locked", f"--target {TARGET}"):
            self.assertIn(flag, args)

    # purpose: MANIFEST and the log line carry started_at, finished_at and a measured duration_s.
    def test_manifest_and_log_carry_timing(self):
        # The stub cargo sleeps, so the duration is a measured one, not zero.
        (self.bin / "cargo").write_text(STUB_CARGO + "sleep 2\n")
        r = self.build()
        self.assertEqual(r.returncode, 0, r.stderr)
        (sid,) = self.ids()
        _, m = self.manifest(sid)
        fmt = "%Y-%m-%dT%H:%M:%SZ"
        t0 = datetime.datetime.strptime(m["started_at"], fmt)
        t1 = datetime.datetime.strptime(m["finished_at"], fmt)
        self.assertEqual(int(m["duration_s"]), int((t1 - t0).total_seconds()))
        self.assertGreaterEqual(int(m["duration_s"]), 2)
        self.assertEqual(m["built_at"], m["finished_at"])
        self.assertIn(f"{m['duration_s']} с", r.stdout)
        self.assertIn(m["started_at"], r.stdout)

    # purpose: A rustc other than the pinned one is refused before cargo runs.
    def test_rustc_mismatch_refused_before_build(self):
        (self.bin / "rustc").write_text("#!/bin/sh\necho 'rustc 1.0.0 (other 2020-01-01)'\n")
        r = self.build()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("rustc не совпадает", r.stderr)
        self.assertIn("rustc 1.0.0", r.stderr)
        self.assertFalse(self.log.exists(), "cargo must not run")
        self.assertEqual(self.ids(), [])

    # purpose: build_machine comes from the environment and cargo version is recorded.
    def test_manifest_has_build_machine_from_env(self):
        r = self.build(env={"BARECHAT_BUILD_MACHINE": "m-one"})
        self.assertEqual(r.returncode, 0, r.stderr)
        (sid,) = self.ids()
        self.assertEqual(self.manifest(sid)[1]["build_machine"], "m-one")
        self.assertIn("cargo=", (self.tdir() / sid / "MANIFEST").read_text())

    # purpose: Without the variable, build_machine is the word unset.
    def test_build_machine_unset_marker(self):
        r = self.build()
        (sid,) = self.ids()
        self.assertEqual(self.manifest(sid)[1]["build_machine"], "unset")

    # ---- per-target dir, stable cache key, NDK pin ------------------------
    def android(self, rev, tdir=None, target="aarch64-linux-android"):
        ndk = self.tmp / f"ndk-{rev}"
        bin_ = ndk / "toolchains/llvm/prebuilt/linux-x86_64/bin"
        bin_.mkdir(parents=True, exist_ok=True)
        (ndk / "source.properties").write_text(f"Pkg.Desc = Android NDK\nPkg.Revision = {rev}\n")
        for n in ("clang", "clang++", "llvm-ar", "llvm-ranlib"):
            (bin_ / n).write_text("")
        self.write("android/app/build.gradle.kts", "minSdk = 24\n")
        (self.bin / "cargo").write_text(STUB_CARGO.replace('echo "$@" >> "$STUB_LOG"', 'echo "$@" >> "$STUB_LOG"; [ "$1" = build ] || exit 0') + 'echo "$CARGO_TARGET_DIR" > "$STUB_LOG.dir"\n'
                                        'printf "%s" "$CARGO_ENCODED_RUSTFLAGS" | tr "\\\\037" " " > "$STUB_LOG.rf"\n')
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-qm", "android", "--allow-empty")
        e = dict(self.env, ANDROID_NDK_HOME=str(ndk))
        if tdir:
            e["BARECHAT_CORE_TARGET_DIR"] = tdir
        return run(["bash", str(self.repo / "scripts/build-core.sh"), target], self.repo, e)

    # purpose: An NDK other than the pinned revision is refused before cargo runs.
    def test_ndk_mismatch_refused_before_build(self):
        r = self.android("27.0.12077973")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("NDK не совпадает", r.stderr)
        self.assertFalse(self.log.exists(), "cargo must not run")

    # purpose: The libgcc -L path does not depend on the NDK major, and cargo gets the per-target dir.
    def test_ndk_pinned_version_builds_with_stable_rustflags(self):
        pin = (REPO / "scripts/core-ndk-version").read_text().strip()
        r = self.android(pin)
        self.assertEqual(r.returncode, 0, r.stderr)
        rf = Path(str(self.log) + ".rf").read_text()
        tgt = (self.tmp / "tgt").resolve()
        # no NDK major and no repo-relative spelling in the cache key
        # the shared helper's three remap pairs first, then the NDK -L, nothing else
        self.assertEqual(rf, f"--remap-path-prefix={Path.home()}/.cargo=/cargo --remap-path-prefix=/stub/sysroot=/rustc "
                             f"--remap-path-prefix={self.repo.resolve()}=/barechat -L {tgt}/cargokit/libgcc_workaround/unwind")
        self.assertEqual(Path(str(self.log) + ".dir").read_text().strip(),
                         f"{tgt}/by-target/aarch64-linux-android")

    # purpose: Two spellings of one target dir give identical RUSTFLAGS.
    def test_target_dir_spelling_does_not_change_rustflags(self):
        pin = (REPO / "scripts/core-ndk-version").read_text().strip()
        real = self.tmp / "real"
        real.mkdir()
        (self.tmp / "alias").symlink_to(real)
        self.assertEqual(self.android(pin, tdir=str(self.tmp / "alias")).returncode, 0)
        rf1 = Path(str(self.log) + ".rf").read_text()
        self.assertEqual(self.android(pin, tdir=f"{real}/x/..").returncode, 0)
        self.assertEqual(rf1, Path(str(self.log) + ".rf").read_text())
        self.assertIn(str(real), rf1)

    # purpose: The first build seeds the per-target dir from the old layout and does not seed again.
    def test_first_build_seeds_per_target_dir_from_legacy_layout(self):
        legacy = self.tmp / "tgt"
        (legacy / TARGET / "release/deps").mkdir(parents=True)
        (legacy / TARGET / "release/deps/marker").write_text("warm")
        (legacy / "release").mkdir()
        (legacy / "release/host").write_text("h")
        r = self.build()
        self.assertEqual(r.returncode, 0, r.stderr)
        ct = legacy.resolve() / "by-target" / TARGET
        self.assertEqual((ct / TARGET / "release/deps/marker").read_text(), "warm")
        self.assertEqual((ct / "release/host").read_text(), "h")
        self.assertFalse((legacy / TARGET).exists(), "legacy goes after the successful build (see the legacy-removal test)")
        # a second build must not seed again over a changed dir
        (ct / TARGET / "release/deps/marker").write_text("changed")
        self.commit("native/barechat_core/src/lib.rs", "v2\n")
        self.assertEqual(self.build().returncode, 0)
        self.assertEqual((ct / TARGET / "release/deps/marker").read_text(), "changed")

    # purpose: Two candidate builds in a row leave one candidate id besides latest.
    def test_two_candidates_in_a_row_leave_one_candidate_id(self):
        self.assertEqual(self.build().returncode, 0)
        (master,) = self.ids()
        self.commit("native/barechat_core/src/lib.rs", "c1\n")
        self.assertEqual(self.build("--candidate").returncode, 0)
        self.commit("native/barechat_core/src/lib.rs", "c2\n")
        self.assertEqual(self.build("--candidate").returncode, 0)
        ids = self.ids()
        self.assertEqual(len(ids), 2, ids)
        cand = os.readlink(self.tdir() / "candidate")
        self.assertEqual(os.readlink(self.tdir() / "latest"), master)
        self.assertEqual(sorted(ids), sorted([master, cand]))

    # purpose: --promote makes the candidate latest, drops the pointer and the old id.
    def test_promote_makes_candidate_latest_and_removes_it(self):
        self.assertEqual(self.build().returncode, 0)
        self.commit("native/barechat_core/src/lib.rs", "c1\n")
        self.assertEqual(self.build("--candidate").returncode, 0)
        cand = os.readlink(self.tdir() / "candidate")
        r = self.build("--promote")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(os.readlink(self.tdir() / "latest"), cand)
        self.assertFalse((self.tdir() / "candidate").is_symlink())
        self.assertEqual(self.ids(), [cand])
        r = self.build("--promote")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("нет candidate", r.stderr)

    # purpose: Over the size ceiling the build trims incremental, else wipes and rebuilds from zero.
    def test_target_dir_over_ceiling_trims_incremental_or_wipes(self):
        ct = self.tmp / "tgt" / "by-target" / TARGET
        (ct / TARGET / "release/incremental/x").mkdir(parents=True)
        (ct / TARGET / "release/incremental/x/big").write_bytes(b"0" * 3 * 1024 * 1024)
        r = self.build(env={"BARECHAT_CORE_TARGET_MAX_MB": "2"})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("убираю incremental", r.stdout)
        self.assertFalse((ct / TARGET / "release/incremental").exists())
        # nothing trimmable: wipes and rebuilds from zero, cargo runs
        self.log.unlink()
        (ct / TARGET / "release/deps").mkdir(parents=True, exist_ok=True)
        (ct / TARGET / "release/deps/big").write_bytes(b"0" * 3 * 1024 * 1024)
        self.commit("native/barechat_core/src/lib.rs", "v9\n")
        r = self.build(env={"BARECHAT_CORE_TARGET_MAX_MB": "2"})
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("wipe-пересборки", r.stdout)
        self.assertTrue(self.log.exists(), "cargo must run after wipe")
        used = int(subprocess.run(["du", "-sm", str(ct)], capture_output=True, text=True).stdout.split()[0])
        self.assertLess(used, 2)
        self.assertNotIn("уберите устаревшее вручную", r.stdout + r.stderr)

    # purpose: Old-layout dirs are removed only after a successful build; by-target is never touched.
    def test_legacy_dir_removed_only_after_success(self):
        legacy = self.tmp / "tgt"
        (legacy / TARGET / "release/deps").mkdir(parents=True)
        (legacy / TARGET / "release/deps/m").write_text("x")
        (legacy / "release/deps").mkdir(parents=True)
        (legacy / "other-triple/release").mkdir(parents=True)
        # a failed build (symbol check) keeps every legacy dir
        r = self.build(env={"STUB_SYMCHECK_RC": "1"})
        self.assertNotEqual(r.returncode, 0)
        self.assertTrue((legacy / TARGET).is_dir())
        # success: this target's old dir goes, the shared one stays while
        # another legacy per-target dir exists, by-target stays
        r = self.build()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse((legacy / TARGET).exists())
        self.assertTrue((legacy / "release/deps").is_dir())
        self.assertTrue((legacy / "other-triple/release").is_dir())
        self.assertTrue((legacy / "by-target" / TARGET).is_dir())
        # the last legacy dir gone: the shared host dir goes too
        shutil.rmtree(legacy / "other-triple")
        self.commit("native/barechat_core/src/lib.rs", "v5\n")
        self.assertEqual(self.build().returncode, 0)
        self.assertFalse((legacy / "release").exists())
        self.assertTrue((legacy / "by-target" / TARGET).is_dir())

    # purpose: The next candidate build evicts an old candidate bundle left by a trial.
    def test_next_candidate_build_evicts_an_old_candidate_id(self):
        # an old candidate bundle placed by hand (as a trial build leaves it)
        self.assertEqual(self.build().returncode, 0)
        (latest,) = self.ids()
        old = "ab" * 32
        d = self.tdir() / old
        d.mkdir()
        (d / "MANIFEST").write_text(HEADER + "\nsource_id=" + old + "\n")
        os.symlink(old, self.tdir() / "candidate")
        self.commit("native/barechat_core/src/lib.rs", "next\n")
        self.assertEqual(self.build("--candidate").returncode, 0)
        self.assertFalse(d.exists(), "old candidate id must be evicted")
        self.assertEqual(os.readlink(self.tdir() / "latest"), latest)
        self.assertEqual(len(self.ids()), 2)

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

    # ---- run pins ---------------------------------------------------------
    def fake_bundle(self, sid):
        d = self.tdir() / sid
        d.mkdir(parents=True, exist_ok=True)
        (d / "MANIFEST").write_text(HEADER + "\nsource_id=" + sid + "\n")

    def pin(self, name, text, age_min=0):
        pd = self.tdir() / "pins"
        pd.mkdir(parents=True, exist_ok=True)
        f = pd / name
        f.write_text(text)
        if age_min:
            t = datetime.datetime.now().timestamp() - age_min * 60
            os.utime(f, (t, t))
        return f

    def three_ids(self):
        """latest=A (plain build), candidate=B; returns (A, B)."""
        self.assertEqual(self.build().returncode, 0)
        a = os.readlink(self.tdir() / "latest")
        self.commit("native/barechat_core/src/lib.rs", "v2\n")
        self.assertEqual(self.build("--candidate").returncode, 0)
        return a, os.readlink(self.tdir() / "candidate")

    def test_pinned_id_survives_a_candidate_build(self):
        a, b = self.three_ids()
        c = "c" * 64
        self.fake_bundle(c)
        self.pin("run-aaaaaaaaaaaa", c + "\n")
        self.commit("native/barechat_core/src/lib.rs", "v3\n")
        self.assertEqual(self.build("--candidate").returncode, 0)
        d = os.readlink(self.tdir() / "candidate")
        self.assertEqual(self.ids(), sorted([a, c, d]))
        self.assertNotIn(b, self.ids())
        self.assertTrue((self.tdir() / "pins" / "run-aaaaaaaaaaaa").is_file())

    def test_stale_pin_protects_nothing_and_is_deleted(self):
        a, b = self.three_ids()
        c = "c" * 64
        self.fake_bundle(c)
        f = self.pin("run-old", c + "\n", age_min=721)
        self.commit("native/barechat_core/src/lib.rs", "v3\n")
        self.assertEqual(self.build("--candidate").returncode, 0)
        self.assertNotIn(c, self.ids())
        self.assertFalse(f.exists())

    def test_pin_max_age_is_configurable(self):
        a, b = self.three_ids()
        c = "c" * 64
        self.fake_bundle(c)
        self.pin("run-x", c + "\n", age_min=10)
        self.commit("native/barechat_core/src/lib.rs", "v3\n")
        self.assertEqual(self.build("--candidate", env={"BARECHAT_CORE_PIN_MAX_MIN": "5"}).returncode, 0)
        self.assertNotIn(c, self.ids())

    def test_malformed_pin_protects_nothing_and_does_not_crash(self):
        a, b = self.three_ids()
        c = "c" * 64
        self.fake_bundle(c)
        self.pin("run-short", "abc123\n")
        self.pin("run-upper", "C" * 64 + "\n")
        self.pin("run-empty", "")
        self.pin("run-long", c + "ff\n")
        self.commit("native/barechat_core/src/lib.rs", "v3\n")
        r = self.build("--candidate")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn(c, self.ids())
        self.assertNotIn(b, self.ids())
        self.assertTrue((self.tdir() / "pins").is_dir())

    def test_promote_keeps_pinned_ids(self):
        a, b = self.three_ids()
        c = "c" * 64
        self.fake_bundle(c)
        self.pin("run-p", c + "\n")
        r = run(["bash", str(self.repo / "scripts/build-core.sh"), TARGET, "--promote"], self.repo, dict(self.env))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.ids(), sorted([b, c]))
        self.assertEqual(os.readlink(self.tdir() / "latest"), b)


if __name__ == "__main__":
    unittest.main()
