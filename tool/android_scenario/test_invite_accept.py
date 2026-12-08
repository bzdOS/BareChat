# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_INVITE_ACCEPT
# purpose: Offline tests that an invite-accept step is FAIL while the room is still
#   shown as an invite (list row badge or invite preview screen). Fixtures follow the
#   structure of real frames with fake room names.
# input: none (inline fixtures only).
# output: unittest result; run `python3 -m unittest test_invite_accept` from this directory.
# sideEffects: none
# END_TEST_INVITE_ACCEPT

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402


def dump(*nodes):
    body = "".join(
        '<node class="android.widget.%s" text="" content-desc="%s" resource-id="" bounds="%s" '
        'focused="false" checked="false"/>' % n for n in nodes)
    return '<?xml version="1.0"?><hierarchy>%s</hierarchy>' % body


CHIP = ("Button", "Приглашения (1)", "[18,129][265,201]")
CLEAR = ("Button", "Очистить", "[250,597][368,669]")
HEADER = ("View", "Чаты (2) · Приглашения", "[24,63][160,105]")

# Frame-10 like: filter on, room row still carries the invitation badge.
STILL_INVITE = dump(HEADER, CHIP, CLEAR,
                    ("Button", "bc_fake room 1&#10;ПРИГЛАШЕНИЕ", "[0,703][400,816]"),
                    ("Button", "Принять", "[114,759][223,801]"),
                    ("Button", "Отклонить", "[235,759][364,801]"))
# Frame-11 like: invite preview screen.
PREVIEW = dump(("View", "bc_fake room 1", "[96,282][304,378]"),
               ("Button", "Отклонить", "[96,514][276,586]"),
               ("Button", "Предпросмотр", "[288,514][400,586]"))
# Joined: the row is a normal room, only the filter chip is left.
JOINED = dump(HEADER, ("Button", "Приглашения (0)", "[18,129][265,201]"), CLEAR,
              ("Button", "bc_fake room 1&#10;Привет", "[0,703][400,816]"))
EN_INVITE = dump(("Button", "bc_fake room 1&#10;INVITATION", "[0,703][400,816]"))


class InviteAcceptTests(unittest.TestCase):
    def test_frame10_like_is_fail(self):
        ns = lib.parse_dump(STILL_INVITE)
        self.assertTrue(lib.invite_pending(ns))
        self.assertFalse(lib.accept_ok(ns, 1, 1))

    def test_preview_screen_is_fail(self):
        ns = lib.parse_dump(PREVIEW)
        self.assertTrue(lib.invite_pending(ns))
        self.assertFalse(lib.accept_ok(ns, 1, 1))

    def test_english_badge_is_fail(self):
        self.assertFalse(lib.accept_ok(lib.parse_dump(EN_INVITE), 1, 1))

    def test_joined_room_passes(self):
        ns = lib.parse_dump(JOINED)
        self.assertFalse(lib.invite_pending(ns))
        self.assertTrue(lib.accept_ok(ns, 1, 1))

    def test_filter_chip_alone_is_not_an_invite(self):
        self.assertFalse(lib.invite_pending(lib.parse_dump(dump(CHIP))))

    def test_wrong_count_still_fails(self):
        self.assertFalse(lib.accept_ok(lib.parse_dump(JOINED), 0, 1))

    def test_invite_rows_counts_badges(self):
        self.assertEqual(lib.invite_rows(lib.parse_dump(STILL_INVITE)), 1)
        self.assertEqual(lib.invite_rows(lib.parse_dump(JOINED)), 0)


TWO = dump(HEADER, CHIP, CLEAR,
           ("Button", "fake alpha&#10;ПРИГЛАШЕНИЕ", "[0,603][400,716]"),
           ("Button", "Принять", "[114,659][223,701]"),
           ("Button", "fake beta&#10;ПРИГЛАШЕНИЕ", "[0,703][400,816]"),
           ("Button", "Принять", "[114,759][223,801]"))
OTHER_GONE = dump(HEADER, CHIP, CLEAR,
                  ("Button", "fake beta&#10;ПРИГЛАШЕНИЕ", "[0,703][400,816]"),
                  ("Button", "Принять", "[114,759][223,801]"))
TAPPED_GONE = dump(HEADER, CHIP, CLEAR,
                   ("Button", "fake alpha&#10;ПРИГЛАШЕНИЕ", "[0,603][400,716]"),
                   ("Button", "Принять", "[114,659][223,701]"))


