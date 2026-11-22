#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_GEN_SCENARIO
# purpose: Tests for the scenario step tables generated from schema/barechat.xml and for the
#   drift check that compares them with the committed ones.
# intent: Show the check fails on a real difference (changed id, missing table, extra table)
#   and passes once the difference is gone; show wired is yes only for an id a widget carries.
# context: run with python3 scripts/test_gen_scenario.py.
# END_TEST_GEN_SCENARIO

import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
GEN = os.path.join(HERE, "gen_schema.py")
CHECK = os.path.join(HERE, "check_schema_gen.py")
STEPS = os.path.join(ROOT, "tool", "scenario", "generated")

SMALL = """<?xml version="1.0" encoding="UTF-8"?>
<barechat>
  <screen id="demo">
    <widget id="box" kind="text" semantics-id="demo.box" l10n-key="signIn"/>
  </screen>
  <scenario id="s1">
    <step id="a" action="check" semantics-id="demo.box" assert="present" platforms="linux windows"/>
    <step id="b" action="check" semantics-id="demo.missing" assert="present" platforms="linux"/>
  </scenario>
</barechat>
"""


def run(script, *args):
    return subprocess.run([sys.executable, script, *args], capture_output=True, text=True)


def gen_small(tmp, xml_text):
    xml = os.path.join(tmp, "s.xml")
    with open(xml, "w", encoding="utf-8") as fh:
        fh.write(xml_text)
    steps = os.path.join(tmp, "steps")
    r = run(GEN, "--xml", xml, "--out", os.path.join(tmp, "k.dart"),
            "--finders-out", os.path.join(tmp, "f.dart"), "--steps-dir", steps)
    return r, steps


class ScenarioTables(unittest.TestCase):
    def test_real_tables_match_the_schema(self):
        r = run(CHECK)
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "schema-gen: OK"))

    def test_changed_id_in_a_committed_table_is_caught_and_restoring_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = os.path.join(tmp, "steps")
            shutil.copytree(STEPS, d)
            self.assertEqual(run(CHECK, "--committed-steps-dir", d).returncode, 0)
            p = os.path.join(d, "chat-open-toolbar.windows.g.tsv")
            with open(p, encoding="utf-8") as fh:
                good = fh.read()
            with open(p, "w", encoding="utf-8") as fh:
                fh.write(good.replace("chat.message-toolbar", "chat.toolbar"))
            r = run(CHECK, "--committed-steps-dir", d)
            self.assertEqual(r.returncode, 1)
            self.assertIn("chat-open-toolbar.windows.g.tsv differs", r.stdout)
            with open(p, "w", encoding="utf-8") as fh:
                fh.write(good)
            self.assertEqual(run(CHECK, "--committed-steps-dir", d).returncode, 0)

    def test_missing_and_extra_tables_are_caught(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = os.path.join(tmp, "steps")
            shutil.copytree(STEPS, d)
            os.remove(os.path.join(d, "chat-open-toolbar.linux.g.tsv"))
            r = run(CHECK, "--committed-steps-dir", d)
            self.assertEqual(r.returncode, 1)
            self.assertIn("chat-open-toolbar.linux.g.tsv", r.stdout)
            shutil.copy(os.path.join(STEPS, "chat-open-toolbar.linux.g.tsv"), d)
            shutil.copy(os.path.join(STEPS, "chat-open-toolbar.linux.g.tsv"), os.path.join(d, "old.linux.g.tsv"))
            r = run(CHECK, "--committed-steps-dir", d)
            self.assertEqual(r.returncode, 1)
            self.assertIn("old.linux.g.tsv", r.stdout)

    def test_wired_is_yes_only_for_an_id_a_widget_carries(self):
        with tempfile.TemporaryDirectory() as tmp:
            r, steps = gen_small(tmp, SMALL)
            self.assertEqual(r.returncode, 0, r.stderr)
            with open(os.path.join(steps, "s1.linux.g.tsv"), encoding="utf-8") as fh:
                rows = [l.split("\t") for l in fh.read().splitlines()[2:]]
            self.assertEqual([(x[0], x[-1]) for x in rows], [("a", "yes"), ("b", "no")])
            with open(os.path.join(steps, "s1.windows.g.tsv"), encoding="utf-8") as fh:
                self.assertEqual(len(fh.read().splitlines()), 3)

    def test_unknown_action_is_refused_and_writes_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            r, steps = gen_small(tmp, SMALL.replace('action="check" semantics-id="demo.box"', 'action="hack" semantics-id="demo.box"'))
            self.assertEqual(r.returncode, 1)
            self.assertFalse(os.path.exists(steps))

    def test_the_chat_open_toolbar_steps_are_in_the_schema_in_order(self):
        with open(os.path.join(STEPS, "chat-open-toolbar.linux.g.tsv"), encoding="utf-8") as fh:
            names = [l.split("\t")[0] for l in fh.read().splitlines()[2:]]
        self.assertEqual(names, ["relaunch", "preview-not-placeholder", "click-message", "toolbar-inside-viewport"])


if __name__ == "__main__":
    unittest.main()
