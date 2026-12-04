# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_NAV_TO_LIST
# purpose: Offline behaviour tests that navigation to the chat list is self-verifying: one stale
#   dump or one missed tap must not make a step fail or pass wrongly.
# input: none (scripted fake device).
# output: unittest result; run `python3 test_nav_to_list.py` from this directory.
# sideEffects: none
# END_TEST_NAV_TO_LIST

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402


def dump(*nodes):
    body = "".join(
        '<node class="android.widget.%s" text="" content-desc="%s" resource-id="" bounds="%s" '
        'focused="false" checked="false"/>' % n for n in nodes)
    return '<?xml version="1.0"?><hierarchy>%s</hierarchy>' % body


HEADER = ("View", "Чаты (1) · Приглашения", "[24,63][160,105]")
PLAIN = ("View", "Чаты (1)", "[24,63][160,105]")
CLEAR = ("Button", "Очистить", "[250,597][368,669]")
ROW = ("Button", "bc_fake room&#10;Привет", "[0,703][400,816]")
BACK = ("Button", "Назад к комнатам", "[0,30][80,100]")

FILTERED = dump(HEADER, CLEAR)
LIST = dump(PLAIN, ROW)
LIST_FILTERED_ROW = dump(HEADER, CLEAR, ROW)
CHAT = dump(BACK, ("EditText", "Сообщение", "[0,900][400,960]"))


class FakeDev:
    # nodes() returns the scripted screens in order; the last one repeats.
    def __init__(self, *screens):
        self.screens = [lib.parse_dump(x) for x in screens]
        self.taps = []
        self.keys = []

    def nodes(self):
        return self.screens.pop(0) if len(self.screens) > 1 else self.screens[0]

    def tap_node(self, n):
        self.taps.append(n["desc"])

    def adb(self, *args):
        self.keys.append(args)
        return ""

    def swipes(self):
        return [a for a in self.keys if "swipe" in a]


NOSLEEP = lambda s: None  # noqa: E731


class ClearFilterTests(unittest.TestCase):
    def test_stale_first_dump_without_header_still_taps_clear(self):
        dev = FakeDev(LIST, FILTERED, LIST, LIST)
        self.assertEqual(lib.clear_invites_filter(dev, NOSLEEP), "")
        self.assertEqual(dev.taps, ["Очистить"])

    def test_filter_returning_on_confirmation_dump_is_not_off(self):
        dev = FakeDev(FILTERED, LIST, FILTERED)
        self.assertNotEqual(lib.clear_invites_filter(dev, NOSLEEP), "")
        self.assertGreaterEqual(len(dev.taps), 2)

    def test_two_clean_dumps_without_any_tap_is_off(self):
        dev = FakeDev(LIST)
        self.assertEqual(lib.clear_invites_filter(dev, NOSLEEP), "")
        self.assertEqual(dev.taps, [])


class EnsureChatListTests(unittest.TestCase):
    def test_from_open_chat_taps_back_then_confirms(self):
        dev = FakeDev(CHAT, LIST, LIST)
        self.assertEqual(lib.ensure_chat_list(dev, NOSLEEP), "")
        self.assertEqual(dev.taps, ["Назад к комнатам"])
        self.assertEqual(dev.keys, [])

    def test_chat_that_never_closes_gives_reason(self):
        dev = FakeDev(CHAT)
        why = lib.ensure_chat_list(dev, NOSLEEP)
        self.assertIn("chat still open", why)
        self.assertEqual(len(dev.taps), 5)

    def test_back_key_when_no_back_button(self):
        other = dump(("View", "Что-то", "[0,0][10,10]"))
        dev = FakeDev(other, LIST, LIST)
        self.assertEqual(lib.ensure_chat_list(dev, NOSLEEP), "")
        self.assertEqual(dev.keys, [("shell", "input", "keyevent", "KEYCODE_BACK")])

    def test_filter_that_stays_on_gives_reason(self):
        dev = FakeDev(FILTERED)
        self.assertIn("Invites filter still on", lib.ensure_chat_list(dev, NOSLEEP))

    def test_allow_filter_keeps_the_filter_on(self):
        dev = FakeDev(FILTERED_LIST_HDR := dump(HEADER, CLEAR, ROW))
        self.assertEqual(lib.ensure_chat_list(dev, NOSLEEP, allow_filter=True), "")
        self.assertEqual(dev.taps, [])

    def test_single_clean_dump_is_not_enough(self):
        dev = FakeDev(LIST, FILTERED)
        self.assertNotEqual(lib.ensure_chat_list(dev, NOSLEEP), "")


