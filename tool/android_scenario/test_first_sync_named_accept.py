# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_FIRST_SYNC_NAMED_ACCEPT
# purpose: (1) An invites step that finds no filter control names the real cause when the
#   chat list never synced ("first sync not delivered after N s"), and keeps the old reason
#   when the list did sync. (2) The new-room accept step taps the Accept button of the named
#   room, not the first one, and reports which room it accepted; a leftover invite of another
#   room neither fails nor satisfies it.
# input: none (scripted dumps through a fake device; no adb).
# output: unittest result.
# sideEffects: temp dir only
# END_TEST_FIRST_SYNC_NAMED_ACCEPT

import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402


def dump(*nodes):
    body = "".join(
        '<node class="android.widget.%s" text="" content-desc="%s" resource-id="" bounds="%s" '
        'focused="false" checked="false"/>' % n for n in nodes)
    return lib.parse_dump('<?xml version="1.0"?><hierarchy>%s</hierarchy>' % body)


SPINNER = dump(("View", "Чаты (0)", "[24,63][160,105]"), ("View", "Загрузка", "[100,400][300,500]"))
SYNCED_NO_FILTER = dump(("View", "Чаты (0)", "[24,63][160,105]"),
                        ("View", "Синхронизировано только что · 12:00", "[24,110][360,140]"))
ROW_ONLY = dump(("View", "Чаты (1)", "[24,63][160,105]"),
                ("Button", "bc_room&#10;Привет", "[0,703][400,816]"))

CHIP = ("Button", "Приглашения (2)", "[18,129][265,201]")
CLEAR = ("Button", "Очистить", "[250,597][368,669]")
HEADER_ON = ("View", "Чаты (3) · Приглашения", "[24,63][160,105]")
OLD_ROW = ("Button", "bc_old room&#10;ПРИГЛАШЕНИЕ", "[0,603][400,716]")
OLD_ACCEPT = ("Button", "Принять", "[114,659][223,701]")
NEW_ROW = ("Button", "bc_new room&#10;ПРИГЛАШЕНИЕ", "[0,703][400,816]")
NEW_ACCEPT = ("Button", "Принять", "[114,759][223,801]")


class R:
    def __init__(self, out=b"", rc=0):
        self.stdout, self.stderr, self.returncode = out, b"", rc


def no_sleep():
    """time.sleep off, including the sleep bound as a default argument in
    scenario_lib (clear_invites_filter) that mock.patch("time.sleep") does not reach."""
    import contextlib
    st = contextlib.ExitStack()
    st.enter_context(mock.patch("time.sleep"))
    st.enter_context(mock.patch.object(lib.clear_invites_filter, "__defaults__", (lambda *_: None,)))
    st.enter_context(mock.patch.object(lib.open_invites_filter, "__defaults__", (lambda *_: None,)))
    return st


def fake_run(args, **kw):
    """No real adb: the logcat helper of the device calls subprocess directly."""
    if "date" in args:
        return R(b"11-22 18:30:00.000\n")
    return R()


class FakeDevice(scenario.Device):
    """Device whose dumps come from a script; records the taps."""

    def __init__(self, outdir, frames):
        super().__init__("s", outdir)
        self.frames = frames  # name -> nodes
        self.state = "start"
        self.taps = []

    def adb(self, *args, binary=False):
        if "date" in args:
            return "11-22 18:30:00.000\n"
        return b"" if binary else ""

    def nodes(self):
        return self.frames[self.state]

    def evidence(self, label):
        return "00-" + label, self.nodes()

    def tap_node(self, node):
        self.taps.append(node["desc"] + "@" + str(node["bounds"]))
        if node["bounds"] == (114, 759, 223, 801):  # Accept of the new room
            self.state = "new_joined"
        elif node["desc"] == "Очистить":
            self.state = "unfiltered"


