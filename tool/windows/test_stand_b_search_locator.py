# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Side B of the Windows stand is the LINUX app, whose AT-SPI tree carries no Semantics identifier, so
its search field is found the way field_locator.linux of tool/scenario/search_steps.json says (by accessible name,
the l10n needle of the shared builder). Behavioural: a fake wl_semantics tree (FakeAtspi) is read through the
scenario's real command lines; every call it receives is recorded."""
import json
import os
import subprocess
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402
import search_locator  # noqa: E402
from uia_fake import FakeAtspi  # noqa: E402

HINT_EN = "Search rooms"


@pytest.fixture(autouse=True)
def _no_sleep(monkeypatch):
    clock = [0.0]
    monkeypatch.setattr(S.time, "sleep", lambda s: clock.__setitem__(0, clock[0] + s))


def _joiner(tmp_path, monkeypatch, at):
    sc = S.Scenario.__new__(S.Scenario)
    sc.env = {"PATH": "/usr/bin"}
    sc.cfg = {"sync_wait": 1, "STAND_LINUX_BUNDLE": "/bundle"}
    sc.room, sc.run, sc.out, sc.owned = "scen-1", "r1", str(tmp_path), {}
    sc.notes = []
    sc.say = sc.notes.append
    sc.frame_b = lambda name: name
    sc.find_xvfb = lambda: None
    sc.b_sign_in = lambda: None
    sc.typed = []
    sc.type_b = sc.typed.append
    sc.b_accept_and_open = lambda: None
    monkeypatch.setattr(S, "proc_start", lambda pid: "t0")
    monkeypatch.setattr(S, "free_display", lambda exists: ":99")
    monkeypatch.setattr(S, "B_SYNC_WAIT", 3)
    monkeypatch.setattr(S, "STEP_POLL", 1)

    def run(cmd, **k):
        if cmd[0].endswith("stand_session.sh"):
            return subprocess.CompletedProcess(cmd, 0, "display=:99 pid=4321\n", "")
        return at.run(cmd, **k)
    monkeypatch.setattr(S.subprocess, "run", run)
    return sc


def test_b_join_finds_the_search_field_by_name_when_atk_has_no_id(tmp_path, monkeypatch):
    at = FakeAtspi()
    at.add(HINT_EN + "\n" + HINT_EN, "text", ident="")     # the Linux tree: a name, never an id
    sc = _joiner(tmp_path, monkeypatch, at)
    sc.b_join()
    assert at.acted and sc.typed == ["scen-1"]
    assert all("--id" not in cmd for cmd, _ in at.calls)


def test_b_join_without_the_field_fails_with_the_same_message(tmp_path, monkeypatch):
    at = FakeAtspi()
    at.add("Chats (0)", "text")
    sc = _joiner(tmp_path, monkeypatch, at)
    with pytest.raises(S.StepFail, match=r"side B list did not finish its first sync after 3s"):
        sc.b_join()
    assert sc.typed == []


def test_the_name_needle_is_the_shared_builders_not_typed_here():
    by, val = search_locator.locate("linux")
    with open(os.path.join(os.path.dirname(S.HERE), "scenario", "search_steps.json"), encoding="utf-8") as fh:
        loc = json.load(fh)["field_locator"]["linux"]
    assert (by, loc["by"]) == ("name", "name")
    import l10n_core
    assert val == l10n_core.needle([loc["l10n_key"]])
    assert S.Scenario.b_search_locator(None) == (by, val)


def test_a_locator_that_says_id_makes_side_b_use_the_id(tmp_path, monkeypatch):
    steps = json.loads(json.dumps(S._SEARCH))
    steps["field_locator"]["linux"] = {"by": "id"}
    monkeypatch.setattr(S, "_SEARCH", steps)
    at = FakeAtspi()
    at.add("x", "text", ident=steps["field_id"])
    sc = _joiner(tmp_path, monkeypatch, at)
    sc.b_join()
    assert any("--id" in cmd for cmd, _ in at.calls)


def test_every_side_b_search_lookup_goes_through_the_linux_locator(tmp_path, monkeypatch):
    """Recording fake: each public side-B search lookup is called and the wl_semantics command lines it made are read
    back; none may carry --id while the Linux locator says name, all must carry the locator's needle."""
    at = FakeAtspi()
    at.add(HINT_EN, "text")
    sc = _joiner(tmp_path, monkeypatch, at)
    sc.pid_b, sc.disp = 4321, ":99"
    by, val = sc.b_search_locator()
    assert by == "name"
    assert sc.b_has_search("list") is True
    sc.b_act_search("search")
    assert len(at.calls) == 2
    for cmd, _ in at.calls:
        assert "--id" not in cmd
        assert cmd[-1] == val
    # the old id route does not find a Linux node: it is a miss on a name-only tree
    assert sc.b_has_id("list", S.B_SEARCH_ID) is False