def count_based_old(before, after):
    # the previous rule: a drop of the invite-row count
    return lib.invite_rows(lib.parse_dump(after)) < lib.invite_rows(lib.parse_dump(before))


class PerRoomTests(unittest.TestCase):
    def setUp(self):
        ns = lib.parse_dump(TWO)
        self.btn = [n for n in ns if n["desc"] == "Принять"][1]  # tap Accept of "fake beta"
        self.name = lib.invite_row_name(ns, self.btn)

    def test_row_name_from_tapped_button(self):
        self.assertEqual(self.name, "fake beta")

    def test_other_rooms_row_gone_is_not_accepted(self):
        # old count rule says "accepted"; the per-room rule must say still an invite
        self.assertTrue(count_based_old(TWO, OTHER_GONE))
        self.assertTrue(lib.room_still_invite(lib.parse_dump(OTHER_GONE), self.name))

    def test_tapped_room_gone_passes(self):
        self.assertFalse(lib.room_still_invite(lib.parse_dump(TAPPED_GONE), self.name))

    def test_preview_of_tapped_room_is_still_invite(self):
        pv = dump(("View", "fake beta", "[96,282][304,378]"), ("Button", "Предпросмотр", "[288,514][400,586]"))
        self.assertTrue(lib.room_still_invite(lib.parse_dump(pv), "fake beta"))

    def test_unknown_name_is_not_success(self):
        self.assertTrue(lib.room_still_invite(lib.parse_dump(JOINED), ""))


class ScrubTests(unittest.TestCase):
    def test_scrub_removes_user_names(self):
        t = "I flutter: accept invite !r:x failed for bc_fakeword_ab12 and @bc_other_9z:srv"
        out = lib.scrub_user_names(t)
        self.assertNotIn("bc_fakeword_ab12", out)
        self.assertNotIn("bc_other_9z", out)
        self.assertIn("<user>", out)

    def test_log_filter_keeps_accept_and_sync(self):
        t = "a flutter: accept invite x failed\nb unrelated\nc sync restart\n"
        self.assertEqual(lib.accept_log_lines(t).count("\n"), 2)


class AcceptLogFileTests(unittest.TestCase):
    SAMPLE = ("11-21 10:00:01.000  123  123 I barechat: room joined bc_test_a1\n"
              "11-21 10:00:02.000  123  130 W RustStdoutStderr: matrix_sdk poll\n"
              "11-21 10:00:03.000  123  123 I flutter: accept invite !r:x ok\n")

    def test_non_flutter_lines_survive_and_names_scrubbed(self):
        out = lib.accept_log_file(0, "", self.SAMPLE, "11-21 10:00:00.000")
        self.assertIn("RustStdoutStderr: matrix_sdk poll", out)
        self.assertIn("barechat: room joined", out)
        self.assertNotIn("bc_test_a1", out)
        self.assertIn("# adb rc=0 since=11-21 10:00:00.000", out)

    def test_adb_failure_is_in_file(self):
        out = lib.accept_log_file(1, "adb: device offline\nbad -T", "", "xx")
        self.assertIn("# adb rc=1 since=xx", out)
        self.assertIn("adb: device offline", out)
        self.assertNotIn("# logcat returned no lines", out)

    def test_empty_with_rc0_is_explicit(self):
        out = lib.accept_log_file(0, "", "", "xx")
        self.assertIn("# logcat returned no lines", out)

    def test_capped_to_last_lines(self):
        t = "".join("line%d\n" % i for i in range(5000))
        out = lib.accept_log_file(0, "", t, "xx")
        self.assertIn("line4999", out)
        self.assertNotIn("line1000\n", out)

    def test_early_sync_round_survives_the_cap(self):
        # The window starts at login: the first sync round is line 0 of 5000.
        first = "12-07 05:35:01.000 1 2 I core: sync round end first=true round=1 outcome=ok ms=900 shape=join=22 inv=21 left=0 echo=0 pace_ms=0"
        t = first + "\n" + "".join("line%d\n" % i for i in range(5000))
        out = lib.accept_log_file(0, "", t, "xx")
        self.assertIn(" first_inv=21 ", lib.sync_rounds_summary(out))


