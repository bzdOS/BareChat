# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_SHARE_WAIT_BLIND
# purpose: The wait for the room on the share page tells a screen that could not be read (every
#   uiautomator dump failed, the app never idle: the 2026-12-05 run) from a screen read without the
#   room within the same 20 s bound (the wait is never extended), and names the dump failure.
# input: none. output: unittest/pytest result. sideEffects: none.
# END_TEST_SHARE_WAIT_BLIND

import os
import sys
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402


class Dev:
    """wait_for polls `script` (a list of node lists); budgets are recorded, not slept."""

    def __init__(self, script, failures):
        self.script, self.dump_failures, self.budgets = list(script), [], []
        self._fail = failures

    def wait_for(self, pred, secs=15, step=1.5):
        self.budgets.append(secs)
        ns = self.script.pop(0) if self.script else []
        self.dump_failures = list(self._fail) if not ns else []
        return ns


ROOM = {"cls": "Button", "text": "", "desc": "RoomX", "rid": "", "pkg": "", "bounds": (0, 100, 400, 200)}


def has(ns):
    return any(n["desc"] == "RoomX" for n in ns)


class ShareWait(unittest.TestCase):
    def test_blind_names_dump_failure_without_extending_the_wait(self):
        d = Dev([[], []], ["rc=0 ERROR: could not get idle state. "])
        ns, why = mf._wait_share_room(d, has)
        self.assertEqual(ns, [])
        self.assertEqual(d.budgets, [20])
        self.assertIn("could not be read", why)
        self.assertIn("could not get idle state", why)

    def test_room_found_within_the_bound_is_ok(self):
        d = Dev([[ROOM]], [])
        ns, why = mf._wait_share_room(d, has)
        self.assertTrue(has(ns))
        self.assertEqual(why, "")

    def test_screen_read_without_room_is_not_called_blind(self):
        other = [dict(ROOM, desc="Other")]
        d = Dev([other], [])
        ns, why = mf._wait_share_room(d, has)
        self.assertEqual(why, "")
        self.assertEqual(d.budgets, [20])


if __name__ == "__main__":
    unittest.main()
