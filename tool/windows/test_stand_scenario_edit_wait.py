# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""The edit step presses Up only after A's "to edit" is on the server."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}


def _sc(tmp_path, monkeypatch, log, server_has_it):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.say = lambda t: None
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    sc.type_composer = lambda text, **k: log.append(("type", text))
    sc.gi = lambda *a: log.append(a)
    sc.frame_a = sc.frame_b = lambda n: n
    sc.await_text_a = lambda *a, **k: None
    seq = {"n": 0}

    def ids():
        seq["n"] += 1
        log.append(("ids",))
        return {"e1"}
    sc.room_event_ids = ids

    def await_new(before, what, fail=True, **k):
        log.append(("await", what, sorted(before)))
        if what == "A's message to edit" and not server_has_it:
            return []
        return [{"event_id": "e2"}]
    sc.await_new_a_event = await_new
    return sc


def test_up_is_pressed_after_the_message_is_awaited(tmp_path, monkeypatch):
    log = []
    sc = _sc(tmp_path, monkeypatch, log, True)
    sc.edit()
    names = [a[0] if a[0] != "key" else a[1] for a in log]
    first = names.index("await")
    assert names.index("Enter") < first < names.index("Up")
    assert log[first][1] == "A's message to edit"
    # the edit itself is judged after Up
    assert ("await", "A's edit", ["e1"]) in log[names.index("Up"):]


def test_message_not_on_server_is_no_verdict_before_up(tmp_path,
                                                        monkeypatch):
    log = []
    sc = _sc(tmp_path, monkeypatch, log, False)
    sc.edit()   # the wait does not fail; Up is still pressed once
    assert [a for a in log if a == ("key", "Up")] == [("key", "Up")]
