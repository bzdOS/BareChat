# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_SCENARIO_LIB
# purpose: Offline unit tests of the scenario parsing and step-check logic
#   (scenario_lib.py) and the user-name prefix of the shared stand script.
# input: none (inline fixtures only; no device, no network).
# output: unittest result; run with `python3 -m unittest test_scenario_lib`
#   from this directory.
# sideEffects: writes a temporary credentials file under a temp directory.
# END_TEST_SCENARIO_LIB

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402
import subprocess  # noqa: E402


def dump(*nodes):
    body = "".join(
        '<node class="android.widget.%s" text="%s" content-desc="%s" resource-id="" bounds="%s" '
        'focused="false" checked="false"/>' % n for n in nodes)
    return '<?xml version="1.0"?><hierarchy>%s</hierarchy>' % body


B = "[0,100][400,200]"


class ParseTests(unittest.TestCase):
    def test_parse_and_find(self):
        ns = lib.parse_dump(dump(("Button", "", "Назад к комнатам", B)))
        self.assertEqual(lib.center(ns[0]), (200, 150))
        self.assertIsNotNone(lib.find(ns, lib.N_BACK))
        self.assertIsNone(lib.find(ns, "нет такого"))

    def test_garbage_is_empty(self):
        self.assertEqual(lib.parse_dump("not xml"), [])

    def test_offscreen_node_is_not_found(self):
        ns = lib.parse_dump(dump(("Button", "", "Назад к комнатам", "[0,0][0,0]")))
        self.assertIsNone(lib.find(ns, lib.N_BACK))

    def test_entities_decoded(self):
        ns = lib.parse_dump(dump(("Button", "", "Реагировать: &#128077;", B)))
        self.assertIn(lib.THUMBS_UP, ns[0]["desc"])


class ConsoleTests(unittest.TestCase):
    def test_parse_console(self):
        self.assertTrue(lib.parse_console('log noise\n{"ok": true, "x": 1}\n')["ok"])
        self.assertFalse(lib.parse_console("panic: boom")["ok"])
        self.assertFalse(lib.parse_console('{"error": "e"}')["ok"])

    def test_message_received_needs_decrypted_message_from_sender(self):
        good = {"type": "m.room.message", "sender": "@p:s", "body": "hello there"}
        utd = {"type": "m.room.encrypted", "sender": "@p:s", "body": ""}
        other = {"type": "m.room.message", "sender": "@q:s", "body": "hello there"}
        self.assertTrue(lib.message_received([good], "@p:s", "hello"))
        self.assertFalse(lib.message_received([utd], "@p:s", ""))  # undecryptable never counts
        self.assertFalse(lib.message_received([other], "@p:s", "hello"))
        self.assertFalse(lib.message_received([], "@p:s", "hello"))
        self.assertEqual(lib.undecryptable([good, utd, utd]), 2)

    def test_edit_event_body_counts(self):
        edit = {"type": "m.room.message", "sender": "@p:s", "body": "* edit2 1"}
        self.assertTrue(lib.message_received([edit], "@p:s", "edit2 1"))


