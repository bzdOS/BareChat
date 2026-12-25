#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_GEN_DESIGN_TOKENS
# purpose: Check scripts/gen_design_tokens.py on a small data file.
# intent: The generator's output, its --check drift mode and its refusal of
#   an invalid data file are each shown to pass and to fail on a real defect.
# context: run python3 -m unittest scripts/test_gen_design_tokens.py or pytest.
# END_TEST_GEN_DESIGN_TOKENS

import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
GEN = os.path.join(HERE, "gen_design_tokens.py")
XSD = os.path.join(ROOT, "schema", "design_tokens.xsd")

FIXTURE = """<?xml version="1.0" encoding="UTF-8"?>
<design_tokens version="9.9">
  <colors>
    <color id="bg" role="app background" light="#112233" dark="#445566"/>
    <color id="scrim" role="dim" light="rgba(1,2,3,.5)" dark="rgba(0,0,0,.66)"/>
  </colors>
  <fonts>
    <font id="text" family="Test Sans">
      <face weight="400" asset="assets/fonts/T/T-Regular.ttf"/>
    </font>
  </fonts>
  <typography>
    <style id="body" font="text" size="13" weight="400"/>
    <style id="caption" font="text" size="10.5" weight="700" letterSpacing="1.1" uppercase="true"/>
  </typography>
  <radii>
    <radius id="card" value="14"/>
  </radii>
  <spacing>
    <space id="4" value="4"/>
    <space id="12" value="12"/>
  </spacing>
</design_tokens>
"""


class GenDesignTokensTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)
        self.xml = os.path.join(self.dir, "t.xml")
        self.out = os.path.join(self.dir, "t.g.dart")
        self.write_xml(FIXTURE)

    def write_xml(self, text):
        with open(self.xml, "w", encoding="utf-8") as fh:
            fh.write(text)

    def run_gen(self, *extra):
        return subprocess.run(
            [sys.executable, GEN, "--xml", self.xml, "--xsd", XSD,
             "--out", self.out, *extra],
            capture_output=True, text=True,
        )

    def test_output_has_tokens(self):
        self.assertEqual(self.run_gen().returncode, 0)
        text = open(self.out, encoding="utf-8").read()
        self.assertTrue(text.startswith("// GENERATED — do not edit"))
        self.assertIn("bg: Color(0xFF112233),", text)
        self.assertIn("bg: Color(0xFF445566),", text)
        self.assertIn("scrim: Color.fromRGBO(1, 2, 3, 0.5),", text)
        self.assertIn("static const String fontText = 'Test Sans';", text)
        self.assertIn("static const double radiusCard = 14.0;", text)
        self.assertIn("static const double space4 = 4.0;", text)
        self.assertIn("static const double space12 = 12.0;", text)
        self.assertIn("static const bool captionUppercase = true;", text)
        self.assertIn("letterSpacing: 1.1", text)
        self.assertIn("class BCPalette extends ThemeExtension<BCPalette>", text)
        self.assertIn("static BCPalette of(BuildContext context)", text)

    def test_deterministic(self):
        self.run_gen()
        first = open(self.out, encoding="utf-8").read()
        self.run_gen()
        self.assertEqual(first, open(self.out, encoding="utf-8").read())

    def test_check_clean_and_drift(self):
        self.run_gen()
        self.assertEqual(self.run_gen("--check").returncode, 0)
        self.write_xml(FIXTURE.replace("#445566", "#445567"))
        self.assertEqual(self.run_gen("--check").returncode, 1)
        # --check never writes
        self.assertNotIn("445567", open(self.out, encoding="utf-8").read())
        self.run_gen()
        self.assertEqual(self.run_gen("--check").returncode, 0)

    def test_check_missing_output_is_drift(self):
        self.assertEqual(self.run_gen("--check").returncode, 1)

    def test_missing_dark_rejected(self):
        self.write_xml(FIXTURE.replace(' dark="#445566"', ""))
        proc = self.run_gen()
        self.assertEqual(proc.returncode, 1)
        self.assertFalse(os.path.exists(self.out))

    def test_unknown_font_rejected(self):
        self.write_xml(FIXTURE.replace('font="text" size="13"', 'font="nope" size="13"'))
        self.assertEqual(self.run_gen().returncode, 1)

    def test_committed_file_is_current(self):
        proc = subprocess.run([sys.executable, GEN, "--check"],
                              capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)


if __name__ == "__main__":
    unittest.main()
