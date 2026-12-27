#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: No function disposes a text controller right after `await showDialog`:
#   the closing dialog still draws the field, on a disposed controller.
# input: the Dart sources of the app.
# output: unittest verdict; a failure names the file and line.
# END_AI_HEADER
import pathlib
import re
import unittest

LIB = pathlib.Path(__file__).resolve().parents[2] / "lib"
MADE = re.compile(r"\bfinal (\w+) = TextEditingController\(")


def disposed_under_dialog(text):
    """Line numbers of local controllers disposed after a dialog of the same function."""
    out = []
    for made in MADE.finditer(text):
        end = text.find("\n  }\n", made.end())
        body = text[made.end():end if end > 0 else len(text)]
        done = body.find(made.group(1) + ".dispose()")
        if done > 0 and "await show" in body[:done]:
            out.append(text.count("\n", 0, made.start()) + 1)
    return out


class DialogTextController(unittest.TestCase):
    def test_no_dialog_field_outlives_its_controller(self):
        bad = ["%s:%d" % (p.relative_to(LIB), n) for p in sorted(LIB.rglob("*.dart"))
               for n in disposed_under_dialog(p.read_text(encoding="utf-8"))]
        self.assertEqual(bad, [], "use BCInputDialog, which owns its controller")

    def test_the_pattern_is_seen(self):
        text = ("  Future<void> f() async {\n    final c = TextEditingController();\n"
                "    final r = await showDialog(builder: (_) => x(c));\n    c.dispose();\n  }\n")
        self.assertEqual(disposed_under_dialog(text), [2])


if __name__ == "__main__":
    unittest.main()
