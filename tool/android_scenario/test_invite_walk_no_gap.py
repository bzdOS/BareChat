# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_INVITE_WALK_NO_GAP
# purpose: The invite-list walk in s_accept_invite drags slowly (no fling), so no row between two
#   dumps is skipped; a gap (two dumps sharing no row) is closed by one drag back; the failure
#   reason says how many screens and gaps the walk had. The fake list models a fling (swipe
#   shorter than 600 ms moves 2.5x the distance) so the OLD swipe (450 px, 300 ms) is shown to skip
#   the wanted row, which proves the fake reproduces the defect.
# input: none (fake device, no adb).
# output: unittest result.
# sideEffects: temp dir only
# END_TEST_INVITE_WALK_NO_GAP

import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402
from test_first_sync_named_accept import (  # noqa: E402
    CHIP, CLEAR, HEADER_ON, dump, fake_run, no_sleep)

ROW_H, TOP, BOTTOM = 73, 82, 709
NAMES = ["bc_room %02d" % i for i in range(25)]
# Row 12 lies at content y 876..949: inside the 627..1125 px a 450 px / 300 ms fling skips on the
# first step (627 px window, 1125 px move). Row 17 is the wanted room of the phone run.
WANTED_IDX = 12


class ScrollDevice(scenario.Device):
    """A list of invite rows; swipes move it (fling when shorter than 600 ms)."""

    def __init__(self, outdir, names=NAMES, jump_on_swipe=None, jump_extra=0):
        super().__init__("s", outdir)
        self.names, self.offset, self.taps, self.swipes = list(names), 0, [], []
        self.jump_on_swipe, self.jump_extra, self.dumps = jump_on_swipe, jump_extra, []
        self.max_offset = max(0, len(self.names) * ROW_H - (BOTTOM - TOP))
        self.unfiltered = False
        self.jump = None  # (offset before, offset after) of the forced jump
        self.dump_names, self.back_at = [], None

    def adb(self, *args, binary=False):
        if "date" in args:
            return "11-22 18:30:00.000\n"
        if "swipe" in args:
            i = args.index("swipe")
            x1, y1, x2, y2, ms = (int(a) for a in args[i + 1:i + 6])
            if (x1, y1) == (200, 300) and y2 == 800:  # filter-row recall, not a list step
                return ""
            dist = y1 - y2
            move = dist * 2.5 if ms < 600 else dist
            self.swipes.append((dist, ms))
            if dist > 0 and self.jump_on_swipe is not None and len(self.swipes) == self.jump_on_swipe:
                move += self.jump_extra
            before = self.offset
            self.offset = min(max(0, self.offset + move), self.max_offset)
            if move != dist and self.jump is None and dist > 0 and move > dist:
                self.jump = (before, self.offset)
            if dist < 0 and self.back_at is None:
                self.back_at = len(self.dump_names)  # first dump after the drag back
            return ""
        return b"" if binary else ""

    def nodes(self):
        self.dumps.append(self.offset)
        specs = [("View", "Чаты (%d)" % len(self.names), "[24,63][160,105]")]
        if self.unfiltered:
            return dump(*specs, CHIP)
        specs += [HEADER_ON, CHIP, CLEAR]
        vis = []
        for i, name in enumerate(self.names):
            y1 = TOP + i * ROW_H - int(self.offset)
            if y1 < TOP or y1 + ROW_H > BOTTOM:
                continue
            vis.append(name)
            specs.append(("Button", "%s&#10;ПРИГЛАШЕНИЕ" % name, "[0,%d][400,%d]" % (y1, y1 + ROW_H)))
            specs.append(("Button", "Принять", "[114,%d][223,%d]" % (y1 + 20, y1 + 60)))
        self.dump_names.append(vis)
        return dump(*specs)

    def evidence(self, label):
        return "00-" + label, self.nodes()

    def tap_node(self, node):
        self.taps.append(node["desc"])
        if node["desc"] == "Очистить":
            self.unfiltered = True
        elif node["desc"] == "Принять":
            for i, name in enumerate(self.names):
                y1 = TOP + i * ROW_H - int(self.offset)
                if y1 + 20 == node["bounds"][1]:
                    self.accepted = name
                    del self.names[i]
                    break


def run_walk(room, dev):
    with mock.patch("subprocess.run", fake_run), no_sleep():
        r = scenario.Runner(dev, {})
        r.peer_membership = lambda: []
        return r.s_accept_invite(1, "x", room=room)


class InviteWalk(unittest.TestCase):
    def test_slow_drag_finds_and_taps_the_wanted_room(self):
        for idx in (WANTED_IDX, 17):
            with self.subTest(idx=idx), tempfile.TemporaryDirectory() as td:
                d = ScrollDevice(td)
                ok, _n, why = run_walk(NAMES[idx], d)
                self.assertEqual(d.accepted, NAMES[idx], why)
                self.assertEqual(d.taps.count("Принять"), 1)
                self.assertTrue(all(ms >= 600 for _dist, ms in d.swipes), d.swipes)

    def test_falsification_old_fling_swipe_skips_the_wanted_room(self):
        # The OLD walk: 450 px in 300 ms, scrolling down only. On this fake it never shows the
        # wanted row, which is the defect seen on the phone; the fake therefore models it.
        with tempfile.TemporaryDirectory() as td:
            d = ScrollDevice(td)
            wanted, found = NAMES[WANTED_IDX], False
            for _ in range(30):
                btn, names = lib.accept_button_for(d.nodes(), wanted)
                if btn:
                    found = True
                    break
                d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
            self.assertFalse(found, "old swipe unexpectedly saw the wanted row")

    def test_gap_is_closed_by_one_drag_back(self):
        # one fling-sized jump on the 2nd forward drag: the next dump shares no row with the last
        with tempfile.TemporaryDirectory() as td:
            d = ScrollDevice(td, jump_on_swipe=2, jump_extra=400)
            ok, _n, why = run_walk("bc_absent", d)
            self.assertFalse(ok)
            self.assertIn("gaps: 1", why)
            self.assertIn("walk: ", why)
            self.assertTrue(any(dist < 0 and ms >= 600 for dist, ms in d.swipes), d.swipes)
            # rows that only the dump after the drag back shows, and that lie before the jump target
            self.assertIsNotNone(d.jump)
            earlier = {n for names in d.dump_names[:d.back_at] for n in names}
            gap_rows = [n for n in d.dump_names[d.back_at]
                        if n not in earlier and NAMES.index(n) * ROW_H < d.jump[1]]
            self.assertTrue(gap_rows, (d.jump, d.dump_names))
            self.assertTrue(all(repr(n) in why for n in gap_rows), (gap_rows, why))

    def test_absent_room_reports_walk_and_stops_at_list_end(self):
        with tempfile.TemporaryDirectory() as td:
            d = ScrollDevice(td)
            ok, _n, why = run_walk("bc_absent", d)
            self.assertFalse(ok)
            self.assertIn("gaps: 0", why)
            for n in NAMES:  # every row of the list was seen
                self.assertIn(repr(n), why)
            self.assertLess(len(d.swipes), 20)  # stopped at the end, not after the loop bound
            self.assertTrue(any(f.endswith("invite-walk.txt") for f in os.listdir(td)))


if __name__ == "__main__":
    unittest.main()
