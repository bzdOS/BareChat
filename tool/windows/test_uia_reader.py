# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_UIA_READER_MODULE
# MODULE: test_uia_reader.py
# purpose: Test uia_reader.py and the UIA lookups of Scenario
#   against UIA tree fixtures in testdata/ (the line format of
#   uia_reader.UIA_SCRIPT; synthetic, not yet recorded from a real guest).
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_UIA_READER_MODULE
import os
import re
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import uia_reader as U  # noqa: E402
import stand_scenario as S  # noqa: E402

sys.path.insert(0, os.path.join(HERE, "..", "scenario", "generated"))
from ids_g import SEMANTICS_IDS  # noqa: E402


def fixture(name):
    with open(os.path.join(HERE, "testdata", name), encoding="utf-8") as fh:
        return fh.read()


def test_ids_come_from_generated_file():
    login = SEMANTICS_IDS["login"]
    assert U.login_ids() == {"server": login["homeserver"],
                             "user": login["username"],
                             "password": login["password"]}


def test_boxes_by_id():
    found, missing = U.login_boxes(U.parse_tree(fixture("uia_login_tree.tsv")))
    assert missing == []
    assert found == {"server": (701, 187, 1090, 235),
                     "user": (701, 300, 1090, 346),
                     "password": (701, 360, 1090, 413)}


def test_missing_id_reported_not_guessed():
    found, missing = U.login_boxes(
        U.parse_tree(fixture("uia_login_tree_no_password_id.tsv")))
    assert "password" not in found and len(missing) == 1
    assert missing[0].startswith("password(id login.password: 0 hits; name /password|пароль/: 0 hits; buttons seen: [")


def test_duplicate_and_offscreen_not_accepted():
    text = fixture("uia_login_tree.tsv")
    dup = text + "UIA1\tlogin.username\tControlType.Edit\t1\t1\t5\t5\t0\tx\n"
    assert U.login_boxes(U.parse_tree(dup))[1][0].startswith("user(")
    off = text.replace("login.password\tControlType.Edit\t701\t360\t389\t53\t0",
                       "login.password\tControlType.Edit\t701\t360\t389\t53\t1")
    assert U.login_boxes(U.parse_tree(off))[1][0].startswith("password(")


def test_noise_lines_ignored():
    nodes = U.parse_tree("banner\nUIA1\tbad\n"
                         + fixture("uia_login_tree.tsv"))
    assert len(nodes) == 6


class Fake:
    """Just the parts of Scenario that a UIA lookup touches. The agent's ps
    raises: the UIA read must go through the session-1 runner ps1."""
    uia_locate = S.Scenario.uia_locate
    uia_nodes = S.Scenario.uia_nodes

    def __init__(self, rc, text, raises=False):
        self.rc, self.text, self.raises = rc, text, raises
        self.logged, self.reads, self.uia_lines = [], 0, []

    def ps(self, script):
        raise AssertionError("agent ps (session 0) used for UIA")

    def ps1(self, script):
        if "BcWake" in script:
            return 0, "UIAV\tvia=msaa-wake views=1 sent=2\n"
        self.reads += 1
        if self.raises:
            raise OSError("guest gone")
        return self.rc, self.text

    def say(self, t):
        # the per-read stats lines are tested in the read_tree tests
        (self.uia_lines if t.startswith(("UIA read:", "UIA wake")) else self.logged).append(t)

    def fields_a(self, step="login field"):
        def pick(nodes):
            found, missing = U.login_boxes(nodes)
            if missing:
                return None, missing[0]
            return found, None
        return self.uia_locate(step, pick)


def test_fields_a_hit_returns_the_uia_boxes():
    f = Fake(0, fixture("uia_login_tree.tsv"))
    assert f.fields_a() == {"server": (701, 187, 1090, 235),
                            "user": (701, 300, 1090, 346),
                            "password": (701, 360, 1090, 413)}


def test_fields_a_miss_fails_with_reason_and_counts():
    f = Fake(0, fixture("uia_login_tree_no_password_id.tsv"))
    with pytest.raises(S.StepFail) as e:
        f.fields_a()
    msg = str(e.value)
    assert msg.startswith("login field: UIA missed: password("
                          "id login.password: 0 hits; name "
                          "/password|пароль/: 0 hits; buttons seen: [")
    assert "UIA read: windows=" in msg or "nodes=" in msg


@pytest.mark.parametrize("rc,raises", [(0, True), (1, False)])
def test_fields_a_uia_read_fails_step_fails(rc, raises):
    f = Fake(rc, fixture("uia_login_tree.tsv"), raises)
    with pytest.raises(S.StepFail, match="login field: UIA missed: "
                                         "read failed"):
        f.fields_a()