MENU_BTN = ("Button", "Другие фильтры", "[300,129][348,177]")
MENU_ENTRY = ("View", "Приглашения (1)", "[100,200][300,248]")
UNREAD = ("Button", "Непрочитанные", "[18,129][150,177]")


class FakeDev:
    # nodes() returns the screens in order, one per call; the last repeats. Taps are recorded.
    def __init__(self, *screens):
        self.screens = [lib.parse_dump(x) for x in screens]
        self.taps = []
        self.adbs = []

    def nodes(self):
        return self.screens.pop(0) if len(self.screens) > 1 else self.screens[0]

    def tap_node(self, n):
        self.taps.append(n["desc"])

    def adb(self, *args):
        self.adbs.append(args)
        return ""

    def swipes(self):
        return [a for a in self.adbs if "swipe" in a]


class InvitesFilterTests(unittest.TestCase):
    def test_old_dump_with_chip_taps_chip(self):
        dev = FakeDev(dump(HEADER, CHIP, CLEAR))
        self.assertEqual(lib.open_invites_filter(dev, lambda s: None), "chip")
        self.assertEqual(dev.taps, ["Приглашения (1)"])

    def test_new_dump_menu_only_opens_menu_then_invites(self):
        row = dump(HEADER, UNREAD, MENU_BTN)
        opened = dump(HEADER, UNREAD, MENU_BTN, MENU_ENTRY)
        dev = FakeDev(row, row, opened)
        self.assertEqual(lib.open_invites_filter(dev, lambda s: None), "menu")
        self.assertEqual(dev.taps, ["Другие фильтры", "Приглашения (1)"])

    def test_english_menu_button(self):
        row = dump(("Button", "More filters", "[300,129][348,177]"))
        opened = dump(("Button", "More filters", "[300,129][348,177]"), ("View", "Invites", "[100,200][300,248]"))
        dev = FakeDev(row, row, opened)
        self.assertEqual(lib.open_invites_filter(dev, lambda s: None), "menu")

    def test_neither_chip_nor_menu_fails(self):
        dev = FakeDev(dump(HEADER, UNREAD, CLEAR))
        self.assertIsNone(lib.open_invites_filter(dev, lambda s: None))
        self.assertEqual(dev.taps, [])

    def test_menu_without_invites_entry_fails(self):
        row = dump(HEADER, UNREAD, MENU_BTN)
        dev = FakeDev(row, row, row)
        self.assertIsNone(lib.open_invites_filter(dev, lambda s: None))


ALL_CHIP = ("Button", "Все", "[18,129][100,201]")
FILTERED = dump(HEADER, ALL_CHIP, UNREAD, MENU_BTN,
                ("View", "Нет ожидающих приглашений", "[0,300][400,400]"))
UNFILTERED = dump(("View", "Чаты (2)", "[24,63][160,105]"), ALL_CHIP, UNREAD, MENU_BTN)


class ClearInvitesFilterTests(unittest.TestCase):
    def test_old_dump_with_clear_taps_clear(self):
        dev = FakeDev(dump(HEADER, ALL_CHIP, CLEAR), dump(HEADER, ALL_CHIP, CLEAR), UNFILTERED)
        self.assertEqual(lib.clear_invites_filter(dev, lambda s: None), "")
        self.assertEqual(dev.taps, ["Очистить"])

    def test_new_dump_without_clear_taps_all_chip(self):
        dev = FakeDev(FILTERED, FILTERED, UNFILTERED)
        self.assertEqual(lib.clear_invites_filter(dev, lambda s: None), "")
        self.assertEqual(dev.taps, ["Все"])

    def test_dump_with_neither_fails(self):
        dev = FakeDev(dump(HEADER, UNREAD, MENU_BTN))
        self.assertIn("neither", lib.clear_invites_filter(dev, lambda s: None))
        self.assertEqual(dev.taps, [])

    def test_still_filtered_after_retry_fails(self):
        dev = FakeDev(FILTERED)
        self.assertIn("twice", lib.clear_invites_filter(dev, lambda s: None))
        self.assertEqual(dev.taps, ["Все", "Все"])

    def test_all_chip_match_is_exact(self):
        other = dump(HEADER, ("Button", "Все чаты", "[18,129][100,201]"))
        dev = FakeDev(other)
        self.assertIn("neither", lib.clear_invites_filter(dev, lambda s: None))

    def test_scrolled_off_filter_row_is_swiped_back_then_all_tapped(self):
        away = dump(HEADER, UNREAD, ("Button", "bc_x&#10;Привет", "[0,703][400,816]"))
        dev = FakeDev(away, away, FILTERED, FILTERED, UNFILTERED)
        self.assertEqual(lib.clear_invites_filter(dev, lambda s: None), "")
        self.assertEqual(dev.taps, ["Все"])
        self.assertEqual(len(dev.swipes()), 2)

    def test_scroll_to_top_button_brings_back_the_filter_row_without_swipes(self):
        here = os.path.dirname(os.path.abspath(__file__))
        with open(os.path.join(here, "testdata", "invites-filter-scrolled-real.xml"), encoding="utf-8") as f:
            scrolled = f.read()
        dev = FakeDev(scrolled, FILTERED, FILTERED, UNFILTERED)
        self.assertEqual(lib.clear_invites_filter(dev, lambda s: None), "")
        self.assertEqual(dev.taps, ["Прокрутить наверх", "Все"])
        self.assertEqual(len(dev.swipes()), 0)

    def test_swipe_count_is_bounded_and_no_tap_without_target(self):
        away = dump(HEADER, UNREAD, ("Button", "bc_x&#10;Привет", "[0,703][400,816]"))
        dev = FakeDev(away)
        self.assertIn("neither", lib.clear_invites_filter(dev, lambda s: None))
        self.assertEqual(len(dev.swipes()), 6)
        self.assertEqual(dev.taps, [])


