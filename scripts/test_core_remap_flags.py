#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fast tests of scripts/core_remap_flags.sh (flag composition, no cargo run).

Run: python3 scripts/test_core_remap_flags.py
"""
from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
HELPER = REPO / "scripts/core_remap_flags.sh"
US = "\x1f"

# START_TEST_CORE_REMAP_FLAGS
# purpose: The three --remap-path-prefix pairs (cargo home, sysroot, repo root) are
#   composed, appended to existing flags, deterministic and not doubled.
# intent: Each rule is red without it; rustc is a stub that prints a fixed sysroot.
# END_TEST_CORE_REMAP_FLAGS


class RemapFlags(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.tmp = Path(t.name).resolve()
        (self.tmp / "bin").mkdir()
        self.sysroot = self.tmp / "rustup/tc"
        self.sysroot.mkdir(parents=True)
        stub = self.tmp / "bin/rustc"
        stub.write_text(f'#!/bin/sh\n[ "$1 $2" = "--print sysroot" ] && echo "{self.sysroot}" || exit 3\n')
        stub.chmod(0o755)
        self.root = self.tmp / "work/repo"
        self.root.mkdir(parents=True)
        self.home = self.tmp / "home"
        self.home.mkdir()

    def sh(self, body, **env):
        e = {"PATH": f"{self.tmp}/bin:/usr/bin:/bin", "HOME": str(self.home)}
        e.update(env)
        r = subprocess.run(["bash", "-c", f'. "{HELPER}"; {body}'], env=e,
                           capture_output=True, text=True, timeout=30)
        return r

    def flags(self, **env):
        r = self.sh(f'core_remap_flags "{self.root}"', **env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.splitlines()

    def test_three_pairs_default_cargo_home(self):
        self.assertEqual(self.flags(), [
            f"--remap-path-prefix={self.home}/.cargo=/cargo",
            f"--remap-path-prefix={self.sysroot}=/rustc",
            f"--remap-path-prefix={self.root}=/barechat"])

    def test_cargo_home_env_wins(self):
        ch = self.tmp / "elsewhere"
        ch.mkdir()
        self.assertIn(f"--remap-path-prefix={ch}=/cargo", self.flags(CARGO_HOME=str(ch)))
        self.assertNotIn(f"--remap-path-prefix={self.home}/.cargo=/cargo", self.flags(CARGO_HOME=str(ch)))

    def test_symlinked_root_mapped_under_both_spellings(self):
        link = self.tmp / "link"
        link.symlink_to(self.root)
        r = self.sh(f'core_remap_flags "{link}"')
        self.assertIn(f"--remap-path-prefix={link}=/barechat", r.stdout)
        self.assertIn(f"--remap-path-prefix={self.root}=/barechat", r.stdout)

    def apply(self, **env):
        r = self.sh(f'core_remap_apply "{self.root}"; core_remap_apply "{self.root}"; printf %s "$CARGO_ENCODED_RUSTFLAGS"', **env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.split(US)

    def test_apply_appends_to_encoded_and_is_idempotent(self):
        out = self.apply(CARGO_ENCODED_RUSTFLAGS=f"-L{US}/x")
        self.assertEqual(out[:2], ["-L", "/x"])
        self.assertEqual(len(out), 5)  # 2 kept + 3 pairs, second call added nothing
        self.assertEqual(out, self.apply(CARGO_ENCODED_RUSTFLAGS=f"-L{US}/x"))  # deterministic

    def test_apply_folds_plain_rustflags(self):
        out = self.apply(RUSTFLAGS="-C  debuginfo=1")
        self.assertEqual(out[:2], ["-C", "debuginfo=1"])
        self.assertEqual(len(out), 5)

    def test_encoded_beats_plain_like_cargo(self):
        out = self.apply(CARGO_ENCODED_RUSTFLAGS="-Ca", RUSTFLAGS="-Cb")
        self.assertEqual(out[0], "-Ca")
        self.assertNotIn("-Cb", out)

    def test_failing_rustc_is_an_error_not_an_empty_flag(self):
        (self.tmp / "bin/rustc").write_text("#!/bin/sh\nexit 1\n")
        r = self.sh(f'core_remap_apply "{self.root}"')
        self.assertNotEqual(r.returncode, 0)

    def test_every_release_build_path_sources_the_helper(self):
        for rel in ("scripts/build-core.sh", "scripts/build_rust.sh", "scripts/headless_gate.sh"):
            self.assertIn("core_remap_apply", (REPO / rel).read_text(), rel)
        self.assertIn("core_remap_rustflags", (REPO / "windows/CMakeLists.txt").read_text())
        self.assertIn("remapFlagsFor(", (REPO / "native/cargokit/build_tool/lib/src/builder.dart").read_text())


if __name__ == "__main__":
    unittest.main()
