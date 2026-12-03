# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""Restart timing column and the unread badge step of the Windows stand scenario.

The badge detector is falsified in both directions on PNGs drawn here: the
same row once with the pill and once without. No stand login is in a fixture.
"""
import os
import sys

import pytest
from PIL import Image, ImageDraw

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}
BAND = (0, 274, 1280, 329)          # room_row_band for a name at y 284
PRIMARY = (30, 90, 220)


def _row_png(path, pill=None, avatar=True, lock=True, scrollbar=True):
    img = Image.new("RGB", (1280, 720), (255, 255, 255))
    d = ImageDraw.Draw(img)
    if avatar:
        d.ellipse((20, 280, 68, 328), fill=PRIMARY)          # 48 px, too high
    d.rectangle((90, 284, 300, 296), fill=(40, 40, 40))      # name
    d.rectangle((90, 308, 400, 318), fill=(120, 120, 120))   # preview
    if lock:   # hollow, narrower than high
        d.rectangle((310, 284, 322, 298), outline=PRIMARY, width=2)
    if scrollbar:
        d.rectangle((1270, 100, 1279, 600), fill=PRIMARY)
    if pill:
        x, y, w, h = pill
        d.rounded_rectangle((x, y, x + w - 1, y + h - 1), radius=h // 2,
                            fill=PRIMARY)
        d.rectangle((x + w // 2 - 2, y + 4, x + w // 2 + 1, y + h - 5),
                    fill=(255, 255, 255))                    # the digit
    img.save(path)
    return str(path)


def test_badge_found_on_the_row_with_it_and_not_on_the_same_row_without(
        tmp_path):
    with_badge = _row_png(tmp_path / "with.png", pill=(1100, 304, 20, 18))
    without = _row_png(tmp_path / "without.png")
    found = S.find_unread_badge(with_badge, BAND)
    assert found is not None and abs(found[0] - 1110) <= 2 \
        and abs(found[1] - 313) <= 2
    assert S.find_unread_badge(without, BAND) is None


def test_badge_found_in_the_red_highlight_colour_and_a_wide_count(tmp_path):
    path = tmp_path / "red.png"
    img = Image.open(_row_png(tmp_path / "x.png"))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((1000, 304, 1030, 322), radius=9, fill=(200, 30, 30))
    img.save(path)
    assert S.find_unread_badge(str(path), BAND) is not None


def test_avatar_lock_and_frame_edge_alone_are_not_a_badge(tmp_path):
    only = _row_png(tmp_path / "o.png", avatar=True, lock=True, scrollbar=True)
    assert S.find_unread_badge(only, BAND) is None
    assert S.find_unread_badge(only, (0, 100, 1280, 600)) is None


def test_a_badge_in_another_row_is_not_this_rows(tmp_path):
    path = _row_png(tmp_path / "other.png", pill=(1100, 404, 20, 18))
    assert S.find_unread_badge(path, BAND) is None
    assert S.find_unread_badge(path, (0, 380, 1280, 440)) is not None


def test_unread_word():
    assert S.has_unread_word("scen-1 hello 1 unread")
    assert not S.has_unread_word("scen-1 hello")


# -- the step ---------------------------------------------------------------
def _unread_scenario(tmp_path, monkeypatch, frames):
    """frames: png paths A's list shows, one per frame_a call of the step."""
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.room = "scen-2"
    sc.say = lambda t: None
    clicks, sent, shots = [], [], []
    sc.click = clicks.append
    it = iter(frames)

    def frame_a(name):
        shots.append(name)
        return next(it)
    sc.frame_a = frame_a
    sc.frame_b = lambda name: name
    sc.tsv_a = lambda path: ROWS
    sc.room_event_ids = lambda: set()
    sc.send_b = lambda text, prefix="07": sent.append(text)
    sc.await_b_event = lambda before, what: None
    monkeypatch.setattr(S, "ocr", lambda *a, **k: "")
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, clicks, sent, shots


def _tsv(*rows):
    head = "\t".join(["level", "page_num", "block_num", "par_num", "line_num",
                      "word_num", "left", "top", "width", "height", "conf",
                      "text"])
    body = [f"5\t1\t1\t1\t{i}\t1\t{x * 2}\t{y * 2}\t100\t30\t90\t{w}"
            for i, (w, x, y) in enumerate(rows)]
    return "\n".join([head] + body)


