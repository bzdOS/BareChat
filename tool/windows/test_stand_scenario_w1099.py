# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""Restart timing column and the unread badge step of the Windows stand scenario.

The unread marker and the preview line are read through UIA (a fake tree,
FakeUia): the same row once with the marker and once without. No stand login
is in a fixture.
"""
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402
import uia_reader as U  # noqa: E402
from uia_fake import FakeUia  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}
ROW_ID = U.semantics_id("chatlist", "room-row")
PREVIEW_ID = U.semantics_id("chatlist", "room-preview")
ROW_BOX = (0, 274, 1280, 329)


def _boom(*a, **k):
    raise AssertionError("frame/OCR read of app state")


def _no_frames(monkeypatch):
    """The app's list is read through UIA only: every frame reader raises."""
    for name in ("find_unread_badge", "find_room_row", "room_row_band",
                 "has_unread_word"):
        monkeypatch.setattr(S, name, _boom, raising=False)


def test_the_frame_badge_finders_are_gone():
    for name in ("find_unread_badge", "has_unread_word", "room_row_band",
                 "find_room_row"):
        assert not hasattr(S, name), name


def _tree(rooms=("scen-2",), unread=None, preview=None):
    """A's chat list as UIA nodes: one row per room, an optional unread marker
    inside the first row, an optional preview line."""
    fu = FakeUia()
    for i, name in enumerate(rooms):
        y = 274 + i * 60
        fu.add(ROW_ID, name, (0, y, 1280, y + 55))
    if unread:
        fu.add("", unread, (1100, 304, 1120, 322))
    if preview is not None:
        fu.add(PREVIEW_ID, preview, (90, 304, 700, 320))
    return fu


# -- the step ---------------------------------------------------------------
def _unread_scenario(tmp_path, monkeypatch, fu):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.room = "scen-2"
    sc.say = lambda t: None
    clicks, sent, shots = [], [], []
    sc.click = clicks.append
    fu.attach(sc)

    def frame_a(name):
        shots.append(name)
        return f"{name}.png"
    sc.frame_a = frame_a
    sc.frame_b = lambda name: name
    sc.room_event_ids = lambda: set()
    sc.send_b = lambda text, prefix="07": sent.append(text)
    sc.await_b_event = lambda before, what: None
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    _no_frames(monkeypatch)
    return sc, clicks, sent, shots


def test_unread_step_is_before_restart_and_in_the_restart_block():
    assert S.STEPS.index("unread_before_restart") + 1 == S.STEPS.index("restart")
    assert "unread_before_restart" in dict(S.BLOCKS)["restart"]
    assert callable(S.Scenario.unread_before_restart)


def test_unread_step_passes_with_a_marker_and_sends_the_probe(tmp_path,
                                                              monkeypatch):
    sc, clicks, sent, shots = _unread_scenario(
        tmp_path, monkeypatch, _tree(unread="1 unread"))
    sc.unread_before_restart()
    assert sent == [f"unread probe {sc.run}"]
    assert shots == ["11t-list", "11u-unread-list"]
    assert clicks == []   # already on the list: BACK is not pressed


def test_unread_marker_is_found_by_the_name_of_the_pill_too(tmp_path,
                                                            monkeypatch):
    sc, clicks, sent, shots = _unread_scenario(
        tmp_path, monkeypatch, _tree(unread="3 UNREAD MESSAGES"))
    sc.unread_before_restart()


def test_unread_step_fails_without_a_marker(tmp_path, monkeypatch):
    sc, clicks, sent, shots = _unread_scenario(tmp_path, monkeypatch, _tree())
    with pytest.raises(S.StepFail, match="no unread badge on the room row"):
        sc.unread_before_restart()
    assert sent == [f"unread probe {sc.run}"]
    assert shots[-1] == "11u-unread-list"


def test_a_marker_in_another_row_is_not_this_rows(tmp_path, monkeypatch):
    fu = _tree(rooms=("scen-2", "other"))
    fu.add("", "2 unread", (1100, 334, 1120, 352))   # inside the second row
    sc, clicks, sent, shots = _unread_scenario(tmp_path, monkeypatch, fu)
    with pytest.raises(S.StepFail, match="no unread badge on the room row"):
        sc.unread_before_restart()


def test_unread_step_goes_back_when_a_chat_is_open(tmp_path, monkeypatch):
    import uia_reader
    fu = FakeUia()                # a chat is open: its Back label, no room row
    fu.add("", uia_reader.arb_names("chatViewShortcutBackToRooms")[0],
           (10, 10, 50, 30))
    sc, clicks, sent, shots = _unread_scenario(tmp_path, monkeypatch, fu)
    listed = _tree(unread="1 unread").nodes

    def on_read(f):
        if clicks and len(f.nodes) == 1:     # BACK pressed: the list comes up
            f.nodes[:] = listed
    fu.on_read = on_read
    sc.unread_before_restart()
    assert clicks == [(30, 20)]      # the centre of the Back label, by UIA


# -- the preview step must accept the probe as the last message ---------------
def _preview_scenario(tmp_path, monkeypatch, fu):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.room = "scen-2"
    sc.frame_a = lambda name: "f"
    sc.say = lambda t: None
    fu.attach(sc)
    _no_frames(monkeypatch)
    return sc


