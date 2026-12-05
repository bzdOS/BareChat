# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_NET_ROOM_GUARD
# purpose: The net steps act only inside the encrypted room. Real evidence shape (run d3bfce4a, dumps
#   73-78): media_cancel_upload left the app on the share picker ("Поделиться в...", search field, room
#   rows); net_peer_message_after_restore never saw the text and net_phone_message_after_restore typed
#   into the picker search. net_cut must open the room first and cut nothing when that fails; the two
#   after-restore steps must fail with what was searched when the room is not open, typing nothing.
# input: none (fake device). output: unittest result. sideEffects: none
# END_TEST_NET_ROOM_GUARD

import os
import sys
import unittest
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

ROOM = "bc_and enc 103407"


def dump(*items):
    rows = []
    for i, (cls, desc) in enumerate(items):
        rows.append('<node class="android.widget.%s" text="" content-desc=%s bounds="[0,%d][400,%d]"/>'
                    % (cls, quoteattr(desc), 100 + i * 100, 190 + i * 100))
    return lib.parse_dump("<hierarchy>" + "".join(rows) + "</hierarchy>")


PICKER = dump(("Button", "Отмена"), ("TextView", "Поделиться в..."), ("EditText", "Поиск"),
              ("Button", "B\n" + ROOM), ("Button", "B\nbc_and new 103709"))


def room_screen():
    return dump(("Button", lib.N_BACK[0]),
                ("TextView", ROOM), ("EditText", "msg"))


class Dev:
    def __init__(self, ns):
        self.ns, self.cmds = ns, []

    def adb(self, *a):
        self.cmds.append(a)
        return ""

    def nodes(self):
        return self.ns

    def evidence(self, label):
        return label, self.ns

    def wait_for(self, check, t):
        return self.ns


def runner(ns):
    r = scenario.Runner(Dev(ns), {})
    r.rooms = {"names": {"enc": ROOM}}
    r.stamp = "103407"
    r.composed = []
    r.compose = lambda t: r.composed.append(t)
    r.hide_keyboard = lambda: None
    r.peer = lambda *a: (True, "peer ok")
    return r


class Guard(unittest.TestCase):
    def test_picker_is_not_the_room(self):
        why = runner(PICKER).room_guard(PICKER)
        self.assertIn(ROOM, why)
        self.assertIn("Поделиться в...", why)

    def test_room_screen_passes(self):
        ns = room_screen()
        self.assertTrue(lib.is_room_open(ns), "fixture must be a room screen")
        self.assertEqual("", runner(ns).room_guard(ns))

    def test_peer_after_fails_on_picker_without_waiting(self):
        ok, _, note = runner(PICKER).s_net_peer_after()
        self.assertFalse(ok)
        self.assertIn("not open", note)

    def test_phone_after_types_nothing_on_picker(self):
        r = runner(PICKER)
        ok, _, note = r.s_net_phone_after()
        self.assertFalse(ok)
        self.assertEqual([], r.composed)
        self.assertIn("not open", note)

    def test_net_cut_cuts_nothing_when_room_not_opened(self):
        r = runner(PICKER)
        r.s_open_enc = lambda key="enc": (False, "open-enc", "room did not open")
        ok, _, note = r.s_net_cut()
        self.assertFalse(ok)
        self.assertTrue(note.startswith("setup: "))
        self.assertEqual([], r.dev.cmds)

    def test_net_cut_opens_room_before_cutting(self):
        r = runner(room_screen())
        order = []
        r.s_open_enc = lambda key="enc": (order.append("open"), (True, "n", ""))[1]
        r.dev.adb = lambda *a: order.append("adb") or ""
        r.s_net_cut()
        self.assertEqual("open", order[0])


if __name__ == "__main__":
    unittest.main()