ROWS = _tsv(("scen-2", 90, 284))
HEADER_ROWS = _tsv(("scen-2", 300, 60))   # the name in a chat's header


def test_unread_step_is_before_restart_and_in_the_restart_block():
    assert S.STEPS.index("unread_before_restart") + 1 == S.STEPS.index("restart")
    assert "unread_before_restart" in dict(S.BLOCKS)["restart"]
    assert callable(S.Scenario.unread_before_restart)


def test_unread_step_passes_with_a_badge_and_sends_the_probe(tmp_path,
                                                             monkeypatch):
    with_badge = _row_png(tmp_path / "w.png", pill=(1100, 304, 20, 18))
    list_frame = _row_png(tmp_path / "l.png")
    sc, clicks, sent, shots = _unread_scenario(
        tmp_path, monkeypatch, [list_frame, with_badge])
    sc.unread_before_restart()
    assert sent == [f"unread probe {sc.run}"]
    assert shots == ["11t-list", "11u-unread-list"]
    assert clicks == []   # already on the list: BACK is not pressed


def test_unread_step_fails_without_a_badge(tmp_path, monkeypatch):
    without = _row_png(tmp_path / "n.png")
    sc, clicks, sent, shots = _unread_scenario(
        tmp_path, monkeypatch, [without] * (3 + int(S.STEP_WAIT // S.STEP_POLL)))
    with pytest.raises(S.StepFail, match="no unread badge on the room row"):
        sc.unread_before_restart()
    assert sent == [f"unread probe {sc.run}"]
    assert shots[-1] == "11u-unread-list"


def test_unread_step_goes_back_when_a_chat_is_open(tmp_path, monkeypatch):
    with_badge = _row_png(tmp_path / "w.png", pill=(1100, 304, 20, 18))
    sc, clicks, sent, shots = _unread_scenario(
        tmp_path, monkeypatch, [with_badge, with_badge])
    sc.tsv_a = lambda path: HEADER_ROWS if len(shots) == 1 else ROWS
    sc.unread_before_restart()
    assert clicks == [S.BACK]


def test_unread_step_accepts_the_unread_word_when_no_pill_is_seen(
        tmp_path, monkeypatch):
    without = _row_png(tmp_path / "n.png")
    sc, clicks, sent, shots = _unread_scenario(
        tmp_path, monkeypatch, [without, without])
    monkeypatch.setattr(S, "ocr", lambda *a, **k: "scen-2 hello 1 unread")
    sc.unread_before_restart()


# -- the preview step must accept the probe as the last message ---------------
def test_preview_accepts_the_unread_probe_as_last_message(tmp_path,
                                                          monkeypatch):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.room = "scen-2"
    sc.frame_a = lambda name: "f"
    sc.tsv_a = lambda path: ROWS
    sc.say = lambda t: None
    monkeypatch.setattr(S, "ocr", lambda *a, **k: "scen-2 unread probe 2026")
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

    def shown(name):
        after = list_after if name == "12-restart" else history_after
        return clk.t - t_start["t"] >= after

    def fake_ocr(path, *a, **k):
        if not shown(path):
            return "loading"
        return "scen-2" if path == "12-restart" else "hello from b hello from a"
    monkeypatch.setattr(S, "ocr", fake_ocr)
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
    assert rows == [["step", "result", "frame", "ms"],
                    ["restart", "OK", "f1", "1500"],
                    ["restart_history", "OK", "f2", "2500"],
                    ["other", "OK", "f3", ""]]


def test_a_second_restart_does_not_rewrite_the_recorded_restart_ms(
        tmp_path, monkeypatch):
    sc, sleeps, clk = _timed(tmp_path, monkeypatch, 1.2, 2.3)
    sc.restart()
    sc.record("restart", "OK", "f1", "OK restart")
    clk.t += 10
    sc.restart()                  # the re-check of the withdraw step
    os.makedirs(sc.out, exist_ok=True)
    assert open(sc.write_table()).read().splitlines()[1].endswith("\t1500")


def test_no_threshold_on_the_ms(tmp_path, monkeypatch):
    sc, sleeps, clk = _timed(tmp_path, monkeypatch, 30, 40)   # far over 2 s
    sc.restart()
    sc.restart_history()
    assert sc.ms["restart_history"] > 30000
