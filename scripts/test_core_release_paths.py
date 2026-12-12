#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""A release-built Rust core carries no host path (slow: a real cargo release build).

Builds native/barechat_core in release for the host through scripts/build_rust.sh
(the helper every pipeline build uses) into BARECHAT_REMAP_TARGET_DIR, then reads
the library's printable strings. It must hold none of: $HOME, CARGO_HOME, the rustc
sysroot, the work tree; it must hold the remapped prefix /cargo/registry/src/.
The control build is the same cargo release build WITHOUT the helper: its strings
must hold those paths, which proves the check can fail.

Slow (full dependency graph, twice): runs only with BARECHAT_RUN_RELEASE_BUILD_TEST=1.
Run: BARECHAT_RUN_RELEASE_BUILD_TEST=1 BARECHAT_REMAP_TARGET_DIR=/private/var/tmp/bcb/remap-target \
     python3 scripts/test_core_release_paths.py
"""
from __future__ import annotations

import os
import re
import subprocess
import sys
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
CRATE = REPO / "native/barechat_core"
# The core is built with the pinned toolchain (scripts/core-rustc-version), as build-core.sh does.
os.environ.setdefault("RUSTUP_TOOLCHAIN", re.search(r"rustc (\d+\.\d+\.\d+)", (REPO / "scripts/core-rustc-version").read_text()).group(1))
BASE = Path(os.environ.get("BARECHAT_REMAP_TARGET_DIR", "/private/var/tmp/bcb/remap-target"))

# START_TEST_CORE_RELEASE_PATHS
# purpose: Prove with the real library, not with the flag list, that no host path is left.
# intent: Positive build through the helper must be clean; the plain build must leak.
# END_TEST_CORE_RELEASE_PATHS


def lib_name():
    if sys.platform == "darwin":
        return "libbarechat_core.dylib"
    if sys.platform.startswith("win"):
        return "barechat_core.dll"
    return "libbarechat_core.so"


def strings_of(path: Path) -> str:
    data = path.read_bytes()
    return "\n".join(m.decode("latin-1") for m in re.findall(rb"[\x20-\x7e]{6,}", data))


def forbidden() -> dict[str, str]:
    home = os.environ["HOME"]
    ch = os.environ.get("CARGO_HOME") or f"{home}/.cargo"
    sysroot = subprocess.run(["rustc", "--print", "sysroot"], capture_output=True, text=True,
                             check=True).stdout.strip()
    out = {"HOME": home, "CARGO_HOME": ch, "sysroot": sysroot, "work tree": str(REPO)}
    real = os.path.realpath(str(REPO))
    if real != str(REPO):
        out["work tree (physical)"] = real
    return out


def build(target_dir: Path, plain: bool) -> Path:
    env = dict(os.environ, CARGO_TARGET_DIR=str(target_dir))
    env.pop("CARGO_ENCODED_RUSTFLAGS", None)
    env.pop("RUSTFLAGS", None)
    cmd = (["cargo", "build"] if plain else [str(REPO / "scripts/build_rust.sh")]) + [
        "--release", "--lib", "--locked"]
    r = subprocess.run(cmd, cwd=CRATE, env=env, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr[-2000:]
    lib = target_dir / "release" / lib_name()
    assert lib.is_file(), lib
    return lib


@unittest.skipUnless(os.environ.get("BARECHAT_RUN_RELEASE_BUILD_TEST") == "1",
                     "slow real release build; set BARECHAT_RUN_RELEASE_BUILD_TEST=1")
class ReleasePaths(unittest.TestCase):
    def test_remapped_release_core_has_no_host_path(self):
        s = strings_of(build(BASE / "remapped", plain=False))
        for what, p in forbidden().items():
            self.assertNotIn(p, s, f"the release core still carries {what}: {p}")
        self.assertIn("/cargo/registry/src/", s)
        print(f"remapped: {len(s)} chars of strings, "
              f"{s.count('/cargo/registry/src/')} '/cargo/registry/src/' occurrences")

    def test_control_plain_release_core_leaks_paths(self):
        # The instrument must be able to fail: without the helper the same check sees the paths.
        s = strings_of(build(BASE / "plain", plain=True))
        leaked = [what for what, p in forbidden().items() if p in s]
        self.assertIn("CARGO_HOME", leaked, f"control build is clean, the check proves nothing: {leaked}")
        print(f"control leaks: {leaked}")


if __name__ == "__main__":
    unittest.main()