def test_preview_accepts_the_unread_probe_as_last_message(tmp_path,
                                                          monkeypatch):
    sc = _preview_scenario(tmp_path, monkeypatch,
                           _tree(preview="unread probe 2026"))
    sc.e2ee_preview_after_restart()


def test_preview_with_no_messages_text_fails_in_both_locales(tmp_path,
                                                             monkeypatch):
    for text in ("No messages yet", "Пока нет сообщений"):
        sc = _preview_scenario(tmp_path, monkeypatch, _tree(preview=text))
        with pytest.raises(S.StepFail, match="there are no messages"):
            sc.e2ee_preview_after_restart()


def test_preview_miss_fails_through_uia_with_the_counts(tmp_path, monkeypatch):
    sc = _preview_scenario(tmp_path, monkeypatch, _tree(rooms=("other",)))
    with pytest.raises(S.StepFail, match="room row after the restart: UIA "
                                         "missed: room row .*0 hits"):
        sc.e2ee_preview_after_restart()
    sc = _preview_scenario(tmp_path, monkeypatch, _tree())
    with pytest.raises(S.StepFail, match="room preview after the restart: "
                                         "UIA missed"):
        sc.e2ee_preview_after_restart()


# -- timing -------------------------------------------------------------------
class Clock:
    def __init__(self):
        self.t = 100.0

    def mono(self):
        return self.t

    def sleep(self, s):
        self.t += s


def _timed(tmp_path, monkeypatch, list_after, history_after):
    """A scenario whose frames take no time itself; the fake clock moves only
    by sleeps, and the list / the history show after that many seconds."""
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.room = "scen-2"
    sc.say = lambda t: None
    clk = Clock()
    sleeps = []
    t_start = {}

    def sleep(s):
        sleeps.append(s)
        clk.sleep(s)

    def start_app():
        t_start["t"] = clk.t
    sc.start_app = start_app
    sc.gi = lambda *a, **k: None
    sc.open_room = lambda: None
    sc.frame_a = lambda name: name
    sc.click = lambda *a: None

    fu = FakeUia()

    def tree(f):
        """The UIA tree after that many seconds: the room row, later the
        history text in the accessible names."""
        f.clear()
        f.add("", "BareChat", (0, 0, 1280, 720))   # window up, app not listed
        f.add("", "Loading", (0, 0, 100, 20))
        if "t" not in t_start:
            return
        el = clk.t - t_start["t"]
        if el >= list_after:
            f.add(U.semantics_id("chatlist", "room-row"), "scen-2",
                  (10, 200, 300, 240))
        if el >= history_after:
            f.add("", "hello from b", (10, 300, 200, 330))
            f.add("", "hello from a", (10, 340, 200, 370))
    fu.on_read = tree
    sc.uia = fu.attach(sc)
    monkeypatch.setattr(S.time, "sleep", sleep)
    monkeypatch.setattr(S.time, "monotonic", clk.mono)
    return sc, sleeps, clk


def test_restart_block_polls_at_half_a_second_and_measures_from_the_relaunch(
        tmp_path, monkeypatch):
    sc, sleeps, clk = _timed(tmp_path, monkeypatch, 1.2, 2.3)
    sc.restart()
    sc.restart_history()
    assert S.STEP_POLL == 3 and S.STEP_WAIT == 45   # global values untouched
    assert set(sleeps) - {4} == {0.5}
    # shown at the first poll at or after 1.2 s / 2.3 s: 1.5 s and 2.5 s
    assert sc.ms["restart"] == 1500
    assert sc.ms["restart_history"] == 2500


def test_ms_goes_to_the_log_and_to_the_trailing_column_of_steps_tsv(
        tmp_path, monkeypatch):
    sc, sleeps, clk = _timed(tmp_path, monkeypatch, 1.2, 2.3)
    notes = []
    sc.say = notes.append
    sc.last_frame = None
    sc.restart()
    sc.record("restart", "OK", "f1", "OK restart")
    sc.restart_history()
    sc.record("restart_history", "OK", "f2", "OK restart_history")
    sc.record("other", "OK", "f3", "OK other")
    assert "relaunch -> room listed: 1500 ms" in notes
    assert any(n.startswith("relaunch -> history visible: 2500 ms")
               for n in notes)
    os.makedirs(sc.out, exist_ok=True)
    rows = [r.split("\t") for r in
            open(sc.write_table()).read().splitlines()]
    assert rows == [["step", "result", "frame", "ms", "reason"],
                    ["restart", "OK", "f1", "1500", "-"],
                    ["restart_history", "OK", "f2", "2500", "-"],
                    ["other", "OK", "f3", "0", "-"]]   # no measured ms and no begun step: wall 0, never empty


def test_a_second_restart_does_not_rewrite_the_recorded_restart_ms(
        tmp_path, monkeypatch):
    sc, sleeps, clk = _timed(tmp_path, monkeypatch, 1.2, 2.3)
    sc.restart()
    sc.record("restart", "OK", "f1", "OK restart")
    clk.t += 10
    sc.restart()                  # the re-check of the withdraw step
    os.makedirs(sc.out, exist_ok=True)
    assert open(sc.write_table()).read().splitlines()[1].split("\t")[3] == "1500"


def test_no_threshold_on_the_ms(tmp_path, monkeypatch):
    sc, sleeps, clk = _timed(tmp_path, monkeypatch, 30, 40)   # far over 2 s
    sc.restart()
    sc.restart_history()
    assert sc.ms["restart_history"] > 30000