class FirstSyncReason(unittest.TestCase):
    def run_step(self, frame, login_secs_ago=33):
        with tempfile.TemporaryDirectory() as td, mock.patch("subprocess.run", fake_run), no_sleep():
            d = FakeDevice(td, {"start": frame})
            r = scenario.Runner(d, {})
            r.list_reached_at = scenario.time.time() - login_secs_ago
            r.peer_membership = lambda: []
            ok, _name, why = r.s_accept_invite()
            return ok, why

    def test_spinner_only_names_the_first_sync(self):
        ok, why = self.run_step(SPINNER)
        self.assertFalse(ok)
        self.assertIn("first sync not delivered after 3", why)  # 33 s, a little more under load
        self.assertNotIn("no pending-invites filter", why)

    def test_synced_list_without_filter_keeps_the_old_reason(self):
        ok, why = self.run_step(SYNCED_NO_FILTER)
        self.assertFalse(ok)
        self.assertIn("no pending-invites filter", why)
        self.assertNotIn("first sync", why)

    def test_a_room_row_counts_as_synced(self):
        self.assertTrue(lib.list_synced(ROW_ONLY))
        self.assertTrue(lib.list_synced(SYNCED_NO_FILTER))
        self.assertFalse(lib.list_synced(SPINNER))
        self.assertFalse(lib.list_synced([]))


class NamedAccept(unittest.TestCase):
    def frames(self):
        both = dump(HEADER_ON, CHIP, CLEAR, OLD_ROW, OLD_ACCEPT, NEW_ROW, NEW_ACCEPT)
        joined = dump(HEADER_ON, CHIP, CLEAR, OLD_ROW, OLD_ACCEPT,
                      ("Button", "bc_new room&#10;Привет", "[0,703][400,816]"))
        unfiltered = dump(("View", "Чаты (3)", "[24,63][160,105]"), CHIP)
        return {"start": both, "new_joined": joined, "unfiltered": unfiltered}

    def run_step(self, room):
        with tempfile.TemporaryDirectory() as td, mock.patch("subprocess.run", fake_run), no_sleep():
            d = FakeDevice(td, self.frames())
            r = scenario.Runner(d, {})
            r.peer_membership = lambda: []
            ok, _name, why = r.s_accept_invite(1, "x", room=room)
            return ok, why, d.taps

    def test_taps_the_named_room_not_the_first_accept(self):
        ok, why, taps = self.run_step("bc_new room")
        self.assertTrue(ok, why)
        accepts = [t for t in taps if t.startswith("Принять")]
        self.assertEqual(accepts, ["Принять@(114, 759, 223, 801)"])
        self.assertIn("bc_new room", why)
        self.assertNotIn("bc_old room", why)

    def test_leftover_invite_does_not_fail_the_step(self):
        ok, _why, _taps = self.run_step("bc_new room")
        self.assertTrue(ok)  # bc_old room is still an invite in the final frame

    def test_missing_room_is_not_replaced_by_another_invite(self):
        ok, why, taps = self.run_step("bc_absent room")
        self.assertFalse(ok)
        self.assertEqual([t for t in taps if t.startswith("Принять")], [])
        self.assertIn("no Accept button for room 'bc_absent room'", why)
        self.assertIn("bc_old room", why)

    def test_new_room_setup_passes_the_named_room(self):
        with tempfile.TemporaryDirectory() as td, mock.patch("subprocess.run", fake_run), no_sleep():
            d = FakeDevice(td, self.frames())
            r = scenario.Runner(d, {})
            r.peer = lambda *a: (True, "")
            r.peer_env = {"SCENARIO_DIR": td}
            import json
            json.dump({"names": {"enc": "bc_old room", "new": "bc_new room"}},
                      open(os.path.join(td, "rooms.json"), "w"))
            r.hide_keyboard = lambda: None
            ok, _name, why = r.s_new_room_setup()
            self.assertTrue(ok, why)
            self.assertIn("bc_new room", why)
            self.assertEqual([t for t in d.taps if t.startswith("Принять")], ["Принять@(114, 759, 223, 801)"])


if __name__ == "__main__":
    unittest.main()
