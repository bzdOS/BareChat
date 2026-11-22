#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""android/rust_builder/abi_select.py (called by build.gradle) picks the ABIs
whose prebuilt-core task is scheduled. Gradle itself is not run; the selection
is a script the gradle file calls, and this tests that script, plus that
build.gradle really wires it in.

Run: python3 scripts/test_rust_builder_abi_select.py
"""
import os
import subprocess
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RB = os.path.join(ROOT, "android", "rust_builder")
SEL = os.path.join(RB, "abi_select.py")
ALL = ["arm64-v8a", "armeabi-v7a", "x86_64"]


def run(*args):
    r = subprocess.run([sys.executable, SEL, *args], capture_output=True, text=True)
    return r.returncode, r.stdout.split()


class T(unittest.TestCase):
    def test_x64_only(self):
        self.assertEqual(run("android-x64"), (0, ["x86_64"]))

    def test_arm64_and_arm(self):
        self.assertEqual(run("android-arm,android-arm64"), (0, ["arm64-v8a", "armeabi-v7a"]))

    def test_no_property_all(self):
        self.assertEqual(run(), (0, ALL))
        self.assertEqual(run(""), (0, ALL))

    def test_unknown_fails_loudly(self):
        code, out = run("android-riscv")
        self.assertNotEqual(code, 0)
        self.assertEqual(out, [])

    def test_gradle_uses_selection(self):
        s = open(os.path.join(RB, "build.gradle")).read()
        self.assertIn("abi_select.py", s)
        self.assertIn("wantedAbis.contains(abi)", s)
        self.assertIn('hasProperty("target-platform")', s)


if __name__ == "__main__":
    unittest.main()
