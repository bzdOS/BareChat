#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""BARECHAT_CORE_BUILD_FROM_SOURCE decides who produces the Rust core in the
Linux build: cargo only with the flag set to 1, the prebuilt core from the store
otherwise.

Behaviour test: the REAL linux/CMakeLists.txt is configured and its
barechat_core_rust target is built in a temp tree. Flutter's own CMake
(linux/flutter, which needs the Flutter SDK and plugin downloads) is replaced by
a stub in the temp copy; `cargo` on PATH is a script that records its arguments;
the store holds a fake prebuilt library (Base from test_core_prebuilt.py).

The Android build.gradle makes the same decision in Groovy with no helper
outside gradle; it cannot be run here and is deliberately not text-checked.

Run: python3 scripts/test_core_build_flag.py
"""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_core_prebuilt import LIB, REPO, Base  # noqa: E402

CMAKE = shutil.which("cmake")
GTK = subprocess.run(["pkg-config", "--exists", "gtk+-3.0"]).returncode == 0 \
    if shutil.which("pkg-config") else False

FLUTTER_STUB = """\
add_library(flutter INTERFACE)
add_custom_target(flutter_assemble)
set(FLUTTER_LIBRARY "${CMAKE_CURRENT_BINARY_DIR}/libflutter_stub.so" PARENT_SCOPE)
set(FLUTTER_ICU_DATA_FILE "${CMAKE_CURRENT_BINARY_DIR}/icudtl.dat" PARENT_SCOPE)
set(PROJECT_BUILD_DIR "${CMAKE_CURRENT_BINARY_DIR}/" PARENT_SCOPE)
set(AOT_LIBRARY "${CMAKE_CURRENT_BINARY_DIR}/app.so" PARENT_SCOPE)
"""


@unittest.skipUnless(CMAKE, "cmake not installed")
@unittest.skipUnless(GTK, "gtk+-3.0 development files not installed (the real CMakeLists requires them)")
class LinuxCoreBuildFlag(Base):
    def setUp(self):
        super().setUp()
        shutil.copytree(REPO / "linux", self.root / "linux")
        shutil.copy(REPO / "pubspec.yaml", self.root / "pubspec.yaml")
        flutter = self.root / "linux" / "flutter"
        (flutter / "CMakeLists.txt").write_text(FLUTTER_STUB)
        (flutter / "generated_plugins.cmake").write_text("")
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.cargo_log = self.tmp / "cargo.log"
        cargo = self.bin / "cargo"
        cargo.write_text(f'#!/bin/sh\necho "$@" >> "{self.cargo_log}"\n')
        cargo.chmod(0o755)
        self.build = self.tmp / "build"
        self.prebuilt = self.build / "barechat_core_prebuilt" / "libbarechat_core.so"

    def run_build(self, flag, cmake_lists=None, build_type="Release"):
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                   BARECHAT_CORE_STORE=str(self.store))
        env.pop("BARECHAT_CORE_BUILD_FROM_SOURCE", None)
        if flag is not None:
            env["BARECHAT_CORE_BUILD_FROM_SOURCE"] = flag
        if cmake_lists is not None:
            (self.root / "linux" / "CMakeLists.txt").write_text(cmake_lists)
        conf = subprocess.run(
            [CMAKE, "-S", str(self.root / "linux"), "-B", str(self.build),
             f"-DCMAKE_BUILD_TYPE={build_type}"],
            capture_output=True, text=True, env=env, timeout=120)
        self.assertEqual(conf.returncode, 0, conf.stdout + conf.stderr)
        return subprocess.run(
            [CMAKE, "--build", str(self.build), "--target", "barechat_core_rust"],
            capture_output=True, text=True, env=env, timeout=120)

    def cargo_calls(self):
        return self.cargo_log.read_text().splitlines() if self.cargo_log.exists() else []

    def assert_prebuilt(self, r):
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.cargo_calls(), [], "cargo must not run")
        self.assertEqual(self.prebuilt.read_bytes(), LIB)

    def test_without_flag_uses_prebuilt_and_never_runs_cargo(self):
        self.assert_prebuilt(self.run_build(None))

    def test_flag_other_than_1_uses_prebuilt(self):
        for value in ("0", ""):
            with self.subTest(value=value):
                shutil.rmtree(self.build, ignore_errors=True)
                self.assert_prebuilt(self.run_build(value))

    def test_flag_1_runs_cargo_and_does_not_use_prebuilt(self):
        r = self.run_build("1")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        calls = self.cargo_calls()
        self.assertEqual(len(calls), 1, calls)
        self.assertTrue(calls[0].startswith("build --release --manifest-path "), calls)
        self.assertTrue(calls[0].endswith("native/barechat_core/Cargo.toml"), calls)
        self.assertFalse(self.prebuilt.exists(), "prebuilt must not be copied")

    def test_flag_1_debug_passes_no_empty_cargo_argument(self):
        r = self.run_build("1", build_type="Debug")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        calls = self.cargo_calls()
        self.assertEqual(len(calls), 1, calls)
        self.assertTrue(calls[0].startswith("build --manifest-path "), calls)

    def test_prebuilt_mode_fails_when_store_has_no_matching_core(self):
        # The default build must not fall back to cargo when the store is stale.
        (self.root / "native/barechat_core/src/lib.rs").write_bytes(b"changed\n")
        r = self.run_build(None)
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.cargo_calls(), [])


if __name__ == "__main__":
    unittest.main()
