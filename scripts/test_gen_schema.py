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
import shutil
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

    def test_param_key_emits_function_and_finder(self):
        xml_text = SMALL.replace(
            "</screen>",
            '    <widget id="row" kind="list" semantics-id="demo.row" key="demo-row-" param="roomId"/>\n  </screen>')
        with tempfile.TemporaryDirectory() as tmp:
            xml = os.path.join(tmp, "d.xml")
            out = os.path.join(tmp, "k.dart")
            fout = os.path.join(tmp, "f.dart")
            open(xml, "w", encoding="utf-8").write(xml_text)
            self.assertEqual(
                run(GEN, "--xml", xml, "--out", out, "--finders-out", fout).returncode, 0)
            text = open(out, encoding="utf-8").read()
            ftext = open(fout, encoding="utf-8").read()
        self.assertIn("static ValueKey<String> row(String roomId) =>", text)
        self.assertIn("ValueKey<String>('demo-row-$roomId');", text)
        self.assertNotIn("static const row = ValueKey", text)
        self.assertIn("static Finder rowByKey(String roomId) =>", ftext)
        self.assertIn("find.byKey(DemoPageKeys.row(roomId));", ftext)

    def test_step_param_reaches_the_table_and_the_key_function(self):
        row = '    <widget id="row" kind="list" semantics-id="demo.row" key="demo-row-" param="roomId"/>\n  </screen>'
        step = '<step id="see" action="expect-present" semantics-id="demo.row" %s platforms="headless"/>'
        xml = SMALL.replace("</screen>", row).replace(
            "</barechat>", '  <scenario id="s">%s</scenario>\n</barechat>' % (step % 'by="key" param="!r"'))
        sys.path.insert(0, os.path.dirname(os.path.abspath(GEN)))
        import gen_schema
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "u.xml")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(xml)
            table = gen_schema.generate_steps(path)["s.headless.g.tsv"].splitlines()
            self.assertEqual(table[1].split("\t")[-1], "param")
            self.assertEqual(table[2].split("\t")[-1], "!r")
            self.assertIn("DemoPageIds.row: DemoPageKeys.row,", gen_schema.generate_finders(path))
            for bad in ('by="key"', 'param="!r"'):
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(xml.replace('by="key" param="!r"', bad))
                with self.assertRaises(SystemExit):
                    gen_schema.generate_steps(path)

    def test_param_type_is_used_in_signature_and_finder(self):
        row = '<widget id="row" kind="list" semantics-id="demo.row" key="demo-row-" param="%s" param-type="%s"/>'
        for ptype in ("int", "String?"):
            xml_text = SMALL.replace("</screen>", "    " + row % ("index", ptype) + "\n  </screen>")
            with tempfile.TemporaryDirectory() as tmp:
                xml = os.path.join(tmp, "d.xml")
                out = os.path.join(tmp, "k.dart")
                fout = os.path.join(tmp, "f.dart")
                open(xml, "w", encoding="utf-8").write(xml_text)
                self.assertEqual(
                    run(GEN, "--xml", xml, "--out", out, "--finders-out", fout).returncode, 0)
                text = open(out, encoding="utf-8").read()
                ftext = open(fout, encoding="utf-8").read()
            self.assertIn("row(%s index) =>" % ptype, text)
            self.assertIn("rowByKey(%s index) =>" % ptype, ftext)

    def test_param_type_outside_enum_is_rejected(self):
        bad = SMALL.replace("</screen>", '    <widget id="row" kind="list" semantics-id="demo.row" key="k-" param="p" param-type="Object"/>\n  </screen>')
        with tempfile.TemporaryDirectory() as tmp:
            xml = os.path.join(tmp, "d.xml")
            open(xml, "w", encoding="utf-8").write(bad)
            r = run(GEN, "--xml", xml, "--out", os.path.join(tmp, "k.dart"),
                    "--finders-out", os.path.join(tmp, "f.dart"))
        self.assertNotEqual(r.returncode, 0)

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

    def headless(self, scenario_xml):
        sys.path.insert(0, HERE)
        import gen_schema
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "s.xml")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write('<barechat><screen id="login">'
                         '<widget id="homeserver" kind="text-field" semantics-id="login.homeserver"/>'
                         '<widget id="error" kind="text" semantics-id="login.error"/>'
                         '</screen>' + scenario_xml + '</barechat>')
            return gen_schema.generate_headless(path)

    def test_headless_unknown_semantics_id_raises(self):
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login"><step id="a" action="tap" semantics-id="login.nope" platforms="headless"/></scenario>')
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login"><step id="a" action="expect-text" semantics-id="login.nope" l10n-key="signIn" platforms="headless"/></scenario>')

    def assert_run_from_table(self, scn, step):
        """A scenario with no Dart test of its own is not let through unread: it gets a step
        table for the driver, and a step naming an unknown widget still stops the generator."""
        import gen_schema
        xml = '<scenario id="%s">%s</scenario>' % (scn, step)
        self.assertEqual(self.headless(xml), {})
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "s.xml")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write('<barechat><screen id="login">'
                         '<widget id="homeserver" kind="text-field" semantics-id="login.homeserver"/>'
                         '</screen>' + xml + '</barechat>')
            self.assertIn(scn + ".headless.g.tsv", gen_schema.generate_steps(path))
        with self.assertRaises(SystemExit):
            self.headless(xml.replace("login.homeserver", "login.nope"))

    def test_headless_other_scenario_is_run_from_its_table(self):
        self.headless("")
        self.assert_run_from_table(
            "chat", '<step id="a" action="tap" semantics-id="login.homeserver" platforms="headless"/>')

    def test_headless_logout_gets_a_test_and_other_only_a_table(self):
        step = '<step id="a" action="tap" semantics-id="login.homeserver" platforms="headless"/>'
        self.assertIn("logout_scenario_g_test.dart", self.headless('<scenario id="logout">' + step + '</scenario>'))
        self.assert_run_from_table("settings", step)

    def test_headless_expect_present(self):
        out = self.headless('<scenario id="login"><step id="a" action="expect-present" semantics-id="login.homeserver" platforms="headless"/></scenario>')
        self.assertIn("expect(LoginFinders.homeserver, findsOneWidget);", out["login_scenario_g_test.dart"])
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login"><step id="a" action="expect-present" semantics-id="login.nope" platforms="headless"/></scenario>')

    def test_headless_driver_only_actions(self):
        absent = '<step id="a" action="expect-absent" semantics-id="login.homeserver" platforms="headless"/>'
        emit = '<step id="b" action="backend-emit" value="hi" platforms="headless"/>'
        # run by the generic widget test only: accepted for its scenarios, no Dart file written
        for scn in ("receive-message", "reaction", "restart"):
            self.assertEqual(self.headless('<scenario id="%s">%s%s</scenario>' % (scn, absent, emit)), {})
        # the generated per-scenario Dart tests cannot run them, so they stay refused there
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login">' + absent + '</scenario>')
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login">' + emit + '</scenario>')
        # an unknown semantics id and a missing emit value are errors
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="restart"><step id="a" action="expect-absent" semantics-id="login.nope" platforms="headless"/></scenario>')
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="receive-message"><step id="a" action="backend-emit" platforms="headless"/></scenario>')

    def test_headless_long_press_is_driver_only(self):
        press = '<step id="a" action="long-press" semantics-id="login.homeserver" platforms="headless"/>'
        self.assertEqual(self.headless('<scenario id="reaction">%s</scenario>' % press), {})
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login">%s</scenario>' % press)
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="reaction"><step id="a" action="long-press" semantics-id="login.nope" platforms="headless"/></scenario>')

    def test_headless_hover_is_driver_only(self):
        hover = '<step id="a" action="hover" semantics-id="login.homeserver" platforms="headless"/>'
        self.assertEqual(self.headless('<scenario id="hover-actions">%s</scenario>' % hover), {})
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login">%s</scenario>' % hover)
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="hover-actions"><step id="a" action="hover" semantics-id="login.nope" platforms="headless"/></scenario>')

    def test_headless_scroll_is_driver_only_and_needs_pixels(self):
        step = '<step id="a" action="scroll" semantics-id="login.homeserver" %s platforms="headless"/>'
        self.assertEqual(self.headless('<scenario id="sticky-day">%s</scenario>' % (step % 'value="300"')), {})
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login">%s</scenario>' % (step % 'value="300"'))
        for bad in ('', 'value="up"', 'value="0"'):
            with self.assertRaises(SystemExit):
                self.headless('<scenario id="sticky-day">%s</scenario>' % (step % bad))

    # Step ids that no schema widget or lib widget carries yet; the step is
    # UNWIRED on purpose. Remove the entry when the widget gets defined.
    KNOWN_UNDEFINED_IDS = set()

    def test_scenario_steps_reference_defined_widgets(self):
        import xml.etree.ElementTree as ET
        root = ET.parse(XML).getroot()
        ids = {w.get("semantics-id") for w in root.iter("widget")}
        bad = []
        for st in root.iter("step"):
            for attr in ("semantics-id", "within-semantics-id"):
                v = st.get(attr)
                if v and v not in ids and v not in self.KNOWN_UNDEFINED_IDS:
                    bad.append("%s %s=%s" % (st.get("id"), attr, v))
        self.assertEqual(bad, [])
        self.assertEqual(sorted(self.KNOWN_UNDEFINED_IDS & ids), [], "defined now: drop it from KNOWN_UNDEFINED_IDS")

    def test_driver_only_backend_steps_need_their_value(self):
        ok = ('<scenario id="send-message"><step id="a" action="expect-backend-call" value="send:x" platforms="headless"/>'
              '<step id="b" action="wait-sync" platforms="headless"/>'
              '<step id="c" action="expect-count" semantics-id="login.error" value="1" platforms="headless"/></scenario>')
        self.headless(ok)
        for bad in ('<step id="a" action="expect-backend-call" platforms="headless"/>',
                    '<step id="a" action="expect-count" semantics-id="login.error" platforms="headless"/>',
                    '<step id="a" action="expect-count" value="1" platforms="headless"/>'):
            with self.assertRaises(SystemExit):
                self.headless('<scenario id="send-message">%s</scenario>' % bad)

    def test_headless_by_key_needs_a_key(self):
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login"><step id="a" action="tap" semantics-id="login.homeserver" by="key" platforms="headless"/></scenario>')

    def test_headless_step_comments_and_text_inside_id(self):
        out = self.headless('<scenario id="login">'
                            '<step id="first" action="enter-text" semantics-id="login.homeserver" value="x" platforms="headless"/>'
                            '<step id="second" action="expect-text" semantics-id="login.error" l10n-key="signIn" platforms="headless"/>'
                            '</scenario>')
        text = out["login_scenario_g_test.dart"]
        self.assertIn("// step first", text)
        self.assertIn("// step second", text)
        self.assertIn("find.descendant(of: LoginFinders.error, matching: find.text(L10nEn().signIn))", text)

    def test_inspect_py_matches_schema(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location(
            "inspect_g", os.path.join(ROOT, "tool", "scenario", "generated", "inspect_g.py"))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        self.assertEqual(mod.INSPECT_ENDPOINTS["set-text"], ("/setText", "POST"))
        self.assertEqual(mod.INSPECT_BASE, "http://127.0.0.1:%d" % mod.INSPECT_PORT)

    def test_check_fails_on_changed_inspect(self):
        with tempfile.TemporaryDirectory() as tmp:
            copy = os.path.join(tmp, "inspect_endpoints.g.dart")
            path = os.path.join(ROOT, "lib", "barechat", "features", "generated", "inspect_endpoints.g.dart")
            with open(path, encoding="utf-8") as fh:
                text = fh.read()
            with open(copy, "w", encoding="utf-8") as fh:
                fh.write(text)
            self.assertEqual(run(CHECK, "--committed-inspect", copy).returncode, 0)
            with open(copy, "w", encoding="utf-8") as fh:
                fh.write(text.replace("'/setText'", "'/settext'", 1))
            res = run(CHECK, "--committed-inspect", copy)
            self.assertEqual(res.returncode, 1)
            self.assertEqual(res.stdout.strip(), "schema-gen: FAIL inspect_endpoints.g.dart differs")

    def test_check_fails_on_a_table_git_does_not_track(self):
        with tempfile.TemporaryDirectory() as tmp:
            tables = os.path.join(tmp, "generated")
            shutil.copytree(os.path.join(ROOT, "tool", "scenario", "generated"), tables,
                            ignore=shutil.ignore_patterns("__pycache__", "*.dart"))
            left_out = sorted(n for n in os.listdir(tables) if n.endswith(".g.tsv"))[0]

            def git(*args):
                env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
                subprocess.run(["git", "-C", tmp, *args], check=True, capture_output=True, env=env)

            res = run(CHECK, "--committed-steps-dir", tables)
            self.assertEqual((res.returncode, res.stdout.strip()), (0, "schema-gen: OK"))
            self.assertIn("not a git tree, tracked check skipped", res.stderr)

            git("init", "-q")
            git("add", "generated")
            git("rm", "-q", "--cached", "generated/" + left_out)
            res = run(CHECK, "--committed-steps-dir", tables)
            self.assertEqual(res.returncode, 1)
            self.assertIn("schema-gen: FAIL не добавлен в git: ", res.stdout)
            self.assertIn(left_out, res.stdout)

            git("add", "generated/" + left_out)
            res = run(CHECK, "--committed-steps-dir", tables)
            self.assertEqual((res.returncode, res.stdout.strip()), (0, "schema-gen: OK"))


if __name__ == "__main__":
    unittest.main()
