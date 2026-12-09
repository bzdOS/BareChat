# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Android _enable_autosave: the details page must be SHOWN (by id) before the switch is searched; the
autobuild run on 0dccbfcc blamed a missing switch while the dump showed the chat (header tap did nothing).
Run: python3 -m pytest -q -p no:cacheprovider tool/android_scenario/test_room_details_android.py
"""
import os
import sys
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402
import test_media_steps as T  # noqa: E402

SWITCH = "Auto-save media to gallery"


def chat():
    return T.dump("RoomX", rid="chat.chat-header-room-name")


def details():
    ns = T.dump("Back", SWITCH, rid="room-settings.back")
    for n in ns:
        n["checked"] = True
    return ns


class Dev(T.FakeDev):
    """nodes() = the screen now; a tap switches to `after_tap`, a swipe to `after_swipe` (if given)."""

    def __init__(self, tmp, first, after_tap, after_swipe=None):
        super().__init__(tmp, [first])
        self.cur, self.after_tap, self.after_swipe = first, after_tap, after_swipe
        self.swipes = 0

    def nodes(self):
        return self.cur

    def tap_node(self, node):
        super().tap_node(node)
        self.cur = self.after_tap

    def adb(self, *a):
        if a[:2] == ("shell", "input") and a[2] == "swipe":
            self.swipes += 1
            if self.after_swipe is not None:
                self.cur = self.after_swipe
        return super().adb(*a)


def run(tmp, dev):
    with unittest.mock.patch.object(mf.time, "sleep", lambda s: None), \
            unittest.mock.patch.object(mf.time, "monotonic", iter(range(10000)).__next__):
        return mf._enable_autosave(T.FakeRunner(dev), "enc")


def test_header_tap_that_leaves_the_chat_is_reported_as_not_opened_and_never_swipes(tmp_path):
    dev = Dev(str(tmp_path), chat(), chat())
    why = run(tmp_path, dev)
    assert why.startswith("room details did not open after the header tap (screen: chat|"), why
    assert dev.swipes == 0


def test_details_page_opened_by_the_tap_enables_the_switch(tmp_path):
    dev = Dev(str(tmp_path), chat(), details())
    assert run(tmp_path, dev) == ""
    assert dev.swipes == 0


def test_page_closing_during_the_search_is_reported_as_closed(tmp_path):
    no_switch = T.dump("Back", "Something else", rid="room-settings.back")
    dev = Dev(str(tmp_path), chat(), no_switch, after_swipe=chat())
    why = run(tmp_path, dev)
    assert why == "room details closed while looking for the auto-save switch", why
    assert dev.swipes == 1


def test_switch_never_listed_on_a_shown_page_keeps_the_not_found_reason(tmp_path):
    no_switch = T.dump("Back", "Something else", rid="room-settings.back")
    dev = Dev(str(tmp_path), chat(), no_switch)
    assert run(tmp_path, dev) == "auto-save switch not found in room details"
    assert dev.swipes == 8