class OwnRoomPlanTests(unittest.TestCase):
    """The accept_invite plan entries accept this run's own encrypted room."""

    def run_entry(self, entry_of):
        import json
        import tempfile
        from unittest import mock
        import scenario
        import test_first_sync_named_accept as t
        old_row = ("Button", "bc_old room&#10;ПРИГЛАШЕНИЕ", "[0,603][400,716]")
        old_acc = ("Button", "Принять", "[114,659][223,701]")
        mine_row = ("Button", "bc_mine room&#10;ПРИГЛАШЕНИЕ", "[0,703][400,816]")
        mine_acc = ("Button", "Принять", "[114,759][223,801]")
        hdr = ("View", "Чаты (3) · Приглашения", "[24,63][160,105]")
        chip = ("Button", "Приглашения (2)", "[18,129][265,201]")
        frames = {
            "start": t.dump(hdr, chip, CLEAR, old_row, old_acc, mine_row, mine_acc),
            "new_joined": t.dump(hdr, chip, CLEAR, old_row, old_acc,
                                 ("Button", "bc_mine room&#10;Привет", "[0,703][400,816]")),
            "unfiltered": t.dump(("View", "Чаты (3)", "[24,63][160,105]"), chip)}
        with tempfile.TemporaryDirectory() as td, mock.patch("subprocess.run", t.fake_run), \
                t.no_sleep():
            d = t.FakeDevice(td, frames)
            r = scenario.Runner(d, {})
            r.peer_membership = lambda: []
            r.peer_env = {"SCENARIO_DIR": td}
            r.rooms = {"names": {"enc": "bc_mine room"}}  # set only when the plan runs
            fn = entry_of(r)
            ok, _n, why = fn()
            return ok, why, d.taps

    def check(self, entry_of):
        ok, why, taps = self.run_entry(entry_of)
        self.assertTrue(ok, why)
        self.assertEqual([x for x in taps if x.startswith("Принять")], ["Принять@(114, 759, 223, 801)"])
        self.assertIn("bc_mine room", why)

    def test_plan_accept_invite_takes_own_room(self):
        self.check(lambda r: [e for e in r.plan() if e["name"] == "accept_invite"][0]["fn"])

    def test_repeat_plan_accept_invite_takes_own_room(self):
        import scenario
        from unittest import mock
        captured = {}

        def grab(plan, *a, **k):
            captured["plan"] = plan

        def entry(r):
            r.stand_reach = lambda: True
            r.peer = lambda *a: (True, "")
            import json
            import os
            json.dump(r.rooms, open(os.path.join(r.peer_env["SCENARIO_DIR"], "rooms.json"), "w"))
            with mock.patch.object(scenario.lib, "run_plan", grab):
                r.run_repeat(1)
            return [e for e in captured["plan"] if e["name"] == "accept_invite"][0]["fn"]
        self.check(entry)


if __name__ == "__main__":
    unittest.main()