class ScreenTests(unittest.TestCase):
    def test_login_screen(self):
        ns = lib.parse_dump(dump(("EditText", "x", "", B), ("EditText", "", "", B), ("EditText", "", "", B),
                                 ("Button", "", "Войти", B)))
        self.assertTrue(lib.is_login_screen(ns))
        self.assertFalse(lib.is_chat_list(ns))

    def test_chat_list(self):
        ns = lib.parse_dump(dump(("View", "", "Чаты (2)", B), ("EditText", "", "", B)))
        self.assertTrue(lib.is_chat_list(ns))
        self.assertFalse(lib.is_login_screen(ns))

    def test_reaction_not_confused_with_menu_button(self):
        menu = lib.parse_dump(dump(("Button", "", "Реагировать: &#128077;", B)))
        self.assertFalse(lib.reaction_visible(menu, lib.THUMBS_UP))
        shown = lib.parse_dump(dump(("Button", "", "You and bc_and_phone reacted &#128077; — tap to toggle", B)))
        self.assertTrue(lib.reaction_visible(shown, lib.THUMBS_UP))

    def test_encrypted_marker_required(self):
        enc = lib.parse_dump(dump(("Button", "", "Вы&#10;secret 1&#10;Зашифровано&#10;Отправлено", B)))
        plain = lib.parse_dump(dump(("Button", "", "Вы&#10;secret 1&#10;Отправлено", B)))
        self.assertTrue(lib.encrypted_message_visible(enc, "secret 1"))
        self.assertFalse(lib.encrypted_message_visible(plain, "secret 1"))

    def test_edit_and_reply_modes(self):
        ns = lib.parse_dump(dump(("View", "", "Редактирование&#10;old text&#10;Печатает…", B),
                                 ("View", "", "Ответ на&#10;quoted&#10;Ответ…", B)))
        self.assertTrue(lib.edit_mode(ns, "old text"))
        self.assertFalse(lib.edit_mode(ns, "other"))
        self.assertTrue(lib.reply_mode(ns, "quoted"))

    def test_edited_message_replaced(self):
        ns = lib.parse_dump(dump(("Button", "", "Вы&#10;edit1 5", B)))
        self.assertEqual(lib.message_count(ns, "secret 5"), 0)
        self.assertEqual(lib.message_count(ns, "edit1 5"), 1)

    def test_dialogs_and_settings(self):
        ns = lib.parse_dump(dump(("TextView", "Разрешить приложению BareChat отправлять уведомления?", "", B),
                                 ("Button", "Разрешить", "", B)))
        self.assertTrue(lib.allow_dialog(ns))
        ns = lib.parse_dump(dump(("View", "", "Push-уведомления недоступны", B)))
        self.assertTrue(lib.push_unavailable_dialog(ns))
        ns = lib.parse_dump(dump(("Button", "", "Скопировать ID пользователя: @bc_and_phone:x", B)))
        self.assertTrue(lib.settings_visible(ns, "@bc_and_phone"))


class SummaryTests(unittest.TestCase):
    def test_all_ok(self):
        self.assertEqual(lib.summary([("a", True), ("b", True)]), "scenario steps=2/2 ok")

    def test_failed_named(self):
        self.assertEqual(lib.summary([("a", True), ("b", False), ("c", False)]),
                         "scenario steps=1/3 ok; failed: b, c")


class AccountsTests(unittest.TestCase):
    def get(self, prefix, line):
        # `get` reads the file only: no network.
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "a.env")
            with open(p, "w") as f:
                f.write(line)
            e = dict(os.environ, STAND_ACCOUNTS_FILE=p)
            e.pop("STAND_USER_PREFIX", None)
            if prefix is not None:
                e["STAND_USER_PREFIX"] = prefix
            return subprocess.run(["bash", lib.STAND_SCRIPT, "get", "phone"], env=e,
                                  capture_output=True, text=True)

    def test_prefix_default_is_linux(self):
        for pre in (None, ""):
            r = self.get(pre, "bc_lin_phone=x\n")
            self.assertEqual((r.returncode, r.stdout.strip()), (0, "bc_lin_phone"))

    def test_prefix_android(self):
        r = self.get("bc_and_", "bc_and_phone=abc=def\n")
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "bc_and_phone"))

    def test_prefix_garbage_refused(self):
        for pre in ("evil", "bc_X_", "bc__", "bc_and_x", "bc_and_\n"):
            self.assertNotEqual(self.get(pre, "bc_lin_phone=x\n").returncode, 0, pre)

    def test_existing_and_lines_readable(self):
        e = dict(os.environ, STAND_USER_PREFIX="bc_and_")
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "a.env")
            with open(p, "w") as f:
                f.write("bc_and_phone=abc=def\n")
            e["STAND_ACCOUNTS_FILE"] = p
            old = os.environ.copy()
            os.environ.update(e)
            try:
                self.assertEqual(lib.password("phone"), "abc=def")
                self.assertEqual(lib.password("bc_and_phone"), "abc=def")
            finally:
                os.environ.clear()
                os.environ.update(old)
        self.assertEqual(lib.full_name("peer"), "bc_and_peer")
        self.assertEqual(lib.full_name("bc_and_peer"), "bc_and_peer")



if __name__ == "__main__":
    unittest.main()
