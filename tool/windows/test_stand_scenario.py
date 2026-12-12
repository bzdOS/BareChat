# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_SCENARIO_MODULE
# MODULE: test_stand_scenario.py
# purpose: Test the pure logic of stand_scenario.py on the host: required
#   environment, step order, the one summary line, polling, the OCR helper.
# input: none (pytest)
# output: pass/fail
# sideEffects: writes a temporary image under pytest's tmp_path
# usedBy: [pytest]
# END_TEST_STAND_SCENARIO_MODULE
import hashlib
import os
from pathlib import Path
import shutil
import time
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_media  # noqa: E402
import stand_scenario as S  # noqa: E402
import uia_reader as U  # noqa: E402
from uia_fake import FakeUia  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}

@pytest.fixture(autouse=True)
def _skip_ahead_clock(monkeypatch):
    """time.sleep returns at once and moves time.time/time.monotonic forward
    by the slept seconds, so the scenario's waits and polls run their full
    logic (deadlines still expire, intervals still count) without the wall
    clock. The real clock keeps running underneath. Stopping the recorded
    processes waits on the real clock: a signalled child dies in real time, and
    under host load (09.12, load 81) the skipped-ahead grace ran out before the
    kernel had reaped a killed sleeper, so the run said "cleanup host <pids>"."""
    skipped = [0.0]
    real_time, real_mono, real_sleep = time.time, time.monotonic, time.sleep
    monkeypatch.setattr(time, "sleep",
                        lambda s: skipped.__setitem__(0, skipped[0] + s))
    monkeypatch.setattr(time, "time", lambda: real_time() + skipped[0])
    monkeypatch.setattr(time, "monotonic", lambda: real_mono() + skipped[0])
    # poll() and stop_recorded() bound the real time.time/time.sleep as
    # default arguments when stand_scenario was imported: poll's are rebound
    # to the skip-ahead functions; stop_recorded keeps a real sleep, so its
    # grace is real seconds while the processes it signals die
    monkeypatch.setattr(S.poll, "__defaults__",
                        (5, time.time, time.sleep))
    monkeypatch.setattr(S.stop_recorded, "__defaults__",
                        (3.0, real_sleep))


@pytest.fixture(autouse=True)
def _fast_png_save(monkeypatch):
    """Test frames are throwaway PNGs: zlib level 1 instead of 6, same pixels."""
    from PIL import Image
    real = Image.Image.save

    def save(self, fp, format=None, **params):
        if str(fp).lower().endswith(".png") or format == "PNG":
            params.setdefault("compress_level", 1)
        return real(self, fp, format, **params)
    monkeypatch.setattr(Image.Image, "save", save)


@pytest.fixture(autouse=True)
def _no_session1_guest(monkeypatch):
    # no guest in these tests: the session-1 UIA read fails like a gone guest
    def gone(self, script):
        raise OSError("no guest in the scenario tests")
    monkeypatch.setattr(S.Scenario, "ps1", gone)


def _a_login(tmp_path, monkeypatch, bodies=("barechat http://x",), pw_id=True,
             user_text=None, signs_in=True):
    """Side A's login() against a fake UIA tree (FakeUia): three Edit nodes at
    the AutomationIds of the app, the guest's input verb moves focus and fills
    values. Returns (sc, calls); calls are the (args, stdin) of every guest
    input call. `bodies` is unused (kept for the callers' signature)."""
    import uia_reader
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1,
                     "STAND_HOMESERVER": HS})
    sc.ua, sc.ub = "wa123456", "wb123456"
    sc.start_app = lambda: None
    sc.frame_a = lambda name: name
    sc.secret = lambda suffix: FAKE_SECRET
    sc.ps = lambda script: (0, "200 0.001 0.002")   # the warm-up request
    sc.notes = []
    sc.say = sc.notes.append
    ids = uia_reader.login_ids()
    fu = FakeUia()
    fu.edit(ids["server"], "Homeserver", (700, 180, 1090, 235))
    fu.edit(ids["user"], "Username", (700, 300, 1090, 346))
    if pw_id:
        fu.add(ids["password"], "Password", (700, 360, 1090, 413),
               "ControlType.Edit", secret=0)
    fu.attach(sc)
    sc.fu = fu
    real_gi = fu.gi

    def gi(*args, stdin=None):
        out = real_gi(*args, stdin=stdin)
        if args == ("key", "Enter") and signs_in:
            fu.at_enter = [dict(n) for n in fu.nodes]
            fu.clear()               # the form goes away, the list shows
            fu.add("chatlist.search", "Search rooms", (10, 10, 300, 50))
            fu.add("chatlist.popup-room-options", "Ещё", (310, 10, 350, 50))
        return out
    sc.gi = gi
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, fu.calls


def test_each_required_variable_is_required_without_default():
    for key in S.REQUIRED_ENV:
        env = dict(ENV)
        del env[key]
        with pytest.raises(S.StepFail, match=key):
            S.load_config(env)
        env[key] = "  "
        with pytest.raises(S.StepFail, match=key):
            S.load_config(env)
    assert S.load_config(ENV)["sync_wait"] == 25


def test_steps_run_in_the_documented_order_and_all_count():
    seen = []
    steps = [(n, (lambda n=n: seen.append(n))) for n in S.STEPS]
    ok, done, failed, _ = S.run_steps(steps)
    assert ok and seen == list(S.STEPS) and done == len(S.STEPS)
    assert S.summary_line(ok, done, failed, "") == f"SCENARIO: OK steps={done}"


def test_first_failure_names_the_step_and_dependents_do_not_run():
    seen = []

    def boom():
        raise S.StepFail("B did not show\nA's message")
    steps = [("one", lambda: seen.append(1)), ("two", boom),
             ("three", lambda: seen.append(3))]
    plan = {"two": {"needs": ("one",)}, "three": {"needs": ("two",)}}
    ok, done, failed, reason = S.run_steps(steps, plan)
    assert (ok, done, failed, seen) == (False, 1, "two", [1])
    line = S.summary_line(ok, done, failed, reason)
    assert line == "SCENARIO: FAIL step=two B did not show A's message"
    assert "\n" not in line


def test_unexpected_exception_is_a_failed_step_not_a_crash():
    ok, done, failed, reason = S.run_steps([("a", lambda: 1 / 0)])
    assert not ok and failed == "a" and "ZeroDivisionError" in reason


def test_step_order_is_the_documented_scenario():
    assert S.STEPS == ("keep_awake", "reset_app", "stand_reach", "login", "chat_list", "chat_open",
                       "encrypt", "b_join", "recv_ba", "send_ab", "edit",
                       "reply", "settings", "unread_before_restart", "restart",
                       "e2ee_preview_after_restart",
                       "restart_history", "net_cut", "b_send_offline", "net_restore",
                       "recv_after_restore", "send_after_restore",
                       "e2ee_reaction", "e2ee_reaction_withdraw")


def test_blocks_come_in_order_and_the_cut_is_the_last_block():
    assert [b for b, _ in S.BLOCKS] == ["signin", "messages", "restart",
                                        "reconnect", "reaction"]
    names = list(S.STEPS)
    assert names.index("login") < names.index("send_ab") \
        < names.index("restart") < names.index("restart_history") \
        < names.index("net_cut") < names.index("b_send_offline") \
        < names.index("net_restore") < names.index("recv_after_restore") \
        < names.index("send_after_restore")


def test_every_step_name_has_a_method():
    for name in S.STEPS:
        assert callable(getattr(S.Scenario, name)), name


def test_poll_tries_once_then_until_timeout():
    t = [0.0]
    calls = []

    def check():
        calls.append(t[0])
        return len(calls) >= 3
    assert S.poll(check, 100, 5, clock=lambda: t[0],
                  sleep=lambda s: t.__setitem__(0, t[0] + s))
    assert calls == [0.0, 5.0, 10.0]
    t[0] = 0.0
    assert not S.poll(lambda: False, 10, 5, clock=lambda: t[0],
                      sleep=lambda s: t.__setitem__(0, t[0] + s))


def test_contains_folds_case_and_spacing():
    assert S.contains("Hello   FROM\nb", "hello from b")
    assert not S.contains("hello from a", "hello from b")


def _image(tmp_path, text):
    from PIL import Image, ImageDraw, ImageFont
    img = Image.new("RGB", (1280, 720), (250, 250, 250))
    font = None
    lanes = [os.environ.get("WL_FONT_FILE", ""),
             "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
             "/usr/share/fonts/dejavu/DejaVuSans.ttf"]
    for cand in [c for c in lanes if c]:
        if os.path.exists(cand):
            font = ImageFont.truetype(cand, 40)
    if font is None:
        pytest.skip("no TrueType font")
    ImageDraw.Draw(img).text((300, 300), text, fill=(0, 0, 0), font=font)
    path = str(tmp_path / "f.png")
    img.save(path)
    return path


def test_free_display_skips_taken_numbers_and_gives_up():
    taken = {S.x_lock(200), S.x_socket(201)}
    assert S.free_display(lambda p: p in taken) == ":202"
    with pytest.raises(S.StepFail):
        S.free_display(lambda p: True)


def test_free_display_ignores_tmpdir_and_reads_the_x_dir(tmp_path, monkeypatch):
    xdir = tmp_path / "xdir"
    (xdir / ".X11-unix").mkdir(parents=True)
    other = tmp_path / "othertmp"
    other.mkdir()
    monkeypatch.setenv("TMPDIR", str(other))
    monkeypatch.setattr(S.tempfile, "tempdir", None)
    monkeypatch.setattr(S, "X_DIR", str(xdir), raising=False)
    (xdir / ".X200-lock").write_text("1\n")
    (xdir / ".X11-unix" / "X201").write_text("")
    assert S.free_display(os.path.exists) == ":202"
    assert S.x_lock(5) == str(xdir / ".X5-lock")
    assert S.x_socket(5) == str(xdir / ".X11-unix" / "X5")


def test_only_our_own_xvfb_is_ever_matched():
    ok = b"Xvfb\0:200\0-screen\00\0"
    assert S.own_xvfb_pid(":200", "4242\n", ok) == 4242
    assert S.own_xvfb_pid(":201", "4242\n", ok) is None       # another display
    assert S.own_xvfb_pid(":200", "4242\n", b"sleep\0:200\0") is None
    assert S.own_xvfb_pid(":200", "junk", ok) is None


def test_accounts_use_the_win_prefix_for_the_script_and_the_names(tmp_path):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    assert sc.env["STAND_USER_PREFIX"] == "bc_win_"
    assert sc.user("wa1") == "bc_win_wa1"


def test_run_tag_is_unique_and_reaches_the_leftover_checker(tmp_path, monkeypatch):
    a = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    assert a.env["LEFTOVER_RUN_TAG"].startswith("stand-")
    assert str(os.getpid()) in a.env["LEFTOVER_RUN_TAG"]
    seen = {}

    def fake_run(cmd, **kw):
        seen["env"] = kw.get("env")

        class R:
            returncode, stdout, stderr = 0, "LEFTOVER: none", ""
        return R()
    monkeypatch.setattr(S.subprocess, "run", fake_run)
    a.leftover("snapshot", "x")
    assert seen["env"]["LEFTOVER_RUN_TAG"] == a.env["LEFTOVER_RUN_TAG"]


class FakeGuest:
    """The guest's firewall as a set of rule names, behind Scenario.ps."""

    def __init__(self, removal_works=True, input_files=""):
        self.rules = set()
        self.removal_works = removal_works
        self.input_files = input_files

    def ps(self, script):
        if "TICKS" in script or "UtcNow" in script:   # the guest clock
            return 0, "TICKS 1000\n"
        if "-Filter 'input*'" in script:   # the password-file look
            return 0, self.input_files + "CHECKED\n"
        if "SetTcpEntry" in script:   # the close of open connections
            return 0, "tcp_closed=0 tcp_failed=0 tcp_live=0 codes=none live=none\n"
        name = script.split("-DisplayName '")[1].split("'")[0]
        if "New-NetFirewallRule" in script:
            self.rules.add(name)
        elif self.removal_works:
            self.rules.discard(name)
        n = 1 if name in self.rules else 0
        return 0, f"rules={n}\n"


def _scenario(tmp_path, guest, monkeypatch):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1,
                     "STAND_HOMESERVER": "http://" + ".".join(
                         ["10", "0", "0", "7"]) + ":8448"})
    sc.ps = guest.ps
    sc.leftover = lambda *a: (0, "LEFTOVER: none")
    sc.gi = lambda *a, **k: "OK"
    sc.frame_a = lambda name: _fake_frame(sc, name)
    return sc


def _scenario_offline(tmp_path, guest, monkeypatch):
    """_scenario whose A already shows the offline composer line (net_cut waits for it)."""
    sc = _scenario(tmp_path, guest, monkeypatch)
    sc.a_text = lambda *a, **k: "Sending disabled · offline"
    return sc


def _fake_frame(sc, name):
    path = os.path.join(sc.out, f"{name}-{sc.run}.png")
    open(path, "wb").write(b"png")
    sc.last_frame = path
    return path


def _bare(line):
    return line.split(" table=")[0]


def _run(sc, steps):
    sc.steps = lambda: [(n, sc.wrapped(i + 1, n, fn))
                        for i, (n, fn) in enumerate(steps)]
    return sc.execute()


def test_failing_step_after_the_cut_still_removes_the_rule(tmp_path,
                                                           monkeypatch):
    guest = FakeGuest()
    sc = _scenario_offline(tmp_path, guest, monkeypatch)

    def boom():
        raise S.StepFail("B did not show it")
    line, rc = _run(sc, [("net_cut", sc.net_cut), ("boom", boom)])
    assert (_bare(line), rc) == ("SCENARIO: FAIL step=boom B did not show it", 1)
    assert guest.rules == set() and sc.fw_name is None


def test_rule_that_cannot_be_removed_is_a_cleanup_failure(tmp_path,
                                                          monkeypatch):
    guest = FakeGuest(removal_works=False)
    sc = _scenario_offline(tmp_path, guest, monkeypatch)
    line, rc = _run(sc, [("net_cut", sc.net_cut)])
    assert (_bare(line), rc) == ("SCENARIO: FAIL cleanup firewall", 1)
    assert len(guest.rules) == 1


def test_the_rule_blocks_only_the_stand_address_outbound(tmp_path,
                                                         monkeypatch):
    seen = []
    guest = FakeGuest()
    sc = _scenario(tmp_path, guest, monkeypatch)
    sc.ps = lambda script: (seen.append(script), guest.ps(script))[1]
    sc.fw_block()
    script = seen[0]
    assert "-Direction Outbound" in script and "-Action Block" in script
    assert "-RemoteAddress '" + ".".join(["10", "0", "0", "7"]) + "'" in script
    assert S.FW_PREFIX in script
    sc.fw_unblock()
    assert guest.rules == set()


def _block_with(tmp_path, monkeypatch, close_reply):
    seen, said = [], []
    guest = FakeGuest()
    sc = _scenario(tmp_path, guest, monkeypatch)

    def ps(script):
        seen.append(script)
        if "SetTcpEntry" in script:
            return close_reply
        return guest.ps(script)
    sc.ps = ps
    sc._guest = guest
    sc.say = said.append
    return sc, seen, said


def test_block_then_closes_open_connections_to_the_stand(tmp_path, monkeypatch):
    sc, seen, said = _block_with(tmp_path, monkeypatch,
                                 (0, "tcp_closed=2 tcp_failed=0 tcp_live=0 codes=87 live=none\n"))
    sc.fw_block()
    ip = ".".join(["10", "0", "0", "7"])
    assert len(seen) == 2
    assert "New-NetFirewallRule" in seen[0] and ip in seen[0]
    assert "SetTcpEntry" in seen[1] and "'" + ip + "'" in seen[1]
    assert any("tcp_closed=2" in m and "tcp_live=0" in m and "codes=87" in m for m in said)
    assert sc.fw_name  # the rule stays: the cut is in force


def test_vanished_row_errors_are_not_a_failure(tmp_path, monkeypatch):
    sc, seen, said = _block_with(tmp_path, monkeypatch,
                                 (0, "tcp_closed=1 tcp_failed=0 tcp_live=0 codes=87,1168 live=none\n"))
    sc.fw_block()


def test_old_format_output_fails_clearly_and_removes_the_rule(tmp_path, monkeypatch):
    # the exact output of the failed real run
    sc, seen, said = _block_with(tmp_path, monkeypatch, (0, "tcp_closed=2 tcp_failed=1"))
    with pytest.raises(S.StepFail) as e:
        sc.fw_block()
    assert "old format" in str(e.value)
    assert sc._guest.rules == set()


def test_live_rows_left_fail_with_rows_and_remove_the_rule(tmp_path, monkeypatch):
    sc, seen, said = _block_with(tmp_path, monkeypatch,
                                 (0, "tcp_closed=2 tcp_failed=1 tcp_live=1 codes=5 live=5:50123\n"))
    with pytest.raises(S.StepFail) as e:
        sc.fw_block()
    assert "5:50123" in str(e.value) and "1 live" in str(e.value)
    assert sc._guest.rules == set() and sc.fw_name is None
    assert any("Remove-NetFirewallRule" in x for x in seen)


@pytest.mark.parametrize("reply", [(1, "boom"), (0, "nothing")])
def test_failing_close_script_is_a_step_fail_and_removes_the_rule(tmp_path, monkeypatch, reply):
    sc, seen, said = _block_with(tmp_path, monkeypatch, reply)
    with pytest.raises(S.StepFail) as e:
        sc.fw_block()
    assert "SetTcpEntry" in str(e.value)
    assert sc._guest.rules == set() and sc.fw_name is None


def test_stand_address_must_be_an_ip_literal():
    assert S.stand_address("http://" + ".".join(["10", "0", "0", "7"])
                           + ":8448") == ".".join(["10", "0", "0", "7"])
    with pytest.raises(S.StepFail):
        S.stand_address("http://stand.example:8448")


def test_table_has_a_row_with_a_frame_for_every_step(tmp_path, monkeypatch):
    guest = FakeGuest()
    sc = _scenario_offline(tmp_path, guest, monkeypatch)
    quiet = lambda: None
    steps = [(n, quiet) for n in S.STEPS if n not in ("net_cut", "net_restore")]
    steps.insert(S.STEPS.index("net_cut"), ("net_cut", sc.net_cut))
    steps.insert(S.STEPS.index("net_restore"), ("net_restore", sc.net_restore))
    line, rc = _run(sc, steps)
    assert (_bare(line), rc) == (f"SCENARIO: OK steps={len(S.STEPS)}", 0)
    rows = [r.split("\t") for r in
            open(os.path.join(sc.out, "steps.tsv")).read().splitlines()]
    assert rows[0] == ["step", "result", "frame", "ms", "reason"]
    assert [r[0] for r in rows[1:]] == list(S.STEPS) + [S.PASSWORD_STEP]
    for name, result, frame, ms, reason in rows[1:]:
        assert result == "OK" and ms.isdigit() and reason == "-"   # every row has its wall ms
        assert name == S.PASSWORD_STEP or os.path.isfile(frame)


def test_failed_step_row_has_its_frame_and_the_run_stops(tmp_path,
                                                         monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)

    def boom():
        raise S.StepFail("nope")
    monkeypatch.setitem(S.PLAN, "three", {"needs": ("two",)})
    line, rc = _run(sc, [("one", lambda: None), ("two", boom),
                         ("three", lambda: None)])
    assert rc == 1 and _bare(line) == "SCENARIO: FAIL step=two nope skipped=1"
    rows = [r.split("\t") for r in
            open(os.path.join(sc.out, "steps.tsv")).read().splitlines()[1:]]
    assert [(r[0], r[1]) for r in rows] == [("one", "OK"), ("two", "FAIL"),
                                          ("three", "SKIP"),
                                          (S.PASSWORD_STEP, "OK")]
    assert all(os.path.isfile(r[2]) for r in rows[:2])
    assert all(len(r) == 5 for r in rows)
    assert rows[1][4] == "nope"


def _reason_cells(tmp_path, monkeypatch, text):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)

    def boom():
        raise S.StepFail(text)
    _run(sc, [("one", lambda: None), ("two", boom)])
    with open(os.path.join(sc.out, "steps.tsv")) as fh:
        return [r.split("\t") for r in fh.read().splitlines()[1:]]


def test_steps_tsv_fail_row_carries_the_stepfail_text(tmp_path, monkeypatch):
    rows = _reason_cells(tmp_path, monkeypatch, "attach button missing")
    assert len(rows[0]) == 5 and rows[0][4] == "-"
    assert rows[1][1] == "FAIL" and rows[1][4] == "attach button missing"


def test_steps_tsv_reason_tabs_and_newlines_add_no_columns(tmp_path,
                                                           monkeypatch):
    rows = _reason_cells(tmp_path, monkeypatch, "a\tb\nc\r\nd")
    assert all(len(r) == 5 for r in rows)
    assert rows[1][4] == "a b c d"


def test_steps_tsv_reason_is_cut_and_masked(tmp_path, monkeypatch):
    rows = _reason_cells(tmp_path, monkeypatch,
                         "user bc_win_x1 lacks a button " + "x" * 400)
    assert "bc_win_x1" not in rows[1][4] and "<login>" in rows[1][4]
    assert len(rows[1][4]) <= 300


# -- the three new gates ---------------------------------------------------
A_ID = "@bc_win_wa1:localhost"


def _ev(kind, sender=A_ID, eid=None):
    return {"type": kind, "sender": sender, "event_id": eid or kind}