def pkg_dump(pkg, *nodes):
    return dump(*nodes).replace("<node ", '<node package="%s" ' % pkg)


BACK_KEY = ("shell", "input", "keyevent", "KEYCODE_BACK")
MONKEY = ("shell", "monkey", "-p", "im.barechat", "-c", "android.intent.category.LAUNCHER", "1")


class EnsureChatListNoBlindBackTests(unittest.TestCase):
    def test_empty_first_dump_sends_no_back_key(self):
        dev = FakeDev("", LIST, LIST)
        self.assertEqual(lib.ensure_chat_list(dev, NOSLEEP), "")
        self.assertNotIn(BACK_KEY, dev.keys)

    def test_only_empty_dumps_never_send_back_and_say_so(self):
        dev = FakeDev("")
        self.assertIn("no screen dump taken", lib.ensure_chat_list(dev, NOSLEEP))
        self.assertEqual(dev.keys, [])

    def test_launcher_is_brought_back_without_back_key(self):
        launcher = pkg_dump("com.android.launcher3", ("View", "Браузер", "[0,0][10,10]"))
        app_list = pkg_dump("im.barechat", PLAIN, ROW)
        dev = FakeDev(launcher, app_list, app_list)
        self.assertEqual(lib.ensure_chat_list(dev, NOSLEEP), "")
        self.assertNotIn(BACK_KEY, dev.keys)
        self.assertEqual(dev.keys, [MONKEY])

    def test_launcher_that_stays_names_it_in_reason(self):
        dev = FakeDev(pkg_dump("com.android.launcher3", ("View", "Браузер", "[0,0][10,10]")))
        self.assertIn("app was not in front", lib.ensure_chat_list(dev, NOSLEEP))
        self.assertNotIn(BACK_KEY, dev.keys)

    def test_app_open_chat_taps_back_button(self):
        chat = pkg_dump("im.barechat", BACK, ("EditText", "Сообщение", "[0,900][400,960]"))
        dev = FakeDev(chat, LIST, LIST)
        self.assertEqual(lib.ensure_chat_list(dev, NOSLEEP), "")
        self.assertEqual(dev.taps, ["Назад к комнатам"])
        self.assertEqual(dev.keys, [])

    def test_unknown_app_screen_without_back_button_still_sends_back_key(self):
        other = pkg_dump("im.barechat", ("View", "Что-то", "[0,0][10,10]"))
        dev = FakeDev(other, LIST, LIST)
        self.assertEqual(lib.ensure_chat_list(dev, NOSLEEP), "")
        self.assertEqual(dev.keys, [BACK_KEY])


class OpenRoomTests(unittest.TestCase):
    def setUp(self):
        self._sleep = scenario.time.sleep
        scenario.time.sleep = NOSLEEP

    def tearDown(self):
        scenario.time.sleep = self._sleep

    def runner(self, dev):
        r = scenario.Runner.__new__(scenario.Runner)
        r.dev = dev
        return r

    def test_filter_on_is_cleared_then_row_tapped(self):
        dev = FakeDev(LIST_FILTERED_ROW, LIST_FILTERED_ROW, LIST, LIST, LIST, LIST, LIST)
        r = self.runner(dev)
        r.open_room("bc_fake room")
        self.assertEqual(dev.taps[0], "Очистить")
        self.assertTrue(dev.taps[-1].startswith("bc_fake room"))
        self.assertEqual(r.nav_reason, "")

    def test_missing_row_records_nav_reason(self):
        dev = FakeDev(CHAT)
        r = self.runner(dev)
        r.open_room("bc_fake room")
        self.assertIn("chat still open", r.nav_reason)


if __name__ == "__main__":
    unittest.main()
