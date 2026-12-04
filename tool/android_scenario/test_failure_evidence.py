# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_FAILURE_EVIDENCE
# purpose: The reaction wire check polls the peer's server view (not one read) and records
#   attempts and elapsed time; a wire or delete failure leaves the peer event list, the app log
#   and the UI tree in the run dir. Mocked peer, adb and clock.
# input: none. output: unittest result. sideEffects: temp dir only.
# END_TEST_FAILURE_EVIDENCE

import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402


def raw(enc, plain=0):
    return "peer raw ok room=enc plain_reactions=%d encrypted_from_sender=%d plain_messages_from_sender=0" % (plain, enc)


class Clock:
    def __init__(self):
        self.t = 0.0

    def monotonic(self):
        return self.t

    def sleep(self, s):
        self.t += s


def make(td, raw_lines):
    d = scenario.Device("s", td)
    d.nodes = lambda: []
    d.last_xml = "<hierarchy/>"
    adb_calls = []

    def adb(*a, binary=False):
        adb_calls.append(a)
        if "pidof" in a:
            return "4242\n"
        if "logcat" in a:
            return "I/flutter: sync ok\nD/x: Authorization: Bearer abc\n" + "\n".join("L%d" % i for i in range(2500))
        return ""
    d.adb = adb
    d.evidence = lambda n: ("00-" + n, [])
    r = scenario.Runner(d, {})
    r.raw_before = {"plain_reactions": 0, "encrypted_from_sender": 5}
    seen = []

    def peer(*a):
        seen.append(a)
        if a[0] == "raw":
            i = min(len([x for x in seen if x[0] == "raw"]) - 1, len(raw_lines) - 1)
            return True, raw_lines[i]
        return False, ""

    def peer_full(*a):
        return True, "peer rawlist ok room=enc events=2\nm.room.encrypted @phone:h $e1\nm.reaction @peer:h $e2\n"
    r.peer, r.peer_full = peer, peer_full
    return d, r, adb_calls


class WirePoll(unittest.TestCase):
    def run_step(self, td, raw_lines, step="s_reaction_wire"):
        d, r, calls = make(td, raw_lines)
        c = Clock()
        env = {"SCENARIO_PHONE": "phone"}
        with mock.patch.dict(os.environ, env), mock.patch.object(scenario.time, "monotonic", c.monotonic), \
                mock.patch.object(scenario.time, "sleep", c.sleep):
            return r, getattr(r, step)(), calls

    def test_grows_on_third_poll_is_ok_and_delay_recorded(self):
        with tempfile.TemporaryDirectory() as td:
            r, (ok, _n, note), _ = self.run_step(td, [raw(5), raw(5), raw(6)])
            self.assertTrue(ok, note)
            self.assertIn("after 3 polls", note)
            step, delay, limit = r.latency[-1]
            self.assertEqual((step, delay, limit), ("reaction_wire_encrypted_only", 2000, 15000))
            self.assertEqual(os.listdir(td), [])

    def test_never_grows_fails_with_counts_and_evidence(self):
        with tempfile.TemporaryDirectory() as td:
            r, (ok, _n, note), calls = self.run_step(td, [raw(5)])
            self.assertFalse(ok)
            self.assertIn("no new m.room.encrypted event from the phone after the reaction", note)
            self.assertIn("before=5 after=5", note)
            files = sorted(os.listdir(td))
            self.assertEqual(len(files), 3, files)
            by = {k: [f for f in files if f.endswith(k + ".txt")][0] for k in ("peer-raw", "logcat", "ui")}
            self.assertIn("m.room.encrypted @phone:h $e1", open(os.path.join(td, by["peer-raw"])).read())
            log = open(os.path.join(td, by["logcat"])).read()
            self.assertIn("pid=4242", log)
            self.assertNotIn("Bearer", log)
            self.assertLessEqual(len(log.splitlines()), 2004)
            self.assertIn("--pid=4242", [x for c in calls for x in c])
            self.assertIn("<hierarchy/>", open(os.path.join(td, by["ui"])).read())
            self.assertIn("evidence:", note)

    def test_delete_failure_writes_evidence(self):
        with tempfile.TemporaryDirectory() as td:
            d, r, _ = make(td, [raw(5)])
            r._delete_message = lambda: (False, "00-x", "deleted message label on the phone not shown")
            ok, _n, note = r.s_delete_message()
            self.assertFalse(ok)
            self.assertEqual(len(os.listdir(td)), 3)
            self.assertIn("delete-fail", note)

    def test_delete_success_writes_nothing(self):
        with tempfile.TemporaryDirectory() as td:
            d, r, _ = make(td, [raw(5)])
            r._delete_message = lambda: (True, "00-x", "fine")
            self.assertEqual(r.s_delete_message(), (True, "00-x", "fine"))
            self.assertEqual(os.listdir(td), [])


