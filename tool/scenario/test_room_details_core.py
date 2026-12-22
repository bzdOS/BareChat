# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""room_details_core: details_shown / opener / open_details, and the guard that every platform harness opens
the room details through it (behaviour: the platform function calls the core, a fake records the call).
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_room_details_core.py
"""
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
KEYS_G = os.path.join(TOOL, "..", "lib", "barechat", "ui", "generated", "keys.g.dart")
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(TOOL, "windows"))
sys.path.insert(0, os.path.join(TOOL, "android_scenario"))
import room_details_core as core  # noqa: E402
import stand_scenario as S  # noqa: E402
import media_fixtures as mf  # noqa: E402

CHAT = ["chat.chat-header-room-name", "chat.chat-composer-field", "chat.message-list"]
DETAILS = ["room-settings.back", "room-settings.name-field"]


def test_the_ids_are_the_ones_the_app_sets():
    with open(KEYS_G, encoding="utf-8") as fh:
        keys = fh.read()
    for i in core.SPEC["opener_ids"] + core.SPEC["details_ids"] + core.SPEC["chat_ids"]:
        assert "'%s'" % i in keys, i


def test_details_shown_only_for_details_ids():
    assert not core.details_shown([])
    assert not core.details_shown(CHAT)
    assert core.details_shown(DETAILS)
    assert core.details_shown(CHAT + ["room-settings.back"])  # two-pane: chat stays beside the details


def test_opener():
    assert core.opener(CHAT) == "chat.chat-header-room-name"
    assert core.opener(DETAILS) is None


def drive(before, after):
    taps, reads = [], []

    def read():
        reads.append(1)
        return before

    def settle(pred):
        assert pred is core.details_shown
        return after
    return core.open_details(taps.append, read, settle), taps


def test_chat_screen_after_the_tap_gives_the_did_not_open_reason():
    why, taps = drive(CHAT, CHAT)
    assert taps == ["chat.chat-header-room-name"]
    assert why.startswith("room details did not open after the header tap (screen: chat|")
    assert "chat.chat-composer-field" in why


def test_details_screen_after_the_tap_is_ok_with_one_tap():
    why, taps = drive(CHAT, DETAILS)
    assert why == "" and len(taps) == 1


def test_already_shown_taps_nothing():
    why, taps = drive(DETAILS, DETAILS)
    assert why == "" and taps == []


def test_no_opener_on_screen_is_reported_not_tapped():
    taps, reads = [], []

    def read():
        reads.append(1)
        return ["chatlist.room-row"]

    def settle(pred):
        # opener missing: core waits for a known screen; it never appears
        return ["chatlist.room-row"]

    why = core.open_details(taps.append, read, settle)
    assert taps == [] and "opener not on screen" in why and "other|chatlist.room-row" in why


def test_transitional_screen_then_chat_opens_details():
    """After a heavy step the first read can miss the opener (settling/animation);
    wait for a known screen, then tap once — no retry tap on an unknown screen."""
    taps, reads = [], []

    def read():
        reads.append(1)
        return ["other", "content"]  # transitional: no opener, no details, no chat ids

    def settle(pred):
        # first wait: until opener/details appears -> returns chat screen
        # second wait: until details shown -> returns details
        if pred is core.details_shown:
            return DETAILS
        # the "known screen" predicate
        assert pred(["chat.chat-header-room-name"]) is True
        assert pred(["room-settings.back"]) is True
        assert pred(["other", "content"]) is False
        return CHAT

    why = core.open_details(taps.append, read, settle)
    assert why == ""
    assert taps == ["chat.chat-header-room-name"]
    assert len(reads) == 1


def test_transitional_screen_that_never_settles_is_reported():
    taps, waits = [], []

    def read():
        return ["other", "content"]

    def settle(pred):
        # every wait returns the same unreadable/transitional screen
        waits.append(1)
        return ["other", "content"]

    why = core.open_details(taps.append, read, settle)
    assert taps == [] and "opener not on screen" in why and "other|content,other" in why
    assert len(waits) == core.SETTLE_ROUNDS  # bounded, not forever


def test_transition_longer_than_one_wait_is_waited_again_then_the_opener_is_tapped():
    # ad5623f3, step media_autosave_gallery: the first read AND the first wait saw only
    # content,navigationBarBackground; the chat was back on the next read. One wait (the old code) failed
    # the step, the wait is now repeated.
    taps = []
    pre = iter([["content", "navigationBarBackground"], CHAT])

    def settle(pred):
        if pred is core.details_shown:
            return DETAILS
        return next(pre)

    why = core.open_details(taps.append, lambda: ["content", "navigationBarBackground"], settle)
    assert why == "" and taps == ["chat.chat-header-room-name"]


def test_chat_on_the_first_read_is_not_waited_for():
    taps, waits = [], []

    def settle(pred):
        waits.append(1)
        return CHAT

    why = core.open_details(taps.append, lambda: CHAT, settle)
    assert taps == ["chat.chat-header-room-name"] and len(waits) == 1  # only the wait after the tap
    assert why.startswith("room details did not open after the header tap")


# ---- the guard: every platform opens the details through the core --------------------------------------

class Recorded(Exception):
    pass


def test_android_enable_autosave_goes_through_the_core(monkeypatch):
    calls = []
    monkeypatch.setattr(core, "open_details", lambda *a: calls.append(a) or "FAKE-REASON")

    class Dev:
        def adb(self, *a):
            return ""

        def nodes(self):
            raise AssertionError("the platform read the screen without going through the core")

    class R:
        dev = Dev()
        rooms = {"names": {"enc": "RoomX"}}
    assert mf._enable_autosave(R(), "enc") == "FAKE-REASON"
    assert len(calls) == 1


def test_windows_encrypt_goes_through_the_core(monkeypatch):
    calls = []
    monkeypatch.setattr(core, "open_details", lambda *a: calls.append(a) or "FAKE-REASON")
    sc = S.Scenario.__new__(S.Scenario)
    sc.say = lambda *a: None
    sc.uia_nodes = lambda step: pytest.fail("the platform read the screen without going through the core")
    with pytest.raises(S.StepFail, match="FAKE-REASON"):
        sc.encrypt()
    assert len(calls) == 1


def test_windows_encrypt_already_encrypted_room_proves_on_without_clicks(monkeypatch):
    """A room encrypted by default offers no enable button: encrypt() proves the ON state
    through encrypt_settle and presses no enable controls."""
    sc = S.Scenario.__new__(S.Scenario)
    clicks = []
    backs = []
    monkeypatch.setattr(sc, "open_room_details", lambda: "")
    monkeypatch.setattr(sc, "room_settings_reveal_enable", lambda: None)
    monkeypatch.setattr(sc, "encrypt_settle",
                        lambda: ({"on": True, "dialog": False, "off_button": False}, "enabled"))
    monkeypatch.setattr(sc, "click_uia", lambda step, *a: clicks.append(step))
    monkeypatch.setattr(sc, "click_back", lambda step: backs.append(step))
    sc.encrypt()
    assert clicks == [] and backs == ["back from room settings"]
