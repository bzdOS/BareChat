#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_GEN_SCHEMA
# purpose: Tests for the schema constant generator and its drift check.
# intent: Show the check fails on a real difference and passes once it is gone.
# context: run with python3 scripts/test_gen_schema.py.
# END_TEST_GEN_SCHEMA

import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
GEN = os.path.join(HERE, "gen_schema.py")
CHECK = os.path.join(HERE, "check_schema_gen.py")
FINDERS = os.path.join(ROOT, "test", "barechat", "support", "finders.g.dart")
XML = os.path.join(ROOT, "schema", "barechat.xml")
COMMITTED = os.path.join(ROOT, "lib", "barechat", "ui", "generated", "keys.g.dart")

SMALL = """<?xml version="1.0" encoding="UTF-8"?>
<barechat>
  <screen id="demo-page">
    <widget id="send-now" kind="button" semantics-id="demo.send-now" key="demo_send_now_button" l10n-key="signIn"/>
    <widget id="plain" kind="link" semantics-id="demo.plain" l10n-key="signIn"/>
  </screen>
</barechat>
"""


def run(script, *args):
    return subprocess.run(
        [sys.executable, script, *args], capture_output=True, text=True
    )


class GenSchemaTest(unittest.TestCase):
    def test_real_data_matches_committed(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = os.path.join(tmp, "k.dart")
            fout = os.path.join(tmp, "f.dart")
            self.assertEqual(
                run(GEN, "--out", out, "--finders-out", fout).returncode, 0
            )
            with open(out, encoding="utf-8") as a, open(COMMITTED, encoding="utf-8") as b:
                self.assertEqual(a.read(), b.read())
            with open(fout, encoding="utf-8") as a, open(FINDERS, encoding="utf-8") as b:
                self.assertEqual(a.read(), b.read())

    def test_temp_data_produces_constants(self):
        with tempfile.TemporaryDirectory() as tmp:
            xml = os.path.join(tmp, "d.xml")
            out = os.path.join(tmp, "k.dart")
            fout = os.path.join(tmp, "f.dart")
            with open(xml, "w", encoding="utf-8") as fh:
                fh.write(SMALL)
            self.assertEqual(
                run(GEN, "--xml", xml, "--out", out, "--finders-out", fout).returncode, 0
            )
            with open(out, encoding="utf-8") as fh:
                text = fh.read()
            with open(fout, encoding="utf-8") as fh:
                ftext = fh.read()
        self.assertIn("abstract final class DemoPageFinders {", ftext)
        self.assertIn(
            "static Finder get sendNow => "
            "find.bySemanticsIdentifier(DemoPageIds.sendNow);",
            ftext,
        )
        self.assertIn("static Finder get sendNowByKey =>", ftext)
        self.assertIn("find.byKey(DemoPageKeys.sendNow)", ftext)
        self.assertIn("static Finder get plain =>", ftext)
        self.assertNotIn("plainByKey", ftext)
        self.assertIn("abstract final class DemoPageIds {", text)
        self.assertIn("static const sendNow = 'demo.send-now';", text)
        self.assertIn("abstract final class DemoPageKeys {", text)
        self.assertIn("ValueKey<String>('demo_send_now_button')", text)
        keys_part = text.split("DemoPageKeys")[1]
        self.assertNotIn("plain", keys_part)

    def test_invalid_data_writes_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            xml = os.path.join(tmp, "d.xml")
            out = os.path.join(tmp, "k.dart")
            with open(xml, "w", encoding="utf-8") as fh:
                fh.write("<barechat><bogus/></barechat>")
            self.assertEqual(run(GEN, "--xml", xml, "--out", out).returncode, 1)
            self.assertFalse(os.path.exists(out))

    def test_check_ok_then_fail_on_changed_value(self):
        res = run(CHECK)
        self.assertEqual((res.returncode, res.stdout.strip()), (0, "schema-gen: OK"))
        with tempfile.TemporaryDirectory() as tmp:
            copy = os.path.join(tmp, "keys.g.dart")
            with open(COMMITTED, encoding="utf-8") as fh:
                text = fh.read()
            self.assertIn("login_username_field", text)
            with open(copy, "w", encoding="utf-8") as fh:
                fh.write(text.replace("login_username_field", "login_user_field", 1))
            res = run(CHECK, "--xml", XML, "--committed", copy)
            self.assertEqual(res.returncode, 1)
            self.assertEqual(res.stdout.strip(), "schema-gen: FAIL keys.g.dart differs")
            with open(copy, "w", encoding="utf-8") as fh:
                fh.write(text)
            self.assertEqual(run(CHECK, "--committed", copy).returncode, 0)

    def test_check_fails_on_changed_finders(self):
        with tempfile.TemporaryDirectory() as tmp:
            copy = os.path.join(tmp, "finders.g.dart")
            with open(FINDERS, encoding="utf-8") as fh:
                text = fh.read()
            self.assertIn("LoginIds.username", text)
            with open(copy, "w", encoding="utf-8") as fh:
                fh.write(text)
            res = run(CHECK, "--committed-finders", copy)
            self.assertEqual((res.returncode, res.stdout.strip()), (0, "schema-gen: OK"))
            with open(copy, "w", encoding="utf-8") as fh:
                fh.write(text.replace("LoginIds.username", "LoginIds.user", 1))
            res = run(CHECK, "--committed-finders", copy)
            self.assertEqual(res.returncode, 1)
            self.assertEqual(res.stdout.strip(), "schema-gen: FAIL finders.g.dart differs")


if __name__ == "__main__":
    unittest.main()
