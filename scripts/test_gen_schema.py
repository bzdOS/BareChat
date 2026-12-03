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

    def test_no_object_param_in_generated_files(self):
        for path in (COMMITTED, FINDERS):
            self.assertNotIn("Object?", open(path, encoding="utf-8").read(), path)
        text = open(COMMITTED, encoding="utf-8").read()
        self.assertIn("xEditVersion(int index)", text)

    def test_real_param_keys_keep_their_old_strings(self):
        text = open(COMMITTED, encoding="utf-8").read()
        for prefix, name in [("spaces-sidebar-row-", "row"), ("spaces-sidebar-toggle-", "toggle"),
                             ("story-media-", "storyMedia"), ("story-avatar-", "storyAvatar"),
                             ("bc-url-preview-", "preview"), ("bc-url-preview-stack-", "urlPreviewStack"),
                             ("x_edit_version_", "xEditVersion"), ("tt_", "roomTooltip")]:
            self.assertRegex(text, r"ValueKey<String> %s\((String|int) \w+\) =>\s+ValueKey<String>\('%s\$\w+'\);" % (name, prefix))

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

    def test_headless_other_scenario_rejected(self):
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="chat"><step id="a" action="tap" semantics-id="login.homeserver" platforms="headless"/></scenario>')

    def test_headless_logout_accepted_and_other_rejected(self):
        step = '<step id="a" action="tap" semantics-id="login.homeserver" platforms="headless"/>'
        self.assertIn("logout_scenario_g_test.dart", self.headless('<scenario id="logout">' + step + '</scenario>'))
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="settings">' + step + '</scenario>')

    def test_headless_expect_present(self):
        out = self.headless('<scenario id="login"><step id="a" action="expect-present" semantics-id="login.homeserver" platforms="headless"/></scenario>')
        self.assertIn("expect(LoginFinders.homeserver, findsOneWidget);", out["login_scenario_g_test.dart"])
        with self.assertRaises(SystemExit):
            self.headless('<scenario id="login"><step id="a" action="expect-present" semantics-id="login.nope" platforms="headless"/></scenario>')

    def test_headless_driver_only_actions(self):
        absent = '<step id="a" action="expect-absent" semantics-id="login.homeserver" platforms="headless"/>'
        emit = '<step id="b" action="backend-emit" value="hi" platforms="headless"/>'
        # run by the generic widget test only: accepted for its scenarios, no Dart file written
        for scn in ("receive-message", "restart"):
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

    def test_logout_scenario_confirms_and_expects_login(self):
        text = open(os.path.join(ROOT, "test", "barechat", "generated", "logout_scenario_g_test.dart"), encoding="utf-8").read()
        self.assertIn("tester.tap(DialogFinders.confirm)", text)
        self.assertIn("expect(LoginFinders.signIn, findsOneWidget);", text)

    def test_confirm_dialog_buttons_carry_dialog_ids(self):
        text = open(os.path.join(ROOT, "lib", "barechat", "ui", "utils.dart"), encoding="utf-8").read()
        i = text.index("Future<bool> confirmDialog(")
        body = text[i:text.index("maskSecret", i)]
        self.assertEqual(body.count("identifier: DialogIds.cancel,"), 1)
        self.assertEqual(body.count("identifier: DialogIds.confirm,"), 1)
        self.assertLess(body.index("DialogIds.cancel"), body.index("TextButton("))
        self.assertLess(body.index("DialogIds.confirm"), body.index("FilledButton("))

    def test_no_string_literal_identifier_in_covered_files(self):
        import re
        # a literal key, also split over lines, inside a ternary or interpolated
        # ('tt_${room.id}'); per-row keys are generated functions now
        pat = re.compile(
            r"identifier:\s*['\"]"
            r"|ValueKey(<String>)?\(\s*['\"][^'\"]*['\"]\s*,?\s*\)"
            r"|ValueKey\([^()]*\?\s*['\"][^'\"$]*['\"]\s*:"
        )
        covered = ("login.dart", "chat_list.dart", "chat_view.dart",
                   "app_settings_page.dart", "media_settings.dart", "room_settings.dart",
                   os.path.join("widgets", "chat_input.dart"),
                   os.path.join("widgets", "message_bubble.dart"),
                   os.path.join("widgets", "chat_list_item.dart"),
                   "story_viewer.dart", os.path.join("widgets", "stories_bar.dart"),
                   os.path.join("widgets", "url_preview.dart"),
                   os.path.join("widgets", "spaces_sidebar.dart"))
        for name in covered:
            path = os.path.join(ROOT, "lib", "barechat", "ui", name)
            text = open(path, encoding="utf-8").read()
            m = pat.search(text)
            self.assertIsNone(m, "%s:%d: %s" % (
                name, text[:m.start()].count("\n") + 1 if m else 0, m.group(0) if m else ""))

    def test_chat_buttons_carry_their_semantics_ids(self):
        want = {
            "widgets/chat_input.dart": ["chatSendButton", "chatComposerAttachFile",
                                        "chatComposerEmojiEntry", "chatComposerStickerEntry"],
            "widgets/message_bubble.dart": ["xEditHistoryOpen"],
        }
        for name, ids in want.items():
            text = open(os.path.join(ROOT, "lib", "barechat", "ui", name), encoding="utf-8").read()
            for i in ids:
                self.assertEqual(text.count("identifier: ChatIds.%s," % i), 1, "%s %s" % (name, i))

    def test_app_settings_widgets_carry_their_semantics_ids(self):
        text = open(os.path.join(ROOT, "lib", "barechat", "ui", "app_settings_page.dart"),
                    encoding="utf-8").read()
        for i in ["back", "clearRecentEmoji", "clearRecentStickers", "about", "sourceCode",
                  "agentSettingsTile", "agentHubTile", "bugReport", "website",
                  "editStringField", "editCancel", "editSave"]:
            self.assertEqual(text.count("AppSettingsIds.%s," % i), 1, i)

    def test_media_settings_widgets_carry_their_semantics_ids(self):
        text = open(os.path.join(ROOT, "lib", "barechat", "ui", "media_settings.dart"),
                    encoding="utf-8").read()
        for i in ["autoLoadImages", "linkPreviews", "showCaptions", "clearMediaCache",
                  "mediaArchiveTile", "mediaArchiveDelete", "deleteDialogCancel",
                  "deleteDialogConfirm", "fontSizeSlider", "stickerSizeSlider",
                  "previewLinesSlider", "bubbleRadiusSlider"]:
            self.assertEqual(text.count("MediaSettingsIds.%s," % i), 1, i)

    def test_room_settings_widgets_carry_their_semantics_ids(self):
        text = open(os.path.join(ROOT, "lib", "barechat", "ui", "room_settings.dart"),
                    encoding="utf-8").read()
        for i in ["back", "changeAvatar", "memberSearch", "inviteMember", "isDirect",
                  "mentionsOnly", "autoSaveMedia", "muted", "enableEncryption",
                  "resetEncryptionKeys", "clearLocalCache", "clearAllMessages", "leaveRoom",
                  "forgetRoom", "confirmField", "confirmCancel", "confirmClear",
                  "nameField", "topicField", "copyRoomName", "copyRoomId", "copyTopic",
                  "saveNameTopic", "aclAdd"]:
            self.assertEqual(text.count("RoomSettingsIds.%s," % i), 1, i)

    def test_shared_semantics_helper_is_the_only_one(self):
        ui = os.path.join(ROOT, "lib", "barechat", "ui")
        for name in ["app_settings_page.dart", "media_settings.dart", "room_settings.dart"]:
            text = open(os.path.join(ui, name), encoding="utf-8").read()
            self.assertNotIn("Widget _sid(", text, name)
            self.assertNotIn("Widget _id(", text, name)
            self.assertIn("withSemanticsId(", text, name)
        utils = open(os.path.join(ui, "utils.dart"), encoding="utf-8").read()
        self.assertEqual(utils.count("Widget withSemanticsId("), 1)

    def test_lib_wide_key_literals_are_only_the_listed_internals(self):
        import glob
        import re
        # Keys with no test or scenario reader, kept out of the schema on purpose.
        internals = {"spaces-sidebar-tree"}
        pat = re.compile(r"\b(?:ValueKey(?:<String>)?|Key)\(\s*(['\"])(.*?)\1\s*[,)]")
        found = {}
        for path in sorted(glob.glob(os.path.join(ROOT, "lib", "**", "*.dart"), recursive=True)):
            if os.sep + "generated" + os.sep in path:
                continue
            with open(path, encoding="utf-8") as fh:
                text = fh.read()
            for m in pat.finditer(text):
                found.setdefault(m.group(2), []).append(
                    "%s:%d" % (os.path.relpath(path, ROOT), text[:m.start()].count("\n") + 1))
        self.assertEqual(sorted(set(found) - internals), [], found)
        self.assertEqual(sorted(internals - set(found)), [], "stale entry in the internals list")

    # Schema widgets that still have no semantics id wrap in lib (empty now).
    # The list may only shrink: the test below fails when an entry gets wrapped, and fails
    # for any widget missing from both lib and this list.
    UNWRAPPED_ALLOWLIST = set()
    # Widgets sitting in more than one branch of one build method.
    MULTI_WRAP = {"AgentHubIds.hubError": 2}

    def test_every_schema_widget_has_exactly_one_semantics_wrap(self):
        import glob
        import re
        import xml.etree.ElementTree as ET

        def camel(i, up=False):
            p = i.split("-")
            r = p[0] + "".join(x.capitalize() for x in p[1:])
            return r[0].upper() + r[1:] if up else r

        lib = ""
        for path in glob.glob(os.path.join(ROOT, "lib", "**", "*.dart"), recursive=True):
            if os.sep + "generated" + os.sep in path:
                continue
            with open(path, encoding="utf-8") as fh:
                lib += fh.read()
        missing, bad_count, stale = [], [], []
        seen = set()
        for sc in ET.parse(XML).getroot().iter("screen"):
            for w in sc.iter("widget"):
                if w.get("kind") == "list" or w.get("param"):
                    continue
                ref = camel(sc.get("id"), True) + "Ids." + camel(w.get("id"))
                seen.add(ref)
                n = len(re.findall(r"withSemanticsId\(\s*[^,]*?\b%s\b" % re.escape(ref), lib)) \
                    + len(re.findall(r"identifier:\s*%s\b" % re.escape(ref), lib))
                if ref in self.UNWRAPPED_ALLOWLIST:
                    if n:
                        stale.append(ref)
                elif n == 0:
                    missing.append(ref)
                elif n != self.MULTI_WRAP.get(ref, 1):
                    bad_count.append("%s x%d" % (ref, n))
        self.assertEqual(missing, [])
        self.assertEqual(bad_count, [])
        self.assertEqual(stale, [], "wrapped now: remove from the allowlist")
        self.assertEqual(sorted(self.UNWRAPPED_ALLOWLIST - seen), [], "not a schema widget")

    # Step ids that no schema widget or lib widget carries yet; the step is
    # UNWIRED on purpose. Remove the entry when the widget gets defined.
    KNOWN_UNDEFINED_IDS = set()

    def test_scenario_drivers_use_ids_g_not_semantics_literals(self):
        import glob
        import re
        import xml.etree.ElementTree as ET
        root = ET.parse(XML).getroot()
        screens = {sc.get("id") for sc in root.iter("screen")}
        ids = {w.get("semantics-id") for w in root.iter("widget")}
        files = []
        for sub in ("scenario", "android_scenario", "linux", "windows"):
            files += glob.glob(os.path.join(ROOT, "tool", sub, "**", "*.py"), recursive=True)
        files += glob.glob(os.path.join(ROOT, "scripts", "ux_*.py"))
        files = [f for f in files if os.sep + "generated" + os.sep not in f]
        self.assertTrue(any(f.endswith("headless_runner.py") for f in files))
        for must in ("scenario_lib.py", "stand_scenario.py", "test_uia_reader.py"):
            self.assertTrue(any(f.endswith(os.sep + must) for f in files), must)
        lit = re.compile(r"""(['"])([a-z][a-z0-9-]*\.[a-z][a-z0-9-]*)\1""")
        bad = []
        for path in sorted(files):
            with open(path, encoding="utf-8") as fh:
                for n, line in enumerate(fh, 1):
                    for m in lit.finditer(line):
                        v = m.group(2)
                        if v in ids or (v.split(".")[0] in screens and v not in self.KNOWN_UNDEFINED_IDS):
                            bad.append("%s:%d: %s" % (os.path.relpath(path, ROOT), n, v))
        self.assertEqual(bad, [])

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

    def test_agent_screens_use_the_shared_semantics_helper(self):
        import glob
        import re
        agent = os.path.join(ROOT, "lib", "barechat", "agent")
        files = sorted(glob.glob(os.path.join(agent, "**", "*.dart"), recursive=True))
        for path in files:
            with open(path, encoding="utf-8") as fh:
                text = fh.read()
            self.assertIsNone(re.search(r"Widget\s+_?\w*(sid|semanticsid|withid)\w*\(", text, re.I), path)
        wrapped = {
            "hub_page.dart": ["AgentHubIds.hubUnavailable", "AgentHubIds.hubNode", "AgentHubIds.hubNotFound",
                              "AgentHubIds.hubCreate", "AgentHubIds.hubSync", "AgentHubIds.hubSettings",
                              "AgentHubIds.hubFolder", "AgentHubIds.hubError", "AgentHubIds.hubSyncMsg"],
            "agent_chat_view.dart": ["AgentChatIds.agentConfirmCard", "AgentChatIds.agentConfirmDecline",
                                     "AgentChatIds.agentConfirmSend", "AgentChatIds.agentInput", "AgentChatIds.agentSend",
                                     "AgentChatIds.agentClear", "AgentChatIds.agentConfirmText"],
            "agent_settings_page.dart": ["AgentSettingsIds.agentKeyInput", "AgentSettingsIds.agentKeySave",
                                         "AgentSettingsIds.agentKeyMasked", "AgentSettingsIds.agentKeyRemove"],
        }
        for name, ids in wrapped.items():
            path = [f for f in files if f.endswith(os.sep + name)][0]
            with open(path, encoding="utf-8") as fh:
                text = fh.read()
            for i in ids:
                # hubError sits in two branches of the page, one visible at a time
                self.assertEqual(text.count("withSemanticsId(%s," % i), 2 if i == "AgentHubIds.hubError" else 1, i)

    def test_tests_use_generated_keys_not_schema_literals(self):
        import glob
        import re
        import xml.etree.ElementTree as ET
        exact, prefixes = set(), set()
        for w in ET.parse(XML).getroot().iter("widget"):
            if w.get("key") and w.get("param"):
                prefixes.add(w.get("key"))
            elif w.get("key"):
                exact.add(w.get("key"))
        self.assertGreater(len(exact), 40)
        pat = re.compile(r"ValueKey(?:<String>)?\(\s*'([^'$]*)'\s*,?\s*\)")
        bad = []
        for path in sorted(glob.glob(os.path.join(ROOT, "test", "barechat", "*.dart"))):
            # schema_keys_test.dart pins the generated constants to the data
            # file values on purpose; with generated names it would be a tautology.
            if os.path.basename(path) == "schema_keys_test.dart":
                continue
            text = open(path, encoding="utf-8").read()
            for m in pat.finditer(text):
                k = m.group(1)
                if k in exact or any(k.startswith(p) and len(k) > len(p) for p in prefixes):
                    bad.append("%s:%d: %s" % (os.path.basename(path), text[:m.start()].count("\n") + 1, m.group(0)))
            for m in re.finditer(r"ValueKey(?:<String>)?\(\s*'([^'$]*)\$", text):
                if m.group(1) in prefixes:
                    bad.append("%s:%d: %s" % (os.path.basename(path), text[:m.start()].count("\n") + 1, m.group(0)))
        self.assertEqual(bad, [])

    def test_agent_lib_uses_generated_keys_not_schema_literals(self):
        import glob
        import re
        import xml.etree.ElementTree as ET
        exact, prefixes = set(), set()
        for sc in ET.parse(XML).getroot().iter("screen"):
            if sc.get("id").startswith("agent"):
                for w in sc.iter("widget"):
                    if w.get("key") and w.get("param"):
                        prefixes.add(w.get("key"))
                    elif w.get("key"):
                        exact.add(w.get("key"))
        self.assertGreaterEqual(len(exact), 22)
        self.assertEqual(len(prefixes), 2)
        pat = re.compile(r"ValueKey(?:<String>)?\(\s*'([^'$]*)'\s*,?\s*\)")
        bad = []
        for path in sorted(glob.glob(os.path.join(ROOT, "lib", "barechat", "agent", "**", "*.dart"), recursive=True)):
            text = open(path, encoding="utf-8").read()
            for m in pat.finditer(text):
                if m.group(1) in exact:
                    bad.append("%s:%d: %s" % (os.path.basename(path), text[:m.start()].count("\n") + 1, m.group(0)))
            for m in re.finditer(r"ValueKey(?:<String>)?\(\s*'(\w*)\$", text):
                if m.group(1) in prefixes:
                    bad.append("%s:%d: %s" % (os.path.basename(path), text[:m.start()].count("\n") + 1, m.group(0)))
        self.assertEqual(bad, [])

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

    def test_inspect_endpoints_single_sourced(self):
        # The path of every inspection endpoint exists as a literal only in the schema and the
        # files generated from it. The Dart server, the Python clients and the scenario drivers
        # use InspectEndpoints.* / inspect_g.INSPECT_*; a new quoted path or the port number in
        # them fails here.
        import glob
        import re
        import xml.etree.ElementTree as ET
        root = ET.parse(XML).getroot()
        paths = [e.get("path") for e in root.findall("inspect-endpoint")]
        port = root.find("inspect-port").get("value")
        self.assertGreaterEqual(len(paths), 8)
        quoted = re.compile(r"""['"](%s)['"]""" % "|".join(re.escape(p) for p in paths))
        gen_dart = os.path.join("lib", "barechat", "features", "generated")
        dart = os.path.join(ROOT, "lib", "barechat", "features", "dev_inspect_server.dart")
        py_files = []
        for sub in ("scripts", "tool"):
            for dirpath, _, names in os.walk(os.path.join(ROOT, sub)):
                if os.sep + "generated" in dirpath + os.sep:
                    continue
                py_files += [os.path.join(dirpath, n) for n in names
                             if n.endswith(".py") and not n.startswith("test_")]
        self.assertTrue(any(f.endswith("ux_add_account_flow.py") for f in py_files))
        # Only these files talk to the inspection server. Other drivers quote "/login" and "/state"
        # for the Matrix homeserver API (tool/android_scenario/peer.py, tool/windows/stand_scenario.py),
        # which are different paths with the same spelling; they are not the inspect endpoints.
        inspect_clients = [f for f in py_files
                           if os.path.basename(f).startswith("ux_")
                           or os.sep + os.path.join("tool", "scenario") + os.sep in f]
        bad = []
        for f in [dart] + py_files:
            with open(f, encoding="utf-8") as fh:
                for n, line in enumerate(fh, 1):
                    code = line.split("//")[0] if f.endswith(".dart") else line.split("#")[0]
                    if (f == dart or f in inspect_clients) and quoted.search(code) or re.search(r"\b%s\b" % port, code):
                        bad.append("%s:%d" % (os.path.relpath(f, ROOT), n))
        self.assertEqual(bad, [], "literal inspect path or port outside the schema: %s" % bad)
        self.assertIn("InspectEndpoints.", open(dart, encoding="utf-8").read())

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


if __name__ == "__main__":
    unittest.main()