def test_wire_gate_fails_on_open_reaction_and_passes_on_encrypted_only():
    open_r = [_ev("m.reaction", eid="r"), _ev("m.room.encrypted", eid="e")]
    bad = S.reaction_wire_problems(S.new_events(open_r, {"old"}), A_ID)
    assert bad and "m.reaction" in bad[0]
    good = S.reaction_wire_problems(
        S.new_events([_ev("m.room.encrypted", eid="e")], {"old"}), A_ID)
    assert good == []
    # nothing at all from A is a failure too, an old event is not new
    assert S.reaction_wire_problems([], A_ID)
    assert S.new_events([_ev("m.reaction", eid="old")], {"old"}) == []
    # a reaction of the other side is not A's
    assert S.reaction_wire_problems(
        [_ev("m.reaction", sender="@b:x"), _ev("m.room.encrypted")],
        A_ID) == []


def test_preview_gate_recognises_the_empty_text_in_both_languages():
    assert S.preview_is_empty("scen-1 No messages yet 12:00")
    assert S.preview_is_empty("scen-1 Пока нет сообщений")
    assert not S.preview_is_empty("scen-1 reply from a 12:00")


def _bubbles(tmp_path, texts, name="b.png"):
    """Own bubbles as blue boxes; texts = white lines inside each of them."""
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (1280, 720), (250, 250, 250))
    d = ImageDraw.Draw(img)
    for i, lines in enumerate(texts):
        y = 100 + i * 110
        d.rectangle((800, y, 1200, y + 90), fill=(30, 90, 200))
        for k in range(lines):
            d.rectangle((820, y + 10 + k * 20, 900, y + 18 + k * 20),
                        fill=(255, 255, 255))
    path = str(tmp_path / name)
    img.save(path)
    return path


class Api:
    """Side B's API: login, rooms, name state, /messages (canned)."""

    def __init__(self, chunks):
        self.chunks = list(chunks)

    def __call__(self, method, path, token=None, body=None):
        if path == "/login":
            return {"access_token": "t", "user_id": "@wb1:localhost"}
        if path == "/joined_rooms":
            return {"joined_rooms": ["!r:x"]}
        if path.endswith("/state"):
            return [{"type": "m.room.name", "content": {"name": "scen-0"}}]
        if "/messages" in path:
            return {"chunk": self.chunks.pop(0) if len(self.chunks) > 1
                    else self.chunks[0]}
        return {}


def test_user_id_domain_comes_from_the_login_answer(tmp_path, monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room, sc.ua, sc.ub = "scen-0", "wa1", "wb1"
    sc.secret = lambda s: "pw"
    calls = []

    def api(method, path, token=None, body=None):
        calls.append(path)
        if path == "/login":
            return {"access_token": "t", "user_id": "@x:stand.example"}
        return {}
    sc.api = api
    typed = []
    sc.click = lambda *a, **k: None
    sc.type_a = typed.append
    sc.frame_a = lambda name: "f"
    sc.click_menu_item = lambda label: None
    sc.fill_group_dialog = lambda: typed.append(
        f"@{sc.user('wb1')}:{sc.server_domain()}")
    fu = FakeUia()
    fu.add("", "Create", (600, 500, 680, 530))
    sc.uia = fu.attach(sc)
    sc.room_listed = lambda: True
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    sc.chat_list()
    assert typed[-1] == f"@{sc.user('wb1')}:stand.example"
    assert sc.server_domain() == "stand.example"
    assert calls == ["/login"]   # B's kept session; logged out at teardown
    sc.b_api_logout()
    assert calls == ["/login", "/logout"]


def test_skipped_steps_are_named_in_the_summary_line(tmp_path, monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)

    def skip():
        raise S.StepSkip("existing pair")
    line, rc = _run(sc, [("one", lambda: None), ("two", skip)])
    assert _bare(line) == "SCENARIO: OK steps=2 skipped=1"
    assert S.summary_line(False, 1, "x", "r", 2) == "SCENARIO: FAIL step=x r skipped=2"
    assert S.summary_line(True, 3, "", "") == "SCENARIO: OK steps=3"


def test_skipped_step_is_a_skip_row_and_listed(tmp_path, monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)

    def skip():
        raise S.StepSkip("nothing to do")
    _run(sc, [("one", lambda: None), ("two", skip)])
    assert sc.skipped == ["two"]
    assert ("two", "SKIP", "-") in sc.rows


def test_missing_pair_fails_the_run_at_the_start_with_the_reason(
        monkeypatch, capsys):
    env = {k: v for k, v in ENV.items() if k != "STAND_PAIR_SUFFIX"}
    for bad in (None, "", "  "):
        e = dict(env) if bad is None else {**env, "STAND_PAIR_SUFFIX": bad}
        with pytest.raises(S.StepFail, match="STAND_PAIR_SUFFIX"):
            S.load_config(e)
    monkeypatch.setattr(S.os, "environ", env)
    monkeypatch.setattr(S, "Scenario", lambda *a, **k: pytest.fail("started"))
    assert S.main() == 1
    out = capsys.readouterr().out
    assert out.startswith("SCENARIO: FAIL step=config ")
    assert "STAND_PAIR_SUFFIX" in out


def test_no_register_step_method_or_call_exists(tmp_path, monkeypatch):
    assert "register" not in S.STEPS
    assert not hasattr(S.Scenario, "register")
    seen = []

    def run(argv, *a, **k):
        seen.append(list(argv))
        assert "register" not in list(argv)
        raise RuntimeError("no process in this test")

    class Opener:
        def open(self, req, timeout=None):
            seen.append(req.full_url)
            assert "/register" not in req.full_url
            raise RuntimeError("no http in this test")

    monkeypatch.setattr(S.subprocess, "run", run)
    monkeypatch.setattr(S.urllib.request, "build_opener",
                        lambda *a: Opener())
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1,
                     "pair": "pp"})
    for name in S.STEPS:
        try:
            getattr(sc, name)()
        except Exception:
            pass   # no guest here; only the calls it tried are of interest
    assert not [x for x in seen if "register" in str(x).replace(str(tmp_path), "")]


def test_pair_suffix_reaches_the_config_trimmed():
    assert S.load_config({**ENV, "STAND_PAIR_SUFFIX": "  p1 "})["pair"] == "p1"


def test_pair_names_the_accounts_else_the_run_tag(tmp_path, monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    assert (sc.ua, sc.ub) == (f"wa{sc.run}", f"wb{sc.run}")
    sp = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "p"), "sync_wait": 1,
                     "pair": "pp"})
    assert (sp.ua, sp.ub) == ("wapp", "wbpp")


def _tsv(*rows):
    head = "\t".join(["level"] * 12)
    lines = [head]
    for top, height, text in rows:
        f = ["5", "1", "1", "1", "1", "1", "0", str(top), "10", str(height),
             "90", text]
        lines.append("\t".join(f))
    return "\n".join(lines)


def _room_scenario(tmp_path, monkeypatch, rooms):
    """A's chat list as a fake UIA tree: one chatlist.room-row per name."""
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    fu = FakeUia()
    for i, name in enumerate(rooms):
        fu.add(U.semantics_id("chatlist", "room-row"), name,
               (0, 300 + i * 80, 1280, 370 + i * 80))
    fu.attach(sc)
    clicks = []
    sc.click = clicks.append
    return sc, clicks


def test_open_room_clicks_the_row_node_at_its_centre(tmp_path, monkeypatch):
    sc, clicks = _room_scenario(tmp_path, monkeypatch, ["x", "SCEN-ROW"])
    sc.room = "scen-row"
    sc.open_room()
    assert clicks == [(640, 415)]


def test_open_room_matches_a_row_named_with_a_disambiguator(tmp_path,
                                                            monkeypatch):
    sc, clicks = _room_scenario(tmp_path, monkeypatch, ["scen-row, alice"])
    sc.room = "scen-row"
    sc.open_room()
    assert clicks == [(640, 335)]


def test_open_room_without_the_room_is_a_failed_step_with_the_reason(
        tmp_path, monkeypatch):
    sc, clicks = _room_scenario(tmp_path, monkeypatch, ["x"])
    sc.room = "scen-row"
    with pytest.raises(S.StepFail, match=r"room row: UIA missed: room row id "
                                         r"chatlist.room-row: 0 hits; name"):
        sc.open_room()
    assert clicks == []


def test_open_room_with_two_rows_of_one_name_fails_not_guesses(tmp_path,
                                                               monkeypatch):
    sc, clicks = _room_scenario(tmp_path, monkeypatch, ["scen-row"] * 2)
    sc.room = "scen-row"
    with pytest.raises(S.StepFail, match="room row.*2 hits"):
        sc.open_room()
    assert clicks == []


MESSAGE_LIST_ID = "chat.message-list"   # the timeline the bubble lookup is bound to
PEER_BOX = (347, 315, 357, 325)       # B's bubble in the fake chat tree
EMOJI_BOXES = [(244, 264, 264, 284), (280, 264, 300, 284),
               (316, 264, 336, 284)]  # the hover bar above it; 2nd = (290, 274)
EMOJI_CLICK = (290, 274)
PERMALINK_ID_NAME = "Permalink"


def _bar(uia):
    for i, box in enumerate(EMOJI_BOXES):
        uia.add("", "React with " + "👍❤😂"[i], box)


def _menu(uia):
    """The full message menu: its Permalink item and the quick reactions
    (same label as the bar's, but with their own id)."""
    uia.add("", PERMALINK_ID_NAME, (380, 400, 600, 430))
    for i in range(3):
        uia.add(U.semantics_id("chat", "quick-reaction"),
                "React with " + "👍❤😂"[i], (380 + 40 * i, 340, 410 + 40 * i,
                                              370))


def _drop(uia, pred):
    uia.nodes[:] = [n for n in uia.nodes if not pred(n)]


def _is_bar(n):
    return n["name"].startswith("React with") and not n["id"]


def _is_menu(n):
    return n["name"] == PERMALINK_ID_NAME or n["id"] == U.semantics_id(
        "chat", "quick-reaction")


def _react_world(sc, calls, first="bar", swallow=0, stuck=False):
    """What the right click, the emoji click and Escape do to A's tree.
    first: "bar" (the hover bar shows at once), "menu" (the click beat the
    bar: the full menu shows, Escape turns it into the bar), "nothing";
    swallow: emoji clicks that do nothing; stuck: Escape changes nothing."""
    uia, w = sc.uia, {"swallow": swallow}

    def gi(*a, **k):
        calls.append(a)
        if a[:2] == ("click", "--right"):
            if first == "bar":
                _bar(uia)
            elif first == "menu":
                _menu(uia)
        elif a[0] == "click" and (a[1], a[2]) == EMOJI_CLICK:
            if w["swallow"] > 0:
                w["swallow"] -= 1
            else:
                _drop(uia, _is_bar)
        elif a == ("key", "Escape"):
            if stuck:
                return "OK"
            if any(_is_menu(n) for n in uia.nodes):
                _drop(uia, _is_menu)
                _bar(uia)
            else:
                _drop(uia, _is_bar)
        return "OK"
    sc.gi = gi
    return w


CHIP_LABEL = "👍 — 1 reaction — Tap a reaction to toggle · long-press to copy"


def _b_tree(sc, monkeypatch, chip=False, available=True, texts=()):
    """Side B's AT-SPI tree (FakeAtspi) behind the scenario's real
    wl_semantics call lines: a composer, the given texts and, when `chip`, the
    reaction chip with the app's label."""
    from uia_fake import FakeAtspi
    at = FakeAtspi(available=available)
    at.add("Message", "text", (400, 600, 500, 40))
    for t in texts:
        at.add(t, "text")
    if chip:
        at.add(CHIP_LABEL, "push button", (300, 400, 60, 24))
    at.attach(monkeypatch, sc, S)
    sc.frame_b = lambda name: name   # evidence only
    return at


def _react_scenario(tmp_path, monkeypatch, after, preview_ok=True,
                    bubbles=(0, 0), page=("1 reaction",), chip=1,
                    first="bar", swallow=0, stuck=False):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room, sc.ua, sc.ub = "scen-0", "wa1", "wb1"
    sc.secret = lambda s: "pw"
    sc.api = Api([[_ev("m.room.encrypted", eid="old")], after])
    counts = iter(bubbles)
    sc.empty_own_bubbles = lambda step: next(counts)
    # B's tree: the reaction chip is in it when the page says so
    _b_tree(sc, monkeypatch, chip=any("reaction" in p or "реакци" in p
                                     for p in page))
    sc.frame_b = lambda name: _fake_frame(sc, name)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    sc.uia = FakeUia()
    sc.uia.edit(COMPOSER_ID, "Message", (405, 609, 970, 657))
    sc.uia.add(MESSAGE_LIST_ID, "", (300, 90, 1000, 600), type="Group")
    sc.uia.add("", S.REACT_PEER_TEXT, PEER_BOX)
    for i in range(chip):
        sc.uia.add(CHIP_ID, "👍 1", (258, 163 + 40 * i, 299, 189 + 40 * i))
    sc.ps1 = sc.uia.ps1
    sc.calls = []
    _react_world(sc, sc.calls, first, swallow, stuck)
    return sc


def test_reaction_step_fails_naming_point_1_on_an_open_reaction(tmp_path,
                                                                monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.reaction", eid="n"),
                          _ev("m.room.encrypted", eid="old")])
    with pytest.raises(S.StepFail, match="point 1.*m.reaction"):
        sc.e2ee_reaction()