def test_step_finds_the_field_after_a_pane_only_first_read(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    tree = fixture("uia_login_tree.tsv")
    guest = WakeGatedGuest(tree=tree)
    f = Fake(0, "")
    f.ps1 = guest
    assert f.fields_a()["server"] == (701, 187, 1090, 235)
    # reads first (Pane only), then the wake, then the re-reads (the tree
    # fills one read after the wake)
    assert guest.log == ["read", "wake", "read", "read"] and guest.reads == 3


def test_step_fails_when_the_reader_gives_up_after_the_first_read(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    monkeypatch.setattr(U, "RETRY_WAITS", ())
    f = Fake(0, "")
    f.ps1 = WakeGatedGuest(tree=fixture("uia_login_tree.tsv"))
    with pytest.raises(S.StepFail, match="UIA missed: server"):
        f.fields_a()


WAKE_LINE = "UIAV\tvia=msaa-wake views=1 sent=2\n"
PANE = "UIA1\t\tControlType.Pane\t0\t0\t1280\t720\t0\tBareChat\n"


def with_wake(ps, woken=None):
    """The guest fake: the wake script is answered and recorded, anything else
    is a tree read handed to ps."""
    def run(script):
        if "BcWake" in script:
            if woken is not None:
                woken.append(1)
            return 0, WAKE_LINE
        return ps(script)
    return run


def test_read_tree_window_without_ids_rereads_and_logs(monkeypatch):
    sleeps = []
    monkeypatch.setattr(U.time, "sleep", sleeps.append)
    texts = ["UIAW\t1\n", "UIAW\t1\n" + _node("x.y")]
    calls, logged = [], []

    def ps(script):
        calls.append(script)
        return 0, texts[min(len(calls) - 1, 1)]
    nodes = U.read_tree(with_wake(ps), logged.append)
    assert len(calls) == 2 and sleeps == [1]
    assert [n["id"] for n in nodes] == ["x.y"]
    reads = [l for l in logged if l.startswith("UIA read")]
    assert reads[0].startswith("UIA read: windows=1 nodes=0 with_id=0 ")
    assert reads[1].startswith("UIA read: windows=1 nodes=1 with_id=1 ")
    assert "x.y" not in reads[1]
    # the wake runs after the empty first read, before the re-read
    wake_at = logged.index("UIA wake: rc=0 via=msaa-wake views=1 sent=2")
    assert logged.index(reads[0]) < wake_at < logged.index(reads[1])


def test_read_tree_rereads_at_most_five_reads(monkeypatch):
    sleeps = []
    monkeypatch.setattr(U.time, "sleep", sleeps.append)
    calls = []
    ps = lambda script: (calls.append(1), (0, "UIAW\t1\n"))[1]
    assert U.read_tree(with_wake(ps)) == [] and len(calls) == 5
    assert sleeps == [1, 2, 2, 4]


def test_read_tree_stops_on_two_named_nodes_without_id(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    calls = []
    ps = lambda script: (calls.append(1), (0, "UIAW\t1\n"
                         + _node("", name="hello") + _node("", name="world")
                         if len(calls) > 1 else "UIAW\t1\n"))[1]
    assert len(U.read_tree(with_wake(ps))) == 2 and len(calls) == 2


def test_read_tree_logs_rc_and_stray_output():
    logged = []
    ps = lambda s: (0, "Add-Type : boom\nUIAW\t0\n")
    U.read_tree(with_wake(ps), logged.append)
    assert [re.sub(r" ms=\d+", "", l) for l in logged if l.startswith("UIA read")] == [
        "UIA read: windows=0 nodes=0 with_id=0 with_name=0 "
        "types=- rc=0 output='Add-Type : boom'"]


def test_read_tree_logs_the_guest_round_trip_of_each_read():
    logged = []

    def ps(script):
        U.time.sleep(0.05)          # a slow guest
        return 0, "UIAW\t0\n"
    U.read_tree(with_wake(ps), logged.append)
    ms = [int(m.group(1)) for l in logged for m in [re.search(r" rc=0 ms=(\d+)$", l)] if m]
    assert len(ms) == 1 and ms[0] >= 50, logged
    logged.clear()
    with pytest.raises(RuntimeError):
        U.read_tree(with_wake(lambda s: (5, "x" * 300)), logged.append)
    assert logged[-1] == "UIA read: rc=5 output=" + repr("x" * 200)


def test_read_tree_no_window_no_reread(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: 1 / 0)
    calls, logged = [], []
    ps = lambda script: (calls.append(1), (0, "UIAW\t0\n"))[1]
    assert U.read_tree(with_wake(ps), logged.append) == [] and len(calls) == 1
    assert any("windows=0 nodes=0" in l for l in logged)


def test_read_tree_nodes_present_no_reread(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: 1 / 0)
    calls = []
    ps = lambda script: (calls.append(1),
                         (0, "UIAW\t1\n" + _node("x.y")))[1]
    assert len(U.read_tree(with_wake(ps))) == 1 and len(calls) == 1


class WakeGatedGuest:
    """Flutter Windows: the tree stays the lone top Pane until a WM_GETOBJECT
    reached the FLUTTERVIEW window, and fills one read after it."""
    def __init__(self, wake_effective=True, tree=None):
        self.tree = tree
        self.woken_at = None
        self.reads = 0
        self.wake_effective = wake_effective
        self.log = []

    def __call__(self, script):
        if "BcWake" in script:
            self.log.append("wake")
            if self.wake_effective and self.woken_at is None:
                self.woken_at = self.reads
            return 0, WAKE_LINE
        self.log.append("read")
        self.reads += 1
        if self.woken_at is not None and self.reads > self.woken_at + 1:
            return 0, "UIAW\t1\n" + PANE + (
                self.tree if self.tree else _node("login.homeserver"))
        return 0, "UIAW\t1\n" + PANE


def test_pane_only_first_read_then_the_tree_after_the_wake(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    guest = WakeGatedGuest()
    nodes = U.read_tree(guest)
    assert guest.log[0] == "read" and guest.log[1] == "wake"
    assert "login.homeserver" in [n["id"] for n in nodes]
    assert guest.reads == 3


def test_without_the_wake_query_the_tree_never_comes(monkeypatch):
    # falsification of the instrument: a guest where the wake has no effect
    # (as when the query is never sent) stays Pane only after every read
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    guest = WakeGatedGuest(wake_effective=False)
    nodes = U.read_tree(guest)
    assert guest.reads == 5
    assert "login.homeserver" not in [n["id"] for n in nodes]


def test_a_reader_that_gives_up_after_one_read_misses_the_field(monkeypatch):
    # the scenario step finds the field through the retrying reader and fails
    # with a reader that stops after the first read
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    ok = U.read_tree(WakeGatedGuest())
    assert U.node_by_id(ok, "login.homeserver")[0] is not None
    monkeypatch.setattr(U, "RETRY_WAITS", ())
    short = U.read_tree(WakeGatedGuest())
    assert U.node_by_id(short, "login.homeserver")[0] is None


def test_a_failing_wake_is_logged_and_the_reads_go_on(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    logged = []

    def ps(script):
        if "BcWake" in script:
            raise OSError("no guest")
        return 0, "UIAW\t1\n" + _node("x.y")
    assert len(U.read_tree(ps, logged.append)) == 1
    # the first read is non-empty: no wake at all, so nothing fails
    assert not any("wake" in l for l in logged)
    logged.clear()
    texts = iter(["UIAW\t1\n", "UIAW\t1\n" + _node("x.y")])
    ps2 = lambda script: (_ for _ in ()).throw(OSError("no guest")) \
        if "BcWake" in script else (0, next(texts))
    assert len(U.read_tree(ps2, logged.append)) == 1
    assert "UIA wake failed: OSError" in logged


def test_scenario_ps1_runs_in_session_1_not_through_the_agent(monkeypatch):
    import guest_input
    seen = []
    monkeypatch.setattr(guest_input, "run_session1_text",
                        lambda s: (seen.append(s), (0, "r"))[1])
    sc = S.Scenario.__new__(S.Scenario)
    assert sc.ps1("script") == (0, "r") and seen == ["script"]


def test_script_prints_window_count_line():
    assert "UIAW`t" in U.script() and "$wins++" in U.script()


def test_script_targets_process_and_prints_mark():
    s = U.script()
    assert "'barechat'" in s and "UIA1`t" in s and "@NAME@" not in s


def _node(i, box=(100, 600, 800, 650), off=0, name="n"):
    x0, y0, x1, y1 = box
    return (f"UIA1\t{i}\tControlType.Edit\t{x0}\t{y0}\t{x1 - x0}\t{y1 - y0}"
            f"\t{off}\t{name}\n")


COMPOSER = U.composer_id()


def test_composer_id_from_generated_file():
    assert COMPOSER == SEMANTICS_IDS["chat"]["chat-composer-field"]


def test_box_by_id_cases():
    one = U.parse_tree(_node(COMPOSER))
    assert U.box_by_id(one, COMPOSER) == ((100, 600, 800, 650), None)
    two = U.parse_tree(_node(COMPOSER) + _node(COMPOSER, (1, 1, 9, 9)))
    assert U.box_by_id(two, COMPOSER)[0] is None
    off = U.parse_tree(_node(COMPOSER, off=1))
    assert U.box_by_id(off, COMPOSER)[0] is None
    empty = U.parse_tree(_node(COMPOSER, (5, 5, 5, 5)))
    assert U.box_by_id(empty, COMPOSER)[0] is None
    absent = U.parse_tree(_node("chat.other"))
    box, why = U.box_by_id(absent, COMPOSER)
    assert box is None and "0 hits" in why


class ComposerFake:
    composer_node = S.Scenario.composer_node
    uia_nodes = S.Scenario.uia_nodes
    uia_pick = S.Scenario.uia_pick
    type_composer = S.Scenario.type_composer

    def __init__(self, rc, text, raises=False):
        self.rc, self.text, self.raises = rc, text, raises
        self.logged, self.reads, self.uia_lines = [], 0, []

    def ps(self, script):
        raise AssertionError("agent ps (session 0) used for UIA")

    def ps1(self, script):
        if "BcWake" in script:
            return 0, ""
        self.reads += 1
        if self.raises:
            raise OSError("guest gone")
        return self.rc, self.text

    def say(self, t):
        # the per-read stats lines are tested in the read_tree tests
        (self.uia_lines if t.startswith(("UIA read:", "UIA wake")) else self.logged).append(t)

    def type_and_verify(self, label, locate, *a, **k):
        self.node = self.uia_pick(label, locate)


def test_composer_hit_acts_at_the_uia_box_no_frame_search(monkeypatch):
    f = ComposerFake(0, _node(COMPOSER))
    f.type_composer("hi")
    assert f.node["box"] == (100, 600, 800, 650)


@pytest.mark.parametrize("rc,text,raises,why", [
    (0, _node("chat.other"), False, "0 hits"),
    (1, _node(COMPOSER), False, "read failed"),
    (0, "", True, "read failed")])
def test_composer_miss_fails_with_reason_no_frame_search(monkeypatch, rc, text,
                                                         raises, why):
    f = ComposerFake(rc, text, raises)
    with pytest.raises(S.StepFail, match="composer: UIA missed: ") as e:
        f.type_composer("hi")
    assert why in str(e.value)


def _n(name, box, off=False):
    return {"id": "", "type": "Text", "name": name, "box": box,
            "offscreen": off}


def test_box_by_text_cases():
    nodes = [_n("hello from B 2 min", (300, 400, 420, 460)),
             _n("Hello from b", (318, 415, 404, 435)),
             _n("hello from B", (0, 0, 50, 50), off=True)]
    assert U.box_by_text(nodes, "hello from B") == ((318, 415, 404, 435), None)
    box, why = U.box_by_text(nodes, "absent")
    assert box is None and "0 hits" in why


def _order_guest(texts):
    """ps fake recording which script ran: 'wake' or 'read'; reads are answered
    from texts (the last one repeats)."""
    order = []

    def ps(script):
        if script == U.wake_script():
            order.append("wake")
            return 0, WAKE_LINE
        assert script == U.script()
        order.append("read")
        return 0, texts[min(order.count("read") - 1, len(texts) - 1)]
    return ps, order


def test_non_empty_first_read_is_one_ps_call_and_no_wake(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: 1 / 0)
    ps, order = _order_guest(["UIAW\t1\n" + _node("x.y")])
    logged = []
    assert len(U.read_tree(ps, logged.append)) == 1
    assert order == ["read"]
    assert not any(l.startswith("UIA wake") for l in logged)


def test_empty_then_non_empty_is_read_wake_read(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    ps, order = _order_guest(["UIAW\t1\n", "UIAW\t1\n" + _node("x.y")])
    assert len(U.read_tree(ps)) == 1
    assert order == ["read", "wake", "read"]


def test_always_empty_is_read_wake_and_four_more_reads(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    ps, order = _order_guest(["UIAW\t1\n"])
    assert U.read_tree(ps) == []
    assert order == ["read", "wake"] + ["read"] * 4


def test_read_failure_rc_still_raises_without_a_wake():
    order = []

    def ps(script):
        order.append("wake" if script == U.wake_script() else "read")
        return 5, "boom"
    with pytest.raises(RuntimeError, match="rc=5"):
        U.read_tree(ps)
    assert order == ["read"]
