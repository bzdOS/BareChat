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
import os
import shutil
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402

ENV = {k: "x" for k in S.REQUIRED_ENV}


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


def test_first_failure_stops_the_run_and_names_the_step():
    seen = []

    def boom():
        raise S.StepFail("B did not show\nA's message")
    steps = [("one", lambda: seen.append(1)), ("two", boom),
             ("three", lambda: seen.append(3))]
    ok, done, failed, reason = S.run_steps(steps)
    assert (ok, done, failed, seen) == (False, 1, "two", [1])
    line = S.summary_line(ok, done, failed, reason)
    assert line == "SCENARIO: FAIL step=two B did not show A's message"
    assert "\n" not in line


def test_unexpected_exception_is_a_failed_step_not_a_crash():
    ok, done, failed, reason = S.run_steps([("a", lambda: 1 / 0)])
    assert not ok and failed == "a" and "ZeroDivisionError" in reason


def test_step_order_is_the_documented_scenario():
    assert S.STEPS == ("register", "login", "chat_list", "chat_open",
                       "encrypt", "b_join", "recv_ba", "send_ab", "edit",
                       "reply", "settings", "restart", "restart_history",
                       "net_cut", "b_send_offline", "net_restore",
                       "recv_after_restore", "send_after_restore")


def test_blocks_come_in_order_and_the_cut_is_the_last_block():
    assert [b for b, _ in S.BLOCKS] == ["signin", "messages", "restart",
                                        "reconnect"]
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


def test_login_form_is_recognised_by_its_logo_word():
    assert S.login_form_visible("x barechat y")
    assert not S.login_form_visible("scen-12 room list")


def _image(tmp_path, text):
    from PIL import Image, ImageDraw, ImageFont
    img = Image.new("RGB", (1280, 720), (250, 250, 250))
    font = None
    for cand in ("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
                 "/usr/share/fonts/dejavu/DejaVuSans.ttf"):
        if os.path.exists(cand):
            font = ImageFont.truetype(cand, 40)
    if font is None:
        pytest.skip("no TrueType font")
    ImageDraw.Draw(img).text((300, 300), text, fill=(0, 0, 0), font=font)
    path = str(tmp_path / "f.png")
    img.save(path)
    return path


@pytest.mark.skipif(shutil.which("tesseract") is None, reason="no tesseract")
def test_ocr_finds_text_that_is_there_and_not_text_that_is_not(tmp_path):
    p = _image(tmp_path, "hello from B")
    text = S.ocr(p)
    assert S.contains(text, "hello from b")        # the defect-free side
    assert not S.contains(text, "reply from a")    # and the absent side
    assert not S.contains(S.ocr(_image(tmp_path, "")), "hello from b")


def test_free_display_skips_taken_numbers_and_gives_up():
    taken = {S.x_lock(200), S.x_socket(201)}
    assert S.free_display(lambda p: p in taken) == ":202"
    with pytest.raises(S.StepFail):
        S.free_display(lambda p: True)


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


class FakeGuest:
    """The guest's firewall as a set of rule names, behind Scenario.ps."""

    def __init__(self, removal_works=True):
        self.rules = set()
        self.removal_works = removal_works

    def ps(self, script):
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
    sc.gi = lambda *a, **k: "OK"
    sc.frame_a = lambda name: _fake_frame(sc, name)
    return sc


def _fake_frame(sc, name):
    path = os.path.join(sc.out, f"{name}-{sc.run}.png")
    open(path, "wb").write(b"png")
    sc.last_frame = path
    return path


def _run(sc, steps):
    sc.steps = lambda: [(n, sc.wrapped(i + 1, n, fn))
                        for i, (n, fn) in enumerate(steps)]
    return sc.execute()


def test_failing_step_after_the_cut_still_removes_the_rule(tmp_path,
                                                           monkeypatch):
    guest = FakeGuest()
    sc = _scenario(tmp_path, guest, monkeypatch)

    def boom():
        raise S.StepFail("B did not show it")
    line, rc = _run(sc, [("net_cut", sc.net_cut), ("boom", boom)])
    assert (line, rc) == ("SCENARIO: FAIL step=boom B did not show it", 1)
    assert guest.rules == set() and sc.fw_name is None


def test_rule_that_cannot_be_removed_is_a_cleanup_failure(tmp_path,
                                                          monkeypatch):
    guest = FakeGuest(removal_works=False)
    sc = _scenario(tmp_path, guest, monkeypatch)
    line, rc = _run(sc, [("net_cut", sc.net_cut)])
    assert (line, rc) == ("SCENARIO: FAIL cleanup firewall", 1)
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


def test_stand_address_must_be_an_ip_literal():
    assert S.stand_address("http://" + ".".join(["10", "0", "0", "7"])
                           + ":8448") == ".".join(["10", "0", "0", "7"])
    with pytest.raises(S.StepFail):
        S.stand_address("http://stand.example:8448")


def test_table_has_a_row_with_a_frame_for_every_step(tmp_path, monkeypatch):
    guest = FakeGuest()
    sc = _scenario(tmp_path, guest, monkeypatch)
    quiet = lambda: None
    steps = [(n, quiet) for n in S.STEPS if n not in ("net_cut", "net_restore")]
    steps.insert(S.STEPS.index("net_cut"), ("net_cut", sc.net_cut))
    steps.insert(S.STEPS.index("net_restore"), ("net_restore", sc.net_restore))
    line, rc = _run(sc, steps)
    assert (line, rc) == (f"SCENARIO: OK steps={len(S.STEPS)}", 0)
    rows = [r.split("\t") for r in
            open(os.path.join(sc.out, "steps.tsv")).read().splitlines()]
    assert rows[0] == ["step", "result", "frame"]
    assert [r[0] for r in rows[1:]] == list(S.STEPS)
    for _, result, frame in rows[1:]:
        assert result == "OK" and os.path.isfile(frame)


def test_failed_step_row_has_its_frame_and_the_run_stops(tmp_path,
                                                         monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)

    def boom():
        raise S.StepFail("nope")
    line, rc = _run(sc, [("one", lambda: None), ("two", boom),
                         ("three", lambda: None)])
    assert rc == 1 and line == "SCENARIO: FAIL step=two nope"
    rows = [r.split("\t") for r in
            open(os.path.join(sc.out, "steps.tsv")).read().splitlines()[1:]]
    assert [(r[0], r[1]) for r in rows] == [("one", "OK"), ("two", "FAIL")]
    assert all(os.path.isfile(r[2]) for r in rows)
