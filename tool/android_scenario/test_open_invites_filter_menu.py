# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_OPEN_INVITES_FILTER_MENU
# purpose: open_invites_filter polls the "More filters" menu for the Invites entry (up to 4 dumps,
#   1 s apart), re-opens the menu once only when it never showed any fresh node, returns None at
#   once when the menu opened without Invites, and ignores the list header that names Invites.
# input: none (scripted dumps through a fake device; no adb, no real sleep).
# output: unittest result.
# sideEffects: none
# END_TEST_OPEN_INVITES_FILTER_MENU

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402


def dump(*nodes):
    body = "".join(
        '<node class="android.widget.%s" text="" content-desc="%s" resource-id="" bounds="%s" '
        'focused="false" checked="false"/>' % n for n in nodes)
    return lib.parse_dump('<?xml version="1.0"?><hierarchy>%s</hierarchy>' % body)


MORE = ("Button", "Другие фильтры", "[300,129][400,201]")
ALL = ("Button", "Все", "[18,129][100,201]")
HEADER = ("View", "Чаты (3) · Приглашения", "[24,63][160,105]")
PERSONAL = ("View", "Личные", "[200,300][400,360]")
GROUPS = ("View", "Группы", "[200,360][400,420]")
INVITES = ("View", "Приглашения", "[200,420][400,480]")
BASE = dump(MORE, ALL)
OPEN_WITH_ENTRY = dump(MORE, ALL, PERSONAL, INVITES)


class FakeDev:
    """nodes() returns the scripted dumps in order (the last one repeats); tap_node records."""

    def __init__(self, frames):
        self.frames = list(frames)
        self.taps = []

    def nodes(self):
        if len(self.frames) > 1:
            return self.frames.pop(0)
        return self.frames[0]

    def tap_node(self, n):
        self.taps.append(n["desc"] or n["text"])


def run(frames):
    dev = FakeDev(frames)
    sleeps = []
    res = lib.open_invites_filter(dev, sleep=sleeps.append)
    return res, dev.taps, sleeps


class OpenInvitesFilterMenu(unittest.TestCase):
    def test_entry_on_third_dump(self):
        # dumps: chip check, before-tap, then three after the tap; the entry is in the third
        res, taps, _ = run([BASE, BASE, BASE, BASE, OPEN_WITH_ENTRY])
        self.assertEqual(res, "menu")
        self.assertEqual(taps, ["Другие фильтры", "Приглашения"])

    def test_empty_dumps_then_reopen(self):
        # four empty dumps after the first tap, re-find dump, then the entry after the second tap
        res, taps, _ = run([BASE, BASE, [], [], [], [], BASE, OPEN_WITH_ENTRY])
        self.assertEqual(res, "menu")
        self.assertEqual(taps, ["Другие фильтры", "Другие фильтры", "Приглашения"])

    def test_menu_without_invites(self):
        res, taps, _ = run([BASE, BASE, dump(MORE, ALL, PERSONAL, GROUPS)])
        self.assertIsNone(res)
        self.assertEqual(taps, ["Другие фильтры"])

    def test_menu_never_opens(self):
        res, taps, _ = run([BASE, BASE, BASE])
        self.assertIsNone(res)
        self.assertEqual(taps, ["Другие фильтры", "Другие фильтры"])

    def test_chip_in_filter_row(self):
        res, taps, _ = run([dump(MORE, ALL, ("Button", "Приглашения (2)", "[18,129][265,201]"))])
        self.assertEqual(res, "chip")
        self.assertEqual(taps, ["Приглашения (2)"])

    def test_header_before_tap_not_entry(self):
        base = dump(HEADER, MORE, ALL)
        res, taps, _ = run([base, base, base])
        self.assertIsNone(res)
        self.assertEqual(taps, ["Другие фильтры", "Другие фильтры"])

    def test_poll_is_bounded_and_sleeps_before_each_dump(self):
        _, _, sleeps = run([BASE, BASE, BASE])
        self.assertEqual(sleeps, [1] * 8)


if __name__ == "__main__":
    unittest.main()
