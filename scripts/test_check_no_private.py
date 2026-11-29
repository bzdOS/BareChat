#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_CHECK_NO_PRIVATE
# purpose: Tests of the generated-key-id exemption in scripts/check_no_private.py.
# intent: A key id in a generated file passes; a real password literal in a
#   normal file, and a non-key-id value in a generated file, are still flagged.
# END_TEST_CHECK_NO_PRIVATE

import os
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check_no_private.py")
GEN = "// GENERATED -- do not edit\n"


def run_on(files):
    with tempfile.TemporaryDirectory() as d:
        for name, text in files.items():
            os.makedirs(os.path.dirname(os.path.join(d, name)) or d, exist_ok=True)
            with open(os.path.join(d, name), "w") as fh:
                fh.write(text)
        subprocess.run(["git", "-C", d, "init", "-q"], check=True)
        subprocess.run(["git", "-C", d, "add", "-A"], check=True)
        p = subprocess.run([sys.executable, SCRIPT], capture_output=True, text=True, cwd=d)
        return p.returncode, p.stdout


class KeyIdExemption(unittest.TestCase):
    def test_generated_key_id_passes(self):
        rc, out = run_on({"k.g.dart": GEN + "static const password = 'login.password';\n"})
        self.assertEqual(rc, 0, out)

    def test_real_password_in_normal_file_flagged(self):
        rc, out = run_on({"a.dart": "final password = 'hunter2-sample';\n"})
        self.assertEqual(rc, 1)
        self.assertIn("a.dart:1", out)

    def test_key_id_shape_in_normal_file_flagged(self):
        rc, _ = run_on({"a.dart": "static const password = 'login.password';\n"})
        self.assertEqual(rc, 1)

    def test_non_key_id_value_in_generated_file_flagged(self):
        rc, out = run_on({"k.g.dart": GEN + "static const password = 'Hunter2-Sample!';\n"})
        self.assertEqual(rc, 1)
        self.assertIn("k.g.dart:2", out)


if __name__ == "__main__":
    unittest.main()
