#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: tests of scripts/check_design_literals.py on tiny fixture trees.
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_design_literals as cdl  # noqa: E402


class DesignLiterals(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        os.makedirs(os.path.join(self.root, "tool"))
        os.makedirs(os.path.join(self.root, "lib", "barechat", "generated"))

    def write(self, rel, text):
        with open(os.path.join(self.root, rel), "w", encoding="utf-8") as fh:
            fh.write(text)

    def run_check(self, *extra):
        return cdl.main(["check", "--root", self.root, *extra])

    def test_each_kind_is_counted_and_tokens_are_not(self):
        self.write(
            "lib/a.dart",
            "BorderRadius.circular(\n  8); Radius.circular(2); fontSize: 14;\n"
            "Color(0xFF000000); Colors.white; Color.fromARGB(1, 2, 3, 4);\n"
            "BorderRadius.circular(BCTokens.radiusCard); Colors.transparent;\n"
            "BCTokens.body.fontSize; dartColor(x); // Colors.red\n"
            "  // fontSize: 3\n",
        )
        self.write("lib/barechat/generated/x.g.dart", "Color(0xFF000000);\n")
        found = cdl.count(self.root)
        self.assertEqual(list(found), ["lib/a.dart"])
        self.assertEqual(found["lib/a.dart"]["radius"], 2)
        self.assertEqual(found["lib/a.dart"]["fontSize"], 1)
        # a trailing comment still counts: only whole comment lines are cut
        self.assertEqual(found["lib/a.dart"]["color"], 4)

    def test_a_fields_own_outline_counts_outside_the_theme(self):
        os.makedirs(os.path.join(self.root, "lib", "config"))
        self.write("lib/config/themes.dart", "border: OutlineInputBorder(),\n")
        self.write(
            "lib/a.dart",
            "border: const OutlineInputBorder(), border: InputBorder.none,\n",
        )
        self.assertEqual(cdl.count(self.root), {"lib/a.dart": {"inputBorder": 1}})

    def test_font_icons_count_in_the_screens_only(self):
        ui = os.path.join(self.root, "lib", "barechat", "ui", "widgets")
        os.makedirs(ui)
        self.write("lib/barechat/ui/widgets/a.dart", "Icon(Icons.add); BCIcons.chat;\n")
        self.write("lib/b.dart", "Icon(Icons.add);\n")
        self.assertEqual(
            cdl.count(self.root),
            {"lib/barechat/ui/widgets/a.dart": {"materialIcon": 1}},
        )

    def test_the_baseline_only_shrinks(self):
        self.write("lib/a.dart", "fontSize: 14;\n")
        self.assertEqual(self.run_check(), 1)  # no baseline yet
        self.assertEqual(self.run_check("--write-baseline"), 0)
        self.assertEqual(self.run_check(), 0)
        self.write("lib/a.dart", "fontSize: 14; fontSize: 15;\n")
        self.assertEqual(self.run_check(), 1)
        self.assertEqual(self.run_check("--write-baseline"), 1)
        self.write("lib/b.dart", "Colors.red;\n")
        self.write("lib/a.dart", "")
        self.assertEqual(self.run_check("--write-baseline"), 1)  # a new file
        os.remove(os.path.join(self.root, "lib", "b.dart"))
        self.assertEqual(self.run_check(), 1)  # stale record
        self.assertEqual(self.run_check("--write-baseline"), 0)
        with open(os.path.join(self.root, "tool", "design_literal_baseline.json")) as fh:
            self.assertEqual(json.load(fh)["files"], {})


if __name__ == "__main__":
    unittest.main()