def redacted(n):
    return "peer redacted ok room=enc redacted_from_sender=%d" % n


class DeleteConfirm(unittest.TestCase):
    """_delete_message with a mocked phone: the confirm tap, its absence and the peer poll."""

    def run_delete(self, td, confirm_label, redacted_lines):
        d = scenario.Device("s", td)
        d.last_xml = "<hierarchy><dialog/></hierarchy>"
        d.nodes = lambda: []
        taps = []
        d.adb = lambda *a, binary=False: ""
        d.tap_node = lambda n: taps.append(n)
        d.wait_for = lambda *a, **k: True
        r = scenario.Runner(d, {})
        r.compose = lambda t: None
        r.hide_keyboard = lambda: None
        r.open_menu_for = lambda t: []
        r.settle = lambda: 0  # the real one waits for this host's load to drop
        peer_calls = []

        def peer(*a):
            peer_calls.append(a)
            i = min(len(peer_calls) - 1, len(redacted_lines) - 1)
            return True, redacted_lines[i]

        def menu_item(needles, max_swipes=6, pick=None):
            if len(taps) == 0:
                return "menu-action"
            return {"label": confirm_label} if confirm_label else None
        r.peer, r.menu_item = peer, menu_item
        r.stamp = "x"
        c = Clock()
        with mock.patch.dict(os.environ, {"SCENARIO_PHONE": "phone"}), \
                mock.patch.object(scenario.time, "monotonic", c.monotonic), \
                mock.patch.object(scenario.time, "sleep", c.sleep), \
                mock.patch.object(lib, "own_deleted_state", lambda *a: (True, "")), \
                mock.patch.object(lib, "measure_latency", lambda *a, **k: (100, None)), \
                mock.patch.object(lib, "deleted_bubble_count", lambda *a: 0):
            return r._delete_message(), taps, peer_calls

    def test_confirm_missing_fails_at_once_with_dump_and_no_peer_check(self):
        with tempfile.TemporaryDirectory() as td:
            (ok, name, note), taps, peer_calls = self.run_delete(td, None, [redacted(1), redacted(2)])
            self.assertFalse(ok)
            self.assertIn("delete confirm button not found in dialog; evidence: ", note)
            self.assertTrue(note.endswith(name))
            self.assertIn("delete-confirm-missing", name)
            self.assertIn("<dialog/>", open(os.path.join(td, name)).read())
            self.assertEqual(len(taps), 1)  # only the menu action, no confirm tap
            self.assertEqual([c for c in peer_calls], [("redacted", "enc", "phone")])  # the "before" read only

    def test_confirm_labels_cover_english_and_russian(self):
        keys = lib.arb_strings(lib.DELETE_CONFIRM_KEYS)
        self.assertIn("Удалить", keys)
        self.assertIn("Delete", keys)
        ru = {"cls": "Button", "text": "Удалить", "desc": "", "bounds": (0, 0, 10, 10)}
        en = dict(ru, text="Delete")
        hide = lib.arb_strings(lib.HIDE_FOR_ME_KEYS)
        for node in (ru, en):
            self.assertIs(lib.delete_button([node], keys, hide), node)

    def test_confirm_found_taps_it_and_redacted_on_third_poll_is_ok(self):
        with tempfile.TemporaryDirectory() as td:
            (ok, name, note), taps, peer_calls = self.run_delete(
                td, "Удалить", [redacted(1), redacted(1), redacted(1), redacted(2)])
            self.assertTrue(ok, note)
            self.assertEqual(taps[-1], {"label": "Удалить"})
            self.assertEqual(len(peer_calls), 4)  # before + 3 polls

    def test_never_redacted_fails_after_budget(self):
        with tempfile.TemporaryDirectory() as td:
            (ok, name, note), taps, peer_calls = self.run_delete(td, "Delete", [redacted(1)])
            self.assertFalse(ok)
            self.assertIn("peer does not see the message as redacted", note)
            self.assertEqual(len(peer_calls), 1 + scenario.WIRE_POLL_BUDGET_S // scenario.WIRE_POLL_STEP_S + 1)


class Helpers(unittest.TestCase):
    def test_raw_list_has_no_body(self):
        t = lib.raw_list_text([{"type": "m.room.encrypted", "sender": "@a:h", "event_id": "$1",
                                "content": {"body": "SECRET-BODY"}}])
        self.assertEqual(t, "m.room.encrypted @a:h $1\n")


if __name__ == "__main__":
    unittest.main()