def test_reaction_step_passes_with_encrypted_event_only(tmp_path, monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")])
    sc.e2ee_reaction()
    # right click on the bubble's centre, then the 2nd emoji of the bar
    assert sc.calls[0] == ("click", "--right", 352, 320)
    assert ("click", *EMOJI_CLICK) in sc.calls


def test_reaction_step_clicks_only_by_uia_with_no_frame_finder_left():
    for gone in ("find_reaction_emoji", "find_peer_bubble",
                 "find_reaction_chip", "message_menu_open", "find_reply_arrow"):
        assert not hasattr(S, gone), gone


def test_reaction_step_closes_the_panel_with_esc_only_while_it_is_open(
        tmp_path, monkeypatch):
    """The click normally closes the row itself, and Escape on a closed row
    pops the chat route: it follows the emoji click only while the bar is
    still in the tree (an open bar would intercept the withdraw click)."""
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")], swallow=1)
    # the click is lost once but the event is on the wire: no second click,
    # the row is still open, so Escape closes it
    sc.e2ee_reaction()
    assert sc.calls.count(("click", *EMOJI_CLICK)) == 1
    assert ("key", "Escape") in sc.calls
    assert sc.calls.index(("key", "Escape")) > sc.calls.index(
        ("click", *EMOJI_CLICK))


def test_reaction_step_sends_no_escape_when_the_row_is_already_closed(
        tmp_path, monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")])
    sc.e2ee_reaction()
    assert ("click", *EMOJI_CLICK) in sc.calls
    assert ("key", "Escape") not in sc.calls


def test_swallowed_emoji_click_is_repeated_once_when_nothing_was_sent(
        tmp_path, monkeypatch):
    """Run 20261204T122942Z: row open after the click, no event from A. The
    first click is lost; the second one reacts."""
    new = [_ev("m.room.encrypted", eid="n"), _ev("m.room.encrypted", eid="old")]
    old = [_ev("m.room.encrypted", eid="old")]
    sc = _react_scenario(tmp_path, monkeypatch, [], swallow=1)
    # reads: before, check after the first click, then the wire polling
    sc.api = Api([[_ev("m.room.encrypted", eid="old")], old, new])
    sc.e2ee_reaction()
    assert sc.calls.count(("click", *EMOJI_CLICK)) == 2
    assert ("key", "Escape") not in sc.calls


def test_open_row_with_the_event_already_sent_is_not_clicked_again(
        tmp_path, monkeypatch):
    """A slow tap that did send must not be toggled off by a second click."""
    new = [_ev("m.room.encrypted", eid="n"), _ev("m.room.encrypted", eid="old")]
    sc = _react_scenario(tmp_path, monkeypatch, [], swallow=1)
    sc.api = Api([[_ev("m.room.encrypted", eid="old")], new])
    sc.e2ee_reaction()
    assert sc.calls.count(("click", *EMOJI_CLICK)) == 1


def test_swallowed_click_twice_still_fails_naming_point_1(tmp_path,
                                                          monkeypatch):
    old = [_ev("m.room.encrypted", eid="old")]
    sc = _react_scenario(tmp_path, monkeypatch, [], swallow=9)
    sc.api = Api([[_ev("m.room.encrypted", eid="old")], old])
    with pytest.raises(S.StepFail, match="point 1"):
        sc.e2ee_reaction()
    assert sc.calls.count(("click", *EMOJI_CLICK)) == 2   # one retry at most


def test_menu_race_row_found_first_sends_no_escape_for_it(tmp_path,
                                                          monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")], first="bar")
    sc.e2ee_reaction()
    assert ("key", "Escape") not in sc.calls
    assert sc.hover_menu_seen is False


def test_menu_race_open_menu_gets_one_escape_then_the_hover_bar(
        tmp_path, monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")], first="menu")
    sc.e2ee_reaction()
    assert sc.calls.count(("key", "Escape")) == 1
    assert sc.calls.index(("key", "Escape")) < sc.calls.index(
        ("click", *EMOJI_CLICK))
    assert sc.hover_menu_seen is True


def test_menu_race_no_row_and_no_menu_fails_without_escape(tmp_path,
                                                          monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")], first="nothing")
    with pytest.raises(S.StepFail, match="no row of emoji after the right "
                                         "click: UIA missed: hover emoji 1:0"):
        sc.e2ee_reaction()
    assert ("key", "Escape") not in sc.calls


def test_menu_race_menu_open_and_still_no_row_fails_after_one_escape(
        tmp_path, monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")], first="menu",
                         stuck=True)
    with pytest.raises(S.StepFail, match="no row of emoji after the right "
                                         "click.*Escape did not bring"):
        sc.e2ee_reaction()
    assert sc.calls.count(("key", "Escape")) == 1


def test_quick_reactions_of_the_full_menu_are_never_the_hover_bar(
        tmp_path, monkeypatch):
    # same label, own id: the id keeps them out of the bar
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")], first="nothing")
    _menu(sc.uia)
    nodes = U.parse_tree(sc.uia.render())
    assert U.hover_emojis(nodes, 320) == [] and U.message_menu_open(nodes)


def test_reaction_step_accepts_the_russian_reaction_text(tmp_path,
                                                         monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")],
                         page=("1 реакция",))
    sc.e2ee_reaction()


def test_reaction_step_names_point_2_for_an_empty_bubble(tmp_path,
                                                         monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")], bubbles=(0, 1))
    with pytest.raises(S.StepFail, match="point 2"):
        sc.e2ee_reaction()


def test_reaction_step_names_point_3_when_no_side_shows_it(tmp_path,
                                                           monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")], page=("hello",),
                         chip=0)
    with pytest.raises(S.StepFail, match="point 3: A.*point 3: B"):
        sc.e2ee_reaction()


def test_reaction_step_names_point_3_for_a_only_by_the_chip_node(tmp_path,
                                                                 monkeypatch):
    # B shows the word, A has no chip node: A alone is named, never B
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")], chip=0)
    with pytest.raises(S.StepFail) as e:
        sc.e2ee_reaction()
    assert "point 3: A shows no reaction" in str(e.value)
    assert "point 3: B" not in str(e.value)


def test_reaction_chip_count_needs_the_chat_in_the_tree(tmp_path,
                                                        monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch, [], chip=2)
    assert sc.reaction_chip_count("chips") == 2
    sc.uia.nodes[:] = [n for n in sc.uia.nodes if n["id"] != COMPOSER_ID]
    with pytest.raises(S.StepFail, match=r"chips: UIA missed: the chat "
                                          r"composer is not in the tree"):
        sc.reaction_chip_count("chips")


def _ptsv(*rows):
    """Scale-2 tesseract tsv: rows of (word, x, y) in screen pixels."""
    head = "\t".join(["level", "page_num", "block_num", "par_num",
                      "line_num", "word_num", "left", "top", "width",
                      "height", "conf", "text"])
    body = [f"5\t1\t1\t1\t{i}\t1\t{x * 2}\t{y * 2}\t100\t30\t90\t{w}"
            for i, (w, x, y) in enumerate(rows)]
    return "\n".join([head] + body)


ROWS = _ptsv(("scen-1", 20, 284), ("scen-2", 20, 352))


class PwGuest:
    def __init__(self, left):
        self.left = left

    def ps(self, script):
        if "UtcNow" in script:
            return 0, "TICKS 1000\n"
        assert "-Filter 'input*'" in script
        return 0, (f"LEFT {self.left}\n" if self.left else "") + "CHECKED\n"


def test_password_file_left_in_the_guest_is_a_failed_last_row(tmp_path,
                                                              monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.ps = PwGuest("input42.ps1 5000").ps
    line, rc = _run(sc, [("one", lambda: None)])
    assert rc == 1 and line.startswith(f"SCENARIO: FAIL step={S.PASSWORD_STEP}")
    assert "input42.ps1" in line and "of this run" in line
    # Pre-existing files warn instead of failing: a file locked by a dead
    # guest process (sharing violation, retention exit 2) must not hold every
    # later tick red; the run's own leftovers above still fail.
    sc = _scenario(tmp_path / "y", FakeGuest(), monkeypatch)
    sc.ps = PwGuest("input7.ps1 10").ps   # older than the guest start (1000)
    line, rc = _run(sc, [("one", lambda: None)])
    assert rc == 0 and "from before this run: input7.ps1" in line
    sc = _scenario(tmp_path / "x", FakeGuest(), monkeypatch)
    sc.ps = PwGuest(None).ps
    line, rc = _run(sc, [("one", lambda: None)])
    assert (_bare(line), rc) == ("SCENARIO: OK steps=1", 0)


# -- host cleanup of recorded processes -------------------------------------
import signal as _signal  # noqa: E402
import subprocess as _sp  # noqa: E402


def _sleeper():
    return _sp.Popen(["sleep", "300"])


def _gone(p):
    return p.poll() is not None


def _hostscn(tmp_path, monkeypatch, procs, steps):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path)})
    sc.fw_name = None
    monkeypatch.setattr(sc, "gi", lambda *a, **k: None)
    sc.leftover = lambda *a: (0, "LEFTOVER: none")
    sc.ps = lambda script: (0, "CHECKED\n")   # no guest in these tests
    for p in procs:
        sc.owned[p.pid] = S.proc_start(p.pid)
    monkeypatch.setattr(sc, "steps", lambda: steps)
    return sc


def test_recorded_processes_stop_on_success(tmp_path, monkeypatch):
    p, q = _sleeper(), _sleeper()
    sc = _hostscn(tmp_path, monkeypatch, [p, q], [("a", lambda: None)])
    try:
        line, rc = sc.execute()
        assert _bare(line) == "SCENARIO: OK steps=1" and rc == 0
        assert _gone(p) and _gone(q)
    finally:
        p.kill(), q.kill()


def test_recorded_processes_stop_on_exception_in_cleanup_path(tmp_path, monkeypatch):
    p = _sleeper()

    def boom():
        raise RuntimeError("x")
    sc = _hostscn(tmp_path, monkeypatch, [p], [("a", boom)])
    try:
        line, rc = sc.execute()
        assert rc == 1 and line.startswith("SCENARIO: FAIL step=a")
        assert _gone(p)
    finally:
        p.kill()


def test_recorded_processes_stop_on_signal(tmp_path, monkeypatch):
    p = _sleeper()

    def hit():
        os.kill(os.getpid(), _signal.SIGTERM)
    sc = _hostscn(tmp_path, monkeypatch, [p], [("a", hit)])
    try:
        # the outer timeout's SIGTERM still yields a readable SCENARIO line
        line, rc = sc.execute()
        assert _bare(line).startswith("SCENARIO: FAIL step=")
        assert f"run killed mid-step: signal {int(_signal.SIGTERM)}" in line
        assert rc == 1
        assert _gone(p)
    finally:
        p.kill()


def test_signal_after_a_failed_step_names_that_step(tmp_path, monkeypatch):
    sc = None

    def bad():   # records its row the way Scenario.steps() wrappers do
        sc.record("a", "FAIL", None, "FAIL a broken")
        raise S.StepFail("broken")

    def hit():
        os.kill(os.getpid(), _signal.SIGTERM)
    sc = _hostscn(tmp_path, monkeypatch, [], [("a", bad), ("b", hit)])
    line, rc = sc.execute()
    assert _bare(line).startswith("SCENARIO: FAIL step=a ") and rc == 1


def test_foreign_process_with_a_recorded_pid_is_not_touched(tmp_path, monkeypatch):
    mine, foreign = _sleeper(), _sleeper()
    sc = _hostscn(tmp_path, monkeypatch, [mine], [("a", lambda: None)])
    sc.owned[foreign.pid] = "1"   # the pid now belongs to someone else
    try:
        sc.execute()
        assert _gone(mine) and not _gone(foreign)
    finally:
        mine.kill(), foreign.kill()


def test_survivor_gives_fail_cleanup_host(tmp_path, monkeypatch):
    p = _sleeper()
    sc = _hostscn(tmp_path, monkeypatch, [p], [("a", lambda: None)])
    monkeypatch.setattr(S, "stop_recorded", lambda owned: list(owned))
    try:
        line, rc = sc.execute()
        assert _bare(line) == f"SCENARIO: FAIL cleanup host {p.pid}" and rc == 1
    finally:
        p.kill()


def test_each_run_has_its_own_directory_and_table(tmp_path, monkeypatch):
    root = tmp_path / "o"
    lines = []
    for _ in range(2):
        sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
        line, rc = _run(sc, [("one", lambda: None)])
        lines.append(line)
        if len(lines) == 1:
            first = line.split(" table=")[1]
            before = open(first).read()
    t1, t2 = (ln.split(" table=")[1] for ln in lines)
    assert t1 != t2 and os.path.isfile(t1) and os.path.isfile(t2)
    assert os.path.dirname(t1) != os.path.dirname(t2)
    assert len([d for d in os.listdir(root)
                if os.path.isdir(root / d)]) == 2
    assert not (root / "steps.tsv").exists()
    assert open(t1).read() == before
    assert oct(os.stat(os.path.dirname(t2)).st_mode & 0o777) == "0o700"


def test_snapshot_failure_before_start_is_red_and_runs_no_step(tmp_path,
                                                               monkeypatch):
    sc = _hostscn(tmp_path, monkeypatch, [], [("a", lambda: None)])
    sc.leftover = lambda *a: (2, "bad argument")
    line, rc = sc.execute()
    assert rc == 1 and line.startswith("SCENARIO: FAIL leftover snapshot")
    assert sc.rows == []


def test_snapshot_then_check_since_it_are_both_called(tmp_path, monkeypatch):
    sc = _hostscn(tmp_path, monkeypatch, [], [("a", lambda: None)])
    calls = []
    sc.leftover = lambda *a: (calls.append(a) or (0, "LEFTOVER: none"))
    line, rc = sc.execute()
    assert rc == 0
    assert calls[0] == ("snapshot", sc.snap)
    assert calls[-1] == ("check", "--since", sc.snap,
                         "--within", str(os.getpid()))
    assert os.path.dirname(sc.snap) == sc.out


def test_check_exit_1_or_2_after_cleanup_is_a_red_run(tmp_path, monkeypatch):
    for code, text, tail in ((1, "LEFTOVER: n=1 pid=77", "host 77"),
                             (2, "bad argument", "host check-rc2")):
        sc = _hostscn(tmp_path / str(code), monkeypatch, [],
                      [("a", lambda: None)])
        sc.leftover = lambda *a, c=code, x=text: (
            (0, "LEFTOVER: none") if a[0] == "snapshot" else (c, x))
        line, rc = sc.execute()
        assert rc == 1 and line.startswith("SCENARIO: FAIL cleanup " + tail)


def test_files_older_than_the_run_are_named_as_earlier_ones():
    assert S.password_files_reason([], 1000) == ""
    r = S.password_files_reason([["a.ps1", "500"], ["b.ps1", "2000"]], 1000)
    assert "earlier input files, from before this run: a.ps1" in r
    assert "input files of this run: b.ps1" in r
    assert "this run" in S.password_files_reason([["a", "1"]], None)


def test_only_this_runs_files_fail_the_password_gate(tmp_path, monkeypatch):
    # purpose: A file a dead guest process keeps locked (sharing violation,
    #   retention exit 2) warns in the verdict line instead of failing the
    #   tick; the run's own leftovers still fail. Red on master (old files
    #   fail there), green on the branch; uses only APIs present on master.
    sc = _scenario(tmp_path, FakeGuest(input_files="LEFT input11 500 \n"), monkeypatch)
    line, rc = _run(sc, [("one", lambda: None)])
    assert rc == 0 and "from before this run: input11" in line
    sc = _scenario(tmp_path / "z", FakeGuest(input_files="LEFT input22 2000 \n"), monkeypatch)
    line, rc = _run(sc, [("one", lambda: None)])
    assert rc == 1 and "input files of this run: input22" in line


# -- withdraw point ---------------------------------------------------------
WCHIP_BOX = (258, 163, 299, 189)   # where the fake UIA tree has the chip
WCHIP_CENTRE = ((WCHIP_BOX[0] + WCHIP_BOX[2]) // 2,
                (WCHIP_BOX[1] + WCHIP_BOX[3]) // 2)
CHIP_ID = U.semantics_id("chat", "reaction-chip")
COMPOSER_ID = U.composer_id()


def _wframe(tmp_path, name, bubble=True, chip=True, dx=0, dy=0):
    """A 1280x720 frame (the size the step requires of A's frames); the
    bubble and chip are only drawn for the bubble-count helper."""
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (1280, 720), (249, 249, 249))
    d = ImageDraw.Draw(img)
    if bubble:
        d.rectangle((246 + dx, 112 + dy, 459 + dx, 282 + dy),
                    fill=(226, 226, 226))
    if chip:
        x0, y0, x1, y1 = WCHIP_BOX
        d.rounded_rectangle((x0 + dx, y0 + dy, x1 + dx, y1 + dy), 8,
                            fill=(23, 96, 165))
    path = str(tmp_path / name)
    img.save(path)
    return path


class WGuest:
    """The guest's process table and event log behind Scenario.ps."""

    def __init__(self, alive=True, responding=True, dies_on_click=False):
        self.alive, self.responding = alive, responding
        self.dies_on_click = dies_on_click
        self.scripts = []

    def ps(self, script):
        self.scripts.append(script)
        if "Get-Process" in script:
            if not self.alive:
                return 0, "BCPROC 0 \n"
            return 0, f"BCPROC 1 4276:{self.responding}\n"
        if "GCLOCK" in script:
            return 0, "GCLOCK 2026-11-17 11:40:00\n"
        if "Get-WinEvent" in script:
            return 0, ("GUEST LOCAL 2026-11-17 11:41:00\nEVENT 2026-11-17 "
                       "11:40:30 Id 1000\nFaulting application barechat.exe\n"
                       "DONE\n")
        return 0, ""


def _chat_tree(uia, chip=True, box=WCHIP_BOX):
    """The open chat as UIA sees it: the composer, and one reaction chip."""
    uia.clear()
    uia.edit(COMPOSER_ID, "Message", (405, 609, 970, 657))
    if chip:
        uia.add(CHIP_ID, "👍 1", box)
    return uia


def _drop_chips(uia):
    uia.nodes[:] = [n for n in uia.nodes if n["id"] != CHIP_ID]


def _wscenario(tmp_path, monkeypatch, guest=None, a_frames=("ok",),
               b_text="nothing here", ocr_a="", chip_after=False,
               chip_b=False):
    """A's chat is a fake UIA tree with one chip; a click on the chip takes
    it away (chip_after=True: the click does not). Frames are blank."""
    guest = guest or WGuest()
    sc = _scenario(tmp_path, guest, monkeypatch)
    sc.cfg["sync_wait"] = 0
    sc.guest = guest
    sc.clicks = []
    sc.uia = _chat_tree(FakeUia())
    sc.ps1 = sc.uia.ps1

    def click(pt, right=False):
        sc.clicks.append(pt)
        setattr(guest, "alive", not guest.dies_on_click and guest.alive)
        if not chip_after and WCHIP_BOX[0] <= pt[0] <= WCHIP_BOX[2] \
                and WCHIP_BOX[1] <= pt[1] <= WCHIP_BOX[3]:
            _drop_chips(sc.uia)
    sc.click = click
    seq = [_wframe(tmp_path, "before.png", chip=False)] + [
        _wframe(tmp_path, f"after{i}.png", chip=False) for i in range(6)]
    it = iter(seq)

    def frame_a(name):
        sc.last_frame = next(it)
        return sc.last_frame
    sc.frame_a = frame_a

    def frame_b(name):
        sc.last_frame = _wframe(tmp_path, f"b-{name}.png", chip=False)
        return sc.last_frame
    sc.frame_b = frame_b
    sc.restart = lambda: None
    sc.open_room = lambda: None
    sc.b_at = _b_tree(sc, monkeypatch, chip=chip_b, texts=[b_text])
    if ocr_a:
        sc.uia.add("", ocr_a, (500, 300, 900, 330))
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc


def test_withdraw_passes_when_alive_responsive_and_chip_gone(tmp_path,
                                                             monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    sc.e2ee_reaction_withdraw()
    assert sc.clicks == [WCHIP_CENTRE]


def test_withdraw_positive_process_alive_is_read_from_the_guest(tmp_path,
                                                                monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    sc.e2ee_reaction_withdraw()
    assert any("Get-Process -Name barechat" in x for x in sc.guest.scripts)
    assert not [f for f in os.listdir(sc.out) if f.startswith("crash-")]


def test_withdraw_positive_window_responds_and_shows_no_error(tmp_path,
                                                              monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, ocr_a="scen-1 hello from b")
    sc.e2ee_reaction_withdraw()


def test_withdraw_positive_chip_gone_on_both_sides(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, b_text="after restore from a")
    sc.e2ee_reaction_withdraw()
    assert U.reaction_chips(U.parse_tree(sc.uia.render())) == []


def test_withdraw_takes_the_chip_by_uia_with_every_frame_finder_raising(
        tmp_path, monkeypatch):
    # the chip is told by its AutomationId alone: the frame finders of the old
    # path are gone, and what is left of frame work must not be asked
    assert not hasattr(S, "find_reaction_chip")
    assert not hasattr(S, "reaction_chip_height")
    sc = _wscenario(tmp_path, monkeypatch)
    sc.e2ee_reaction_withdraw()
    assert sc.clicks == [WCHIP_CENTRE]


def test_withdraw_view_judges_b_by_its_chip_node(tmp_path, monkeypatch):
    """A chip node in B's tree fails the view, its absence passes it (both
    directions); the word 'reaction' in a message is not a chip."""
    sc = _wscenario(tmp_path, monkeypatch)
    _chat_tree(sc.uia, chip=False)
    sc.b_at.add("scen 1 reaction", "text")
    assert sc.withdraw_view_problems("t") == []
    sc.b_at.add(CHIP_LABEL, "push button", (300, 400, 60, 24))
    assert sc.withdraw_view_problems("t") == ["(c) reaction chip on B t"]


def test_withdraw_view_fails_on_a_chip_on_a(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    _chat_tree(sc.uia, chip=True)
    assert sc.withdraw_view_problems("t") == ["(c) reaction chip on A t"]
    _chat_tree(sc.uia, chip=False)
    assert sc.withdraw_view_problems("t") == []


def test_withdraw_view_cannot_judge_a_chip_in_a_tree_without_the_chat(
        tmp_path, monkeypatch):
    # an empty or foreign tree must never read as "the chip is gone"
    sc = _wscenario(tmp_path, monkeypatch)
    sc.uia.clear()
    out = sc.withdraw_view_problems("t")
    assert len(out) == 2 and "UIA missed: the chat composer is not in the " \
        "tree" in out[0] and "A t could not be judged" in out[1]


def test_withdraw_closes_an_open_toolbar_only_while_it_is_open(tmp_path,
                                                                 monkeypatch):
    for opened, keys in ((True, [("key", "Escape")]), (False, [])):
        sc = _wscenario(tmp_path, monkeypatch)
        seen = []
        sc.gi = lambda *a: seen.append(a)
        if opened:   # the hover bar's emoji button is in the tree
            sc.uia.add("", "React with 👍", (240, 240, 260, 260))
        sc.e2ee_reaction_withdraw()
        assert seen == keys


def test_withdraw_fails_on_the_deleted_message_text(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, ocr_a="сообщение удалено")
    with pytest.raises(S.StepFail,
                       match=r"deleted-message bubble on A after withdraw"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_rechecks_the_same_facts_after_a_restart(tmp_path,
                                                           monkeypatch):
    """Blocker: the app has to be seen again after a restart: the chip and
    the deleted-message text are judged a second time."""
    sc = _wscenario(tmp_path, monkeypatch)
    calls = []

    def restart():
        calls.append("restart")
        sc.uia.add("", "сообщение удалено", (500, 300, 900, 330))
    sc.restart = restart
    sc.open_room = lambda: calls.append("open")
    with pytest.raises(S.StepFail,
                       match=r"deleted-message bubble on A after restart"):
        sc.e2ee_reaction_withdraw()
    assert calls == ["restart", "open"]


def test_withdraw_rechecks_the_chip_by_uia_after_a_restart(tmp_path,
                                                            monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    sc.restart = lambda: _chat_tree(sc.uia, chip=True)   # it came back
    with pytest.raises(S.StepFail,
                       match=r"reaction chip on A after restart"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_fails_and_saves_evidence_when_the_process_is_dead(
        tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, guest=WGuest(dies_on_click=True))
    sc.guest.dies_on_click = False
    orig = sc.click

    def click(pt, right=False):
        orig(pt)
        sc.guest.alive = False
    sc.click = click
    with pytest.raises(S.StepFail, match=r"\(a\).*gone after the withdrawal.*crash-evidence"):
        sc.e2ee_reaction_withdraw()
    text = open(os.path.join(sc.out, f"crash-evidence-{sc.run}.txt")).read()
    assert "Faulting application barechat.exe" in text
    # read-only on the guest: nothing but queries was sent
    for script in sc.guest.scripts:
        assert not any(w in script for w in ("Remove-", "Stop-", "Set-",
                                             "Out-File", "New-Item"))


def test_withdraw_fails_when_the_chip_is_still_on_a(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, chip_after=True)
    with pytest.raises(S.StepFail, match=r"\(c\).*still shown on A"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_fails_when_the_chip_cannot_be_judged_on_a(tmp_path,
                                                            monkeypatch):
    # the chip goes, and so does the chat: the tree no longer proves "gone"
    sc = _wscenario(tmp_path, monkeypatch)
    sc.click = lambda pt, right=False: (sc.clicks.append(pt),
                                        sc.uia.clear())
    with pytest.raises(S.StepFail, match=r"\(c\).*could not be judged"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_fails_when_the_chip_is_still_on_b(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, chip_b=True)
    with pytest.raises(S.StepFail, match=r"\(c\).*still shown on B"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_fails_when_the_window_does_not_respond(tmp_path,
                                                         monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, guest=WGuest(responding=False))
    with pytest.raises(S.StepFail, match=r"\(b\)"):
        sc.e2ee_reaction_withdraw()


def _wdraw(path, boxes, size=None):
    """Blue blocks drawn over a frame; size: a frame of another size."""
    from PIL import Image, ImageDraw
    img = Image.open(path).convert("RGB")
    if size:
        img = img.crop((0, 0) + size)
    d = ImageDraw.Draw(img)
    for box in boxes:
        d.rectangle(box, fill=(23, 96, 165))
    img.save(path)
    return path


def _w_no_chip(uia):
    _chat_tree(uia, chip=False)


def _w_two_chips(uia):
    _chat_tree(uia)
    uia.add(CHIP_ID, "❤ 1", (258, 220, 299, 246))


def _w_chip_off_screen(uia):
    _chat_tree(uia, chip=False)
    uia.add(CHIP_ID, "👍 1", WCHIP_BOX, off=True)


def _w_empty_tree(uia):
    uia.clear()


def _w_other_id(uia):
    _chat_tree(uia, chip=False)
    uia.add("chat.other", "👍 1", WCHIP_BOX)


@pytest.mark.parametrize("make", [_w_no_chip, _w_two_chips,
                                  _w_chip_off_screen, _w_empty_tree,
                                  _w_other_id])
def test_withdraw_without_certainty_never_clicks(tmp_path, monkeypatch, make):
    sc = _wscenario(tmp_path, monkeypatch)
    make(sc.uia)
    with pytest.raises(S.StepFail,
                       match=r"reaction chip to take back: UIA missed: "
                             r"chat.reaction-chip:\d hits \[UIA read: "):
        sc.e2ee_reaction_withdraw()
    assert sc.clicks == []


@pytest.mark.parametrize("dx,dy", [(0, 0), (20, 0), (-20, 0), (0, 20),
                                   (0, -20), (20, -20), (-20, 13)])
def test_withdraw_clicks_the_chip_where_it_is_not_where_it_was(
        tmp_path, monkeypatch, dx, dy):
    sc = _wscenario(tmp_path, monkeypatch)
    box = (WCHIP_BOX[0] + dx, WCHIP_BOX[1] + dy,
           WCHIP_BOX[2] + dx, WCHIP_BOX[3] + dy)
    _chat_tree(sc.uia, box=box)
    sc.click = lambda pt, right=False: (sc.clicks.append(pt),
                                        _drop_chips(sc.uia))
    sc.e2ee_reaction_withdraw()
    assert sc.clicks == [(round((box[0] + box[2]) / 2),
                          round((box[1] + box[3]) / 2))]


@pytest.mark.parametrize("dx,dy", [(20, 0), (-20, 0), (0, 20), (0, -20)])
def test_reaction_right_click_lands_on_the_shifted_bubble(tmp_path,
                                                          monkeypatch, dx, dy):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")])
    # the bubble moved: UIA reports it at the shifted box, the click follows
    peer = [n for n in sc.uia.nodes if n["name"] == S.REACT_PEER_TEXT][0]
    peer["box"] = (347 + dx, 315 + dy, 357 + dx, 325 + dy)
    sc.e2ee_reaction()
    assert sc.calls[0] == ("click", "--right", 352 + dx, 320 + dy)


def test_withdraw_step_runs_after_a_failed_reaction_step():
    seen = []

    def boom():
        raise S.StepFail("reaction defect")
    steps = [("e2ee_reaction", boom),
             ("e2ee_reaction_withdraw", lambda: seen.append("w")),
             ("later", lambda: seen.append("later"))]
    ok, done, failed, reason = S.run_steps(steps)
    assert (ok, failed, reason, seen) == (False, "e2ee_reaction",
                                          "reaction defect", ["w", "later"])


def test_withdraw_step_is_its_own_row_after_the_reaction_step():
    assert S.STEPS[-2:] == ("e2ee_reaction", "e2ee_reaction_withdraw")


def test_tool_failure_keeps_whole_diagnosis_in_log_and_last_line_in_fail(tmp_path):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    fake = tmp_path / "fake_tool.py"
    fake.write_text(
        "print('diagnosis: Состояние: Готово')\n"
        "print('diagnosis: Остановить, если выполняется: Отключено')\n"
        "print('FAIL guest_launch: never ran state=Ready last_result=0x41303')\n"
        "raise SystemExit(1)\n", encoding="utf-8")
    S_HERE = S.HERE
    S.HERE = str(tmp_path)
    try:
        with pytest.raises(S.StepFail) as e:
            sc.tool("fake_tool.py", "--x")
    finally:
        S.HERE = S_HERE
    assert str(e.value) == ("fake_tool.py: FAIL guest_launch: never ran "
                            "state=Ready last_result=0x41303")
    log = open(sc.log, encoding="utf-8").read()
    assert "Состояние: Готово" in log
    assert "Остановить, если выполняется: Отключено" in log


def test_tool_environment_verdict_becomes_env_reason(tmp_path):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    fake = tmp_path / "fake_tool.py"
    fake.write_text(
        "print('FAIL guest_launch: ENVIRONMENT: guest session locked at "
        "capture (LogonUI in session 1); the app was not judged')\n"
        "raise SystemExit(1)\n", encoding="utf-8")
    S_HERE = S.HERE
    S.HERE = str(tmp_path)
    try:
        with pytest.raises(S.StepFail) as e:
            sc.tool("fake_tool.py", "--x")
    finally:
        S.HERE = S_HERE
    assert str(e.value) == ("env: guest session locked at capture (LogonUI "
                            "in session 1); the app was not judged")


def test_reset_app_is_before_login_and_keep_awake_before_all():
    assert S.STEPS[0] == "keep_awake"
    assert S.STEPS.index("reset_app") < S.STEPS.index("login")
    assert S.BLOCKS[0] == ("signin", ("keep_awake", "reset_app",
                                      "stand_reach", "login"))
    assert callable(S.Scenario.reset_app)


FAKE_SECRET = "fake-secret-zz9"
FORM_OK = "barechat bc_win_wa123456 Пароль"   # real frame: label, no hint


PROBE_OK = ("bc_win_wa123456", "")
PROBE_IN_USER = ("bc_win_wa123456x", "")   # the click missed
TOOLTIP = "Ваш пароль отправляется только на ваш домашний сервер".lower()


HS = "http://" + ".".join(["10", "0", "0", "7"]) + ":8448"


def _login_ocr_boom(*a, **k):
    raise AssertionError("OCR read of an app field")


def _secret_sent(calls):
    return [c for c in calls if c[1] == FAKE_SECRET]


def _enter_pressed(calls):
    return ("key", "Enter") in [c[0] for c in calls]


def _login_clicks(calls):
    return [tuple(int(v) for v in c[0][1:]) for c in calls
            if c[0][0] == "click"]


def test_a_login_happy_path_types_the_secret_once_after_the_checks(
        tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, ("barechat http://x", "chat"))
    sc.login()
    sent = _secret_sent(calls)
    assert len(sent) == 1 and sent[0][0] == ("type", "--stdin")
    assert _enter_pressed(calls)
    order = [c[0] for c in calls]
    assert order.index(("type", HS)) < order.index(("type", "bc_win_wa123456")) \
        < order.index(("type", "--stdin")) < order.index(("key", "Enter"))
    # the values the app reports are what the step judged, no frame read
    assert sc.fu.at_enter[0]["value"] == HS
    assert sc.fu.at_enter[1]["value"] == "bc_win_wa123456"
    assert "password length in field: 15, expected 15" in sc.notes
    assert FAKE_SECRET not in " ".join(sc.notes)


def test_a_login_fields_are_clicked_at_their_uia_centres(tmp_path,
                                                         monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, ("barechat http://x", "chat"))
    sc.login()
    clicks = _login_clicks(calls)
    assert (895, 208) in clicks      # server (700,180,1090,235)
    assert (895, 323) in clicks      # user
    assert (895, 386) in clicks      # password


def test_a_login_never_sends_a_tab_key(tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, ("barechat http://x", "chat"))
    sc.login()
    assert not [c for c in calls if c[0][:1] == ("key",) and "Tab" in c[0]]


@pytest.mark.parametrize("start", ["https://matrix-client.matrix.org", "",
                                   "домашний сервер"])
def test_a_homeserver_not_in_its_field_fails_before_the_username(
        tmp_path, monkeypatch, start):
    sc, calls = _a_login(tmp_path, monkeypatch)
    sc.fu.nodes[0]["value"] = start
    sc.fu.drop_typing = 1           # the server typing is lost
    with pytest.raises(S.StepFail, match="homeserver not in field"):
        sc.login()
    assert _secret_sent(calls) == []
    # the typed server text is read back at once (replace_field_text): the form stops there,
    # the username is never typed
    assert ("type", "bc_win_wa123456") not in [c[0] for c in calls]
    assert not _enter_pressed(calls)


def test_a_username_not_in_its_field_never_sends_the_secret(tmp_path,
                                                            monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch)
    typed = []
    real = sc.fu.gi

    def gi(*a, stdin=None):
        if a[0] == "type" and a[1] == "bc_win_wa123456":
            typed.append(1)
            return "OK"             # the user typing is lost
        return real(*a, stdin=stdin)
    sc.gi = gi
    with pytest.raises(S.StepFail, match="username not in field"):
        sc.login()
    assert typed and _secret_sent(calls) == []


def test_a_password_field_that_never_takes_focus_never_gets_the_secret(
        tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch)
    real = sc.fu.gi
    pw = (895, 386)

    def gi(*a, stdin=None):
        if a[0] == "click" and (int(a[1]), int(a[2])) == pw:
            return "OK"             # the click misses
        return real(*a, stdin=stdin)
    sc.gi = gi
    with pytest.raises(S.StepFail, match="password field did not take focus"):
        sc.login()
    assert _secret_sent(calls) == []


def _login_past_password(sc):
    """Run A's login; a failure AFTER the password step (the fake sign-in)
    is not what these tests judge, so it is swallowed and returned."""
    try:
        sc.login()
    except S.StepFail as e:  # noqa: PERF203
        assert "password not in field" not in str(e)
        return e
    return None


def test_a_password_with_no_length_in_the_tree_goes_on_to_the_sign_in(
        tmp_path, monkeypatch):
    # the app hides the password from semantics (hideValueFromSemantics):
    # UIA gives no length, so the length is logged as unknown and the sign-in
    # result is the verdict; Enter is pressed and the secret is never logged
    sc, calls = _a_login(tmp_path, monkeypatch)
    real = sc.fu.gi

    def gi(*a, stdin=None):
        out = real(*a, stdin=stdin)
        for n in sc.fu.nodes:
            if a[:2] == ("type", "--stdin") and n["secret"] is not None:
                n["secret"] = None      # the node reports no length at all
        return out
    sc.gi = gi
    e = _login_past_password(sc)
    assert _enter_pressed(calls)
    assert any("password length in field: unknown" in x for x in sc.notes)
    assert FAKE_SECRET not in str(e) + " ".join(sc.notes)


def test_a_password_with_a_wrong_length_fails_before_enter(
        tmp_path, monkeypatch):
    # when UIA does give a length, a wrong one still stops before Enter
    sc, calls = _a_login(tmp_path, monkeypatch)
    real = sc.fu.gi

    def gi(*a, stdin=None):
        out = real(*a, stdin=stdin)
        for n in sc.fu.nodes:
            if a[:2] == ("type", "--stdin") and n["secret"] is not None:
                n["secret"] = 3
        return out
    sc.gi = gi
    with pytest.raises(S.StepFail, match="password not in field: 3 characters"):
        sc.login()
    assert not _enter_pressed(calls)


def test_a_password_node_missing_fails_through_uia_with_the_counts(
        tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, pw_id=False)
    with pytest.raises(S.StepFail, match=r"password field.*UIA missed: .*"
                                         r"\[UIA read: windows="):
        sc.login()
    assert _secret_sent(calls) == []


def _warm_login(tmp_path, monkeypatch, ps_answer):
    sc, calls = _a_login(tmp_path, monkeypatch)
    os.makedirs(sc.out, exist_ok=True)
    with open(os.path.join(sc.out, "preflight.txt"), "w",
              encoding="utf-8") as fh:
        fh.write("2026-01-01T00:00:00Z S1=console 200 0.010 0.012\n")
    order, commands = [], []
    real = sc.fu.gi

    def gi(*a, stdin=None):
        order.append(("gi",) + a)
        return real(*a, stdin=stdin)
    sc.gi = gi

    def ps(script):
        order.append(("ps", script))
        commands.append(script)
        if isinstance(ps_answer, Exception):
            raise ps_answer
        return ps_answer
    sc.ps = ps
    reached = []
    sc.await_signin = lambda *a, **k: reached.append(True)
    return sc, order, commands, reached


def test_warmup_runs_after_password_typed_and_before_enter(
        tmp_path, monkeypatch):
    sc, order, commands, reached = _warm_login(
        tmp_path, monkeypatch, (0, "200 0.002 0.004"))
    sc.login()
    typed = order.index(("gi", "type", "--stdin"))
    warm = [i for i, c in enumerate(order) if c[0] == "ps"][0]
    enter = order.index(("gi", "key", "Enter"))
    assert typed < warm < enter
    assert reached == [True]


@pytest.mark.parametrize("answer", [RuntimeError("guest agent down"),
                                    (0, "000 0.000 10.001")])
def test_warmup_failure_never_fails_login(tmp_path, monkeypatch, answer):
    sc, order, commands, reached = _warm_login(tmp_path, monkeypatch, answer)
    sc.login()
    assert ("gi", "key", "Enter") in order and reached == [True]
    assert len(commands) == 1   # no retry
    lines = open(os.path.join(sc.out, "preflight.txt"),
                 encoding="utf-8").read().splitlines()
    assert lines[0].endswith("S1=console 200 0.010 0.012")
    assert len(lines) == 2 and "warm-up before sign-in: " in lines[1]
    assert FAKE_SECRET not in lines[1] and sc.user(sc.ua) not in lines[1]


def test_warmup_command_targets_versions_url_with_short_timeout(
        tmp_path, monkeypatch):
    sc, order, commands, reached = _warm_login(
        tmp_path, monkeypatch, (0, "200 0.002 0.004"))
    sc.login()
    cmd = commands[0]
    assert cmd.startswith("curl.exe ")
    assert HS + "/_matrix/client/versions" in cmd and "--max-time 10" in cmd
    assert FAKE_SECRET not in cmd and sc.user(sc.ua) not in cmd


def test_a_login_never_sends_a_tab_key(tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    try:
        sc.login()
    except S.StepFail:
        pass   # the form never goes away in this fake; only the keys matter
    assert not [c for c in calls if c[0][:1] == ("key",) and "Tab" in c[0]]


FORM = (True, "вход http://h:8448 войти")
PROGRESS = (True, "вход подтверждено: http://h:8448/ войти")
LIST = (False, "scen-1 chat list")


def _await(tmp_path, monkeypatch, frames):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    notes = []
    sc.say = notes.append
    seq = iter(frames)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, notes, lambda: next(seq, frames[-1])


def test_signin_state_is_judged_from_the_tree_text_alone():
    assert S.signin_state(False, "неверный пароль") == ("gone", "")
    assert S.signin_state(True, "вход войти") == ("form", "")
    assert S.signin_state(True, "вход подтверждено: http://h войти") == (
        "progress", "")
    state, why = S.signin_state(True, "вход bc_win_wa123456 неверный пароль")
    assert state == "error" and "<login>" in why and "неверн" in why


def test_signin_in_progress_is_waited_out_and_its_duration_noted(
        tmp_path, monkeypatch):
    sc, notes, grab = _await(tmp_path, monkeypatch,
                             [PROGRESS, PROGRESS, PROGRESS, LIST])
    sc.await_signin(grab)
    assert notes == [f"sign-in took about {4 * S.LOGIN_POLL}s"]


def test_signin_timeout_while_in_progress_says_so(tmp_path, monkeypatch):
    sc, notes, grab = _await(tmp_path, monkeypatch, [PROGRESS])
    with pytest.raises(S.StepFail, match=r"sign-in still in progress after "
                                         rf"{S.LOGIN_WAIT}s"):
        sc.await_signin(grab)


def test_signin_timeout_with_a_plain_form_says_so(tmp_path, monkeypatch):
    sc, notes, grab = _await(tmp_path, monkeypatch, [FORM])
    with pytest.raises(S.StepFail, match=r"sign-in form still on screen after "
                                         rf"{S.LOGIN_WAIT}s, password length "
                                         "unknown"):
        sc.await_signin(grab, masks=lambda: None)
    with pytest.raises(S.StepFail, match="password still filled .15 char"):
        sc.await_signin(grab, masks=lambda: 15)


def test_signin_error_fails_at_once_with_the_login_masked(
        tmp_path, monkeypatch):
    err = (True, "вход http://h:8448 bc_win_wa123456 неверный пароль")
    sc, notes, grab = _await(tmp_path, monkeypatch, [PROGRESS, err, LIST])
    with pytest.raises(S.StepFail, match="sign-in refused: .*неверный") as exc:
        sc.await_signin(grab)
    assert "wa123456" not in str(exc.value)
    assert "<login>" in str(exc.value)


def test_signin_without_the_chat_list_is_not_an_ok(tmp_path, monkeypatch):
    # 07.12: the tree read missed the form while the app stayed on it; the
    # step said OK and chat_list failed instead. No list -> no OK.
    sc, notes, grab = _await(tmp_path, monkeypatch, [(False, "вход", False)])
    with pytest.raises(S.StepFail, match=r"sign-in not confirmed after "
                                         rf"{S.LOGIN_WAIT}s: the chat list "
                                         "never showed"):
        sc.await_signin(grab)
    assert not any(n.startswith("sign-in took") for n in notes)


def test_signin_waits_for_the_chat_list_after_the_form_goes(
        tmp_path, monkeypatch):
    blank = (False, "", False)
    sc, notes, grab = _await(tmp_path, monkeypatch,
                             [PROGRESS, blank, blank, LIST + (True,)])
    sc.await_signin(grab)
    assert notes == [f"sign-in took about {4 * S.LOGIN_POLL}s"]


def test_signin_error_over_a_hidden_form_fails_at_once(tmp_path, monkeypatch):
    err = (False, "не удалось подключиться к серверу", False)
    sc, notes, grab = _await(tmp_path, monkeypatch, [err, LIST + (True,)])
    with pytest.raises(S.StepFail, match="sign-in refused: .*не удалось"):
        sc.await_signin(grab)


def _uia(id="", name=""):
    return {"id": id, "type": "ControlType.Button", "name": name,
            "box": (10, 10, 110, 50), "offscreen": False, "value": "",
            "focus": False}


def test_a_signin_view_reports_form_and_chat_list_from_the_tree(
        tmp_path, monkeypatch):
    import uia_reader as U
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o")})
    sc.frame_a = lambda name: name
    reads = iter([
        [_uia(U.login_ids()["server"], "Сервер")],
        [_uia(U.semantics_id("chatlist", "popup-room-options"), "Ещё")],
        [],
    ])
    sc.uia_nodes = lambda step: next(reads)
    form, _, listed = sc.a_signin_view()
    assert form and not listed
    form, _, listed = sc.a_signin_view()
    assert not form and listed
    assert sc.a_signin_view() == (True, "", False)


def _a_screens(tmp_path, monkeypatch, texts):
    """Side A whose consecutive room-list reads (UIA) show texts as the
    rows (the last one repeats); a text equal to the room is its row."""
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.room, sc.ua, sc.ub = "scen-123456", "wa123456", "wb123456"
    notes, shots = [], []
    sc.say = notes.append
    sc.click = lambda *a, **k: None
    sc.type_a = lambda t: None
    sc.server_domain = lambda: "stand.example"
    sc.open_room = lambda: None
    sc.click_menu_item = lambda label: None
    sc.fill_group_dialog = lambda: None
    sc.frame_a = lambda name: shots.append(name) or name
    fu = FakeUia()
    fu.add("", "Create", (600, 500, 680, 530))
    sc.uia = fu.attach(sc)
    state = {"i": 0}

    def room_listed():
        t = texts[min(state["i"], len(texts) - 1)]
        state["i"] += 1
        return t == sc.room
    sc.room_listed = room_listed
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, notes, shots


def test_chat_list_waits_for_the_room_that_shows_up_late(tmp_path, monkeypatch):
    # real run: first frame lists only older rooms, a later one has the new
    sc, notes, shots = _a_screens(tmp_path, monkeypatch,
                                  ["older room", "older room", "scen-123456"])
    sc.chat_list()
    assert len(shots) == 3 + 2   # plus the two record frames 03a, 03b
    assert [n for n in notes if "shown after" in n] == [
        f"room shown after {2 * S.STEP_POLL}s"]


def test_chat_list_without_the_room_fails_with_the_waited_time(
        tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["older room"])
    with pytest.raises(S.StepFail, match=rf"the new room is not in the chat "
                                         rf"list after {S.STEP_WAIT}s"):
        sc.chat_list()


def _server_a(sc, rooms, calls, raise_on=None):
    sc.secret = lambda suffix: "pw"
    sc.user = lambda suffix: "u"

    def api(method, path, tok=None, body=None):
        calls.append((method, path))
        if raise_on and path == raise_on:
            raise OSError("down")
        if path == "/login":
            return {"access_token": "t"}
        if path == "/joined_rooms":
            return {"joined_rooms": list(rooms)}
        if path.endswith("/state"):
            return [{"type": "m.room.name", "content": {"name": rooms[
                __import__("urllib.parse").parse.unquote(path.split("/")[2])]}}]
        return {}
    sc.api = api


def test_chat_list_failure_says_room_exists_on_server(tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["older room"])
    calls = []
    _server_a(sc, {"!r:x": "scen-123456"}, calls)
    with pytest.raises(S.StepFail, match="exists on the server"):
        sc.chat_list()
    assert ("POST", "/logout") in calls


def test_chat_list_failure_says_room_was_not_created(tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["older room"])
    calls = []
    _server_a(sc, {"!r:x": "other"}, calls)
    with pytest.raises(S.StepFail, match="was not created"):
        sc.chat_list()
    assert ("POST", "/logout") in calls


def test_chat_list_failure_keeps_message_when_server_check_raises(
        tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["older room"])
    calls = []
    _server_a(sc, {}, calls, raise_on="/joined_rooms")
    with pytest.raises(S.StepFail, match=rf"the new room is not in the chat "
                       rf"list after {S.STEP_WAIT}s.*server check failed: "
                       "OSError"):
        sc.chat_list()
    assert ("POST", "/logout") in calls


def test_chat_list_takes_the_two_record_frames_in_order(tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["scen-123456"])
    sc.chat_list()
    assert shots[:3] == ["03a-group-dialog", "03b-after-create",
                         "03-chat-list"]


def _restart_sc(tmp_path, monkeypatch, per_read):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["x"])
    fu = FakeUia()

    def fill(f):
        f.clear()
        per_read[min(max(len(shots) - 1, 0), len(per_read) - 1)](f)
    fu.on_read = fill
    sc.uia = fu.attach(sc)
    sc.start_app = lambda: None
    sc.gi = lambda *a, **k: None
    sc.room_listed = S.Scenario.room_listed.__get__(sc)
    return sc, shots


def _row(f, name="scen-123456"):
    f.add(U.semantics_id("chatlist", "room-row"), name, (10, 200, 300, 240))


def test_restart_waits_for_the_room_and_fails_at_once_on_the_form(
        tmp_path, monkeypatch):
    sc, shots = _restart_sc(tmp_path, monkeypatch,
                            [lambda f: None, _row])
    sc.restart()
    assert len(shots) == 2
    sc2, s2 = _restart_sc(tmp_path, monkeypatch, [
        lambda f: f.edit(U.login_ids()["server"], "Homeserver", (1, 1, 9, 9),
                         value="https://example.org")])
    with pytest.raises(S.StepFail, match="sign-in form after the restart"):
        sc2.restart()
    assert len(s2) == 1


def test_history_after_restart_names_what_is_still_missing(
        tmp_path, monkeypatch):
    sc, shots = _restart_sc(tmp_path, monkeypatch, [
        lambda f: f.add("", "hello from b", (10, 300, 200, 330))])
    with pytest.raises(S.StepFail, match="history after the restart lacks: "
                                         "hello from a"):
        sc.restart_history()


def test_homeserver_host_is_compared_without_scheme_port_or_spaces():
    assert S.homeserver_host("https://Stand.Example:8448/") == "stand.example"
    assert S.host_in_text("10.0.0.7", "http://10.0.0.7:8448")
    assert S.host_in_text("10.0.0.7", "10. 0.0.7")
    assert not S.host_in_text("10.0.0.7", "10.0.0.8")


@pytest.mark.parametrize("banner", [
    "Домашний сервер https://example.org Что-то пошло не так. "
    "Проверьте адрес и попробуйте снова.",
    "Домашний сервер http://10.0.0.7:8448 вход проверьте адрес"])
def test_signin_banner_about_a_wrong_address_is_an_error_at_once(banner):
    state, detail = S.signin_state("bc_win_wa123456", banner)
    assert state == "error"
    assert "адрес" in detail.lower() or "пошло" in detail.lower()


def _menu_tsv(*words):
    head = "level\tpage\tblock\tpar\tline\tword\tleft\ttop\twidth\theight\tconf\ttext"
    rows = [f"5\t1\t{b}\t1\t{ln}\t1\t{x}\t{y}\t{w}\t{h}\t90\t{t}"
            for t, b, ln, x, y, w, h in words]
    return "\n".join([head] + rows)


# the «Принять» word of the invite frame (scale 2 boxes) and its screen centre;
# an agent row above it, as in run 20261204T152623Z
INVITE_TSV = _menu_tsv(("ИИ-агент", 1, 1, 100, 400, 120, 20),
                       ("Принять", 2, 1, 304, 580, 100, 20))
INVITE_ACCEPT = (177, 295)


def _menu_scenario(tmp_path, monkeypatch, kind_names, close_after=1):
    """A with an open overflow menu in a FakeUia tree: kind_names is
    [(name, box)]; the item node vanishes after close_after clicks on it
    (the menu closed), or stays when close_after is None. Returns
    (sc, clicks)."""
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    fu = FakeUia()
    fu.add("", "Chats", (0, 0, 50, 20))   # the app's other nodes stay
    for name, box in kind_names:
        fu.add("", name, box)
    sc.uia = fu.attach(sc)
    clicks = []
    real = fu.gi

    def gi(*a, **k):
        if a[0] == "click":
            pt = (int(a[1]), int(a[2]))
            clicks.append(pt)
            hit = [n for n in fu.nodes if n["box"][0] <= pt[0] <= n["box"][2]
                   and n["box"][1] <= pt[1] <= n["box"][3]]
            if hit and close_after is not None and \
                    sum(1 for c in clicks if c == pt) >= close_after:
                fu.nodes[:] = [n for n in fu.nodes if n not in hit]
        return real(*a, **k)
    sc.gi = gi
    sc.frame_a = lambda name: name
    return sc, clicks


_SETTINGS_BOX = (1050, 440, 1250, 480)    # centre (1150, 460)


def test_menu_item_with_an_empty_tree_fails_not_closed(tmp_path, monkeypatch):
    sc, clicks = _menu_scenario(tmp_path, monkeypatch,
                                [("Settings", _SETTINGS_BOX)],
                                close_after=None)
    real = sc.gi
    sc.gi = lambda *a, **k: (real(*a, **k), sc.uia.nodes.clear())[0]
    with pytest.raises(S.StepFail, match="UIA missed"):
        sc.click_menu_item("settings")


_REPLY_ARROW = (403, 295, 419, 311)    # centre (411, 303)
_PEER = (358, 327)


def _reply_scenario(tmp_path, monkeypatch, peer, after, header=None,
                    bar="hover"):
    """A with the chat in a FakeUia tree: the peer's bubble text at `peer`,
    the room name in the header; a right click shows the hover bar (bar=
    "hover": the Reply arrow above the point, "menu": only the message menu
    with Permalink, then the bar once Escape was pressed, "none": nothing)."""
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    fu = FakeUia()
    fu.add("", header or sc.room, (100, 40, 300, 70))
    fu.add(MESSAGE_LIST_ID, "", (0, 90, 1000, 700), type="Group")
    if peer:
        fu.add("", "hello from B", (peer[0] - 5, peer[1] - 5,
                                    peer[0] + 5, peer[1] + 5))
    sc.uia = fu.attach(sc)
    clicks, typed, keys = [], [], []
    state = {"bar": bar}

    def click(p, right=False):
        clicks.append((p, right))
        if right and state["bar"] == "hover":
            fu.add("", "Reply", _REPLY_ARROW)
        elif right and state["bar"] in ("menu", "menu2"):
            fu.add("", "Permalink", (500, 300, 600, 330))

    def gi(*a, **k):
        if a[0] == "key":
            keys.append(a[1])
            if a[1] == "Escape" and state["bar"] == "menu":
                fu.nodes[:] = [n for n in fu.nodes
                               if n["name"] != "Permalink"]
                fu.add("", "Reply", _REPLY_ARROW)
        return "OK"
    sc.click, sc.gi = click, gi
    sc.type_a = typed.append
    sc.type_composer = lambda text, **k: typed.append(text)
    sc.frame_a = lambda name: name
    sc.server_domain = lambda: "srv"
    calls = []

    def msgs():
        calls.append(1)
        return [{"event_id": "old", "sender": "@x:srv"}] if len(calls) == 1 \
            else [{"event_id": "old", "sender": "@x:srv"}] + after
    sc.b_messages = msgs
    sc.keys, sc.typed = keys, typed
    return sc, clicks


def _scenario_user(tmp_path, monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    return sc.user(sc.ua)


def _mine_events(tmp_path, monkeypatch):
    return [{"event_id": "n", "type": "m.room.encrypted",
             "sender": f"@{_scenario_user(tmp_path, monkeypatch)}:srv"}]


def test_reply_right_clicks_the_uia_bubble_then_the_uia_arrow(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, _PEER,
                                 _mine_events(tmp_path, monkeypatch))
    sc.reply()
    assert clicks[0] == (_PEER, True)
    assert clicks[1][0] == (411, 303)
    assert sc.typed == ["reply from A"]


def test_reply_without_an_arrow_fails_and_clicks_nothing_more(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, _PEER, [], bar="none")
    with pytest.raises(S.StepFail, match="no reply arrow in the toolbar.*"
                       "UIA missed: hover reply:0 hits"):
        sc.reply()
    assert clicks == [(_PEER, True)]


def test_reply_menu_race_open_menu_gets_one_escape_then_the_arrow(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, _PEER,
                                 _mine_events(tmp_path, monkeypatch), bar="menu")
    sc.reply()
    assert sc.keys.count("Escape") == 1
    assert clicks[1][0] == (411, 303)


def test_reply_menu_race_no_menu_and_no_arrow_fails_without_escape(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, _PEER, [], bar="none")
    with pytest.raises(S.StepFail) as e:
        sc.reply()
    assert "no reply arrow in the toolbar after the right click" in str(e.value)
    assert "Escape did not" not in str(e.value)
    assert sc.keys == []


def test_reply_menu_race_menu_twice_fails_with_the_menu_wording(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, _PEER, [],
                                 bar="menu2")
    with pytest.raises(S.StepFail, match="message menu opened instead and "
                                         "Escape did not bring the hover bar"):
        sc.reply()
    assert sc.keys.count("Escape") == 1


def test_reply_fails_when_a_left_the_room_and_types_nothing(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, _PEER, [],
                                 header="prevxA 123")
    with pytest.raises(S.StepFail, match="A left the scenario room.*prevxA"):
        sc.reply()
    assert sc.typed == []


def test_reply_finds_the_bubble_through_uia_with_every_frame_finder_raising(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, None, [])
    sc.uia.add("", "hello from B", (318, 415, 404, 435))
    sc.uia.add("", "other", (0, 0, 9, 9))
    with pytest.raises(S.StepFail, match="did not arrive"):
        sc.reply()
    assert clicks[0] == ((361, 425), True)


def test_reply_uia_miss_fails_and_clicks_nothing(tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, None, [])
    sc.uia.add("", "hello from B", (1, 1, 9, 9), off=True)
    with pytest.raises(S.StepFail, match="reply: UIA missed: hello from B:0"):
        sc.reply()
    assert clicks == []


def test_reply_not_in_the_room_fails_when_no_event_of_a_arrived(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, _PEER, [])
    with pytest.raises(S.StepFail, match="did not arrive in the scenario room"):
        sc.reply()
























def _scenario_user(tmp_path, monkeypatch):
    return _scenario(tmp_path, FakeGuest(), monkeypatch).user(
        _scenario(tmp_path, FakeGuest(), monkeypatch).ua)


def _uia_line(name, box, off=0):
    x0, y0, x1, y1 = box
    return (f"UIA1\t\tText\t{x0}\t{y0}\t{x1 - x0}\t{y1 - y0}\t{off}\t{name}\n")






def test_reaction_finds_the_bubble_through_uia_not_the_frame(
        tmp_path, monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")])
    peer = [n for n in sc.uia.nodes if n["name"] == S.REACT_PEER_TEXT][0]
    peer["box"] = (318, 415, 404, 435)
    sc.uia.add("", "hello from B", (0, 0, 9, 9))       # a decoy elsewhere
    sc.e2ee_reaction()   # the frame finders of the bubble no longer exist
    assert sc.calls[0] == ("click", "--right", 361, 425)


def test_reaction_uia_miss_fails_and_clicks_nothing(tmp_path, monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")])
    for n in sc.uia.nodes:
        if n["name"] == S.REACT_PEER_TEXT:
            n["off"] = True
    with pytest.raises(S.StepFail, match="react: UIA missed"):
        sc.e2ee_reaction()
    assert sc.calls == []


def _aevent_scenario(tmp_path, monkeypatch, after):
    """An A step run where the room data (not a frame) decides."""
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    sc.click = lambda *a, **k: None
    sc.type_a = lambda t: None
    sc.gi = lambda *a, **k: None
    sc.frame_a = lambda name: name
    sc.server_domain = lambda: "srv"
    sc.await_text_a = lambda *a, **k: None
    sc.type_composer = lambda *a, **k: None
    calls = []

    def msgs():
        calls.append(1)
        old = [{"event_id": "old", "sender": "@x:srv"}]
        return old if len(calls) == 1 else old + after
    sc.b_messages = msgs
    sc.frame_b = lambda name: name
    sc.wait_text = lambda *a, **k: True
    return sc


def _mine(tmp_path, monkeypatch, eid="n"):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    return {"event_id": eid, "sender": f"@{sc.user(sc.ua)}:srv",
            "type": "m.room.encrypted"}


@pytest.mark.parametrize("step,msg", [
    ("send_ab", "A's message did not arrive"),
    ("edit", "A's edit did not arrive"),
    ("send_after_restore", "after the network came back did not arrive")])
def test_a_event_step_fails_without_a_new_room_event_despite_ocr(
        tmp_path, monkeypatch, step, msg):
    sc = _aevent_scenario(tmp_path, monkeypatch,
                          [{"event_id": "o", "sender": "@other:srv"}])
    with pytest.raises(S.StepFail, match=msg):
        getattr(sc, step)()


@pytest.mark.parametrize("step", ["send_ab", "edit", "send_after_restore"])
def test_a_event_step_passes_on_a_new_event_of_a(tmp_path, monkeypatch, step):
    sc = _aevent_scenario(tmp_path, monkeypatch,
                          [_mine(tmp_path, monkeypatch)])
    sc.wait_text = lambda *a, **k: False   # OCR does not decide
    getattr(sc, step)()


# ---- sign-in field locator and B reaction chip --
from PIL import Image, ImageDraw, ImageFont  # noqa: E402

# 29.11: путь к шрифту переопределяется WL_FONT_FILE. На федоре /usr только для
# чтения и DejaVu нет — без переопределения 20 кейсов падали OSError «cannot open
# resource», маскируя настоящий регресс (нашла приёмка 4597).
_DEJAVU = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
FONT_FILE = os.environ.get("WL_FONT_FILE") or _DEJAVU
needs_ocr = pytest.mark.skipif(
    shutil.which("tesseract") is None or not os.path.exists(FONT_FILE),
    reason="no tesseract or DejaVu font")
REAL_RUN = ("/var/lib/barechat-autobuild/master/windows/scn/"
            "20261122T220904Z-3694149")
needs_real = pytest.mark.skipif(not os.path.isdir(REAL_RUN),
                                reason="real run frames not on this host")


def _form(path, left, top, width=390, size=(1280, 720), gap=60, logo=False,
          banner=False, fields=3):
    """Synthetic sign-in form: labelled outlined fields stacked from `top`,
    label floating on the border (server) or resting inside (password)."""
    img = Image.new("RGB", size, (250, 250, 250))
    d = ImageDraw.Draw(img)
    small = ImageFont.truetype(FONT_FILE, 14)
    big = ImageFont.truetype(FONT_FILE, 18)
    if logo:
        d.rectangle((left + width // 2 - 15, top - 70, left + width // 2 + 15,
                     top - 40), outline=(30, 90, 160), width=3)
    y = top
    for i, (label, resting) in enumerate((("Домашний сервер", False),
                                          ("Имя пользователя", False),
                                          ("Пароль", True))[:fields]):
        d.rectangle((left, y, left + width, y + 47), outline=(110, 110, 110))
        if resting:
            d.text((left + 16, y + 12), label, fill=(80, 80, 80), font=big)
        else:
            d.rectangle((left + 12, y - 8, left + 12 + 8 * len(label) + 8,
                         y + 8), fill=(250, 250, 250))
            d.text((left + 16, y - 9), label, fill=(80, 80, 80), font=small)
            d.text((left + 16, y + 14), "http://10.0.0.7:8448",
                   fill=(30, 30, 30), font=big)
        y += 47 + gap if not (banner and i == 0) else 47 + gap + 40
        if banner and i == 0:
            d.text((left + 20, y - gap - 28), "Соединение не шифруется",
                   fill=(190, 30, 30), font=big)
    img.save(path)
    return str(path), (left, top, width)


TOOLTIP_RUN = ("/var/lib/barechat-autobuild/master/windows/scn/"
               "20261122T232302Z-1109031/01a-server-typed-022302.png")
needs_tooltip_run = pytest.mark.skipif(not os.path.exists(TOOLTIP_RUN),
                                       reason="real tooltip frame absent")


FOCUS_RUN = ("/var/lib/barechat-autobuild/master/windows/scn/"
             "20261123T000828Z-2121781")
needs_focus_run = pytest.mark.skipif(not os.path.isdir(FOCUS_RUN),
                                     reason="real run frames not on this host")


def _focus_frame(name):
    return os.path.join(FOCUS_RUN, name + "-030828.png")


def test_focus_check_fails_clearly_when_the_click_never_focuses(
        tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch)
    real = sc.fu.gi

    def gi(*a, stdin=None):
        if a[0] == "click" and 300 <= int(a[2]) <= 346:
            return "OK"             # clicks on the username field are lost
        return real(*a, stdin=stdin)
    sc.gi = gi
    with pytest.raises(S.StepFail, match="username field did not take focus"):
        sc.login()
    assert not _secret_sent(calls)
    assert [c[0][1] for c in calls if c[0][0] == "type"] == [
        HS.rstrip("/")]


def test_focus_check_retries_the_click_and_then_types(tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch)
    sc.fu.drop_clicks = 0
    real = sc.fu.gi
    lost = {"n": 1}

    def gi(*a, stdin=None):
        if a[0] == "click" and 300 <= int(a[2]) <= 346 and lost["n"] > 0:
            lost["n"] -= 1
            return "OK"             # the first username click is lost
        return real(*a, stdin=stdin)
    sc.gi = gi
    try:
        sc.login()
    except S.StepFail:
        pass
    user_clicks = [c for c in _login_clicks(calls) if 300 <= c[1] <= 346]
    assert lost["n"] == 0 and len(user_clicks) == 1   # one lost, one landed
    assert any(c[0][0] == "type" and c[0][1] == sc.user(sc.ua)
               for c in calls)


def test_pointer_leaves_the_form_before_the_server_typed_frame(
        tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch)
    order = []
    real = sc.fu.gi
    sc.gi = lambda *a, stdin=None: (order.append(a), real(*a, stdin=stdin))[1]
    base = sc.frame_a
    sc.frame_a = lambda name: order.append(("frame", name)) or base(name)
    try:
        sc.login()
    except S.StepFail:
        pass
    assert order.index(("click", *S.PARK_POINT)) < order.index(
        ("frame", "01a-server-typed"))


# -- B's own bubble --------------------------------------------------------
BLUE = (36, 95, 166)


def _heart(d, cx, cy, fill=(25, 25, 25)):
    d.ellipse((cx - 6, cy - 5, cx, cy + 1), fill=fill)
    d.ellipse((cx, cy - 5, cx + 6, cy + 1), fill=fill)
    d.polygon([(cx - 6, cy - 1), (cx + 6, cy - 1), (cx, cy + 7)], fill=fill)


def _own_bubble(path, size=(1280, 800), chip=True, badge=False, red=False,
                label="1"):
    img = Image.new("RGB", size, (250, 250, 250))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((821, 382, 1033, 533), 12, fill=BLUE)
    f = ImageFont.truetype(FONT_FILE, 15)
    d.text((833, 395), "offline from B", fill=(255, 255, 255), font=f)
    d.text((833, 488), "1 мин назад", fill=(255, 255, 255), font=f)
    if chip:
        w = 28 if not label else 44
        d.rounded_rectangle((833, 418, 833 + w, 440), 10, fill=(235, 235, 235))
        _heart(d, 846, 429, (210, 30, 40) if red else (25, 25, 25))
        if label:
            d.text((862, 421), label, fill=(25, 25, 25), font=f)
    if badge:
        d.rounded_rectangle((900, 487, 962, 507), 10, fill=(235, 235, 235))
        d.text((906, 489), "изменено", fill=(60, 60, 60),
               font=ImageFont.truetype(FONT_FILE, 11))
    img.save(path)
    return str(path)


@pytest.mark.parametrize("chip,shown", [(True, True), (False, False)])
def test_b_judges_the_reaction_by_the_chip_node(tmp_path, monkeypatch, chip,
                                                shown):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    _b_tree(sc, monkeypatch, chip=chip)
    assert sc.b_shows_reaction("f.png") is shown
    assert sc.b_chip_gone("f.png") is (not shown)


def test_b_reaction_word_in_a_message_is_not_a_chip(tmp_path, monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    at = _b_tree(sc, monkeypatch, chip=False)
    at.add("1 реакция on my message", "text")
    assert sc.b_shows_reaction("f.png") is False


def test_b_reaction_check_on_an_unreadable_tree_fails_not_gone(tmp_path,
                                                               monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    _b_tree(sc, monkeypatch, available=False)
    with pytest.raises(S.StepFail, match="AT-SPI missed.*UNAVAILABLE"):
        sc.b_chip_gone("f.png")


# -- A-side finders do not depend on the avatar row or the bubble height ------
def _a_chat(path, avatar, bubble_h):
    img = Image.new("RGB", (1280, 720), (250, 250, 250))
    d = ImageDraw.Draw(img)
    bottom = 400
    top = bottom - bubble_h
    d.rounded_rectangle((306, top, 460, bottom), 12, fill=(225, 225, 225))
    d.rounded_rectangle((318, top + 14, 346, top + 36), 10, fill=BLUE)
    if avatar == "above":    # old: avatar and name on a row above the bubble
        d.ellipse((250, top - 30, 272, top - 8), outline=(120, 80, 70), width=2)
    else:                    # new: avatar bottom-aligned beside the bubble
        d.ellipse((250, bottom - 24, 272, bottom - 2), outline=(120, 80, 70),
                  width=2)
    img.save(path)
    return str(path), (332, top + 25)


# -- New Group dialog: focus and text are proven on frames ---------------------












NARROW_BOXES = {"name": (529, 259, 750, 307), "topic": (529, 315, 750, 363),
                "invite": (529, 371, 750, 419)}




# The dialog with the Encrypt switch is about 735 px wide on a 1280 frame and
# its fields about 690 px; testdata/group_dialog_wide.png is the real frame of
# a red run (the dialog open, nothing typed), the two no_dialog frames are the
# chat list and its menu of the same run.
def _group_uia(tmp_path, monkeypatch, create=True, dialog=True):
    """A with a New Group dialog in a FakeUia tree: name and invite Edit
    nodes named by the app's labels, a Create button."""
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room, sc.ua, sc.ub = "scen-123456", "wa1", "wb1"
    sc.server_domain = lambda: "srv"
    fu = FakeUia()
    if dialog:
        fu.edit("", "Room name", (513, 259, 766, 307))
        fu.edit("", "Invite users (comma-separated)", (513, 371, 766, 419))
    if create:
        fu.add("", "Create", (880, 484, 984, 523))
    sc.uia = fu.attach(sc)
    log = []
    sc.frame_a = lambda name: log.append(("frame", name)) or name
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, fu, log


def test_chat_list_presses_create_where_the_uia_button_is(
        tmp_path, monkeypatch):
    sc, fu, log = _group_uia(tmp_path, monkeypatch)
    sc.click_menu_item = lambda label: None
    sc.room_listed = lambda: True
    # the dialog closes once Create was pressed
    real = sc.gi
    sc.gi = lambda *a, **k: (real(*a, **k), fu.clear(),
                             fu.add("", "x", (0, 0, 5, 5)))[0]
    sc.fill_group_dialog = lambda: None
    sc.chat_list()
    assert [c[0] for c in fu.calls] == [("click", 932, 504)]


def test_chat_list_create_missing_fails_with_reason_and_clicks_nothing(
        tmp_path, monkeypatch):
    sc, fu, log = _group_uia(tmp_path, monkeypatch, create=False)
    sc.click_menu_item = lambda label: None
    sc.fill_group_dialog = lambda: None
    with pytest.raises(S.StepFail, match="group create: UIA missed"):
        sc.chat_list()
    assert fu.calls == []


def test_group_fill_types_each_field_and_reads_the_value_back(
        tmp_path, monkeypatch):
    sc, fu, log = _group_uia(tmp_path, monkeypatch)
    sc.fill_group_dialog()
    vals = {n["name"]: n["value"] for n in fu.nodes if "Edit" in n["type"]}
    assert vals == {"Room name": "scen-123456",
                    "Invite users (comma-separated)": f"@{sc.user('wb1')}:srv"}


@pytest.mark.parametrize("field,label", [
    ("Room name", "Room name"),
    ("Invite users (comma-separated)", "Invite users")])
def test_group_fill_field_missing_fails_and_types_nothing(
        tmp_path, monkeypatch, field, label):
    sc, fu, log = _group_uia(tmp_path, monkeypatch)
    fu.nodes[:] = [n for n in fu.nodes if n["name"] != field]
    with pytest.raises(S.StepFail, match=f"{label} field.*UIA missed"):
        sc.fill_group_dialog()
    typed = [c[1] if c[1] is not None else c[0][1:] for c in fu.calls
             if c[0][0] == "type"]
    assert all("@" not in str(t) for t in typed)
    if field == "Room name":
        assert typed == []


def test_chat_list_fails_at_once_when_the_dialog_is_still_open_after_create(
        tmp_path, monkeypatch):
    sc, fu, log = _group_uia(tmp_path, monkeypatch)
    sc.click_menu_item = lambda label: None
    sc.fill_group_dialog = lambda: None
    with pytest.raises(S.StepFail, match="Create press not registered: New "
                       "Group dialog still open after click.*not created"):
        sc.chat_list()
    assert sc.room_attempted is True
    assert "03-chat-list" not in [e[1] for e in log if e[0] == "frame"]


def test_chat_list_goes_on_to_the_list_when_the_dialog_is_gone(
        tmp_path, monkeypatch):
    sc, fu, log = _group_uia(tmp_path, monkeypatch)
    sc.click_menu_item = lambda label: None
    sc.fill_group_dialog = lambda: None
    sc.room_listed = lambda: True
    real = sc.gi
    sc.gi = lambda *a, **k: (real(*a, **k), fu.clear(),
                             fu.add("", "x", (0, 0, 5, 5)))[0]
    sc.chat_list()
    assert sc.room_attempted is True


def test_group_dialog_open_with_an_empty_tree_fails_not_closed(
        tmp_path, monkeypatch):
    sc, fu, log = _group_uia(tmp_path, monkeypatch, create=False,
                             dialog=False)
    with pytest.raises(S.StepFail, match="tree is empty"):
        sc.group_dialog_open()


def _typing_world(sc, fu, modes):
    """The n-th typing of the guest: modes "ok" (the text lands), "wrong"
    (other text), "lost" (nothing)."""
    real, modes = fu.gi, list(modes)
    log = []

    def gi(*a, stdin=None):
        log.append(a)
        if a[0] == "type":
            mode = modes.pop(0) if modes else "ok"
            if mode == "lost":
                return "OK"
            if mode == "wrong":
                for n in fu.nodes:
                    if n["focus"]:
                        n["value"] = "qqqq wwww"
                fu.replace_next = False
                return "OK"
        return real(*a, stdin=stdin)
    sc.gi = gi
    return log


def _tv(tmp_path, monkeypatch, modes, lose_clicks=0, text="scen-123456"):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    fu = FakeUia()
    fu.edit("", "Room name", (513, 259, 766, 307), value="")
    fu.drop_clicks = lose_clicks
    sc.uia = fu.attach(sc)
    log = _typing_world(sc, fu, modes)
    call = lambda: sc.type_and_verify(
        "Room name field", sc.group_field_node("name"), text,
        "text not in the Room name field")
    return sc, fu, log, call


def _types(log):
    return [a for a in log if a[0] == "type"]


def test_type_and_verify_passes_when_the_read_back_matches(tmp_path,
                                                           monkeypatch):
    sc, fu, log, call = _tv(tmp_path, monkeypatch, ["ok"])
    call()
    assert _types(log) == [("type", "scen-123456")]
    assert ("key", "Ctrl+A") not in log


def test_type_and_verify_retypes_after_a_wrong_read_back(tmp_path,
                                                         monkeypatch):
    sc, fu, log, call = _tv(tmp_path, monkeypatch, ["wrong", "ok"])
    call()
    assert len(_types(log)) == 2
    assert ("key", "Ctrl+A") in log   # the wrong text is replaced
    assert fu.nodes[0]["value"] == "scen-123456"


def test_type_and_verify_fails_when_the_text_never_reads_back(tmp_path,
                                                              monkeypatch):
    sc, fu, log, call = _tv(tmp_path, monkeypatch, ["wrong", "lost"])
    with pytest.raises(S.StepFail, match="text not in the Room name field"):
        call()
    assert len(_types(log)) == S.TYPE_TRIES


def test_type_and_verify_never_types_when_focus_is_never_confirmed(
        tmp_path, monkeypatch):
    sc, fu, log, call = _tv(tmp_path, monkeypatch, ["ok"], lose_clicks=99)
    with pytest.raises(S.StepFail,
                       match="Room name field did not take focus after 3"):
        call()
    assert _types(log) == []


def test_type_and_verify_regains_focus_by_clicking_again(tmp_path,
                                                         monkeypatch):
    sc, fu, log, call = _tv(tmp_path, monkeypatch, ["ok"], lose_clicks=2)
    call()
    assert len([a for a in log if a[0] == "click"]) == 3


# -- message composer: locator and verified typing -----------------------------
COMPOSER_BOX = (405, 609, 970, 657)






def _ctype(tmp_path, monkeypatch, modes, start=None, focus=False):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    fu = FakeUia()
    fu.edit(COMPOSER_ID, "Message", COMPOSER_BOX, value=start or "",
            focus=focus)
    sc.uia = fu.attach(sc)
    log = _typing_world(sc, fu, modes)
    return sc, fu, log


def test_composer_typing_passes_when_the_read_back_matches(tmp_path,
                                                           monkeypatch):
    sc, fu, log = _ctype(tmp_path, monkeypatch, ["ok"])
    sc.type_composer("hello from A")
    assert _types(log) == [("type", "hello from A")]
    assert ("key", "Ctrl+A") not in log
    assert [a for a in log if a[0] == "click"]   # the composer was clicked


def test_composer_typing_retypes_after_a_mismatch(tmp_path, monkeypatch):
    sc, fu, log = _ctype(tmp_path, monkeypatch, ["wrong", "ok"])
    sc.type_composer("hello from A")
    assert ("key", "Ctrl+A") in log
    assert fu.nodes[0]["value"] == "hello from A"


def test_send_never_presses_enter_when_the_text_never_reads_back(
        tmp_path, monkeypatch):
    sc, fu, log = _ctype(tmp_path, monkeypatch, ["wrong", "lost"])
    sc.room_event_ids = lambda: set()
    with pytest.raises(S.StepFail, match="not in the message composer"):
        sc.send_ab()
    assert ("key", "Enter") not in log


def test_composer_edit_box_is_proven_as_a_whole_without_a_click(
        tmp_path, monkeypatch):
    # the edit box opens holding "to edit"; " v1" is appended, the whole is read
    sc, fu, log = _ctype(tmp_path, monkeypatch, ["ok"], start="to edit",
                         focus=True)
    sc.type_composer(" v1", click=False, expect="to edit v1")
    assert fu.nodes[0]["value"] == "to edit v1"
    assert not [a for a in log if a[0] == "click"]


# -- side B's room row with a room search on ----------------------------------
def _lines_tsv(*rows):
    """rows: (line number, top at scale 2, text); one block, one line each."""
    head = "\t".join(["level"] * 12)
    out = [head]
    for ln, top, text in rows:
        out.append("\t".join(["5", "1", "1", "1", str(ln), "1", "0", str(top),
                              "10", "20", "90", text]))
    return "\n".join(out)


SEARCH_ROOM = "scen-045710"
SEARCH_TSV = (  # y at screen scale: 103, 163 (hint), 194 (row title)
    (9, 206, "scen-045710"), (15, 322, "комната"), (15, 322, "соответствует"),
    (15, 322, "«scen-045710»"), (18, 388, "scen-045710"),
    (19, 430, "Пока нет сообщений"))


B_ROWS_FRAME = "/var/tmp/barechat/frames-win-0157/06e-b-rows-045710.png"


WIN_FRAMES_0233 = "/var/tmp/barechat/frames-win-0233"






class _Orphan:
    """An ours-looking sleeper whose parent already exited: not our tree."""
    def __init__(self, link):
        out = _sp.run(["sh", "-c", f"{link} 300 >/dev/null 2>&1 & echo $!"],
                      capture_output=True, text=True, start_new_session=True)
        self.pid = int(out.stdout.strip())

    def kill(self):
        try:
            os.kill(self.pid, 9)
        except OSError:
            pass


def _ours_sleeper(tmp_path, detached):
    link = tmp_path / "flutter_tester"
    if not link.exists():
        link.symlink_to("/bin/sleep")
    if detached:
        return _Orphan(link)
    return _sp.Popen([str(link), "300"])


def _real_leftover(sc):
    sc.leftover = lambda *a: S.Scenario.leftover(sc, *a)


def test_foreign_ours_looking_process_does_not_fail_cleanup(tmp_path,
                                                            monkeypatch):
    sc = _hostscn(tmp_path, monkeypatch, [], [("a", lambda: None)])
    _real_leftover(sc)
    box = []
    sc.steps = lambda: [("a", lambda: box.append(
        _ours_sleeper(tmp_path, True)))]
    try:
        line, rc = sc.execute()
        assert box and _bare(line).startswith("SCENARIO: OK"), line
        assert rc == 0
    finally:
        for p in box:
            p.kill()


def test_ours_looking_survivor_in_our_tree_fails_cleanup(tmp_path,
                                                         monkeypatch):
    sc = _hostscn(tmp_path, monkeypatch, [], [("a", lambda: None)])
    _real_leftover(sc)
    box = []
    sc.steps = lambda: [("a", lambda: box.append(
        _ours_sleeper(tmp_path, False)))]
    try:
        line, rc = sc.execute()
        assert _bare(line) == f"SCENARIO: FAIL cleanup host {box[0].pid}"
        assert rc == 1
    finally:
        for p in box:
            p.kill()


def test_owned_pid_alive_at_end_check_fails_even_outside_the_tree(
        tmp_path, monkeypatch):
    p = _ours_sleeper(tmp_path, True)
    sc = _hostscn(tmp_path, monkeypatch, [p], [("a", lambda: None)])
    monkeypatch.setattr(S, "stop_recorded", lambda owned: [])
    try:
        sc.cleanup_left = ""
        sc.end_check()
        assert sc.cleanup_left == f"host {p.pid}"
    finally:
        p.kill()


def test_withdraw_view_reports_the_russian_deleted_bubble_on_a_and_b(
        tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, ocr_a="Сообщение удалено",
                    b_text="Сообщение удалено")
    out = sc.withdraw_view_problems("t", chips=False)
    assert any("bubble on A" in x for x in out)
    assert any("bubble on B" in x for x in out)


def test_withdraw_view_reports_nothing_for_trees_without_the_words(
        tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, ocr_a="привет всем",
                    b_text="привет всем")
    out = sc.withdraw_view_problems("t", chips=False)
    assert not [x for x in out if "bubble" in x]


def _app_log_scenario(tmp_path, monkeypatch, files):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setenv("BC_GUEST_TMP", "C:\\gt")

    def read(path):
        name = path.rsplit("\\", 1)[-1]
        if name not in files:
            import guest_agent
            raise guest_agent.GuestError(f"read {path}: no such file")
        return files[name]
    sc.read_guest = read
    sc.launches = 1   # one launch of this cycle: its files are _lf(sc, 1, ...)
    return sc


def _lf(sc, n, kind):
    return f"barechat-app-{sc.run}_{n}-{kind}.txt"


def _boom():
    raise S.StepFail("room not in list")


def _app_log_scenario_n(tmp_path, monkeypatch, make_files):
    sc = _app_log_scenario(tmp_path, monkeypatch, {})
    files = make_files(sc)
    def read(path):
        name = path.rsplit("\\", 1)[-1]
        if name not in files:
            import guest_agent
            raise guest_agent.GuestError(f"read {path}: no such file")
        return files[name]
    sc.read_guest = read
    return sc


def test_app_log_lands_in_run_dir_on_fail(tmp_path, monkeypatch):
    sc = _app_log_scenario_n(tmp_path, monkeypatch, lambda sc: {
        _lf(sc, 1, "stdout"): b"sync merge1 room ok\n",
        _lf(sc, 1, "stderr"): b"warn x\n"})
    line, rc = _run(sc, [("chat_list", _boom)])
    assert rc == 1
    text = open(os.path.join(sc.out, "app.log"), encoding="utf-8").read()
    assert "sync merge1 room ok" in text and "warn x" in text


def test_app_log_masks_logins(tmp_path, monkeypatch):
    sc = _app_log_scenario_n(tmp_path, monkeypatch, lambda sc: {
        _lf(sc, 1, "stdout"):
            b"login bc_win_wa1 and bc_alice_x9 and be_bob_7\n",
        _lf(sc, 1, "stderr"): b""})
    _run(sc, [("chat_list", _boom)])
    text = open(os.path.join(sc.out, "app.log"), encoding="utf-8").read()
    assert "bc_win_wa1" not in text and "bc_alice_x9" not in text
    assert "be_bob_7" not in text
    assert "<login>" in text and "<L>" in text


def test_missing_guest_app_log_is_named_and_does_not_crash(tmp_path,
                                                           monkeypatch):
    sc = _app_log_scenario(tmp_path, monkeypatch, {})
    line, rc = _run(sc, [("chat_list", _boom)])
    assert rc == 1 and "FAIL step=chat_list" in line
    log = open(sc.log, encoding="utf-8").read()
    assert _lf(sc, 1, "stdout") + " could not be read" in log
    assert _lf(sc, 1, "stderr") + " could not be read" in log


def _launching_scenario(tmp_path, monkeypatch, guest_files):
    """start_app through the real step code with a fake guest_launch tool:
    each launch writes its lines into the guest file named by --log-tag."""
    sc = _app_log_scenario(tmp_path, monkeypatch, {})
    sc.launches = 0
    sc.cfg["STAND_WIN_EXE_DIR"] = "C:\\app"
    texts = iter(["first launch line\n", "restart launch line\n"])

    def tool(script, *args, **kw):
        a = list(map(str, args))
        tag = a[a.index("--log-tag") + 1] if "--log-tag" in a else ""
        name = f"barechat-app-{tag}-stdout.txt" if tag \
            else "barechat-app-stdout.txt"
        guest_files[name] = next(texts).encode()
        return "OK"
    sc.tool = tool
    def read(path):
        name = path.rsplit("\\", 1)[-1]
        if name not in guest_files:
            import guest_agent
            raise guest_agent.GuestError(f"read {path}: no such file")
        return guest_files[name]
    sc.read_guest = read
    return sc


def test_pulled_log_of_a_cycle_with_a_restart_has_the_restart_launch(
        tmp_path, monkeypatch):
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    files = {}
    sc = _launching_scenario(tmp_path, monkeypatch, files)
    line, rc = _run(sc, [("login", sc.start_app), ("restart", sc.start_app),
                         ("restart_history", _boom)])
    assert rc == 1
    text = open(os.path.join(sc.out, "app.log"), encoding="utf-8").read()
    assert "first launch line" in text and "restart launch line" in text
    assert text.index("first launch line") < text.index("restart launch line")


def test_stale_guest_files_of_an_earlier_cycle_are_not_pulled(tmp_path,
                                                              monkeypatch):
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    files = {"barechat-app-stdout.txt": b"STALE old fixed name\n",
             "barechat-app-stderr.txt": b"STALE old fixed err\n",
             "barechat-app-000001_1-stdout.txt": b"STALE earlier cycle\n"}
    sc = _launching_scenario(tmp_path, monkeypatch, files)
    line, rc = _run(sc, [("login", sc.start_app), ("restart", sc.start_app),
                         ("restart_history", _boom)])
    text = open(os.path.join(sc.out, "app.log"), encoding="utf-8").read()
    assert "restart launch line" in text and "STALE" not in text


# -- the run leaves and forgets its own room, on pass and on failure ---------
class FakeHs:
    """The client API as a table of rooms; every call is recorded."""

    def __init__(self, break_leave=False):
        self.calls = []
        self.break_leave = break_leave
        self.t0_ms = int(S.time.time() * 1000)
        self.rooms = {   # id -> (name, creation ms)
            "!old:x": ("scen-OWN", self.t0_ms - 86400000),   # same name, earlier day
            "!own:x": ("scen-OWN", self.t0_ms),
            "!other:x": ("elsewhere", self.t0_ms)}

    def api(self, method, path, token=None, body=None):
        self.calls.append((method, path))
        if path == "/login":
            return {"access_token": "tok-" + body["identifier"]["user"]}
        if path == "/joined_rooms":
            return {"joined_rooms": list(self.rooms)}
        if path.endswith("/state"):
            rid = path.split("/rooms/")[1].rsplit("/state", 1)[0].replace("%21", "!").replace("%3A", ":")
            name, ts = self.rooms[rid]
            return [{"type": "m.room.name", "content": {"name": name}},
                    {"type": "m.room.create", "origin_server_ts": ts, "content": {}}]
        if path.endswith("/leave") and self.break_leave:
            raise OSError("HTTP Error 500")
        return {}

    def room_calls(self):
        return [c for c in self.calls if c[1].endswith(("/leave", "/forget"))]


def _room_run(tmp_path, monkeypatch, hs, steps, attempted=True):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room = "scen-OWN"
    sc.room_attempted = attempted
    sc.api = hs.api
    sc.secret = lambda suffix: "pw"
    return sc, _run(sc, steps)


def _ok_step():
    return None


def _boom():
    raise S.StepFail("B did not show it")


def test_room_is_left_and_forgotten_by_both_accounts_after_a_pass(tmp_path, monkeypatch):
    hs = FakeHs()
    sc, (line, rc) = _room_run(tmp_path, monkeypatch, hs, [("ok", _ok_step)])
    assert (_bare(line), rc) == ("SCENARIO: OK steps=1", 0)
    assert hs.room_calls() == [("POST", "/rooms/%21own%3Ax/leave"), ("POST", "/rooms/%21own%3Ax/forget")] * 2


def test_room_is_left_and_forgotten_after_a_failure_too(tmp_path, monkeypatch):
    hs = FakeHs()
    sc, (line, rc) = _room_run(tmp_path, monkeypatch, hs, [("boom", _boom)])
    assert (_bare(line), rc) == ("SCENARIO: FAIL step=boom B did not show it", 1)
    assert len(hs.room_calls()) == 4


def test_only_this_runs_room_id_is_ever_left(tmp_path, monkeypatch):
    hs = FakeHs()
    _room_run(tmp_path, monkeypatch, hs, [("ok", _ok_step)])
    assert {c[1].split("/")[2] for c in hs.room_calls()} == {"%21own%3Ax"}


def test_failing_leave_keeps_the_verdict_and_records_one_row(tmp_path, monkeypatch):
    hs = FakeHs(break_leave=True)
    sc, (line, rc) = _room_run(tmp_path, monkeypatch, hs, [("ok", _ok_step)])
    assert (_bare(line), rc) == ("SCENARIO: OK steps=1", 0)
    rows = [r for r in sc.rows if r[0] == S.ROOM_CLEANUP_STEP]
    assert [r[1] for r in rows] == ["FAIL"]
    log = open(sc.log).read()
    assert "room not fully left" in log and "tok-" not in log


def test_no_room_requested_means_no_leave_calls(tmp_path, monkeypatch):
    hs = FakeHs()
    _room_run(tmp_path, monkeypatch, hs, [("ok", _ok_step)], attempted=False)
    assert hs.calls == []


# The rus+eng OCR read the typed "anna" as Cyrillic "аппа"
def _a_login_masks(tmp_path, monkeypatch, n, merged=False, after=None):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    typed = str(tmp_path / "typed.png")
    _mask_png(typed, n, merged)
    sc.frame_a = lambda name: typed if name == "01e-pass-typed" else name
    sc.last_frame = typed
    if after is not None:
        later = str(tmp_path / "later.png")
        _mask_png(later, after)
        sc.last_frame = later
    notes = []
    sc.say = notes.append
    return sc, calls, notes


def _enter_pressed(calls):
    return ("key", "Enter") in [c[0] for c in calls]


SEND_PT = (1003, 691)


def _encrypt_scn(tmp_path, monkeypatch, reads, applog=""):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.encrypt_app_log = lambda: applog
    calls = []
    sc.click = lambda pt: calls.append(("click", pt))
    sc.say = lambda text: calls.append(("say", text))
    reads = iter(reads)
    monkeypatch.setattr(sc, "body_a", lambda path: next(reads))
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, calls


REAL_ENCRYPT = S.Scenario.encrypt


def test_room_name_differs_for_the_same_time_on_different_days():
    day1 = time.strptime("2026-11-20 12:34:56", "%Y-%m-%d %H:%M:%S")
    day2 = time.strptime("2026-11-26 12:34:56", "%Y-%m-%d %H:%M:%S")
    assert S.scenario_room_name(day1) != S.scenario_room_name(day2)


EVIDENCE = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        "testdata")


def _recv_sc(tmp_path, monkeypatch, chunks=None, frames=None):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room = "scen-123456"
    sc.ub = "b1"
    sc.domain = "localhost"
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    seq = list(chunks or [])
    sc.b_messages = lambda: seq.pop(0) if len(seq) > 1 else seq[0]
    if frames:
        sc.frame_a = lambda name: frames[0]
        sc.frame_b = lambda name: frames[1]
    return sc


def _need_tesseract():
    assert shutil.which("tesseract") is not None, "tesseract is missing"


def _header_sc(tmp_path, monkeypatch, names, **kw):
    sc = _recv_sc(tmp_path, monkeypatch, **kw)
    fu = FakeUia()
    for nm, box in names:
        fu.add(U.semantics_id("chatlist", "room-row") if nm.startswith("ROW:")
               else "", nm.replace("ROW:", ""), box)
    sc.uia = fu.attach(sc)
    sc.frame_a = lambda name: name
    return sc


def test_require_room_a_passes_while_a_shows_the_scenario_room(
        tmp_path, monkeypatch):
    sc = _header_sc(tmp_path, monkeypatch, [("scen-123456", (100, 40, 300, 70))])
    sc.require_room_a("07a")


def test_require_room_a_fails_when_a_sat_on_room_settings(
        tmp_path, monkeypatch):
    # the settings page names the room nowhere in the header area; the
    # same name on a chat-list row (any place) is not the header
    sc = _header_sc(tmp_path, monkeypatch, [
        ("Room settings", (100, 40, 300, 70)),
        ("ROW:scen-123456", (10, 50, 300, 90)),
        ("scen-123456", (100, 500, 300, 530))])
    with pytest.raises(S.StepFail, match="A left the scenario room.*Room "
                       "settings"):
        sc.require_room_a("07a", when="recv_ba")


def test_wait_b_room_ready_fails_while_the_timeline_spinner_stands(
        tmp_path, monkeypatch):
    import uia_reader
    sc = _recv_sc(tmp_path, monkeypatch)
    _b_tree(sc, monkeypatch, texts=(uia_reader.arb_names("loadingMessages")[0],))
    with pytest.raises(S.StepFail, match="timeline still loading"):
        sc.wait_b_room_ready("07")


def test_wait_b_room_ready_passes_with_composer_and_no_spinner(
        tmp_path, monkeypatch):
    sc = _recv_sc(tmp_path, monkeypatch)
    _b_tree(sc, monkeypatch)
    sc.wait_b_room_ready("07")


def test_await_b_event_passes_when_a_new_event_of_b_lands(
        tmp_path, monkeypatch):
    sc = _recv_sc(tmp_path, monkeypatch, chunks=[
        [],
        [{"event_id": "e2", "sender": "@bc_win_b1:localhost"}],
    ])
    sc.await_b_event(["e1"], "B's first message")


def test_await_b_event_fails_when_no_new_event_of_b_arrives(
        tmp_path, monkeypatch):
    sc = _recv_sc(tmp_path, monkeypatch, chunks=[
        [{"event_id": "e1", "sender": "@bc_win_b1:localhost"}],
    ])
    with pytest.raises(S.StepFail, match="did not leave side B"):
        sc.await_b_event(["e1"], "B's first message")


def test_recv_ba_names_a_leaving_the_room_not_a_missing_message(
        tmp_path, monkeypatch):
    """The step's guard: A sat on Room settings during the red run's recv_ba
    and the old step blamed a missing message."""
    sc = _header_sc(tmp_path, monkeypatch,
                    [("Room settings", (100, 40, 300, 70))], chunks=[
        [{"event_id": "e2", "sender": "@bc_win_b1:localhost"}],
    ])
    sc.frame_b = lambda name: name
    sc.wait_text = lambda *a, **k: False
    sc.room_event_ids = lambda: ["e1"]
    sc.send_b = lambda text: None
    with pytest.raises(S.StepFail,
                       match="A left the scenario room during recv_ba"):
        sc.recv_ba()


# -- first-sync state of side B's list: «Чаты (N)» + spinner, no rows ----------
SPINNER_FRAME = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                             "testdata", "b_chats0_spinner.png")


def test_sweep_script_removes_by_prefix_and_counts():
    script = S.fw_sweep_script("bc-scn-")
    assert "Get-NetFirewallRule -DisplayName 'bc-scn-*'" in script
    assert "Remove-NetFirewallRule" in script
    assert "rules=" in script
    assert "'it''s-*'" in S.fw_sweep_script("it's-")


class SweepGuest:
    """Guest with a stale rule; records the order of ps and launch calls."""

    def __init__(self, sweep_leaves=0):
        self.rules = {"bc-scn-old-1"}
        self.sweep_leaves = sweep_leaves
        self.events = []

    def ps(self, script):
        if "-Filter 'input*'" in script:   # the password-file look
            return 0, "CHECKED\n"
        if "bc-scn-*" not in script:
            return 0, "rules=0\n"
        self.events.append("sweep")
        self.rules = {r for r in self.rules if not r.startswith("bc-scn-")}
        return 0, f"rules={self.sweep_leaves}\n"


def _sweep_reset(tmp_path, monkeypatch, guest):
    sc = _scenario(tmp_path, guest, monkeypatch)
    sc.ps = guest.ps
    sc.gi = lambda *a, **k: guest.events.append("close")
    sc.tool = lambda script, *a, **k: guest.events.append(script)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return _run(sc, [("reset_app", sc.reset_app)])


def test_reset_sweeps_a_stale_rule_before_anything_launches(tmp_path,
                                                            monkeypatch):
    guest = SweepGuest()
    line, rc = _sweep_reset(tmp_path, monkeypatch, guest)
    assert rc == 0, line
    assert guest.events[:3] == ["sweep", "close", "guest_reset_app.py"]
    assert guest.rules == set()
    assert "guest_launch.py" not in guest.events[:3]


def test_reset_fails_when_a_stale_rule_survives_the_sweep(tmp_path,
                                                          monkeypatch):
    guest = SweepGuest(sweep_leaves=1)
    line, rc = _sweep_reset(tmp_path, monkeypatch, guest)
    assert rc == 1 and "step=reset_app" in line
    assert "a stale block rule of an earlier run" in line
    assert guest.events[0] == "sweep"
    assert "guest_reset_app.py" not in guest.events   # no reset, no launch
    assert "guest_launch.py" not in guest.events


# -- recv_ba FAIL note classifies itself from A's app.log ----------------------
SEND_MS = 1_800_000_000_000   # B's event origin_server_ts (2027-01-15T08:00:00Z)


def _recv_diag_sc(tmp_path, monkeypatch, log, shown):
    sc = _recv_sc(tmp_path, monkeypatch, chunks=[
        [{"event_id": "$ev1", "sender": "@user_b:localhost",
          "origin_server_ts": SEND_MS}]])
    import guest_agent
    monkeypatch.setattr(guest_agent, "guest_tmp", lambda: "C:\\gt")
    sc.launches = 1
    sc.user = lambda who: "user_b"
    sc.room_event_ids = lambda: []
    sc.send_b = lambda text: None
    sc.frame_b = lambda name: None
    sc.require_room_a = lambda *a, **k: None
    sc.wait_text = lambda *a, **k: shown
    sc.read_guest = lambda path: (
        log.encode() if path.endswith("1-stdout.txt") else b"")
    return sc


def _fail_msg(sc):
    with pytest.raises(S.StepFail) as ei:
        sc.recv_ba()
    return str(ei.value)


def test_recv_ba_fail_note_decrypt_errors_after_send(tmp_path, monkeypatch):
    log = ("2027-01-15T07:59:00Z ERROR Failed to decrypt old\n"
           "2027-01-15T08:00:05Z WARN Failed to decrypt event\n"
           "2027-01-15T08:00:06Z WARN Can't find the room key\n"
           "continuation line without timestamp: withheld\n")
    msg = _fail_msg(_recv_diag_sc(tmp_path, monkeypatch, log, False))
    assert "A did not show B's message" in msg
    assert "b_event=$ev1" in msg
    assert "decrypt_errors_after_send=3" in msg
    assert "cause=decrypt" in msg
    assert "a_log_mentions_event=no" in msg


def test_recv_ba_fail_note_errors_only_before_send(tmp_path, monkeypatch):
    log = "".join("2027-01-15T07:00:00Z WARN Failed to decrypt x\n"
                  for _ in range(649)) + "2027-01-15T08:00:09Z INFO sync ok\n"
    msg = _fail_msg(_recv_diag_sc(tmp_path, monkeypatch, log, False))
    assert "decrypt_errors_after_send=0" in msg
    assert "cause=not_shown" in msg


def test_recv_ba_fail_note_event_mention(tmp_path, monkeypatch):
    log = "2027-01-15T08:00:03Z INFO got $ev1 in room\n"
    msg = _fail_msg(_recv_diag_sc(tmp_path, monkeypatch, log, False))
    assert "a_log_mentions_event=yes" in msg


def _sharing_violation(path):
    raise OSError("sharing violation on " + path)


def test_recv_ba_fail_note_reads_log_through_shared_copy(tmp_path, monkeypatch):
    log = ("2027-01-15T08:00:05Z WARN Failed to decrypt a room event: "
           "Can't find the room key event_id=\"$ev1\"\n")
    sc = _recv_diag_sc(tmp_path, monkeypatch, "", False)
    sc.read_guest = _sharing_violation
    sc.read_shared_copy = lambda path: (
        log.encode() if path.endswith("1-stdout.txt") else b"")
    msg = _fail_msg(sc)
    assert "decrypt_errors_after_send=1" in msg
    assert "a_log_mentions_event=yes" in msg
    assert "a_log=unread" not in msg


def test_recv_ba_fail_note_says_unread_when_nothing_could_be_read(
        tmp_path, monkeypatch):
    sc = _recv_diag_sc(tmp_path, monkeypatch, "", False)
    sc.read_guest = _sharing_violation
    def shared(path):
        raise RuntimeError("snapshot copy rc=1: denied")
    sc.read_shared_copy = shared
    msg = _fail_msg(sc)
    assert "a_log=unread" in msg
    assert "snapshot copy rc=1" in msg
    assert "decrypt_errors_after_send=0" not in msg
    assert "cause=not_shown" not in msg


def test_fetch_app_log_writes_app_log_through_shared_copy(tmp_path,
                                                          monkeypatch):
    sc = _recv_diag_sc(tmp_path, monkeypatch, "", False)
    sc.read_guest = _sharing_violation
    sc.read_shared_copy = lambda path: b"line from shared copy\n"
    sc.fetch_app_log()
    with open(os.path.join(sc.out, "app.log"), encoding="utf-8") as fh:
        assert "line from shared copy" in fh.read()


def test_recv_ba_pass_has_no_extra_fields(tmp_path, monkeypatch):
    log = "2027-01-15T08:00:05Z WARN Failed to decrypt event\n"
    sc = _recv_diag_sc(tmp_path, monkeypatch, log, True)
    sc.recv_ba()   # no raise


def _bl(ts, rest):
    return f"2027-01-15T{ts}Z INFO core: {rest}\n"


def test_b_share_lines_drops_lines_before_since():
    log = (_bl("07:59:00", "room_key_share: devices_pre=9 members=9 post=[]")
           + _bl("08:00:05", "room_key_share: devices_pre=1 members=1 post=[S0/W1/N0]"))
    out = S.b_share_lines(log, SEND_MS / 1000.0)
    assert "devices_pre=1" in out and "devices_pre=9" not in out


def test_b_share_lines_keeps_only_marker_lines():
    log = (_bl("08:00:01", "sync ok") + _bl("08:00:02", "recipient_refresh: n=2")
           + _bl("08:00:03", "other noise"))
    out = S.b_share_lines(log, SEND_MS / 1000.0)
    assert out == "recipient_refresh: n=2"
    assert S.b_share_lines(_bl("08:00:01", "sync ok"), SEND_MS / 1000.0) == "none"
    assert S.b_share_lines("no timestamp otk-refill: x\n", 0.0) == "none"


def test_b_share_lines_keeps_last_limit():
    log = "".join(_bl(f"08:00:0{i}", f"zero_recipient_devices: n={i}")
                  for i in range(1, 7))
    out = S.b_share_lines(log, SEND_MS / 1000.0, limit=3)
    assert out == " | ".join(f"zero_recipient_devices: n={i}" for i in (4, 5, 6))


def test_b_share_lines_reads_ansi_coloured_timestamps():
    log = ("\x1b[2m2027-01-15T07:00:00Z\x1b[0m members_without_devices: old\n"
           "\x1b[2m2027-01-15T08:00:07Z\x1b[0m members_without_devices: new\n")
    assert S.b_share_lines(log, SEND_MS / 1000.0) == "members_without_devices: new"


def test_b_share_lines_masks_logins():
    log = _bl("08:00:05", "otk-refill: user bc_ab_cd12 short")
    out = S.b_share_lines(log, SEND_MS / 1000.0)
    assert "bc_ab_cd12" not in out and "<L>" in out


def test_recv_ba_fail_note_carries_b_share(tmp_path, monkeypatch):
    sc = _recv_diag_sc(tmp_path, monkeypatch, "", False)
    home = tmp_path / "homeB-x"
    home.mkdir()
    (home / "stand.log").write_text(
        _bl("08:00:04", "room_key_share: devices_pre=1 members=1 post=[S0/W1/N0]"))
    sc.home_b = str(home)
    msg = _fail_msg(sc)
    assert ("b_share=room_key_share: devices_pre=1 members=1 "
            "post=[S0/W1/N0]") in msg


def test_recv_ba_fail_note_b_share_unread_without_stand_log(tmp_path, monkeypatch):
    sc = _recv_diag_sc(tmp_path, monkeypatch, "", False)
    sc.home_b = str(tmp_path / "nonexistent")
    assert "b_share=unread" in _fail_msg(sc)


def test_recv_diagnosis_reads_coloured_log_timestamps():
    # the real app.log wraps the timestamp in ANSI colour codes
    import calendar
    since = calendar.timegm((2026, 1, 2, 10, 0, 0, 0, 0, 0))
    log = ("\x1b[2m2026-01-02T09:59:00.1Z\x1b[0m \x1b[33m WARN\x1b[0m Failed to decrypt a room event\n"
           "\x1b[2m2026-01-02T10:00:05.1Z\x1b[0m \x1b[33m WARN\x1b[0m Failed to decrypt a room event: Can't find the room key\n")
    assert S.recv_diagnosis(log, since, "$ev1", "@user_b:localhost").startswith(
        "decrypt_errors_after_send=1 ")










def test_app_log_is_read_through_a_share_tolerant_copy_while_app_runs(
        tmp_path, monkeypatch):
    """The running app holds its stdout file open: the direct guest read
    fails with a sharing violation, the in-guest copy path succeeds."""
    import guest_agent
    sc = _app_log_scenario(tmp_path, monkeypatch, {})
    out_name = _lf(sc, 1, "stdout")
    held = "C:\\gt\\" + out_name
    snap = held + ".snap.txt"
    state = {"snap": False, "deleted": False, "scripts": []}

    def read(path):
        if path == held:
            raise guest_agent.GuestError(
                "read: Процесс не может получить доступ к файлу")
        if path == snap and state["snap"]:
            return b"hung in sync loop\n"
        raise guest_agent.GuestError(f"read {path}: no such file")

    def ps(script):
        state["scripts"].append(script)
        if "Remove-Item" in script:
            state["deleted"] = True
            return 0, ""
        assert "'ReadWrite'" in script and snap in script
        state["snap"] = True
        return 0, ""
    sc.read_guest = read
    sc.ps = ps
    line, rc = _run(sc, [("chat_list", _boom)])
    text = open(os.path.join(sc.out, "app.log"), encoding="utf-8").read()
    assert "hung in sync loop" in text
    assert state["deleted"]


# -- stand reachability preflight, before the app is launched ----------------
def _reach_run(tmp_path, monkeypatch, output):
    guest = FakeGuest()
    sc = _scenario(tmp_path, guest, monkeypatch)
    scripts, launched = [], []

    def ps(script):
        if "curl.exe" not in script:
            return guest.ps(script)   # clock and leftover looks of the run
        scripts.append(script)
        return 0, output
    sc.ps = ps
    sc.tool = lambda script, *a, **k: launched.append(script) or "OK"
    sc.gi = lambda *a, **k: None
    line, rc = _run(sc, [("stand_reach", sc.stand_reach),
                         ("login", sc.start_app)])
    return sc, scripts, launched, line, rc


def test_reach_ok_proceeds_and_writes_preflight(tmp_path, monkeypatch):
    sc, scripts, launched, line, rc = _reach_run(
        tmp_path, monkeypatch, "200 0.010 0.012")
    assert (_bare(line), rc) == ("SCENARIO: OK steps=2", 0)
    assert launched == ["guest_launch.py"]
    assert len(scripts) == 1
    assert "curl.exe" in scripts[0] and "--max-time 40" in scripts[0]
    assert "http://10.0.0.7:8448/_matrix/client/versions" in scripts[0]
    text = open(os.path.join(sc.out, "preflight.txt"), encoding="utf-8").read()
    assert text.endswith(" 200 0.010 0.012\n")
    assert text[:4].isdigit() and "T" in text.split()[0]


def test_reach_slow_connect_fails_as_env_and_app_never_launched(
        tmp_path, monkeypatch):
    sc, scripts, launched, line, rc = _reach_run(
        tmp_path, monkeypatch, "200 12.000 12.050")
    assert rc == 1
    assert _bare(line) == ("SCENARIO: FAIL step=stand_reach "
                           "env: stand unreachable from guest (connect 12.0s) skipped=1")
    assert launched == [] and len(scripts) == 1   # no retry, no launch
    assert "12.000" in open(os.path.join(sc.out, "preflight.txt"),
                            encoding="utf-8").read()


@pytest.mark.parametrize("output", ["000 0.000 40.001", "503 0.01 0.02", "",
                                    "curl: (28) timed out"])
def test_reach_bad_answer_fails_as_env(tmp_path, monkeypatch, output):
    sc, scripts, launched, line, rc = _reach_run(tmp_path, monkeypatch, output)
    assert rc == 1 and launched == [] and len(scripts) == 1
    assert "step=stand_reach env: stand unreachable from guest" in line
    assert os.path.exists(os.path.join(sc.out, "preflight.txt"))


def test_reach_locked_session_fails_as_env_and_app_never_launched(
        tmp_path, monkeypatch):
    sc, scripts, launched, line, rc = _reach_run(
        tmp_path, monkeypatch, "LOCKED=1\n200 0.010 0.012")
    assert rc == 1
    assert _bare(line) == ("SCENARIO: FAIL step=stand_reach "
                           "env: guest session locked (LogonUI running) skipped=1")
    assert launched == [] and len(scripts) == 1
    assert "LogonUI" in scripts[0] and "SessionId -eq 1" not in scripts[0]
    text = open(os.path.join(sc.out, "preflight.txt"), encoding="utf-8").read()
    assert "LOCKED=1" in text


def test_reach_lockapp_only_session_fails_as_env_and_app_never_launched(
        tmp_path, monkeypatch):
    # the clock lock screen runs LockApp and no LogonUI: LOCKED=0 was a false
    # "open"; the probe script must also count LockApp in the user session
    sc, scripts, launched, line, rc = _reach_run(
        tmp_path, monkeypatch, "LOCKED=0\nLOCKAPP=1\n200 0.010 0.012")
    assert rc == 1
    assert _bare(line) == ("SCENARIO: FAIL step=stand_reach "
                           "env: guest session locked (LockApp running) skipped=1")
    assert launched == [] and len(scripts) == 1
    assert "LockApp" in scripts[0] and "SessionId -eq 1" not in scripts[0]


def test_reach_open_session_proceeds(tmp_path, monkeypatch):
    sc, scripts, launched, line, rc = _reach_run(
        tmp_path, monkeypatch, "LOCKED=0\n200 0.010 0.012")
    assert (_bare(line), rc) == ("SCENARIO: OK steps=2", 0)


# -- warm-up request right before the sign-in Enter --------------------------
_UPDATE_RU = ("Есть", "свежее", "обновление", "Ваша", "организация",
              "будет", "перезапущено", "ваше", "устройство", "Перезагрузить",
              "сейчас", "В", "другой", "раз", "OK")


def _words_tsv(words):
    return _menu_tsv(*[(w, 1, 1, 100 + 150 * i, 300, 120, 40)
                       for i, w in enumerate(words)])


_INTER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..",
                      "assets", "fonts", "Inter", "Inter-Regular.ttf")


def _login_field(path, login):
    """A 0.9 login field as on the stand frame of 05.12: focused green border
    on the 243 surface, the login in Inter 14 with the text cursor after it."""
    img = Image.new("RGB", (1280, 800), (243, 242, 237))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((416, 230, 863, 277), 10, outline=(14, 110, 90),
                        width=2)
    font = ImageFont.truetype(_INTER, 14)
    d.text((432, 245), login, fill=(30, 30, 30), font=font)
    w = d.textlength(login, font=font)
    d.line((432 + w + 2, 244, 432 + w + 2, 262), fill=(30, 30, 30), width=1)
    img.save(path)
    return str(path)


def _composer_09(path, pill=True, text=None, fill=(241, 240, 234)):
    """Drawn as on the stand frame of 05.12: page F4F3EE, white composer bar
    from y 603 to 663, pill F1F0EA (sur2, the fill in every state) with the
    hint or the typed text, icons left of it."""
    img = Image.new("RGB", (1280, 720), (244, 243, 238))
    d = ImageDraw.Draw(img)
    d.rectangle((248, 603, 1031, 663), fill=(255, 255, 255))
    d.line((248, 602, 1031, 602), fill=(227, 225, 216))
    for cx in (281, 333, 381):
        d.ellipse((cx - 9, 624, cx + 9, 642), fill=(60, 60, 60))
    if pill:
        d.rounded_rectangle(COMPOSER_BOX, 24, fill=fill)
        d.text((425, 622), text or "Сообщение...",
               fill=(32, 36, 31) if text else (138, 145, 132),
               font=ImageFont.truetype(FONT_FILE, 18))
    img.save(path)
    return str(path)


# -- cleanup: a failed session-1 close stops the app from session 0 -----------
def _closescn(tmp_path, monkeypatch, close_exc, ps_result):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path),
                     "STAND_WIN_EXE_DIR": "C:/Rel\\Dir/"})
    sc.fw_name = None
    calls, scripts = [], []

    def gi(*a, **k):
        calls.append(a)
        if close_exc:
            raise close_exc
    monkeypatch.setattr(sc, "gi", gi)

    def ps(script):
        scripts.append(script)
        if isinstance(ps_result, Exception):
            raise ps_result
        return ps_result
    sc.ps = ps
    return sc, scripts


def _say_log(sc):
    with open(sc.log, encoding="utf-8") as fh:
        return fh.read()


def test_close_fails_session0_stops_the_app(tmp_path, monkeypatch):
    sc, scripts = _closescn(tmp_path, monkeypatch, S.StepFail("no session"),
                            (0, "STOPPED 4242\n"))
    sc.cleanup()
    log = _say_log(sc)
    assert "close failed" in log and "4242" in log
    assert sc.cleanup_left == ""
    assert len(scripts) == 1
    assert "c:\\rel\\dir\\barechat.exe" in scripts[0]
    assert "-eq $exe" in scripts[0] and "ExecutablePath" in scripts[0]


def test_close_fails_session0_nothing_running(tmp_path, monkeypatch):
    sc, _ = _closescn(tmp_path, monkeypatch, S.StepFail("x"), (0, ""))
    sc.cleanup()
    assert "nothing of ours was running" in _say_log(sc)
    assert sc.cleanup_left == ""


def test_close_fails_session0_leaves_a_pid(tmp_path, monkeypatch):
    sc, _ = _closescn(tmp_path, monkeypatch, S.StepFail("x"),
                      (0, "LEFT 4242\n"))
    sc.cleanup()
    assert sc.cleanup_left.startswith("guest barechat")
    assert "4242" in sc.cleanup_left


def test_close_fails_session0_call_raises(tmp_path, monkeypatch):
    sc, _ = _closescn(tmp_path, monkeypatch, S.StepFail("x"),
                      RuntimeError("agent down"))
    sc.cleanup()   # must not raise
    assert sc.cleanup_left.startswith("guest barechat")
    assert "agent down" in sc.cleanup_left


def test_close_succeeds_no_session0_call(tmp_path, monkeypatch):
    sc, scripts = _closescn(tmp_path, monkeypatch, None, (0, "STOPPED 1\n"))
    sc.cleanup()
    assert scripts == [] and sc.cleanup_left == ""


def _bsend(monkeypatch, with_button=True, rect=(980, 670, 40, 36),
           available=True):
    from uia_fake import FakeAtspi
    sc = S.Scenario.__new__(S.Scenario)
    sc.env = {}
    at = FakeAtspi(available=available, pid="777")
    if with_button:
        at.add("Send", "push button", rect)
    at.attach(monkeypatch, sc, S)
    return sc, at


def test_b_send_taps_the_named_push_button_with_no_rectangle(monkeypatch):
    sc, at = _bsend(monkeypatch, rect=None)
    tapped = []
    at.on_act = tapped.append
    sc.say = lambda *a: None
    sc.b_send()
    assert [n["name"] for n in tapped] == ["Send"]
    cmd, env = at.calls[0]
    assert "act" in cmd and "--rects" not in cmd and S.B_SEND_NAME in cmd
    assert cmd[cmd.index("--role") + 1] == "push button"
    assert cmd[cmd.index("--pid") + 1] == "777"   # B's own app, its bus
    assert env["DISPLAY"] == ":99"
    assert not hasattr(S.Scenario, "b_send_point")


def test_b_send_name_matches_both_locales_only_as_the_whole_name():
    import re
    for n in ("Send", "send", "Отправить", "отправить"):
        assert re.search(S.B_SEND_NAME, n + "\n", re.I), n
    for n in ("Send file", "Отправить файл"):
        assert not re.search(S.B_SEND_NAME, n + "\n", re.I), n


@pytest.mark.parametrize("kw,why,rc", [
    (dict(with_button=False), "no such node", 1),
    (dict(available=False), "no accessibility bus", 2)])
def test_b_send_miss_fails_with_reason_and_rc(monkeypatch, kw, why, rc):
    sc, _ = _bsend(monkeypatch, **kw)
    sc.say = lambda *a: None
    with pytest.raises(S.StepFail, match=why) as e:
        sc.b_send()
    assert f"rc {rc}" in str(e.value)





# -- the react step's empty-bubble count is a verdict only when bubbles are seen
def _bubble_sc(tmp_path, monkeypatch, nodes):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    fu = FakeUia()
    for n in nodes:
        (fu.edit if n[1].startswith("Message") else fu.add)(*n[:3])
    sc.uia = fu.attach(sc)
    return sc, fu


def _chat_nodes(*extra):
    return [(U.composer_id(), "Message...", (400, 650, 900, 700)), *extra]


def test_empty_own_bubbles_unseen_bubbles_fail_not_pass_vacuously(
        tmp_path, monkeypatch):
    # MSAA: every id empty, so the chat is open (composer by name) but no
    # bubble is in the tree
    sc, fu = _bubble_sc(tmp_path, monkeypatch, [
        ("", "Message...", (400, 650, 900, 700)),
        ("", "hello", (700, 100, 800, 130))])
    with pytest.raises(S.StepFail, match=r"own bubbles not visible over UIA "
                                         r"\(MSAA exposes no bubble id\)"):
        sc.empty_own_bubbles("own bubbles")


def test_empty_own_bubbles_seen_bubbles_are_counted(tmp_path, monkeypatch):
    bid = U.semantics_id("chat", "message-bubble")
    sc, fu = _bubble_sc(tmp_path, monkeypatch, _chat_nodes(
        (bid, "", (700, 100, 900, 150)), ("", "hi", (710, 110, 800, 140)),
        (bid, "", (700, 200, 900, 250))))
    assert sc.empty_own_bubbles("own bubbles") == 1
    fu.nodes[:] = fu.nodes[:2] + fu.nodes[2:3]   # composer, bubble, its text
    assert sc.empty_own_bubbles("own bubbles") == 0


def test_empty_own_bubbles_msaa_footers_count_and_judge(tmp_path, monkeypatch):
    sent = U.arb_names("chatViewSentTimestampDetailsLabel")[0].title() + \
        " 2026-12-05 10:00"
    sc, fu = _bubble_sc(tmp_path, monkeypatch, [
        ("", "Message...", (400, 650, 900, 700)),
        ("", "hello", (700, 100, 900, 120)),
        ("", sent, (700, 130, 800, 178)),
        ("", sent, (700, 330, 800, 378))])      # a footer with no text
    assert sc.empty_own_bubbles("own bubbles") == 1


def _list_tree(sc, rows):
    """The list the app showed at the miss: rows are (type, name) and an
    invites-filter chip; no node carries an AutomationId (MSAA)."""
    fu, listed = sc.uia, sc.room_listed

    def room_listed():   # the dialog's Create button is gone once it is read
        fu.clear()
        for i, (typ, name) in enumerate(rows):
            fu.add("", name, (10, 100 + 60 * i, 400, 150 + 60 * i), typ)
        return listed()
    sc.room_listed = room_listed


def test_chat_list_failure_writes_masked_uia_evidence_and_summary(
        tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["older room"])
    _server_a(sc, {"!r:x": "scen-123456"}, [])
    _list_tree(sc, [("ControlType.Group", "older room"),
                    ("ControlType.Group", "bc_win_wa123456, chat"),
                    ("ControlType.Button", "Invites (2)"),
                    ("ControlType.Text", "x" * 200)])
    with pytest.raises(S.StepFail) as exc:
        sc.chat_list()
    msg = str(exc.value)
    assert "list shows 2 named Group nodes (no row ids): older room | " \
        "<L>, chat" in msg
    assert "invite section present: yes" in msg
    assert "expected name: scen-123456" in msg
    assert "wa123456" not in msg
    lines = (Path(sc.out) / "chat_list-uia.txt").read_text().splitlines()
    assert len(lines) == 4
    assert lines[0] == "Group | older room |  | 10 100 390 50"
    assert lines[1].startswith("Group | <L>, chat | ")
    assert lines[3] == "Text | " + "x" * 80 + " |  | 10 280 390 50"
    assert "wa123456" not in "\n".join(lines)


def test_chat_list_failure_summary_says_no_invite_section(
        tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["older room"])
    _server_a(sc, {"!r:x": "scen-123456"}, [])
    _list_tree(sc, [("ControlType.Group", "older room")])
    with pytest.raises(S.StepFail, match="invite section present: no"):
        sc.chat_list()


def test_chat_list_success_writes_no_uia_evidence(tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["scen-123456"])
    sc.chat_list()
    assert not (Path(sc.out) / "chat_list-uia.txt").exists()


def test_chat_list_failure_keeps_fail_when_evidence_read_raises(
        tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["older room"])
    _server_a(sc, {"!r:x": "scen-123456"}, [])
    real = sc.uia_nodes
    n = {"i": 0}

    def nodes(step):
        if step == "chat_list evidence":
            raise S.StepFail("boom")
        return real(step)
    sc.uia_nodes = nodes
    with pytest.raises(S.StepFail, match="exists on the server.*no UIA "
                                         "evidence: StepFail: boom"):
        sc.chat_list()


def _start_state_sc(monkeypatch, nodes):
    sc = S.Scenario({**ENV, "STAND_OUT": "/nonexistent-o", "sync_wait": 1,
                     "STAND_HOMESERVER": HS})
    sc.say = lambda m: None
    fu = FakeUia()
    for kw in nodes:
        fu.add(**kw)
    fu.attach(sc)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc


@pytest.mark.parametrize("nodes,seen", [
    ([dict(name="BareChat не удалось запустить"),
      dict(name="Повторить", type="ControlType.Button"),
      dict(name="Выйти и сбросить локальные данные",
           type="ControlType.Button")],
     ["Выйти и сбросить локальные данные", "Повторить"]),
    ([dict(name="BareChat could not get its encryption key from the system "
                "secure storage, so it did not create the local store."),
      dict(name="Retry", type="ControlType.Button"),
      dict(name="Sign out and reset local data", type="ControlType.Button")],
     ["Sign out and reset local data", "Retry"]),
    ([dict(id="startup-error.reset", name=""),
      dict(id="startup-error.retry", name="")], ["startup-error.reset"]),
])
def test_start_state_names_the_startup_error_screen(monkeypatch, nodes, seen):
    sc = _start_state_sc(monkeypatch, nodes)
    with pytest.raises(S.StepFail) as e:
        sc.a_start_state(2)
    msg = str(e.value)
    assert msg.startswith("login start state: the app shows its startup error "
                          "screen (secure store key unavailable")
    assert "guest profile/DPAPI, not the sign-in flow" in msg
    for n in seen:
        assert n in msg


def test_start_state_startup_error_names_the_cause(monkeypatch):
    nodes = [dict(name="BareChat could not get its encryption key from the "
                       "system secure storage, so it did not create it."),
             dict(id="startup-error.details", name="  PlatformException: x: "
                  "CryptProtectData failed "),
             dict(name="Retry", type="ControlType.Button"),
             dict(name="Sign out and reset local data",
                  type="ControlType.Button")]
    sc = _start_state_sc(monkeypatch, nodes)
    with pytest.raises(S.StepFail) as e:
        sc.a_start_state(2)
    msg = str(e.value)
    assert "cause: PlatformException: x: CryptProtectData failed" in msg[:200]
    assert "guest profile/DPAPI, not the sign-in flow" in msg
    assert S.startup_error_cause([dict(name="z" * 500)] * 1)[0] == "z" * 200
    assert len(S.startup_error_cause(
        [dict(name=str(i)) for i in range(9)])) == 3


def test_start_state_no_detail_node_means_no_cause_part(monkeypatch):
    sc = _start_state_sc(monkeypatch, [
        dict(name="BareChat could not get its encryption key"),
        dict(name="Retry", type="ControlType.Button")])
    with pytest.raises(S.StepFail) as e:
        sc.a_start_state(2)
    assert str(e.value).startswith("login start state: the app shows its "
                                   "startup error screen (secure store key")
    assert "cause:" not in str(e.value)


def test_start_state_retry_alone_is_not_the_startup_error(monkeypatch):
    sc = _start_state_sc(monkeypatch,
                         [dict(name="Retry", type="ControlType.Button")])
    with pytest.raises(S.StepFail) as e:
        sc.a_start_state(2)
    assert "neither the sign-in form nor the app" in str(e.value)
    assert "startup error" not in str(e.value)


def test_start_state_empty_tree_keeps_the_old_miss(monkeypatch):
    sc = _start_state_sc(monkeypatch, [dict(name="BareChat")])
    with pytest.raises(S.StepFail) as e:
        sc.a_start_state(2)
    assert "neither the sign-in form nor the app" in str(e.value)


# ---- step isolation: the PLAN table and the runner ----------------------

def _fn(seen, name, fail=None):
    def run():
        seen.append(name)
        if fail:
            raise S.StepFail(fail)
    return run


def _plan_run(names, failing=(), reset=None, plan=None):
    """Run the real PLAN over fake steps; -> (result, called, skips)."""
    seen, skips = [], []
    steps = [(n, _fn(seen, n, "broke " + n if n in failing else None))
             for n in names]
    res = S.run_steps(steps, plan, reset=reset,
                      on_skip=lambda n, r: skips.append((n, r)))
    return res, seen, skips


def test_failure_in_restart_block_still_runs_the_reconnect_block():
    res, seen, skips = _plan_run(S.STEPS, failing=("restart",))
    assert res[2] == "restart"
    for n in ("net_cut", "b_send_offline", "net_restore",
              "recv_after_restore", "send_after_restore", "e2ee_reaction"):
        assert n in seen, n
    assert ("e2ee_preview_after_restart", "needs restart") in skips
    assert ("restart_history", "needs restart") in skips


def test_dependent_is_a_skip_with_the_root_and_is_not_called():
    res, seen, skips = _plan_run(S.STEPS, failing=("chat_list",))
    assert "chat_open" not in seen and "encrypt" not in seen
    assert ("chat_open", "needs chat_list") in skips
    # a skip of a skip names the root failure, not the middle step
    assert ("encrypt", "needs chat_list") in skips
    assert ("recv_ba", "needs chat_list") in skips
    assert seen[-1] == "net_restore" or "net_cut" not in seen


def test_reset_after_a_dirty_failure_and_not_after_a_pass():
    calls = []
    _plan_run(S.STEPS, reset=lambda passed: calls.append(set(passed)))
    assert calls == []
    _plan_run(S.STEPS, failing=("edit",),
              reset=lambda passed: calls.append(set(passed)))
    assert len(calls) == 1
    assert {"login", "chat_open", "send_ab"} <= calls[0]
    assert "edit" not in calls[0]


def test_no_reset_after_a_failure_that_is_not_dirty():
    calls = []
    _plan_run(S.STEPS, failing=("b_send_offline",),
              reset=lambda passed: calls.append(1))
    assert calls == []


def test_failing_reset_skips_the_rest_with_the_reason():
    def bad(passed):
        raise S.StepFail("the sign-in form after the relaunch")
    res, seen, skips = _plan_run(S.STEPS, failing=("reply",), reset=bad)
    assert seen[-1] == "reply"
    want = "reset failed after reply: the sign-in form after the relaunch"
    assert ("settings", want) in skips and ("restart", want) in skips
    assert res[2] == "reply"


def test_net_restore_runs_when_net_cut_ran_even_if_b_send_offline_failed():
    res, seen, skips = _plan_run(S.STEPS, failing=("b_send_offline",))
    assert "net_restore" in seen
    assert ("recv_after_restore", "needs b_send_offline") in skips


def test_net_restore_runs_after_a_failed_net_cut():
    res, seen, skips = _plan_run(S.STEPS, failing=("net_cut",))
    assert "net_restore" in seen   # net_cut was run (and failed)
    assert ("b_send_offline", "needs net_cut") in skips


def test_net_restore_is_not_called_when_a_failed_reset_stopped_before_the_cut():
    def bad(passed):
        raise S.StepFail("no")
    res, seen, skips = _plan_run(S.STEPS, failing=("edit",), reset=bad)
    assert "net_cut" not in seen and "net_restore" not in seen   # nothing cut
    assert res[2] == "edit"


def test_net_restore_is_skipped_when_net_cut_never_ran():
    res, seen, skips = _plan_run(S.STEPS, failing=("chat_open",))
    assert "net_restore" not in seen
    assert ("net_restore", "needs chat_open") in skips


def test_first_failure_is_the_reported_one_and_others_are_counted():
    res, seen, skips = _plan_run(S.STEPS, failing=("send_ab", "restart",
                                                   "net_cut"))
    ok, done, failed, reason = res
    assert (ok, failed, reason) == (False, "send_ab", "broke send_ab")
    assert res.other_failed == 2
    line = S.summary_line(ok, done, failed, reason, len(skips),
                          res.other_failed)
    assert line.startswith("SCENARIO: FAIL step=send_ab broke send_ab")
    assert line.endswith(f"skipped={len(skips)} other_failed=2")
    assert " failed=" not in line   # push_build.sh reads that token
    assert S.summary_line(False, 1, "x", "r") == "SCENARIO: FAIL step=x r"


def test_withdraw_is_skipped_when_the_reaction_step_was_skipped():
    res, seen, skips = _plan_run(S.STEPS, failing=("recv_after_restore",))
    assert ("e2ee_reaction", "needs recv_after_restore") in skips
    assert ("e2ee_reaction_withdraw", "needs recv_after_restore") in skips


def test_room_step_resets_first_when_a_skip_left_the_screen_unknown():
    calls = []
    # restart_history is skipped (recv_ba failed -> reset), then the reset
    # worked: the screen is known again, no second reset before net_cut
    _plan_run(S.STEPS, failing=("recv_ba",),
              reset=lambda passed: calls.append(1))
    n_after_failure = len(calls)
    # a failure that is not dirty (reaction) leaves the screen unknown: the
    # first media step, which expects the open room, resets first
    calls.clear()
    names = S.STEPS + S.MEDIA_STEPS[:1]
    _plan_run(names, failing=("e2ee_reaction",),
              reset=lambda passed: calls.append(1))
    assert n_after_failure >= 1 and len(calls) == 1


def test_plan_covers_every_step_and_media_name_and_needs_are_earlier():
    cut = S.STEPS.index("restart_history") + 1   # the agent steps sit after the restart block
    order = (S.STEPS[:cut] + S.stand_agent.STEP_NAMES + S.STEPS[cut:]
             + S.MEDIA_STEPS)
    assert len(set(order)) == len(order)
    assert set(S.PLAN) == set(order)
    assert set(S.MEDIA_STEPS) == (
        set(stand_media.STEP_NAMES) | set(stand_media.SEND_STEP_NAMES)
        | set(stand_media.OFFLINE_STEP_NAMES)
        | set(stand_media.LARGE_STEP_NAMES))
    for i, n in enumerate(order):
        entry = S.PLAN[n]
        for need in entry["needs"] + entry.get("after_attempt", ()):
            assert need in order[:i], f"{n} needs {need}, not an earlier step"


def test_scenario_steps_names_are_all_in_the_plan(monkeypatch, tmp_path):
    monkeypatch.setenv("STAND_MEDIA", "1")
    monkeypatch.setenv(stand_media.LARGE_ENV, "1")
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    names = [n for n, _ in sc.steps()]
    assert names and all(n in S.PLAN for n in names)


def test_skip_row_is_recorded_as_a_skip_row(tmp_path, monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.skip_row("chat_open", "needs chat_list")
    assert sc.rows == [("chat_open", "SKIP", "-")]
    assert sc.skipped == ["chat_open"]


# -- room settings: the wheel scroll runs only when the Enable button is missing
def _reveal_sc(monkeypatch, reads):
    import uia_reader as U
    sc = S.Scenario.__new__(S.Scenario)
    reads = list(reads)
    log = []
    sc.uia_nodes = lambda step: (log.append(("read", step)), reads.pop(0))[1]
    sc.gi = lambda *a, **k: log.append(a)
    sc.say = lambda m: log.append(("say", m))
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    enable = {"id": U.semantics_id("room-settings", "enable-encryption"),
              "type": "ControlType.Button", "name": "", "box": (0, 0, 9, 9),
              "offscreen": False, "value": "", "focus": False}
    other = dict(enable, id="", name="ACL")
    return sc, log, enable, other


def test_room_settings_with_enable_in_view_never_scrolls(monkeypatch):
    sc, log, enable, other = _reveal_sc(monkeypatch, [])
    sc.uia_nodes = lambda step: (log.append(("read", step)), [other, enable])[1]
    sc.room_settings_reveal_enable()
    assert not any(e[0] == "scroll" for e in log)
    assert any(e[0] == "say" and "2 nodes" in e[1] for e in log)


def test_room_settings_without_enable_scrolls_and_logs_both_sizes(monkeypatch):
    sc, log, enable, other = _reveal_sc(monkeypatch, [])
    reads = [[other] * 86, [other] * 5]
    sc.uia_nodes = lambda step: (log.append(("read", step)), reads.pop(0))[1]
    sc.room_settings_reveal_enable()
    # over the page column (the node boxes here are 0-9 wide), not the fixed x 640
    scrolls = [e for e in log if e[0] == "scroll"]
    assert len(scrolls) == 1 and scrolls[0][1] == 4 and scrolls[0][3] == 25
    says = [e[1] for e in log if e[0] == "say"]
    assert any("86 nodes" in m for m in says) and any("5 nodes" in m for m in says)


def test_run_ends_its_guest_worker_and_logs_the_step_totals(tmp_path, monkeypatch):
    import guest_worker
    stopped = []
    monkeypatch.setattr(guest_worker, "stop_worker", lambda run=None: stopped.append(run))
    guest = FakeGuest()
    sc = _scenario(tmp_path, guest, monkeypatch)
    line, rc = _run(sc, [("login", lambda: None)])
    assert stopped == [sc.worker_run] and sc.worker_run
    assert os.environ.get("BC_GUEST_WORKER_RUN") is None   # the run's variable does not outlive it
    assert any(ln.startswith("steps total wall_ms=") for ln in open(sc.log).read().splitlines())
