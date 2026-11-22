#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/check_schema_xsd.py: the real data passes, broken copies fail.

Run: python3 -m unittest scripts/test_check_schema_xsd.py
"""
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
CHECK = os.path.join(HERE, "check_schema_xsd.py")
XSD = os.path.join(ROOT, "schema", "barechat.xsd")
XML = os.path.join(ROOT, "schema", "barechat.xml")

# START_TEST_CHECK_SCHEMA_XSD
# purpose: Tests of the schema checker on the real data and on broken variants.
# intent: Each rule of the schema has a variant that is red without the rule.
# context: Broken variants are written into a temporary directory only.
# END_TEST_CHECK_SCHEMA_XSD


class CheckSchemaTest(unittest.TestCase):
    def run_check(self, xml):
        proc = subprocess.run(
            [sys.executable, CHECK, xml, XSD], capture_output=True, text=True
        )
        return proc.returncode, proc.stdout.strip()

    def broken(self, old, new):
        with open(XML, encoding="utf-8") as fh:
            text = fh.read()
        self.assertIn(old, text)
        mutated = text.replace(old, new, 1)
        self.assertNotEqual(mutated, text)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        path = os.path.join(tmp.name, "broken.xml")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(mutated)
        return path

    def assert_fails(self, old, new):
        code, out = self.run_check(self.broken(old, new))
        self.assertEqual(code, 1, out)
        self.assertTrue(out.startswith("schema: FAIL"), out)
        self.assertEqual(len(out.splitlines()), 1, out)

    def test_real_data_is_green(self):
        code, out = self.run_check(XML)
        self.assertEqual(code, 0, out)
        self.assertTrue(out.startswith("schema: OK"), out)

    def test_duplicate_semantics_id(self):
        self.assert_fails('semantics-id="login.password"', 'semantics-id="login.username"')

    def test_dangling_frame_screen(self):
        self.assert_fails('<frame id="01-start-a" screen="login"/>',
                          '<frame id="01-start-a" screen="nowhere"/>')

    def test_bad_stand_prefix(self):
        self.assert_fails('prefix="bc_lin_"', 'prefix="Bc-Lin"')

    def test_unknown_element(self):
        self.assert_fails('<persona id="anna"', '<mystery id="x"/>\n  <persona id="anna"')


if __name__ == "__main__":
    unittest.main()
