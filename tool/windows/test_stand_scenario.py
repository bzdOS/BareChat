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
import time
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}

# The old fixed login points, now only the fake locator's answer for the
# scenario tests that run on frames which are not images: the scenario clicks
# the centre of whatever find_login_fields returns, and the fake returns the
# boxes of the old layout (A: frame 01c, B: frame 06a-b-login of a real run).
OLD_A_FIELDS = {"server": (701, 187, 1090, 235), "user": (701, 300, 1090, 346),
                "password": (701, 360, 1090, 413)}
OLD_B_FIELDS = {"server": (701, 156, 1090, 204), "user": (701, 269, 1090, 315),
                "password": (701, 329, 1090, 383)}
OLD_LOGIN_SERVER = S.field_centre(OLD_A_FIELDS["server"])
OLD_LOGIN_USER = S.field_centre(OLD_A_FIELDS["user"])
OLD_LOGIN_PASSWORD = S.field_centre(OLD_A_FIELDS["password"])
OLD_B_LOGIN_USER = S.field_centre(OLD_B_FIELDS["user"])
OLD_B_LOGIN_PASSWORD = S.field_centre(OLD_B_FIELDS["password"])
OLD_B_USER_BOX = S.field_crop("user", OLD_B_FIELDS["user"])
OLD_B_PASSWORD_BOX = S.field_crop("password", OLD_B_FIELDS["password"])
OLD_LOGIN_SERVER_BOX = S.field_crop("server", OLD_A_FIELDS["server"])
OLD_LOGIN_USER_BOX = S.field_crop("user", OLD_A_FIELDS["user"])
OLD_LOGIN_PASSWORD_BOX = S.field_crop("password", OLD_A_FIELDS["password"])
REAL_FIND_LOGIN_FIELDS = S.find_login_fields
REAL_FIELD_FOCUSED = S.field_focused
REAL_FIND_GROUP_CREATE = S.find_group_create
REAL_FILL_GROUP_DIALOG = S.Scenario.fill_group_dialog


@pytest.fixture(autouse=True)
def _plain_group_dialog(monkeypatch):
    # chat_list tests run on frames which are names, not images: the dialog
    # fill is the plain click and type of before; its own tests below use
    # REAL_FILL_GROUP_DIALOG on drawn frames
    def plain(self):
        self.click(S.GROUP_NAME)
        self.type_a(self.room)
        self.click(S.GROUP_INVITE)
        self.type_a(f"@{self.user(self.ub)}:{self.server_domain()}")
    monkeypatch.setattr(S.Scenario, "fill_group_dialog", plain)


REAL_GROUP_DIALOG_OPEN = S.Scenario.group_dialog_open


@pytest.fixture(autouse=True)
def _no_group_dialog_after_create(monkeypatch):
    # chat_list tests run on frames which are names, not images: the dialog
    # is gone after Create; the tests of the check use REAL_GROUP_DIALOG_OPEN
    monkeypatch.setattr(S.Scenario, "group_dialog_open",
                        lambda self, path: False)


REAL_SEND_B = S.Scenario.send_b


@pytest.fixture(autouse=True)
def _plain_send_b(monkeypatch):
    # frames of the step tests are names, not images: send_b is the plain
    # click, type and Return of before; its own tests use REAL_SEND_B
    def plain(self, text, prefix="07"):
        self.click_b(S.B_COMPOSER)
        self.type_b(text)
        self.xdo("key", "Return")
    monkeypatch.setattr(S.Scenario, "send_b", plain)


REAL_TYPE_COMPOSER = S.Scenario.type_composer


@pytest.fixture(autouse=True)
def _plain_composer(monkeypatch):
    # the step tests run on frames which are names, not images: the composer
    # typing is the plain click and type of before; the tests of
    # type_composer itself use REAL_TYPE_COMPOSER on drawn frames
    def plain(self, text, click=True, expect=None):
        if click:
            self.click(S.COMPOSER)
        self.type_a(text)
    monkeypatch.setattr(S.Scenario, "type_composer", plain)


@pytest.fixture(autouse=True)
def _fake_login_locator(monkeypatch):
    def fake(path, names=("server", "user", "password")):
        boxes = OLD_B_FIELDS if "-b-" in str(path) else OLD_A_FIELDS
        return {n: boxes[n] for n in names}
    monkeypatch.setattr(S, "find_login_fields", fake)


@pytest.fixture(autouse=True)
def _fake_focus_check(monkeypatch):
    # frames of the login-flow tests are names, not images
    monkeypatch.setattr(S, "field_focused", lambda path, box: True)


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


def test_login_form_is_proven_by_homeserver_text_not_the_splash():
    # the empty field reads its example hint, the filled one its address
    # (frames 01-start / 01a-server-typed of the 28.11 run); a lost "h" of
    # the scheme is a real read and still carries "://"
    assert S.login_form_visible(
        "BareChat Домашний сервер https://example.org Войти")
    assert S.login_form_visible(
        "Домашний сервер http://10.0.0.7:8448 Войти")
    assert S.login_form_visible("Домашний сервер ttp://10.0.0.7:8448")
    # the splash shows the same logo word and must not pass for the form
    assert not S.login_form_visible("BareChat Starting BareChat...")
    assert not S.login_form_visible("scen-12 room list")
    # unfocused empty form: only the title is Latin (frame 11a of 29.11)
    assert S.login_form_visible("Вход в BareChat Домашний сервер Войти")
    assert S.login_form_visible("Bxog 6 BareChat Domawnni cepsep")


LOGIN_UNFOCUSED_FRAME = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                     "testdata", "login_form_unfocused.png")


def test_real_unfocused_login_frame_is_the_form():
    """Real frame, read as caller login() reads it. Needs tesseract."""
    if shutil.which("tesseract") is None:
        pytest.skip("tesseract is missing")
    body = S.ocr(LOGIN_UNFOCUSED_FRAME, (0, 40, 1280, 665), lang="rus+eng")
    assert S.login_form_visible(body), body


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


class FakeB:
    """Side B's screen: a window shows first, the form only after form_after
    frames; typed text lands in the field only once the form is on screen."""

    def __init__(self, sc, lose_first=0, window_after=0, form_after=0,
                 password_lands=True):
        self.calls, self.lose = [], lose_first
        self.searches, self.window_after = 0, window_after
        self.frames, self.form_after = 0, form_after
        self.typed, self.logged_in, self.probed = [], False, False
        self.moved = None
        self.password_lands, self.first_type_frames = password_lands, None
        sc.disp, sc.pid_b = ":99", 1
        sc.xdo = self.xdo
        sc.type_b = lambda text, delay=25: self.xdo("type", text)
        sc.b_window = self.window
        sc.frame_b = self.frame
        sc.ocr_text = lambda name: self.text()

    def window(self):
        self.searches += 1
        return "77" if self.searches > self.window_after else None

    def frame(self, name):
        self.frames += 1
        return name

    def form(self):
        return not self.logged_in and self.frames >= self.form_after

    def text(self):
        if self.logged_in:
            return "scen- room list " + " ".join(self.typed)
        # unfocused: label only; focused and empty: hint; after the probe the
        # masked dot replaces the hint and the label floats up
        pw = ("пароль " if self.probed or self.moved != tuple(
            map(str, OLD_B_LOGIN_PASSWORD)) else "ваш пароль ")
        head = ("домашний сервер https://example.org "
                + pw) if self.form() else "loading "
        return head + " ".join(self.typed)

    def crop_text(self, box):
        # a field crop: the username field holds what was typed, the password
        # field shows its hint until the probe has landed in it, then a dot
        if box == OLD_B_USER_BOX:
            return " ".join(self.typed)
        return "" if self.probed else "ваш пароль"

    def xdo(self, *args, stdin=None):
        self.calls.append(args)
        if args[0] == "mousemove":
            self.moved = tuple(args[1:3])
        if args[0] == "type":
            if self.first_type_frames is None:
                self.first_type_frames = self.frames
            # the probe, after a click on the password field, lands masked
            if args[1] == S.PROBE and self.moved == tuple(
                    map(str, OLD_B_LOGIN_PASSWORD)):
                self.probed = True
            elif self.lose > 0:
                self.lose -= 1
            elif self.form():
                self.typed.append(args[1])
        elif args[0] == "key" and args[1] == "Return" and self.form() \
                and self.password_lands:
            self.logged_in = True


def _b(tmp_path, monkeypatch, **kw):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    fb = FakeB(sc, **kw)
    monkeypatch.setattr(S, "ocr", lambda name, box=None, *a, **k:
                        fb.crop_text(box) if box in (
                            OLD_B_USER_BOX, OLD_B_PASSWORD_BOX) else fb.text())
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, fb


def test_b_waits_for_its_window_then_focuses_it(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch, window_after=2)
    sc.b_focus()
    assert fb.searches == 3
    assert ("windowfocus", "--sync", "77") in fb.calls


def test_b_without_a_window_is_a_clear_failure(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch, window_after=10 ** 9)
    monkeypatch.setattr(S, "B_START_WAIT", 0)
    with pytest.raises(S.StepFail, match="no window"):
        sc.b_focus()


def test_b_login_lost_once_is_retyped_and_seen(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch, lose_first=1)
    sc.b_type_user("bc_win_wb1")
    assert [a for a in fb.calls if a[0] == "type"] == [
        ("type", "bc_win_wb1")] * 2


def test_b_login_never_landing_fails_after_three_tries(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch, lose_first=99)
    with pytest.raises(S.StepFail, match="not in the field after 3"):
        sc.b_type_user("bc_win_wb1")
    assert len([a for a in fb.calls if a[0] == "type"]) == 3


def test_b_sign_in_waits_for_the_form_not_only_the_window(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch, form_after=3)
    monkeypatch.setattr(sc, "secret", lambda suffix: "pw")
    monkeypatch.setattr(S, "LOGIN_WAIT", 0)
    sc.b_sign_in()
    assert fb.first_type_frames is not None
    assert fb.first_type_frames >= 3
    assert fb.logged_in


def test_b_without_the_form_is_a_clear_failure(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch, form_after=10 ** 9)
    monkeypatch.setattr(S, "B_START_WAIT", 0)
    with pytest.raises(S.StepFail, match="sign-in form"):
        sc.b_form()


def test_b_sign_in_fails_when_the_form_does_not_go_away(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch, password_lands=False)
    monkeypatch.setattr(sc, "secret", lambda suffix: "pw")
    monkeypatch.setattr(S, "LOGIN_WAIT", 0)
    with pytest.raises(S.StepFail, match="still on screen"):
        sc.b_sign_in()


def test_b_sign_in_fails_as_input_not_delivered_when_no_masks_are_seen(
        tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch)
    monkeypatch.setattr(sc, "secret", lambda suffix: "pw")
    monkeypatch.setattr(S, "count_masks", lambda path, box: 0)
    with pytest.raises(S.StepFail, match="input_not_delivered"):
        sc.b_sign_in()
    assert ("key", "Return") not in fb.calls


def test_b_sign_in_presses_return_once_the_password_masks_are_seen(
        tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch)
    monkeypatch.setattr(sc, "secret", lambda suffix: "pw")
    monkeypatch.setattr(S, "count_masks", lambda path, box: 2)
    sc.b_sign_in()
    assert ("key", "Return") in fb.calls
    assert fb.logged_in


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
    sc = _scenario(tmp_path, guest, monkeypatch)

    def boom():
        raise S.StepFail("B did not show it")
    line, rc = _run(sc, [("net_cut", sc.net_cut), ("boom", boom)])
    assert (_bare(line), rc) == ("SCENARIO: FAIL step=boom B did not show it", 1)
    assert guest.rules == set() and sc.fw_name is None


def test_rule_that_cannot_be_removed_is_a_cleanup_failure(tmp_path,
                                                          monkeypatch):
    guest = FakeGuest(removal_works=False)
    sc = _scenario(tmp_path, guest, monkeypatch)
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
    assert (_bare(line), rc) == (f"SCENARIO: OK steps={len(S.STEPS)}", 0)
    rows = [r.split("\t") for r in
            open(os.path.join(sc.out, "steps.tsv")).read().splitlines()]
    assert rows[0] == ["step", "result", "frame", "ms"]
    assert [r[0] for r in rows[1:]] == list(S.STEPS) + [S.PASSWORD_STEP]
    for name, result, frame, ms in rows[1:]:
        assert result == "OK" and ms == ""
        assert name == S.PASSWORD_STEP or os.path.isfile(frame)


def test_failed_step_row_has_its_frame_and_the_run_stops(tmp_path,
                                                         monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)

    def boom():
        raise S.StepFail("nope")
    line, rc = _run(sc, [("one", lambda: None), ("two", boom),
                         ("three", lambda: None)])
    assert rc == 1 and _bare(line) == "SCENARIO: FAIL step=two nope"
    rows = [r.split("\t") for r in
            open(os.path.join(sc.out, "steps.tsv")).read().splitlines()[1:]]
    assert [(r[0], r[1]) for r in rows] == [("one", "OK"), ("two", "FAIL"),
                                          (S.PASSWORD_STEP, "OK")]
    assert all(os.path.isfile(r[2]) for r in rows[:2])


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


def test_empty_bubble_is_a_bubble_with_only_time_and_status_lines(tmp_path):
    assert S.own_bubble_lines(_bubbles(tmp_path, [3, 3])) == [3, 3]
    assert S.empty_own_bubbles(_bubbles(tmp_path, [3, 3], "c.png")) == 0
    assert S.empty_own_bubbles(_bubbles(tmp_path, [3, 2], "d.png")) == 1
    assert S.empty_own_bubbles(_bubbles(tmp_path, [], "e.png")) == 0
    # a bubble that scrolls out of view is not an empty one
    assert S.empty_own_bubbles(_bubbles(tmp_path, [3], "f.png")) == 0


def test_reaction_chip_is_a_blue_strip_in_the_left_half(tmp_path):
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (1280, 720), (250, 250, 250))
    p0 = str(tmp_path / "n.png")
    img.save(p0)
    ImageDraw.Draw(img).rounded_rectangle((260, 170, 300, 200), 8,
                                          fill=(30, 90, 200))
    p1 = str(tmp_path / "y.png")
    img.save(p1)
    assert S.reaction_chip_height(p0) == 0
    assert S.reaction_chip_height(p1) >= 15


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
    sc.click_menu_item = lambda label: None   # the menu is OCRed elsewhere
    monkeypatch.setattr(S, "find_group_create", lambda p: S.GROUP_CREATE)
    monkeypatch.setattr(S, "ocr", lambda p, box=None, scale=2: sc.room)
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


def test_row_y_is_the_middle_of_the_matching_word_at_screen_scale():
    tsv = _tsv((100, 20, "other"), (300, 40, "Scen-7"))
    assert S.row_y_from_tsv(tsv, "scen-7") == (300 + 40 // 2) // 2
    assert S.row_y_from_tsv(tsv, "absent") is None
    short = _tsv((300, 40, "scen-7")) + "\n1\t2\t3\tscen-7"
    assert S.row_y_from_tsv(short, "nope") is None
    assert S.row_y_from_tsv("h\n1\t2\t3\tscen-7", "scen-7") is None


def _room_scenario(tmp_path, monkeypatch, tsv):
    from PIL import Image
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    png = str(tmp_path / "list.png")
    Image.new("RGB", (20, 20)).save(png)
    sc.frame_a = lambda name: png
    clicks = []
    sc.click = clicks.append
    monkeypatch.setattr(S.subprocess, "run", lambda *a, **k:
                        type("R", (), {"stdout": tsv})())
    return sc, clicks


def test_open_room_clicks_the_found_row(tmp_path, monkeypatch):
    sc, clicks = _room_scenario(tmp_path, monkeypatch,
                                _tsv((300, 40, "x"), (500, 60, "SCEN-ROW")))
    sc.room = "scen-row"
    sc.open_room()
    assert clicks == [(S.FIRST_ROOM[0], (500 + 30) // 2)]


def test_open_room_without_the_room_is_a_failed_step(tmp_path, monkeypatch):
    sc, clicks = _room_scenario(tmp_path, monkeypatch, _tsv((300, 40, "x")))
    with pytest.raises(S.StepFail, match="not in the list"):
        sc.open_room()
    assert clicks == []


def _react_scenario(tmp_path, monkeypatch, after, preview_ok=True,
                    bubbles=(0, 0), page=("1 reaction",), chip=20):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room, sc.ua, sc.ub = "scen-0", "wa1", "wb1"
    sc.secret = lambda s: "pw"
    sc.api = Api([[_ev("m.room.encrypted", eid="old")], after])
    counts = iter(bubbles)
    monkeypatch.setattr(S, "empty_own_bubbles", lambda p: next(counts))
    monkeypatch.setattr(S, "reaction_chip_height", lambda p: chip)
    monkeypatch.setattr(S, "find_reaction_emoji", lambda p, y, **k: (290, 274))
    monkeypatch.setattr(S, "find_peer_bubble", lambda p, **k: (352, 320))
    # B's frame is not an image here: only the word signal is in play
    monkeypatch.setattr(S, "find_b_reaction_chip", lambda p: None)
    monkeypatch.setattr(S, "ocr", lambda p, box=None, scale=2, lang="eng":
                        " ".join(page))
    sc.frame_b = lambda name: _fake_frame(sc, name)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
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


def test_reaction_step_closes_the_panel_with_esc_before_the_checks(
        tmp_path, monkeypatch):
    """Esc follows the emoji click: the open panel sits over the bubble and
    would intercept the withdraw click."""
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")])
    calls = []
    sc.gi = lambda *a, **k: calls.append(a) or "OK"
    sc.e2ee_reaction()
    assert ("key", "Escape") in calls
    assert calls.index(("key", "Escape")) > calls.index(("click", 290, 274))


def test_reaction_step_sends_no_escape_when_the_row_is_already_closed(
        tmp_path, monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")])
    rows = iter([(290, 274), None])   # toolbar open, then closed by the click
    monkeypatch.setattr(S, "find_reaction_emoji", lambda p, y, **k: next(rows))
    calls = []
    sc.gi = lambda *a, **k: calls.append(a) or "OK"
    sc.e2ee_reaction()
    assert ("click", 290, 274) in calls
    assert ("key", "Escape") not in calls


def _swallowed_click(tmp_path, monkeypatch, chunks, rows):
    """The emoji click may be swallowed. chunks: B's /messages answers after
    the first read; rows: answers of find_reaction_emoji, then None."""
    sc = _react_scenario(tmp_path, monkeypatch, [])
    sc.api = Api([[_ev("m.room.encrypted", eid="old")]] + chunks)
    rows = iter(rows)
    monkeypatch.setattr(S, "find_reaction_emoji",
                        lambda p, y, **k: next(rows, None))
    calls = []
    sc.gi = lambda *a, **k: calls.append(a) or "OK"
    return sc, calls


def test_swallowed_emoji_click_is_repeated_once_when_nothing_was_sent(
        tmp_path, monkeypatch):
    """Run 20261204T122942Z: row open after the click, no event from A. The
    first click is lost; the second one reacts."""
    new = [_ev("m.room.encrypted", eid="n"), _ev("m.room.encrypted", eid="old")]
    old = [_ev("m.room.encrypted", eid="old")]
    # reads: before, check after the first click, then the wire polling
    sc, calls = _swallowed_click(
        tmp_path, monkeypatch, [old, new],
        # 16b row, 16c-panel open, 16c-retry row, 16c-panel2 closed
        [(290, 274), (290, 274), (290, 274), None])
    sc.e2ee_reaction()
    assert calls.count(("click", 290, 274)) == 2
    assert ("key", "Escape") not in calls


def test_open_row_with_the_event_already_sent_is_not_clicked_again(
        tmp_path, monkeypatch):
    """A slow tap that did send must not be toggled off by a second click."""
    new = [_ev("m.room.encrypted", eid="n"), _ev("m.room.encrypted", eid="old")]
    sc, calls = _swallowed_click(
        tmp_path, monkeypatch, [new], [(290, 274), (290, 274), (290, 274)])
    sc.e2ee_reaction()
    assert calls.count(("click", 290, 274)) == 1


def test_swallowed_click_twice_still_fails_naming_point_1(tmp_path,
                                                          monkeypatch):
    old = [_ev("m.room.encrypted", eid="old")]
    sc, calls = _swallowed_click(
        tmp_path, monkeypatch, [old], [(290, 274)] * 6)
    with pytest.raises(S.StepFail, match="point 1"):
        sc.e2ee_reaction()
    assert calls.count(("click", 290, 274)) == 2   # never more than one retry


def _menu_race(tmp_path, monkeypatch, rows, menu):
    """rows: answers of find_reaction_emoji in order; menu: answers of
    message_menu_open. Returns the scenario and the list of gi calls."""
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")])
    rows, menu = iter(rows), iter(menu)
    monkeypatch.setattr(S, "find_reaction_emoji",
                        lambda p, y, **k: next(rows, None))
    monkeypatch.setattr(S, "message_menu_open", lambda p: next(menu, False))
    calls = []
    sc.gi = lambda *a, **k: calls.append(a) or "OK"
    return sc, calls


def test_menu_race_row_found_first_sends_no_escape_for_it(tmp_path,
                                                          monkeypatch):
    # the row is there at once; the later "still open" check sees it closed
    sc, calls = _menu_race(tmp_path, monkeypatch,
                           [(290, 274), None], [True])
    sc.e2ee_reaction()
    assert ("key", "Escape") not in calls


def test_menu_race_open_menu_gets_one_escape_then_the_hover_bar(
        tmp_path, monkeypatch):
    sc, calls = _menu_race(tmp_path, monkeypatch,
                           [None, (290, 274), None], [True])
    sc.e2ee_reaction()
    assert calls.count(("key", "Escape")) == 1
    assert calls.index(("key", "Escape")) < calls.index(("click", 290, 274))


def test_menu_race_no_row_and_no_menu_fails_without_escape(tmp_path,
                                                          monkeypatch):
    sc, calls = _menu_race(tmp_path, monkeypatch, [None], [False])
    with pytest.raises(S.StepFail, match="no row of emoji after the right"):
        sc.e2ee_reaction()
    assert ("key", "Escape") not in calls


def test_menu_race_menu_open_and_still_no_row_fails_after_one_escape(
        tmp_path, monkeypatch):
    sc, calls = _menu_race(tmp_path, monkeypatch, [None, None], [True, True])
    with pytest.raises(S.StepFail, match="no row of emoji after the right"):
        sc.e2ee_reaction()
    assert calls.count(("key", "Escape")) == 1


REAL_FRAMES = "/var/lib/barechat-autobuild/master"
MENU_OPEN_PNG = (REAL_FRAMES + "/windows/scn/20261204T045738Z-2016092/"
                 "16b-toolbar-075738.png")
HOVER_BAR_PNG = ("/var/lib/barechat-autobuild/master.fail-488d7120-"
                 "20261204T032645Z/windows/scn/20261204T030814Z-3514168/"
                 "16b-toolbar-060814.png")


@pytest.mark.skipif(not os.path.exists(MENU_OPEN_PNG),
                    reason="autobuild frame pruned")
def test_message_menu_open_true_on_the_real_menu_frame():
    assert S.message_menu_open(MENU_OPEN_PNG) is True


@pytest.mark.skipif(not os.path.exists(HOVER_BAR_PNG),
                    reason="autobuild frame pruned")
def test_message_menu_open_false_on_the_real_hover_bar_frame():
    assert S.message_menu_open(HOVER_BAR_PNG) is False


def test_message_menu_open_on_synthetic_frames(tmp_path):
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (1280, 720), (249, 249, 249))
    p = str(tmp_path / "plain.png")
    img.save(p)
    assert S.message_menu_open(p) is False
    ImageDraw.Draw(img).rectangle((364, 40, 644, 655), fill=(238, 238, 238))
    p = str(tmp_path / "menu.png")
    img.save(p)
    assert S.message_menu_open(p) is True
    img = Image.new("RGB", (1280, 720), (249, 249, 249))
    ImageDraw.Draw(img).rectangle((364, 300, 644, 400), fill=(238, 238, 238))
    p = str(tmp_path / "short.png")
    img.save(p)
    assert S.message_menu_open(p) is False   # too short for a menu


def test_reaction_step_accepts_the_russian_reaction_text(tmp_path,
                                                         monkeypatch):
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")],
                         page=("1 реакция",), chip=0)
    sc.e2ee_reaction()


def test_reaction_word_matches_russian_and_english_only():
    assert S.has_reaction_word("Foo 1 реакция · больше всего")
    assert S.has_reaction_word("1 reaction")
    assert not S.has_reaction_word("ответ 2 участника hello from a")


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


def _ptsv(*rows):
    """Scale-2 tesseract tsv: rows of (word, x, y) in screen pixels."""
    head = "\t".join(["level", "page_num", "block_num", "par_num",
                      "line_num", "word_num", "left", "top", "width",
                      "height", "conf", "text"])
    body = [f"5\t1\t1\t1\t{i}\t1\t{x * 2}\t{y * 2}\t100\t30\t90\t{w}"
            for i, (w, x, y) in enumerate(rows)]
    return "\n".join([head] + body)


def _preview_scenario(tmp_path, monkeypatch, tsv, text):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room = "scen-2"
    sc.tsv_a = lambda path: tsv
    calls = []

    def ocr(p, box=None, scale=2, lang="eng"):
        calls.append((box, lang))
        return text
    monkeypatch.setattr(S, "ocr", ocr)
    return sc, calls


ROWS = _ptsv(("scen-1", 20, 284), ("scen-2", 20, 352))


def test_preview_step_fails_on_no_messages_yet_and_passes_on_text(
        tmp_path, monkeypatch):
    sc, _ = _preview_scenario(tmp_path, monkeypatch, ROWS,
                              "scen-2 no messages yet")
    with pytest.raises(S.StepFail, match="no messages"):
        sc.e2ee_preview_after_restart()
    sc, _ = _preview_scenario(tmp_path, monkeypatch, ROWS,
                              "scen-2 reply from a")
    sc.e2ee_preview_after_restart()


def test_preview_band_is_below_this_rooms_name_not_a_fixed_row(
        tmp_path, monkeypatch):
    sc, calls = _preview_scenario(tmp_path, monkeypatch, ROWS,
                                  "scen-2 reply from a")
    sc.e2ee_preview_after_restart()
    (box, lang), = calls
    assert lang == "rus+eng"
    assert box[1] == 342 and box[3] == 397  # name top 352: -10 .. +45
    assert S.room_row_band(ROWS, "scen-1") == (0, 274, 1280, 329)


def test_preview_step_fails_when_the_room_is_not_in_the_list(
        tmp_path, monkeypatch):
    sc, calls = _preview_scenario(tmp_path, monkeypatch,
                                  _ptsv(("other", 20, 284)), "reply from a")
    with pytest.raises(S.StepFail, match="scenario room is not in the chat"):
        sc.e2ee_preview_after_restart()
    assert calls == []


def test_preview_step_fails_on_a_russian_stale_phrase_in_the_band(
        tmp_path, monkeypatch):
    sc, _ = _preview_scenario(tmp_path, monkeypatch, ROWS,
                              "scen-2 пока нет сообщений")
    with pytest.raises(S.StepFail, match="no messages"):
        sc.e2ee_preview_after_restart()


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
        with pytest.raises(KeyboardInterrupt):
            sc.execute()
        assert _gone(p)
    finally:
        p.kill()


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
WCHIP_BOX = (258, 163, 299, 189)   # where _wframe draws the chip
WCHIP_CENTRE = ((WCHIP_BOX[0] + WCHIP_BOX[2]) // 2,
                (WCHIP_BOX[1] + WCHIP_BOX[3]) // 2)


def _wframe(tmp_path, name, bubble=True, chip=True, dx=0, dy=0):
    """A frame with a peer bubble and a chip on it (dx, dy shift both)."""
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


def _wscenario(tmp_path, monkeypatch, guest=None, a_frames=("ok",),
               b_text="nothing here", ocr_a="", chip_after=False):
    """a_frames: names of frames A gives in turn; 'ok' = bubble and chip as
    calibrated for the first (before), then bubble only."""
    guest = guest or WGuest()
    sc = _scenario(tmp_path, guest, monkeypatch)
    sc.cfg["sync_wait"] = 0
    sc.guest = guest
    sc.clicks = []
    sc.click = lambda pt, right=False: (
        sc.clicks.append(pt), setattr(guest, "alive", not guest.dies_on_click
                                      and guest.alive))
    seq = [_wframe(tmp_path, "before.png")] + [
        _wframe(tmp_path, f"after{i}.png", chip=chip_after)
        for i in range(6)]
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
    monkeypatch.setattr(S, "ocr", lambda p, box=None, scale=2, lang="eng":
                        b_text if "17d-b-chip" in p
                        else ocr_a)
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
    after = _wframe(tmp_path, "z.png", chip=False)
    assert S.find_reaction_chip(after) is None


def test_bubble_count_counts_the_message_bubbles(tmp_path):
    one = _wframe(tmp_path, "bc1.png", chip=False)
    assert S.bubble_count(one, S.A_BUBBLE_BOX) == 1
    two = _wdraw(one, [(900, 400, 1100, 440)])
    assert S.bubble_count(two, S.A_BUBBLE_BOX) == 2
    blank = _wframe(tmp_path, "bc3.png", bubble=False, chip=False)
    assert S.bubble_count(blank, S.A_BUBBLE_BOX) == 0


def test_withdraw_ignores_a_grown_bubble_count(tmp_path, monkeypatch):
    """Removing the chip shrinks B's bubble and scrolls one more bubble of A
    into view (3->4 on run 20261122T214737Z): that is not a new message, so
    the step no longer judges the bubble count."""
    sc = _wscenario(tmp_path, monkeypatch)
    before = _wframe(tmp_path, "wb.png")
    grown = _wdraw(_wframe(tmp_path, "wg.png", chip=False),
                   [(900, 400, 1100, 440)])
    gone = [_wframe(tmp_path, f"wgc{i}.png", chip=False) for i in range(6)]
    frames = iter([before, grown] + gone)
    sc.frame_a = lambda name: setattr(sc, "last_frame", next(frames)) \
        or sc.last_frame
    assert S.bubble_count(grown, S.A_BUBBLE_BOX) \
        == S.bubble_count(before, S.A_BUBBLE_BOX) + 1
    sc.e2ee_reaction_withdraw()


def test_withdraw_view_judges_b_at_its_own_frame_size(tmp_path, monkeypatch):
    """B's window is 1280x800: no refusal for the size; the reaction word on
    B fails the view, its absence passes it (both directions)."""
    sc = _wscenario(tmp_path, monkeypatch)
    a = _wframe(tmp_path, "va.png", chip=False)
    b = _wdraw(_wframe(tmp_path, "vb.png", chip=False), [], size=(1280, 720))
    from PIL import Image
    Image.new("RGB", (1280, 800), (250, 250, 250)).save(b)
    text = {"t": "scen 1 \u0440\u0435\u0430\u043a\u0446\u0438\u044f"}
    monkeypatch.setattr(S, "ocr", lambda p, box=None, scale=2, lang="eng":
                        text["t"] if p == b else "")
    assert sc.withdraw_view_problems("t", a, b) == \
        ["(c) reaction chip on B t"]
    text["t"] = "scen 6 messages"
    assert sc.withdraw_view_problems("t", a, b) == []


def test_withdraw_view_fails_on_a_chip_on_a(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    with_chip = _wframe(tmp_path, "vc.png")
    without = _wframe(tmp_path, "vn.png", chip=False)
    b = _wframe(tmp_path, "vbb.png", chip=False)
    monkeypatch.setattr(S, "ocr", lambda *a, **k: "")
    assert sc.withdraw_view_problems("t", with_chip, b) == \
        ["(c) reaction chip on A t"]
    assert sc.withdraw_view_problems("t", without, b) == []


def test_withdraw_closes_an_open_toolbar_only_while_it_is_open(tmp_path,
                                                                 monkeypatch):
    for opened, keys in ((True, [("key", "Escape")]), (False, [])):
        sc = _wscenario(tmp_path, monkeypatch)
        seen = []
        sc.gi = lambda *a: seen.append(a)
        monkeypatch.setattr(S, "find_reaction_emoji",
                            lambda path, y, pick=1, **_: (290, 400)
                            if opened else None)
        sc.e2ee_reaction_withdraw()
        assert seen == keys


def test_withdraw_fails_on_the_deleted_message_text(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)

    def ocr(p, box=None, scale=2, lang="eng"):
        if box == (0, 40, 1280, 665):
            return "сообщение удалено"
        if "17d-b-chip" in p:
            return "nothing here"
        return ""
    monkeypatch.setattr(S, "ocr", ocr)
    with pytest.raises(S.StepFail,
                       match=r"deleted-message bubble on A after withdraw"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_rechecks_the_same_facts_after_a_restart(tmp_path,
                                                           monkeypatch):
    """Blocker: the app has to be seen again after a restart — the chip, the
    bubble count and the deleted-message text are judged a second time."""
    sc = _wscenario(tmp_path, monkeypatch)
    calls = []
    sc.restart = lambda: calls.append("restart")
    sc.open_room = lambda: calls.append("open")

    seen = {"a_views": 0}

    def ocr(p, box=None, scale=2, lang="eng"):
        if box == (0, 40, 1280, 665):
            seen["a_views"] += 1
            return ("сообщение удалено" if seen["a_views"] >= 2 else "")
        if "17d-b-chip" in p:
            return "nothing here"
        return ""
    monkeypatch.setattr(S, "ocr", ocr)
    with pytest.raises(S.StepFail,
                       match=r"deleted-message bubble on A after restart"):
        sc.e2ee_reaction_withdraw()
    assert calls == ["restart", "open"]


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


def test_withdraw_fails_when_the_gone_frame_has_another_size(tmp_path,
                                                             monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    frames = [_wframe(tmp_path, "pre.png"),
              _wframe(tmp_path, "mid.png", chip=False)] + [
        _wdraw(_wframe(tmp_path, f"odd{i}.png", chip=False), [],
               size=(1000, 600)) for i in range(6)]
    it = iter(frames)
    sc.frame_a = lambda name: setattr(sc, "last_frame", next(it)) or \
        sc.last_frame
    with pytest.raises(S.StepFail, match=r"\(c\).*size"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_fails_when_the_chip_is_still_on_b(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, b_text="offline from b 1 reaction")
    with pytest.raises(S.StepFail, match=r"\(c\).*still shown on B"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_fails_when_the_window_does_not_respond(tmp_path,
                                                         monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch, guest=WGuest(responding=False))
    with pytest.raises(S.StepFail, match=r"\(b\)"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_fails_on_an_error_window_in_the_frame(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch,
                    ocr_a="BareChat has stopped working".lower())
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


def _w_no_chip(tmp_path):
    return _wframe(tmp_path, "a.png", chip=False)


def _w_chip_outside_the_bubble(tmp_path):
    return _wdraw(_wframe(tmp_path, "b.png", chip=False), [(40, 400, 100, 430)])


def _w_two_chips(tmp_path):
    return _wdraw(_wframe(tmp_path, "c.png"), [(258, 220, 299, 246)])


def _w_frame_of_another_size(tmp_path):
    return _wdraw(_wframe(tmp_path, "d.png"), [], size=(1000, 600))


def _w_no_bubble_at_all(tmp_path):
    return _wframe(tmp_path, "e.png", bubble=False)


def _stray_box_below_the_bubble(tmp_path, name):
    """A blue block entirely below the peer bubble, hanging further than the
    30 px a chip may hang: outside the bubble, centre inside its band."""
    p = _wframe(tmp_path, name, chip=False)
    bx0, _, _, by1 = S.peer_bubble_box(p)
    return _wdraw(p, [(bx0 + 54, by1 + 1, bx0 + 154, by1 + 58)])


def _w_stray_block_below_the_bubble(tmp_path):
    return _stray_box_below_the_bubble(tmp_path, "h.png")


@pytest.mark.parametrize("make", [_w_no_chip, _w_chip_outside_the_bubble,
                                  _w_two_chips, _w_frame_of_another_size,
                                  _w_no_bubble_at_all,
                                  _w_stray_block_below_the_bubble])
def test_withdraw_without_certainty_never_clicks(tmp_path, monkeypatch, make):
    sc = _wscenario(tmp_path, monkeypatch)
    bad = make(tmp_path)
    assert S.find_reaction_chip(bad) is None
    sc.frame_a = lambda name: bad
    with pytest.raises(S.StepFail, match="no reaction chip"):
        sc.e2ee_reaction_withdraw()
    assert sc.clicks == []


def test_a_stray_blue_block_outside_the_bubble_is_not_the_chip(tmp_path):
    p = _wdraw(_wframe(tmp_path, "f.png"), [(40, 400, 100, 430)])
    assert (60 * 30) >= S.WITHDRAW_CHIP_MIN_PX
    assert S.find_reaction_chip(p) == WCHIP_CENTRE   # the chip, not the block


def _chip_patch(area, bubble):
    """A blue rectangle of exactly `area` px, wholly inside the bubble band."""
    bx0, by0, bx1, by1 = bubble
    height = next(h for h in range(15, 1, -1) if area % h == 0)
    width = area // height
    x0 = bx0 + 20
    y1 = by1 + S.CHIP_BELOW_BUBBLE - 2
    y0 = y1 - height + 1
    box = (x0, y0, x0 + width - 1, y1)
    assert (box[2] - box[0] + 1) * (box[3] - box[1] + 1) == area
    assert bx0 <= box[0] and box[2] <= bx1
    assert by0 <= box[1] and box[3] <= by1 + S.CHIP_BELOW_BUBBLE
    return box


@pytest.mark.parametrize("delta", [0, -1])
def test_withdraw_is_calibrated_by_the_chip_size_at_this_step(
        tmp_path, monkeypatch, delta):
    """The calibration belongs to this scenario point: a chip of exactly 300
    px is what the step clicks and takes back; one pixel less is not a chip,
    so the step refuses without clicking. A drifted size or a comparison off
    by one moves the click or the refusal, and this check goes red."""
    assert S.WITHDRAW_CHIP_MIN_PX == 300   # recalibrate the two together
    area = 300 + delta
    bubble = S.peer_bubble_box(_wframe(tmp_path, "cal.png", chip=False))
    box = _chip_patch(area, bubble)
    before = _wdraw(_wframe(tmp_path, "cb.png", chip=False), [box])
    assert S.peer_bubble_box(before) == bubble
    sc = _wscenario(tmp_path, monkeypatch)
    gone = [_wframe(tmp_path, f"cg{i}.png", chip=False) for i in range(6)]
    frames = iter([before] + gone)
    sc.frame_a = lambda name: setattr(sc, "last_frame", next(frames)) \
        or sc.last_frame
    centre = (round((box[0] + box[2]) / 2), round((box[1] + box[3]) / 2))
    if delta == 0:
        sc.e2ee_reaction_withdraw()
        assert sc.clicks == [centre]
    else:
        assert S.find_reaction_chip(before) is None
        with pytest.raises(S.StepFail, match="no reaction chip"):
            sc.e2ee_reaction_withdraw()
        assert sc.clicks == []


def _w_stray_block(kind, bubble):
    """A stray blue block outside the bubble band on one axis only."""
    bx0, by0, bx1, by1 = bubble
    if kind == "x":     # centre inside the y band, left of the bubble
        return (bx0 - 20 - 60, (by0 + by1) // 2 - 15,
                bx0 - 20, (by0 + by1) // 2 + 15)
    top = by1 + S.CHIP_BELOW_BUBBLE + 20    # inside by x, below the band
    return ((bx0 + bx1) // 2 + 20, top, (bx0 + bx1) // 2 + 80, top + 30)


@pytest.mark.parametrize("kind", ["x", "y"])
@pytest.mark.parametrize("chip", [True, False])
def test_a_stray_block_outside_the_band_on_one_axis_is_not_the_chip(
        tmp_path, kind, chip):
    p = _wframe(tmp_path, "g.png", chip=chip)
    bubble = S.peer_bubble_box(p)
    bx0, by0, bx1, by1 = bubble
    block = _w_stray_block(kind, bubble)
    assert (block[2] - block[0] + 1) * (block[3] - block[1] + 1) \
        >= S.WITHDRAW_CHIP_MIN_PX
    assert block[2] < 640                       # left half, so it is seen
    cx, cy = (block[0] + block[2]) / 2, (block[1] + block[3]) / 2
    if kind == "x":
        assert not bx0 <= cx <= bx1 and by0 <= cy <= by1 + S.CHIP_BELOW_BUBBLE
        assert block[2] < bx0 - 1               # apart from the bubble
    else:
        assert bx0 <= cx <= bx1 and cy > by1 + S.CHIP_BELOW_BUBBLE
        assert block[1] > by1 + 1               # apart from the bubble
    p = _wdraw(p, [block])
    assert S.peer_bubble_box(p) == bubble
    assert S.find_reaction_chip(p) == (WCHIP_CENTRE if chip else None)


def test_a_stray_block_whose_centre_is_in_the_band_is_not_the_chip(tmp_path):
    """The band takes a patch only whole: a block that hangs past
    CHIP_BELOW_BUBBLE has its centre in the band and is still not a chip."""
    p = _wframe(tmp_path, "i.png", chip=False)
    bubble = S.peer_bubble_box(p)
    bx0, by0, bx1, by1 = bubble
    block = (bx0 + 54, by1 + 1, bx0 + 154, by1 + 58)
    assert block[1] > by1                       # outside the bubble
    assert (block[2] - block[0] + 1) * (block[3] - block[1] + 1) \
        >= S.WITHDRAW_CHIP_MIN_PX
    assert block[2] < 640                       # left half, so it is seen
    cx, cy = (block[0] + block[2]) / 2, (block[1] + block[3]) / 2
    assert bx0 <= cx <= bx1                     # a centre rule reads it
    assert by0 <= cy <= by1 + S.CHIP_BELOW_BUBBLE
    assert block[3] > by1 + S.CHIP_BELOW_BUBBLE  # but it leaves the band
    p = _wdraw(p, [block])
    assert S.peer_bubble_box(p) == bubble
    assert S.find_reaction_chip(p) is None


@pytest.mark.parametrize("dx,dy", [(0, 0), (20, 0), (-20, 0), (0, 20),
                                   (0, -20), (20, -20), (-20, 13)])
def test_withdraw_clicks_the_chip_where_it_is_not_where_it_was(
        tmp_path, monkeypatch, dx, dy):
    sc = _wscenario(tmp_path, monkeypatch)
    moved = _wframe(tmp_path, "moved.png", dx=dx, dy=dy)
    assert S.find_reaction_chip(moved) == (round(278.5 + dx), 176 + dy)
    frames = iter([moved] + [_wframe(tmp_path, f"a{i}.png", chip=False)
                             for i in range(6)])
    sc.frame_a = lambda name: setattr(sc, "last_frame", next(frames)) \
        or sc.last_frame
    sc.e2ee_reaction_withdraw()
    assert sc.clicks == [(round(278.5 + dx), 176 + dy)]


def _panel(tmp_path, name, dx=0, dy=0, n=5, bubble_chip=True):
    """A frame after the right click: a white panel of n coloured emoji
    (20 px, 36 px apart) above a grey bubble that carries a blue chip."""
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (1280, 720), (249, 249, 249))
    d = ImageDraw.Draw(img)
    d.rectangle((246, 300, 459, 340), fill=(226, 226, 226))
    if bubble_chip:   # a coloured chip near the panel: not an emoji row
        d.rounded_rectangle((258, 330, 299, 350), 8, fill=(23, 96, 165))
    cols = [(250, 200, 30), (220, 40, 40), (40, 160, 60), (240, 130, 20),
            (150, 60, 180)]
    for i in range(n):
        x = 240 + dx + i * 36
        d.ellipse((x, 240 + dy, x + 20, 260 + dy), fill=cols[i % 5])
    path = str(tmp_path / name)
    img.save(path)
    return path


@pytest.mark.parametrize("dx,dy", [(0, 0), (20, 0), (-20, 0), (0, 18),
                                   (0, -20), (-20, 18)])
def test_emoji_row_is_found_where_it_is_and_the_second_is_picked(
        tmp_path, dx, dy):
    p = _panel(tmp_path, "p.png", dx, dy)
    assert S.find_reaction_emoji(p, 324) == (240 + dx + 36 + 10, 250 + dy)
    assert S.find_reaction_emoji(p, 324, pick=0) == (240 + dx + 10, 250 + dy)


def _chat(tmp_path, name, dx=0, dy=0, peer=True):
    """A chat frame: a grey peer bubble with dark text, an own blue bubble
    on the right and a blue chip under a higher peer bubble."""
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (1280, 720), (249, 249, 249))
    d = ImageDraw.Draw(img)
    d.rectangle((246, 150, 420, 185), fill=(226, 226, 226))    # higher peer
    d.rectangle((900, 400, 1100, 440), fill=(23, 96, 165))     # own bubble
    if peer:
        d.rectangle((246 + dx, 300 + dy, 459 + dx, 340 + dy),
                    fill=(226, 226, 226))
        d.rectangle((260 + dx, 315 + dy, 400 + dx, 322 + dy), fill=(20, 20, 20))
    path = str(tmp_path / name)
    img.save(path)
    return path


@pytest.mark.parametrize("dx,dy", [(0, 0), (20, 0), (-20, 0), (0, 20),
                                   (0, -20), (20, 20), (-20, -20)])
def test_peer_bubble_is_found_where_it_is(tmp_path, dx, dy):
    p = _chat(tmp_path, "c.png", dx, dy)
    assert S.find_peer_bubble(p) == (352 + dx, 320 + dy)


def test_no_peer_bubble_is_none_and_the_own_blue_one_is_not_taken(tmp_path):
    p = _chat(tmp_path, "n.png", peer=False)
    assert S.find_peer_bubble(p) == (333, 168)   # only the higher peer bubble
    assert S.find_peer_bubble(str(_blank(tmp_path))) is None


def test_grey_composer_pill_is_not_taken_for_the_peer_bubble(tmp_path):
    from PIL import ImageDraw
    p = _blank(tmp_path)
    from PIL import Image
    img = Image.open(str(p)).convert("RGB")
    d = ImageDraw.Draw(img)
    grey = (225, 225, 225)
    d.rectangle((300, 330, 416, 380), fill=grey)     # peer bubble
    d.rectangle((405, 610, 970, 656), fill=grey)     # composer pill
    img.save(str(p))
    assert S.find_peer_bubble(str(p)) == (358, 355)


def _blank(tmp_path):
    from PIL import Image
    p = tmp_path / "blank.png"
    Image.new("RGB", (1280, 720), (249, 249, 249)).save(str(p))
    return p


@pytest.mark.parametrize("dx,dy", [(20, 0), (-20, 0), (0, 20), (0, -20)])
def test_reaction_right_click_lands_on_the_shifted_bubble(tmp_path,
                                                          monkeypatch, dx, dy):
    real = S.find_peer_bubble
    sc = _react_scenario(tmp_path, monkeypatch,
                         [_ev("m.room.encrypted", eid="n")])
    monkeypatch.setattr(S, "find_peer_bubble", real)
    shifted = _chat(tmp_path, "s.png", dx, dy)
    sc.frame_a = lambda name: shifted if name == "16a-before-react" \
        else _fake_frame(sc, name)
    seen = []
    sc.gi = lambda *a, **k: seen.append(a) or "OK"
    sc.e2ee_reaction()
    assert seen[0] == ("click", "--right", 352 + dx, 320 + dy)


def test_a_lone_coloured_glyph_is_not_a_row_of_emoji(tmp_path):
    assert S.find_reaction_emoji(_panel(tmp_path, "q.png", n=2), 324) is None
    assert S.find_reaction_emoji(_panel(tmp_path, "r.png", n=0), 324) is None


def test_the_old_fixed_points_would_miss_a_shifted_panel(tmp_path):
    # the point the constant scheme clicked (290, 256) is off the second
    # emoji once the panel moves 18 px down: the finder follows it
    p = _panel(tmp_path, "s.png", dy=18)
    x, y = S.find_reaction_emoji(p, 324)
    assert abs(y - 256) > 10 and abs(x - 286) <= 4


def test_withdraw_step_runs_after_a_failed_reaction_step():
    seen = []

    def boom():
        raise S.StepFail("reaction defect")
    steps = [("e2ee_reaction", boom),
             ("e2ee_reaction_withdraw", lambda: seen.append("w")),
             ("later", lambda: seen.append("later"))]
    ok, done, failed, reason = S.run_steps(steps, S.RUN_AFTER_FAILURE)
    assert (ok, failed, reason, seen) == (False, "e2ee_reaction",
                                          "reaction defect", ["w"])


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


def _reset_login_events(tmp_path, monkeypatch, reset_fails=None):
    """Run reset_app then login with every guest call recorded."""
    guest = FakeGuest()
    sc = _scenario(tmp_path, guest, monkeypatch)
    events = []
    sc.gi = lambda *a, **k: events.append(("gi",) + a)
    sc.body_a = lambda path: "form"
    sc.secret = lambda suffix: "pw"
    sc.frame_a = lambda name: _fake_frame(sc, name)
    forms = iter([True, False, False])
    monkeypatch.setattr(S, "login_form_visible", lambda text: next(forms))
    # the filled form is now OCR'd before the secret: show login and hint
    texts = iter(["10.0.0.7", sc.user(sc.ua), "пароль", sc.user(sc.ua), ""])
    monkeypatch.setattr(S, "ocr", lambda *a, **k: next(texts))
    monkeypatch.setattr(S.time, "sleep", lambda s: None)

    def tool(script, *args, stdin=None):
        events.append(("tool", script) + args)
        if script == "guest_reset_app.py" and reset_fails:
            raise S.StepFail(f"{script}: {reset_fails}")
        return "OK"
    sc.tool = tool
    line, rc = _run(sc, [("reset_app", sc.reset_app), ("login", sc.login)])
    return events, line, rc


def test_reset_runs_before_the_login_step_launches_the_app(tmp_path,
                                                           monkeypatch):
    events, line, rc = _reset_login_events(tmp_path, monkeypatch)
    assert (_bare(line), rc) == ("SCENARIO: OK steps=2", 0)
    tools = [e[1] for e in events if e[0] == "tool"]
    assert tools == ["guest_reset_app.py", "guest_launch.py"]
    # the app is closed before the reset, nothing but the close in between
    assert events[0] == ("gi", "close", "barechat")
    assert events.index(("tool", "guest_reset_app.py")) == 1


def test_failed_reset_fails_distinctly_and_login_never_starts(tmp_path,
                                                              monkeypatch):
    events, line, rc = _reset_login_events(
        tmp_path, monkeypatch,
        reset_fails="FAIL guest_reset_app: could not delete x: busy")
    assert rc == 1
    assert _bare(line) == ("SCENARIO: FAIL step=reset_app guest_reset_app.py: "
                           "FAIL guest_reset_app: could not delete x: busy")
    assert not [e for e in events if e[0] == "tool"
                and e[1] == "guest_launch.py"]
    assert not [e for e in events if e[0] == "gi" and e[1] in ("click", "type")]


def test_login_misread_at_its_start_by_ocr_still_counts_as_typed():
    # real run 20261122T142746Z: OCR read the typed bc_ prefix as be_
    assert S.login_in_text("bc_win_wb123456", "man be_win_wb123456 naponb")
    assert not S.login_in_text("bc_win_wb123456", "man be_win_wb123457 naponb")


def test_b_login_ocr_misread_prefix_does_not_fail_the_step(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch)
    monkeypatch.setattr(S, "ocr", lambda *a, **k:
                        "bxog b barechat http://10.0.0.7:8448 "
                        "be_win_wb123456 naponb")
    sc.b_type_user("bc_win_wb123456")
    assert len([a for a in fb.calls if a[0] == "type"]) == 1


def test_b_login_with_a_window_instead_of_the_form_fails_distinctly(
        tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch)
    monkeypatch.setattr(S, "ocr", lambda *a, **k: "scen-1 1 participant")
    with pytest.raises(S.StepFail, match="B's sign-in form not on screen"):
        sc.b_type_user("bc_win_wb123456")


FAKE_SECRET = "fake-secret-zz9"
FORM_OK = "barechat bc_win_wa123456 Пароль"   # real frame: label, no hint


def test_form_check_passes_on_the_real_unfocused_form_text():
    assert "ваш пароль" not in FORM_OK.lower()
    assert S.form_ready_for_secret("bc_win_wa123456", FORM_OK.lower())
    assert not S.form_ready_for_secret("bc_win_wa123456", "barechat ваш логин")


# probe frame as (username crop, password crop): the dot reads as nothing
PROBE_OK = ("bc_win_wa123456", "")
PROBE_IN_USER = ("bc_win_wa123456x", "")   # the click missed
TOOLTIP = "Ваш пароль отправляется только на ваш домашний сервер".lower()


HS = "http://" + ".".join(["10", "0", "0", "7"]) + ":8448"


def _a_login(tmp_path, monkeypatch, form_text, probe_text=PROBE_OK,
             user_text="bc_win_wa123456", server_text="10.0.0.7:8448"):
    """Side A's login() with every guest call recorded; the OCR answers are,
    in order: the username-field crop, the whole filled form, the probe frame."""
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1,
                     "STAND_HOMESERVER": HS})
    calls = []
    sc.ua, sc.ub = "wa123456", "wb123456"
    sc.start_app = lambda: None
    sc.frame_a = lambda name: name
    sc.body_a = lambda path: "домашний сервер https://example.org"
    sc.secret = lambda suffix: FAKE_SECRET
    sc.gi = lambda *a, stdin=None: calls.append((a, stdin))
    texts = iter([server_text, user_text, form_text, *probe_text, *probe_text])
    monkeypatch.setattr(S, "ocr", lambda *a, **k: next(texts))
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, calls


@pytest.mark.parametrize("user_text", ["", "имя пользователя", "bc_win_wb12"])
def test_a_empty_username_field_is_refused_before_the_password_field(
        tmp_path, monkeypatch, user_text):
    # real run: the whole-window OCR saw no login; the crop proves it per field
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK, user_text=user_text)
    with pytest.raises(S.StepFail, match="username not in field"):
        sc.login()
    assert _secret_sent(calls) == []
    clicks = [tuple(c[0][1:]) for c in calls if c[0][0] == "click"]
    assert OLD_LOGIN_PASSWORD not in clicks
    # the probe "x" is never typed
    assert [c[0] for c in calls].count(("type", "x")) == 0


def test_a_username_is_read_from_its_own_crop_box(tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    boxes = []
    real = S.ocr
    monkeypatch.setattr(S, "ocr", lambda p, box=None, *a, **k:
                        boxes.append(box) or real_text.pop(0))
    real_text = ["10.0.0.7", "bc_win_wa123456", FORM_OK, *PROBE_OK, *PROBE_OK]
    try:
        sc.login()
    except S.StepFail:
        pass
    assert boxes[0] == OLD_LOGIN_SERVER_BOX
    assert boxes[1] == OLD_LOGIN_USER_BOX


def _secret_sent(calls):
    return [c for c in calls if c[1] == FAKE_SECRET]


def test_a_login_never_sends_a_tab_key(tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    try:
        sc.login()
    except S.StepFail:
        pass   # the form never goes away in this fake; only the keys matter
    assert not [c for c in calls if c[0][:1] == ("key",) and "Tab" in c[0]]


def test_a_login_fields_are_clicked_by_their_own_points(tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    try:
        sc.login()
    except S.StepFail:
        pass
    clicks = [tuple(c[0][1:]) for c in calls if c[0][0] == "click"]
    assert OLD_LOGIN_USER in clicks and OLD_LOGIN_PASSWORD in clicks


@pytest.mark.parametrize("form", [
    "barechat bc_win_wa123456 not the hint",     # login present, hint gone
    "barechat bc_win_wa123456 fake-secret-zz9",  # secret landed in a field
    "barechat bc_win_wa123456",                  # password label missing
])
def test_a_login_form_not_as_expected_never_sends_the_secret(
        tmp_path, monkeypatch, form):
    sc, calls = _a_login(tmp_path, monkeypatch, form)
    with pytest.raises(S.StepFail, match="password not typed"):
        sc.login()
    assert _secret_sent(calls) == []


def test_a_login_happy_path_types_the_secret_once_after_the_checks(
        tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    try:
        sc.login()
    except S.StepFail:
        pass
    sent = _secret_sent(calls)
    assert len(sent) == 1
    keys = [c[0] for c in calls]
    assert keys.index(("key", "BackSpace")) < calls.index(sent[0])
    assert keys.index(("type", "x")) < keys.index(("key", "BackSpace"))
    assert sent[0][0] == ("type", "--stdin")
    assert calls.index(sent[0]) > calls.index(
        next(c for c in calls if c[0][:1] == ("type",) and c[1] is None))


@pytest.mark.parametrize("probe", [
    PROBE_IN_USER,                          # click missed, probe in username
    ("bc_win_wa123456", "ваш пароль"),      # hint still in the password crop
])
def test_a_missed_password_click_never_sends_the_secret(
        tmp_path, monkeypatch, probe):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK, probe_text=probe)
    with pytest.raises(S.StepFail, match="password field not focused"):
        sc.login()
    assert _secret_sent(calls) == []
    assert ("key", "BackSpace") not in [c[0] for c in calls]


def test_a_tooltip_with_the_hint_words_outside_the_crop_does_not_refuse(
        tmp_path, monkeypatch):
    # real frame: focused field shows one dot; the tooltip below it holds the
    # hint words, so whole-window text has them while the password crop is empty
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)

    def by_box(path, box=None, *a, **k):
        if box == OLD_LOGIN_SERVER_BOX:
            return "10.0.0.7:8448"
        if box == OLD_LOGIN_USER_BOX:
            return "bc_win_wa123456"
        if box == OLD_LOGIN_PASSWORD_BOX:
            return ""
        return "домашний сервер http://10.0.0.7:8448 bc_win_wa123456 пароль " \
            + TOOLTIP
    monkeypatch.setattr(S, "ocr", by_box)
    try:
        sc.login()
    except S.StepFail as exc:
        assert "not focused" not in str(exc)   # only the later fake form step
    assert len(_secret_sent(calls)) == 1


FORM = "вход http://h:8448"
PROGRESS = "вход подтверждено: http://h:8448/ войти"
LIST = "scen-1 chat list"


def _await(tmp_path, monkeypatch, frames):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    notes = []
    sc.say = notes.append
    seq = iter(frames)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, notes, lambda: next(seq, frames[-1])


def test_signin_in_progress_is_waited_out_and_its_duration_noted(
        tmp_path, monkeypatch):
    # real frame of a run: confirmed server line, greyed form, spinner
    sc, notes, grab = _await(tmp_path, monkeypatch,
                             [PROGRESS, PROGRESS, PROGRESS, LIST])
    sc.await_signin("bc_win_wa123456", grab)
    assert notes == [f"sign-in took about {4 * S.LOGIN_POLL}s"]


def test_signin_timeout_while_in_progress_says_so(tmp_path, monkeypatch):
    sc, notes, grab = _await(tmp_path, monkeypatch, [PROGRESS])
    with pytest.raises(S.StepFail, match=r"sign-in still in progress after "
                                         rf"{S.LOGIN_WAIT}s"):
        sc.await_signin("bc_win_wa123456", grab)


def test_signin_timeout_with_a_plain_form_says_so(tmp_path, monkeypatch):
    sc, notes, grab = _await(tmp_path, monkeypatch, [FORM])
    with pytest.raises(S.StepFail, match=r"sign-in form still on screen after "
                                         rf"{S.LOGIN_WAIT}s"):
        sc.await_signin("bc_win_wa123456", grab)


def test_signin_error_fails_at_once_with_the_login_masked(
        tmp_path, monkeypatch):
    err = "вход http://h:8448 bc_win_wa123456 неверный пароль"
    sc, notes, grab = _await(tmp_path, monkeypatch, [PROGRESS, err, LIST])
    with pytest.raises(S.StepFail, match="sign-in refused: .*неверный") as exc:
        sc.await_signin("bc_win_wa123456", grab)
    assert "wa123456" not in str(exc.value)
    assert "<login>" in str(exc.value)


def _a_screens(tmp_path, monkeypatch, texts):
    """Side A whose consecutive frames OCR to texts (the last one repeats)."""
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.room, sc.ua, sc.ub = "scen-123456", "wa123456", "wb123456"
    notes, shots = [], []
    sc.say = notes.append
    sc.click = lambda *a, **k: None
    sc.type_a = lambda t: None
    sc.server_domain = lambda: "stand.example"
    sc.open_room = lambda: None
    sc.click_menu_item = lambda label: None   # the menu is OCRed elsewhere
    sc.frame_a = lambda name: shots.append(name) or str(len(shots) - 1)
    monkeypatch.setattr(S, "ocr", lambda p, box=None, *a, **k:
                        texts[min(int(p), len(texts) - 1)])
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    monkeypatch.setattr(S, "find_group_create", lambda p: S.GROUP_CREATE)
    return sc, notes, shots


def test_chat_list_waits_for_the_room_that_shows_up_late(tmp_path, monkeypatch):
    # real run: first frame lists only older rooms, a later one has the new
    sc, notes, shots = _a_screens(tmp_path, monkeypatch,
                                  ["older room", "older room", "older room", "older room",
                                   "scen-123456"])   # 2 record frames first
    sc.chat_list()
    assert len(shots) == 3 + 2   # plus the two record frames 03a, 03b
    assert notes == [f"room shown after {2 * S.STEP_POLL}s"]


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


def test_restart_waits_for_the_room_and_fails_at_once_on_the_form(
        tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch,
                                  ["loading", "scen-123456"])
    sc.start_app = lambda: None
    sc.restart = S.Scenario.restart.__get__(sc)
    sc.gi = lambda *a, **k: None
    sc.restart()
    assert len(shots) == 2
    sc2, n2, s2 = _a_screens(tmp_path, monkeypatch,
                             ["домашний сервер https://example.org"])
    sc2.start_app = lambda: None
    sc2.gi = lambda *a, **k: None
    with pytest.raises(S.StepFail, match="sign-in form after the restart"):
        sc2.restart()
    assert len(s2) == 1


def test_history_after_restart_names_what_is_still_missing(
        tmp_path, monkeypatch):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["hello from b"])
    with pytest.raises(S.StepFail, match="history after the restart lacks: "
                                         "hello from a"):
        sc.restart_history()


def test_a_password_crop_is_the_tight_box_inside_the_field():
    x0, y0, x1, y1 = OLD_LOGIN_PASSWORD_BOX
    assert 360 < y0 < y1 < 413 and x1 < 1050   # inside the border, left of the eye


def test_b_missed_password_click_never_types_the_secret(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch)
    sc.ub = "wb123456"
    monkeypatch.setattr(sc, "secret", lambda suffix: FAKE_SECRET)
    monkeypatch.setattr(S, "ocr", lambda name, box=None, *a, **k:
                        "bc_win_wb123456x" if box == OLD_B_USER_BOX
                        else ("" if box == OLD_B_PASSWORD_BOX else
                              "домашний сервер http://10.0.0.7:8448 "
                              "bc_win_wb123456 ваш пароль"))
    with pytest.raises(S.StepFail, match="password field not focused"):
        sc.b_sign_in()
    assert not [a for a in fb.calls if a[0] == "type" and "--file" in a]


def _b_with_probe_crops(tmp_path, monkeypatch, user_crop, pass_crop):
    sc, fb = _b(tmp_path, monkeypatch)
    sc.ub = "wb123456"
    monkeypatch.setattr(sc, "secret", lambda suffix: FAKE_SECRET)
    monkeypatch.setattr(S, "ocr", lambda name, box=None, *a, **k:
                        user_crop if box == OLD_B_USER_BOX
                        else (pass_crop if box == OLD_B_PASSWORD_BOX else
                              "домашний сервер http://10.0.0.7:8448 "
                              "bc_win_wb123456 пароль"))
    return sc, fb


def test_b_tooltip_with_the_hint_words_outside_the_crop_does_not_refuse(
        tmp_path, monkeypatch):
    # the whole window holds the tooltip's hint words, the password crop is
    # empty: red on master, where B read the whole window
    sc, fb = _b_with_probe_crops(tmp_path, monkeypatch, "bc_win_wb123456", "")
    monkeypatch.setattr(S, "ocr", lambda name, box=None, *a, **k:
                        "bc_win_wb123456" if box == OLD_B_USER_BOX
                        else ("" if box == OLD_B_PASSWORD_BOX else
                              "домашний сервер http://10.0.0.7:8448 "
                              "bc_win_wb123456 пароль " + TOOLTIP))
    try:
        sc.b_sign_in()
    except S.StepFail as exc:
        assert "not focused" not in str(exc)   # only the later fake steps
    assert [a for a in fb.calls if a[0] == "type" and "--file" in a]


def test_b_probe_still_in_the_password_crop_is_refused(tmp_path, monkeypatch):
    # the hint is still in the password crop: the probe did not land there
    sc, fb = _b_with_probe_crops(tmp_path, monkeypatch, "bc_win_wb123456",
                                 "ваш пароль")
    with pytest.raises(S.StepFail, match="password field not focused"):
        sc.b_sign_in()
    assert not [a for a in fb.calls if a[0] == "type" and "--file" in a]


def test_b_probe_in_the_username_crop_is_refused(tmp_path, monkeypatch):
    sc, fb = _b_with_probe_crops(tmp_path, monkeypatch, "bc_win_wb123456x", "")
    with pytest.raises(S.StepFail, match="password field not focused"):
        sc.b_sign_in()
    assert not [a for a in fb.calls if a[0] == "type" and "--file" in a]


def test_b_crops_from_the_real_frame_boxes_sit_inside_the_fields():
    # boxes find_login_fields returned on real side-B frame 06c-b-probe
    # (numbers only), and the crops field_crop makes of them
    user = S.field_crop("user", (418, 232, 861, 280))
    pw = S.field_crop("password", (417, 292, 862, 347))
    assert user == (422, 240, 856, 276)
    assert pw == (421, 300, 807, 340)
    assert pw[2] < 826   # left of the eye icon (x 826..847 on that frame)
    assert pw[1] > 280   # below the username field


def test_b_probe_accepted_types_the_secret_once_after_backspace(
        tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch)
    sc.ub = "wb123456"
    monkeypatch.setattr(sc, "secret", lambda suffix: FAKE_SECRET)
    sc.b_sign_in()
    secrets = [i for i, a in enumerate(fb.calls)
               if a[0] == "type" and "--file" in a]
    assert len(secrets) == 1
    assert fb.calls.index(("key", "BackSpace")) < secrets[0]


def test_b_sign_in_never_sends_a_tab_key(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch)
    sc.ub = "wb123456"
    monkeypatch.setattr(sc, "secret", lambda suffix: FAKE_SECRET)
    sc.b_sign_in()
    assert not [a for a in fb.calls if a[0] == "key" and a[1].lower() == "tab"]


def test_b_form_not_as_expected_never_types_the_secret(tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch)
    sc.ub = "wb123456"
    monkeypatch.setattr(sc, "secret", lambda suffix: FAKE_SECRET)
    monkeypatch.setattr(S, "ocr", lambda *a, **k:
                        "http://10.0.0.7:8448 "
                        "bc_win_wb123456 no hint here")
    with pytest.raises(S.StepFail, match="password not typed"):
        sc.b_sign_in()
    # the secret goes through "--file -" (stdin); the user login does not
    assert not [a for a in fb.calls if a[0] == "type" and "--file" in a]


def test_login_waits_for_focus_after_clicking_the_username_field(
        tmp_path, monkeypatch):
    # real run 20261122T173250Z: keys typed right after the click were lost
    log = []
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.gi = lambda *a, **k: log.append(("gi",) + a)
    sc.tool = lambda *a, **k: "OK"
    sc.body_a = lambda path: "barechat"
    sc.secret = lambda suffix: "pw"
    sc.frame_a = lambda name: _fake_frame(sc, name)
    monkeypatch.setattr(S, "login_form_visible", lambda text: True)
    sc.cfg["STAND_HOMESERVER"] = HS
    texts = iter(["10.0.0.7", sc.user(sc.ua), "пароль", sc.user(sc.ua), ""])
    monkeypatch.setattr(S, "ocr", lambda *a, **k: next(texts))
    monkeypatch.setattr(S.time, "sleep", lambda s: log.append(("sleep", s)))
    _run(sc, [("login", sc.login)])
    i = log.index(("gi", "click") + tuple(OLD_LOGIN_USER))
    nxt = log[i + 1]
    assert nxt[0] == "sleep" and nxt[1] >= S.FIELD_FOCUS_SETTLE > 0
    assert log[i + 2] == ("gi", "type", sc.user(sc.ua))


def test_login_waits_for_focus_after_clicking_the_homeserver_field(
        tmp_path, monkeypatch):
    # real run 20261122T174924Z: Ctrl+A and the host were lost, default stayed
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    log = []
    sc.gi = lambda *a, stdin=None: log.append(("gi",) + a)
    monkeypatch.setattr(S.time, "sleep", lambda s: log.append(("sleep", s)))
    try:
        sc.login()
    except S.StepFail:
        pass
    i = log.index(("gi", "click") + tuple(OLD_LOGIN_SERVER))
    assert log[i + 1][0] == "sleep" and log[i + 1][1] >= S.FIELD_FOCUS_SETTLE > 0
    assert log[i + 2] == ("gi", "key", "Ctrl+A")


@pytest.mark.parametrize("server_text", [
    "https://matrix-client.matrix.org", "", "домашний сервер"])
def test_a_homeserver_not_in_its_field_fails_before_the_username(
        tmp_path, monkeypatch, server_text):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK,
                         server_text=server_text)
    with pytest.raises(S.StepFail, match="homeserver not in field"):
        sc.login()
    assert _secret_sent(calls) == []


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


def test_b_login_points_lie_inside_the_measured_boxes():
    # boxes measured on frame 06a-b-login of run 20261122T180137Z
    for pt, box in ((OLD_B_LOGIN_USER, (701, 269, 1089, 315)),
                    (OLD_B_LOGIN_PASSWORD, (701, 329, 1089, 383))):
        assert box[0] < pt[0] < box[2] and box[1] < pt[1] < box[3]


def test_b_login_every_attempt_clicks_field_settles_then_types(
        tmp_path, monkeypatch):
    sc, fb = _b(tmp_path, monkeypatch, lose_first=2)
    monkeypatch.setattr(S.time, "sleep",
                        lambda s: fb.calls.append(("sleep", s)))
    sc.b_type_user("bc_win_wb1")
    pt = tuple(map(str, OLD_B_LOGIN_USER))
    seq = [a for a in fb.calls if a[0] in ("mousemove", "type", "sleep")]
    moves = [i for i, a in enumerate(seq)
             if a[0] == "mousemove" and tuple(a[1:3]) == pt]
    types = [i for i, a in enumerate(seq) if a[0] == "type"]
    assert len(moves) == len(types) == 3
    for m, t in zip(moves, types):
        assert ("sleep", S.FIELD_FOCUS_SETTLE) in seq[m:t]


def _join_tail(tmp_path, monkeypatch, texts):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    texts = iter(texts)
    last = [""]

    def nxt(*a, **k):
        # Cyrillic words are matched, so eng-only OCR would never see them.
        assert k.get("lang") == "rus+eng", (a, k)
        last[0] = next(texts, last[0])
        return last[0]
    clicks = []
    sc.room = "scen-1"
    monkeypatch.setattr(S, "ocr", nxt)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    monkeypatch.setattr(sc, "frame_b", lambda name: name)
    monkeypatch.setattr(sc, "click_b", clicks.append)
    # the room row, as the OCR boxes (scale 2) would give it: centre B_ROOM
    room_tsv = _menu_tsv(
        ("scen-1", 1, 1, 2 * S.B_ROOM[0] - 40, 2 * S.B_ROOM[1] - 10, 80, 20))
    monkeypatch.setattr(sc, "tsv_b", lambda path: INVITE_TSV
                        if path.startswith("06-b-invite") else room_tsv)
    return sc, clicks


def test_b_join_happy_path_clicks_accept_then_room(tmp_path, monkeypatch):
    sc, clicks = _join_tail(tmp_path, monkeypatch,
                            ["scen-1 Принять", "scen-1 list", "Сообщение"])
    sc.b_accept_and_open()
    assert clicks == [INVITE_ACCEPT, S.B_ROOM]


def test_b_join_invite_dialog_is_not_the_room_open(tmp_path, monkeypatch):
    sc, clicks = _join_tail(tmp_path, monkeypatch,
                            ["scen-1 Принять", "scen-1 список",
                             "scen-1 Отклонить Предпросмотр Принять"])
    monkeypatch.setattr(S, "STEP_WAIT", 0)
    with pytest.raises(S.StepFail, match="did not open the room"):
        sc.b_accept_and_open()


def test_b_join_accept_fails_when_the_invite_never_goes(tmp_path,
                                                        monkeypatch):
    sc, clicks = _join_tail(tmp_path, monkeypatch, ["scen-1 Принять"])
    monkeypatch.setattr(S, "STEP_WAIT", 0)
    with pytest.raises(S.StepFail, match="invite was not accepted"):
        sc.b_accept_and_open()
    assert clicks == [INVITE_ACCEPT]


def test_b_join_spinner_frame_does_not_vacuously_accept(tmp_path,
                                                        monkeypatch):
    # «Чаты (0)» + spinner, no «Принять»: the step fails naming the invite,
    # it does not click accept and pass the gone check on an empty screen
    # (the vacuum that failed run 20261128T153525Z at b_room_centre).
    sc, clicks = _join_tail(tmp_path, monkeypatch, ["Чаты (0) Загрузка"])
    monkeypatch.setattr(S, "STEP_WAIT", 0)
    with pytest.raises(S.StepFail, match="invite button never showed"):
        sc.b_accept_and_open()
    assert clicks == []


def test_b_join_waits_through_first_sync_before_searching(tmp_path,
                                                          monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room = "scen-1"
    sleeps = []
    monkeypatch.setattr(S.time, "sleep", lambda s: sleeps.append(s))
    monkeypatch.setattr(S, "free_display", lambda exists: ":9")
    monkeypatch.setattr(sc, "find_xvfb", lambda: None)
    monkeypatch.setattr(S.subprocess, "run", lambda *a, **k: type(
        "R", (), {"returncode": 0, "stdout": "pid=4242\n"})())
    monkeypatch.setattr(S, "proc_start", lambda pid: "2026-11-28 00:00:00")
    monkeypatch.setattr(sc, "b_sign_in", lambda: None)
    monkeypatch.setattr(sc, "b_accept_and_open", lambda: None)
    clicks, typed = [], []
    monkeypatch.setattr(sc, "click_b", clicks.append)
    monkeypatch.setattr(sc, "type_b", typed.append)
    sc.frame_b = lambda name: name
    spin = _lines_tsv((1, 60, "Чаты"), (1, 60, "(0)"))
    rows = _lines_tsv((1, 60, "Чаты"), (1, 60, "(1)"), (5, 400, "scen-1"))
    frames = iter([spin, spin, rows])
    sc.tsv_b = lambda p: next(frames)
    sc.b_join()
    assert clicks == [S.B_SEARCH]
    assert typed == ["scen-1"]
    assert sleeps == [S.STEP_POLL, S.STEP_POLL, 2.5]


def test_b_join_fails_when_the_first_sync_never_finishes(tmp_path,
                                                         monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room = "scen-1"
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    monkeypatch.setattr(S, "free_display", lambda exists: ":9")
    monkeypatch.setattr(sc, "find_xvfb", lambda: None)
    monkeypatch.setattr(S.subprocess, "run", lambda *a, **k: type(
        "R", (), {"returncode": 0, "stdout": "pid=4242\n"})())
    monkeypatch.setattr(S, "proc_start", lambda pid: "")
    monkeypatch.setattr(sc, "b_sign_in", lambda: None)
    clicks = []
    monkeypatch.setattr(sc, "click_b", clicks.append)
    sc.frame_b = lambda name: name
    spin = _lines_tsv((1, 60, "Чаты"), (1, 60, "(0)"))
    sc.tsv_b = lambda p: spin
    monkeypatch.setattr(S, "B_SYNC_WAIT", 0)
    with pytest.raises(S.StepFail, match="did not finish its first sync"):
        sc.b_join()
    assert clicks == []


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


def _menu_scenario(tmp_path, monkeypatch, tsvs):
    """One tesseract answer per OCR call, as a list; the last one repeats."""
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    clicks, langs, seen = [], [], []
    sc.click = lambda p: clicks.append(p)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)

    def fake_run(cmd, **k):
        langs.append(cmd[cmd.index("-l") + 1])
        tsv = tsvs[min(len(seen), len(tsvs) - 1)]
        seen.append(tsv)
        return type("R", (), {"stdout": tsv})()
    monkeypatch.setattr(S.subprocess, "run", fake_run)
    from PIL import Image
    sc.frame_a = lambda name: (Image.new("RGB", (40, 40)).save(
        os.path.join(sc.out, "m.png")), os.path.join(sc.out, "m.png"))[1]
    return sc, clicks, langs


_MENU_FULL = _menu_tsv(("Новая", 1, 1, 2200, 300, 100, 40),
                       ("группа", 1, 1, 2320, 300, 120, 40),
                       ("НАСТРОЙКИ", 2, 2, 2200, 900, 200, 40))
_MENU_CLOSED = _menu_tsv()


def test_menu_item_is_clicked_at_the_centre_of_its_label(tmp_path, monkeypatch):
    sc, clicks, langs = _menu_scenario(tmp_path, monkeypatch,
                                       [_MENU_FULL, _MENU_CLOSED,
                                        _MENU_FULL, _MENU_CLOSED])
    sc.click_menu_item("Настройки")
    assert clicks == [S.MENU, (1150, 460)]
    assert langs == ["rus+eng", "rus+eng"]
    sc.click_menu_item("Новая группа")
    assert clicks[-1] == (1160, 160)


def test_menu_item_missing_fails_and_clicks_nothing_more(tmp_path, monkeypatch):
    tsv = _menu_tsv(("Обзор", 1, 1, 2200, 300, 100, 40))
    sc, clicks, langs = _menu_scenario(tmp_path, monkeypatch, [tsv])
    with pytest.raises(S.StepFail, match="menu item Настройки not found"):
        sc.click_menu_item("Настройки")
    assert clicks == [S.MENU]


def test_menu_item_click_not_delivered_fails_after_one_retry(tmp_path,
                                                             monkeypatch):
    sc, clicks, langs = _menu_scenario(tmp_path, monkeypatch,
                                       [_MENU_FULL, _MENU_FULL, _MENU_FULL])
    with pytest.raises(S.StepFail, match="menu item click not delivered"):
        sc.click_menu_item("Настройки")
    assert clicks == [S.MENU, (1150, 460), (1150, 460)]


def test_menu_item_retry_rescues_a_missed_click(tmp_path, monkeypatch):
    sc, clicks, langs = _menu_scenario(tmp_path, monkeypatch,
                                       [_MENU_FULL, _MENU_FULL, _MENU_CLOSED])
    sc.click_menu_item("Настройки")
    assert clicks == [S.MENU, (1150, 460), (1150, 460)]


def test_menu_item_label_elsewhere_is_not_an_open_menu(tmp_path, monkeypatch):
    # The settings page carries the same word as its title, far from where
    # the menu had the item: that is the menu closed, not a second chance.
    moved = _menu_tsv(("НАСТРОЙКИ", 3, 3, 2200, 1300, 200, 40))
    sc, clicks, langs = _menu_scenario(tmp_path, monkeypatch,
                                       [_MENU_FULL, moved])
    sc.click_menu_item("Настройки")
    assert clicks == [S.MENU, (1150, 460)]


def _reply_scenario(tmp_path, monkeypatch, peer, after):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    clicks, typed = [], []
    sc.click = lambda p, right=False: clicks.append((p, right))
    sc.type_a = typed.append
    sc.gi = lambda *a, **k: None
    sc.frame_a = lambda name: name
    sc.server_domain = lambda: "srv"
    monkeypatch.setattr(S, "find_peer_bubble", lambda path, step=1: peer)
    calls = []

    def msgs():
        calls.append(1)
        return [{"event_id": "old", "sender": "@x:srv"}] if len(calls) == 1 \
            else [{"event_id": "old", "sender": "@x:srv"}] + after
    sc.b_messages = msgs
    monkeypatch.setattr(S, "ocr", lambda path, box=None, scale=2, lang="eng":
                        sc.room)
    sc.tsv_a = lambda path: (_ for _ in ()).throw(OSError())
    monkeypatch.setattr(S, "find_reply_arrow", lambda path, peer: (411, 303))
    # the frames are names, not images: no open menu unless a test says so
    monkeypatch.setattr(S, "message_menu_open", lambda path: False)
    # B's OCR would "see" the text (a notification popup) in every case
    sc.wait_text = lambda *a, **k: True
    return sc, clicks


def test_reply_right_clicks_the_found_bubble(tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, (358, 327), [
        {"event_id": "n", "sender": f"@{_scenario_user(tmp_path, monkeypatch)}:srv",
         "type": "m.room.encrypted"}])
    sc.reply()
    assert clicks[0] == ((358, 327), True)
    assert clicks[1][0] == (411, 303)


def _room_ok(sc, monkeypatch, header, words=None):
    monkeypatch.setattr(S, "ocr", lambda path, box=None, scale=2, lang="eng":
                        header)
    sc.tsv_a = lambda path: (_ for _ in ()).throw(OSError()) \
        if words is None else words


def test_reply_without_an_arrow_fails_and_clicks_nothing_more(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, (358, 327), [])
    monkeypatch.setattr(S, "find_reply_arrow", lambda path, peer: None)
    with pytest.raises(S.StepFail, match="no reply arrow in the toolbar"):
        sc.reply()
    assert clicks == [((358, 327), True)]


def _reply_menu_race(tmp_path, monkeypatch, arrows, menu):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, (358, 327), [
        {"event_id": "n", "sender": f"@{_scenario_user(tmp_path, monkeypatch)}:srv",
         "type": "m.room.encrypted"}])
    arrows, menu = iter(arrows), iter(menu)
    monkeypatch.setattr(S, "find_reply_arrow",
                        lambda path, peer: next(arrows, None))
    monkeypatch.setattr(S, "message_menu_open", lambda p: next(menu, False))
    calls = []
    sc.gi = lambda *a, **k: calls.append(a) or "OK"
    return sc, clicks, calls


def test_reply_menu_race_open_menu_gets_one_escape_then_the_arrow(
        tmp_path, monkeypatch):
    sc, clicks, calls = _reply_menu_race(tmp_path, monkeypatch,
                                         [None, (411, 303)], [True])
    sc.reply()
    assert calls.count(("key", "Escape")) == 1
    assert clicks[1][0] == (411, 303)


def test_reply_menu_race_no_menu_and_no_arrow_fails_without_escape(
        tmp_path, monkeypatch):
    sc, clicks, calls = _reply_menu_race(tmp_path, monkeypatch, [None], [False])
    with pytest.raises(S.StepFail) as e:
        sc.reply()
    assert "no reply arrow in the toolbar after the right click" in str(e.value)
    assert "Escape did not" not in str(e.value)
    assert ("key", "Escape") not in calls


def test_reply_menu_race_menu_twice_fails_with_the_menu_wording(
        tmp_path, monkeypatch):
    sc, clicks, calls = _reply_menu_race(tmp_path, monkeypatch,
                                         [None, None], [True, True])
    with pytest.raises(S.StepFail, match="message menu opened instead and "
                                         "Escape did not bring the hover bar"):
        sc.reply()
    assert calls.count(("key", "Escape")) == 1


def _toolbar(tmp_path, name, arrow=True, emoji=True):
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (1280, 720), (249, 249, 249))
    d = ImageDraw.Draw(img)
    d.rectangle((246, 310, 420, 400), fill=(226, 226, 226))   # bubble
    if emoji:
        d.rounded_rectangle((241, 288, 417, 318), 14, fill=(255, 255, 255))
        cols = [(250, 200, 30), (220, 40, 40), (40, 160, 60), (240, 130, 20),
                (150, 60, 180)]
        for i, cx in enumerate((259, 290, 321, 352, 382)):
            d.rectangle((cx - 10, 293, cx + 10, 313), fill=cols[i])
        if arrow:
            d.polygon([(402, 303), (412, 295), (412, 311)], fill=(40, 40, 40))
            d.rectangle((411, 301, 420, 305), fill=(40, 40, 40))
    p = str(tmp_path / name)
    img.save(p)
    return p


def test_reply_arrow_found_at_its_centre(tmp_path):
    x, y = S.find_reply_arrow(_toolbar(tmp_path, "a.png"), (358, 352))
    assert abs(x - 411) <= 4 and abs(y - 303) <= 3


def _toolbar_wide(tmp_path, name):
    from PIL import Image, ImageDraw
    p = _toolbar(tmp_path, name)
    img = Image.open(p)
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((241, 288, 475, 318), 14, fill=(255, 255, 255))
    for cx, col in zip((259, 290, 321, 352, 382),
                       [(250, 200, 30), (220, 40, 40), (40, 160, 60),
                        (240, 130, 20), (150, 60, 180)]):
        d.rectangle((cx - 10, 293, cx + 10, 313), fill=col)
    d.polygon([(405, 303), (413, 295), (413, 311)], fill=(40, 40, 40))
    d.rectangle((413, 301, 418, 305), fill=(40, 40, 40))
    d.rectangle((429, 296, 441, 310), fill=(40, 40, 40))   # forum
    d.rectangle((453, 296, 465, 310), fill=(40, 40, 40))   # copy
    img.save(p)
    return p


def test_reply_arrow_first_icon_when_forum_and_copy_follow(tmp_path):
    x, y = S.find_reply_arrow(_toolbar_wide(tmp_path, "w.png"), (358, 352))
    assert abs(x - 411) <= 5 and abs(y - 303) <= 3


def test_reply_arrow_none_without_toolbar_or_without_arrow(tmp_path):
    assert S.find_reply_arrow(_toolbar(tmp_path, "n.png", emoji=False),
                              (358, 352)) is None
    assert S.find_reply_arrow(_toolbar(tmp_path, "m.png", arrow=False),
                              (358, 352)) is None


def test_reply_fails_when_a_left_the_room_and_types_nothing(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, (358, 327), [])
    _room_ok(sc, monkeypatch, "prevxA 123")
    typed = []
    sc.type_a = typed.append
    with pytest.raises(S.StepFail, match="A left the scenario room.*prevxA"):
        sc.reply()
    assert typed == [] and (S.COMPOSER, False) not in clicks


def _scenario_user(tmp_path, monkeypatch):
    return _scenario(tmp_path, FakeGuest(), monkeypatch).user(
        _scenario(tmp_path, FakeGuest(), monkeypatch).ua)


def test_reply_without_a_bubble_fails(tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, None, [])
    with pytest.raises(S.StepFail, match="no peer bubble"):
        sc.reply()
    assert clicks == []


def test_reply_not_in_the_room_fails_despite_notification_ocr(
        tmp_path, monkeypatch):
    sc, clicks = _reply_scenario(tmp_path, monkeypatch, (358, 327), [])
    with pytest.raises(S.StepFail, match="did not arrive in the scenario room"):
        sc.reply()


def test_reply_event_arrived_rules():
    assert not S.reply_event_arrived([])
    assert S.reply_event_arrived([{"type": "m.room.encrypted"}])
    assert S.reply_event_arrived(
        [{"type": "m.room.message", "content": {"body": "Reply from A"}}])
    assert not S.reply_event_arrived(
        [{"type": "m.room.message", "content": {"body": "other"}}])


def _aevent_scenario(tmp_path, monkeypatch, after):
    """A step run where B's OCR sees the text (a notification) always."""
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    sc.click = lambda *a, **k: None
    sc.type_a = lambda t: None
    sc.gi = lambda *a, **k: None
    sc.frame_a = lambda name: name
    sc.server_domain = lambda: "srv"
    sc.await_text_a = lambda *a, **k: None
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


@needs_ocr
def test_login_fields_are_found_in_the_old_right_half_layout(tmp_path):
    p, _ = _form(tmp_path / "old.png", 701, 187, banner=True)
    f = REAL_FIND_LOGIN_FIELDS(p)
    assert set(f) == {"server", "user", "password"}
    for name, (x0, y0, x1, y1) in f.items():
        assert abs(x0 - 701) <= 3 and abs(x1 - 1091) <= 3
    assert f["server"][1] < f["user"][1] < f["password"][1]
    assert abs(f["server"][1] - 187) <= 3 and abs(f["password"][3] - 48 - 
                                                   f["password"][1]) <= 3


@needs_ocr
def test_login_fields_are_found_in_the_new_centred_column_without_logo(
        tmp_path):
    # new layout: one column maxWidth 448 centred at x=640, no logo, so the
    # fields start higher; nothing here is a point of the old layout
    left = 640 - 224
    p, _ = _form(tmp_path / "new.png", left, 120, width=448)
    f = REAL_FIND_LOGIN_FIELDS(p)
    for name, (x0, y0, x1, y1) in f.items():
        assert abs(x0 - left) <= 3 and abs(x1 - (left + 448)) <= 3
        cx, cy = S.field_centre(f[name])
        assert abs(cx - 640) <= 3
    assert abs(f["server"][1] - 120) <= 3
    assert abs(S.field_centre(f["user"])[1] - (120 + 107 + 24)) <= 4
    assert S.field_centre(f["password"])[1] > S.field_centre(f["user"])[1]
    # the text areas lie inside their fields
    for name, box in f.items():
        x0, y0, x1, y1 = S.field_crop(name, box)
        assert box[0] < x0 < x1 < box[2] and box[1] < y0 < y1 < box[3]


@needs_ocr
def test_login_locator_raises_without_a_form(tmp_path):
    img = Image.new("RGB", (1280, 720), (250, 250, 250))
    d = ImageDraw.Draw(img)
    d.text((100, 100), "Чаты и комнаты", fill=(30, 30, 30),
           font=ImageFont.truetype(FONT_FILE, 20))
    img.save(tmp_path / "nf.png")
    with pytest.raises(S.StepFail, match="homeserver"):
        REAL_FIND_LOGIN_FIELDS(str(tmp_path / "nf.png"))


@needs_ocr
def test_login_locator_names_the_field_that_is_missing(tmp_path):
    p, _ = _form(tmp_path / "two.png", 701, 187, fields=2)
    with pytest.raises(S.StepFail, match="password"):
        REAL_FIND_LOGIN_FIELDS(p)
    assert set(REAL_FIND_LOGIN_FIELDS(p, ("server", "user"))) == {
        "server", "user"}


@needs_ocr
def test_login_locator_needs_the_label_not_just_borders(tmp_path):
    # falsification: a frame with the three bordered boxes but no label text
    p, _ = _form(tmp_path / "lab.png", 701, 187)
    img = Image.open(p)
    ImageDraw.Draw(img).rectangle((690, 170, 1100, 240), fill=(250, 250, 250))
    ImageDraw.Draw(img).rectangle((701, 187, 1091, 234), outline=(110, 110, 110))
    img.save(p)
    with pytest.raises(S.StepFail, match="homeserver"):
        REAL_FIND_LOGIN_FIELDS(p)


@needs_real
@needs_ocr
@pytest.mark.parametrize("frame,boxes", [
    ("01c-user-typed-010904.png", OLD_A_FIELDS),
    ("01-start-010904.png", OLD_A_FIELDS),
    ("01d-probe-010904.png", OLD_A_FIELDS),
    ("06a-b-login-010904.png", OLD_B_FIELDS),
    ("06b-b-form-filled-010904.png", OLD_B_FIELDS),
    ("06c-b-probe-010904.png", OLD_B_FIELDS)])
def test_real_old_frames_login_centres_lie_inside_the_old_boxes(frame, boxes):
    f = REAL_FIND_LOGIN_FIELDS(os.path.join(REAL_RUN, frame))
    for name in ("server", "user", "password"):
        cx, cy = S.field_centre(f[name])
        x0, y0, x1, y1 = boxes[name]
        assert x0 < cx < x1 and y0 < cy < y1, (frame, name, cx, cy)
        crop = S.field_crop(name, f[name])
        assert x0 <= crop[0] and crop[2] <= x1 and y0 <= crop[1] < crop[3] <= y1


@needs_real
@needs_ocr
def test_real_non_form_frame_has_no_login_fields():
    with pytest.raises(S.StepFail, match="homeserver"):
        REAL_FIND_LOGIN_FIELDS(os.path.join(REAL_RUN,
                                            "03-chat-list-010904.png"))


TOOLTIP_RUN = ("/var/lib/barechat-autobuild/master/windows/scn/"
               "20261122T232302Z-1109031/01a-server-typed-022302.png")
needs_tooltip_run = pytest.mark.skipif(not os.path.exists(TOOLTIP_RUN),
                                       reason="real tooltip frame absent")


@needs_tooltip_run
@needs_ocr
def test_real_frame_with_a_tooltip_over_the_form_gives_the_true_boxes():
    f = REAL_FIND_LOGIN_FIELDS(TOOLTIP_RUN)
    assert 295 <= f["user"][1] <= 303 and 344 <= f["user"][3] <= 350
    assert 355 <= f["password"][1] <= 363 and 410 <= f["password"][3] <= 418


FOCUS_RUN = ("/var/lib/barechat-autobuild/master/windows/scn/"
             "20261123T000828Z-2121781")
needs_focus_run = pytest.mark.skipif(not os.path.isdir(FOCUS_RUN),
                                     reason="real run frames not on this host")


def _focus_frame(name):
    return os.path.join(FOCUS_RUN, name + "-030828.png")


@needs_focus_run
@needs_ocr
def test_real_b_frame_with_a_focused_server_field_gives_the_true_boxes():
    # the focused field's small blue label is not read by OCR; the form is
    # found by its three equal-width boxes
    f = REAL_FIND_LOGIN_FIELDS(_focus_frame("06a-b-login"))
    assert 153 <= f["server"][1] <= 160 and 200 <= f["server"][3] <= 206
    assert 265 <= f["user"][1] <= 271 and 313 <= f["user"][3] <= 319
    assert 325 <= f["password"][1] <= 331 and 381 <= f["password"][3] <= 387
    for box in f.values():
        assert 698 <= box[0] <= 706 and 1084 <= box[2] <= 1092


@needs_focus_run
@needs_ocr
@pytest.mark.parametrize("frame", ["01-start", "01a-server-typed",
                                   "01c-user-typed"])
def test_real_a_frames_still_give_the_true_boxes(frame):
    f = REAL_FIND_LOGIN_FIELDS(_focus_frame(frame))
    assert 184 <= f["server"][1] <= 190 and 232 <= f["server"][3] <= 238
    assert 296 <= f["user"][1] <= 302 and 344 <= f["user"][3] <= 350
    assert 356 <= f["password"][1] <= 362 and 410 <= f["password"][3] <= 418


@needs_focus_run
@needs_ocr
@pytest.mark.parametrize("frame", ["03-chat-list", "04-chat", "05-encrypted"])
def test_real_non_form_frames_of_the_focus_run_raise(frame):
    with pytest.raises(S.StepFail, match="homeserver"):
        REAL_FIND_LOGIN_FIELDS(_focus_frame(frame))


@needs_focus_run
def test_real_focus_run_frame_is_not_found_by_label_ocr_alone():
    # falsification of the premise: OCR of the whole frame does not read the
    # focused label, so an anchor on that label cannot find this form
    words = [w[1].lower() for w in S.tsv_words(
        S.tsv_of(_focus_frame("06a-b-login")))]
    assert not any(w.startswith(("домашн", "сервер", "homeserver"))
                   for w in words)


@needs_tooltip_run
def test_real_focus_colour_tells_focused_from_unfocused():
    fn = REAL_FIELD_FOCUSED
    assert fn(TOOLTIP_RUN, (701, 187, 1088, 234))        # server: focused
    assert not fn(TOOLTIP_RUN, (703, 299, 1087, 347))    # user: not


def test_focus_check_fails_clearly_when_the_click_never_focuses(
        tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    monkeypatch.setattr(S, "field_focused", lambda path, box: False)
    with pytest.raises(S.StepFail, match="username field did not take focus"):
        sc.login()
    assert [c for c in calls if c[0][:1] == ("type",)] == [
        c for c in calls if c[0] == ("type", HS.rstrip("/"))]
    assert not _secret_sent(calls)


def test_focus_check_retries_the_click_and_then_types(tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    answers = iter([False, True, True])
    monkeypatch.setattr(S, "field_focused",
                        lambda path, box: next(answers, True))
    try:
        sc.login()
    except S.StepFail:
        pass
    clicks = [tuple(c[0][1:]) for c in calls if c[0][0] == "click"]
    assert clicks.count(OLD_LOGIN_USER) == 2


def test_pointer_leaves_the_form_before_the_server_typed_frame(
        tmp_path, monkeypatch):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    order = []
    sc.gi = lambda *a, stdin=None: order.append(a)
    sc.frame_a = lambda name: order.append(("frame", name)) or name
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


@pytest.mark.parametrize("kw", [{}, {"label": ""}, {"red": True},
                                {"size": (1280, 720)}])
def test_b_chip_is_found_inside_the_own_bubble(tmp_path, kw):
    c = S.find_b_reaction_chip(_own_bubble(tmp_path / "c.png", **kw))
    assert c is not None and 833 < c[0] < 880 and 418 < c[1] < 440


@pytest.mark.parametrize("kw", [{"chip": False},
                                {"chip": False, "badge": True}])
def test_b_chip_is_absent_without_a_pill_and_an_edit_badge_is_not_one(
        tmp_path, kw):
    assert S.find_b_reaction_chip(_own_bubble(tmp_path / "n.png", **kw)) is None


def test_b_chip_is_not_taken_from_a_grey_peer_bubble(tmp_path):
    img = Image.new("RGB", (1280, 800), (250, 250, 250))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((306, 380, 500, 500), 12, fill=(225, 225, 225))
    d.rounded_rectangle((318, 418, 346, 440), 10, fill=(245, 245, 245))
    _heart(d, 331, 429)
    img.save(tmp_path / "p.png")
    assert S.find_b_reaction_chip(str(tmp_path / "p.png")) is None


@needs_real
@pytest.mark.parametrize("frame,present", [
    ("16d-b-reaction-010904.png", True),
    ("17g-b-after-010904.png", False), ("17i-b-restart-010904.png", False),
    ("17d-b-chip-010904.png", False)])
def test_real_b_frames_chip_present_and_withdrawn(frame, present):
    c = S.find_b_reaction_chip(os.path.join(REAL_RUN, frame))
    assert (c is not None) == present
    if present:
        assert 833 <= c[0] <= 860 and 418 <= c[1] <= 440


def _b_scn(tmp_path, monkeypatch, chip, word):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S, "find_b_reaction_chip",
                        lambda p: (1, 1) if chip else None)
    monkeypatch.setattr(S, "ocr", lambda *a, **k:
                        "1 реакция" if word else "hello")
    return sc


@pytest.mark.parametrize("chip,word,shown", [
    (True, False, True), (False, True, True), (True, True, True),
    (False, False, False)])
def test_b_judges_the_reaction_by_chip_or_word(tmp_path, monkeypatch, chip,
                                               word, shown):
    sc = _b_scn(tmp_path, monkeypatch, chip, word)
    assert sc.b_shows_reaction("f.png") is shown
    assert sc.b_chip_gone("f.png") is (not shown)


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


@pytest.mark.parametrize("avatar,h", [("above", 100), ("beside", 72),
                                      ("beside", 100), ("above", 72)])
def test_a_side_chip_and_bubble_finders_ignore_avatar_row_and_height(
        tmp_path, avatar, h):
    p, centre = _a_chat(tmp_path / "a.png", avatar, h)
    box = S.peer_bubble_box(p)
    assert box is not None and abs(box[0] - 306) <= 2 and abs(box[3] - 400) <= 2
    assert abs(box[3] - box[1] - h) <= 3
    assert S.find_peer_bubble(p) == (round((box[0] + box[2]) / 2),
                                     round((box[1] + box[3]) / 2))
    c = S.find_reaction_chip(p)
    assert c is not None and abs(c[0] - centre[0]) <= 2 \
        and abs(c[1] - centre[1]) <= 2


# -- New Group dialog: focus and text are proven on frames ---------------------
GREY_BORDER = (176, 176, 176)
FOCUS_BORDER = (23, 96, 165)
GROUP_BOXES = {"name": (513, 259, 766, 307), "topic": (513, 315, 766, 363),
               "invite": (513, 371, 766, 418)}


def _group_dialog(path, focused=None, typed=None):
    """Drawn New Group dialog over a dimmed page (scrim darker than the grey
    field borders, as on a real frame); the focused field has a blue border,
    typed maps a field to the text drawn in it."""
    img = Image.new("RGB", (1280, 720), (150, 150, 150))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((485, 188, 795, 507), 28, fill=(232, 232, 232))
    font = ImageFont.truetype(FONT_FILE, 17)
    for name, (x0, y0, x1, y1) in GROUP_BOXES.items():
        col = FOCUS_BORDER if name == focused else GREY_BORDER
        d.rounded_rectangle((x0, y0, x1, y1), 10, outline=col,
                            width=2 if name == focused else 1)
        text = (typed or {}).get(name)
        d.text((x0 + 14, y0 + 13), text or {"name": "Room name",
               "topic": "Topic", "invite": "Invite"}[name],
               fill=(20, 20, 20) if text else (110, 110, 110), font=font)
    img.save(path)
    return str(path)


@needs_ocr
def test_group_fields_are_found_by_their_borders(tmp_path):
    f = S.find_group_fields(_group_dialog(tmp_path / "g.png"))
    assert set(f) == {"name", "topic", "invite"}
    for name, (x0, y0, x1, y1) in f.items():
        gx0, gy0, gx1, gy1 = GROUP_BOXES[name]
        # the straight part of a rounded border starts after the corner
        assert abs(x0 - gx0) <= 12 and abs(x1 - gx1) <= 12
        assert abs(y0 - gy0) <= 3 and abs(y1 - gy1) <= 3


def test_group_fields_raise_on_a_frame_without_the_dialog(tmp_path):
    Image.new("RGB", (1280, 720), (250, 250, 250)).save(tmp_path / "e.png")
    with pytest.raises(S.StepFail, match="New Group dialog fields"):
        S.find_group_fields(str(tmp_path / "e.png"))


@needs_ocr
def test_group_focus_and_text_are_told_apart_in_both_directions(tmp_path):
    # defect present: name field unfocused and empty; defect gone: focused
    # with the name in it
    bad = _group_dialog(tmp_path / "bad.png", focused="invite",
                        typed={"invite": "@bc_win_wb123456:srv"})
    good = _group_dialog(tmp_path / "good.png", focused="name",
                         typed={"name": "scen-123456"})
    fb, fg = S.find_group_fields(bad), S.find_group_fields(good)
    assert not REAL_FIELD_FOCUSED(bad, fb["name"])
    assert REAL_FIELD_FOCUSED(bad, fb["invite"])
    assert REAL_FIELD_FOCUSED(good, fg["name"])
    assert not S.field_has_text(bad, fb["name"], "scen-123456")
    assert S.field_has_text(good, fg["name"], "scen-123456")
    assert S.field_has_text(bad, fb["invite"], "bc_win_wb123456")


REAL_GROUP_FAIL = ("/var/lib/barechat-autobuild/master/windows/scn/"
                   "20261123T004406Z-2905207/03a-group-dialog-034406.png")


@pytest.fixture
def real_group_fail(tmp_path):
    # the run dir rotates every autobuild tick: read the bytes once, here,
    # and skip when they cannot be read (not only when the path is absent)
    try:
        with open(REAL_GROUP_FAIL, "rb") as fh:
            data = fh.read()
    except OSError:
        pytest.skip("real failing frame not on this host")
    if not data:
        pytest.skip("real failing frame unreadable")
    p = tmp_path / "real-03a.png"
    p.write_bytes(data)
    return str(p)


@needs_ocr
def test_real_failing_group_frame_has_an_empty_unfocused_room_name(
        real_group_fail):
    p = real_group_fail
    f = S.find_group_fields(p)
    assert not REAL_FIELD_FOCUSED(p, f["name"])
    assert REAL_FIELD_FOCUSED(p, f["invite"])
    assert not S.field_has_text(p, f["name"], "scen-034406")
    assert not S.field_has_text(p, f["name"], "scen-030828")


NARROW_BOXES = {"name": (529, 259, 750, 307), "topic": (529, 315, 750, 363),
                "invite": (529, 371, 750, 419)}


def _group_states(path, boxes, floated=(), focused=None,
                  dialog=(485, 188, 795, 507)):
    """Drawn dialog like a real narrow one: a field whose label floated has a
    gap cut in its top border (so that border line is too short to be seen)
    and the small label sits on the border; the others show a placeholder."""
    img = Image.new("RGB", (1280, 720), (150, 150, 150))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle(dialog, 28, fill=(232, 232, 232))
    big, small = (ImageFont.truetype(FONT_FILE, 17),
                  ImageFont.truetype(FONT_FILE, 12))
    for name, (x0, y0, x1, y1) in boxes.items():
        on = name == focused
        d.rounded_rectangle((x0, y0, x1, y1), 10,
                            outline=FOCUS_BORDER if on else GREY_BORDER,
                            width=2 if on else 1)
        if name in floated:
            d.rectangle((x0 + 12, y0 - 3, x0 + 120, y0 + 3), fill=(232, 232, 232))
            d.text((x0 + 16, y0 - 8), "Label", fill=(23, 96, 165), font=small)
        else:
            d.text((x0 + 14, y0 + 13), "Placeholder", fill=(110, 110, 110),
                   font=big)
    img.save(path)
    return str(path)


@needs_ocr
@pytest.mark.parametrize("boxes", [GROUP_BOXES, NARROW_BOXES])
@pytest.mark.parametrize("floated,focused", [
    ((), None), (("name",), "name"), (("invite",), "invite"),
    (("name", "invite"), "invite"), (("name",), None),
    (("invite",), None), (("name", "topic", "invite"), "topic")])
def test_group_fields_are_found_in_every_label_state(
        tmp_path, boxes, floated, focused):
    p = _group_states(tmp_path / "s.png", boxes, floated, focused)
    f = S.find_group_fields(p)
    assert list(f) == ["name", "topic", "invite"]
    for name, (x0, y0, x1, y1) in f.items():
        gx0, gy0, gx1, gy1 = boxes[name]
        assert abs(y0 - gy0) <= 3 and abs(y1 - gy1) <= 3, (name, f)
        assert abs(x0 - gx0) <= 12 and abs(x1 - gx1) <= 12, (name, f)
    for name in f:
        assert REAL_FIELD_FOCUSED(p, f[name]) == (name == focused), (name, f)


# The dialog with the Encrypt switch is about 735 px wide on a 1280 frame and
# its fields about 690 px; testdata/group_dialog_wide.png is the real frame of
# a red run (the dialog open, nothing typed), the two no_dialog frames are the
# chat list and its menu of the same run.
TESTDATA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "testdata")
WIDE_BOXES = {"name": (296, 219, 984, 267), "topic": (296, 275, 984, 323),
              "invite": (296, 331, 984, 379)}


def test_real_wide_group_dialog_frame_gives_three_ordered_fields():
    p = os.path.join(TESTDATA, "group_dialog_wide.png")
    f = S.find_group_fields(p)
    assert list(f) == ["name", "topic", "invite"]
    assert f["name"][1] < f["topic"][1] < f["invite"][1]
    for name, (x0, y0, x1, y1) in f.items():
        gx0, gy0, gx1, gy1 = WIDE_BOXES[name]
        assert abs(y1 - y0 - 47) <= 3, (name, f)
        assert abs(y0 - gy0) <= 3 and abs(y1 - gy1) <= 3, (name, f)
        assert abs(x0 - gx0) <= 12 and abs(x1 - gx1) <= 12, (name, f)
        # a click at the centre lands inside the real field, and the point
        # field_focused reads is on the field's top border
        assert gx0 < (x0 + x1) // 2 < gx1 and x1 - 40 < gx1
    assert not any(REAL_FIELD_FOCUSED(p, b) for b in f.values())


@pytest.mark.parametrize("name", ["chat_list_menu_no_dialog.png",
                                  "chat_list_no_dialog.png"])
def test_real_frames_without_the_group_dialog_still_raise(name):
    with pytest.raises(S.StepFail, match="New Group dialog fields"):
        S.find_group_fields(os.path.join(TESTDATA, name))


@needs_ocr
@pytest.mark.parametrize("floated,focused", [
    ((), None), (("name",), "name"), (("invite",), "invite"),
    (("name", "topic", "invite"), "topic")])
def test_wide_group_fields_are_found_in_every_label_state(
        tmp_path, floated, focused):
    p = _group_states(tmp_path / "w.png", WIDE_BOXES, floated, focused,
                      dialog=(273, 148, 1007, 547))
    f = S.find_group_fields(p)
    assert list(f) == ["name", "topic", "invite"]
    for name, (x0, y0, x1, y1) in f.items():
        gx0, gy0, gx1, gy1 = WIDE_BOXES[name]
        assert abs(y0 - gy0) <= 3 and abs(y1 - gy1) <= 3, (name, f)
        assert abs(x0 - gx0) <= 12 and abs(x1 - gx1) <= 12, (name, f)
    for name in f:
        assert REAL_FIELD_FOCUSED(p, f[name]) == (name == focused), (name, f)


# -- Create button: its place follows the dialog width -------------------------
# testdata/group_dialog_wide_filled.png is the real frame before Create was
# pressed (name and invitee typed, the stand login painted over). The real
# click at the old fixed point GROUP_CREATE hit blank dialog area and nothing
# happened; the button is the blue block at x 880..984, y 484..523.
WIDE_FILLED = os.path.join(TESTDATA, "group_dialog_wide_filled.png")


def test_create_button_is_found_on_the_real_wide_dialog():
    x, y = S.find_group_create(WIDE_FILLED)
    assert 880 <= x <= 984 and 484 <= y <= 523, (x, y)
    # the fixed point of the narrow dialog is not on the button
    gx, gy = S.GROUP_CREATE
    assert not (880 <= gx <= 984 and 484 <= gy <= 523)


@pytest.mark.parametrize("name", ["chat_list_menu_no_dialog.png",
                                  "chat_list_no_dialog.png"])
def test_create_button_not_found_on_frames_without_the_dialog(name):
    with pytest.raises(S.StepFail, match="Create button not found"):
        S.find_group_create(os.path.join(TESTDATA, name))


def test_create_button_is_found_on_a_narrow_dialog_too(tmp_path):
    img = Image.new("RGB", (1280, 720), (150, 150, 150))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((485, 188, 795, 507), 28, fill=(232, 232, 232))
    d.rounded_rectangle((655, 445, 775, 484), 20, fill=FOCUS_BORDER)
    d.text((560, 458), "Cancel", fill=FOCUS_BORDER,
           font=ImageFont.truetype(FONT_FILE, 17))
    img.save(tmp_path / "n.png")
    x, y = S.find_group_create(str(tmp_path / "n.png"))
    assert abs(x - 715) <= 3 and abs(y - 464) <= 3, (x, y)


def test_chat_list_presses_create_where_the_button_is_on_the_frame(
        tmp_path, monkeypatch):
    sc, log = _group_scn(tmp_path, monkeypatch, lambda b: True,
                         lambda b: True)
    monkeypatch.setattr(S, "find_group_create", REAL_FIND_GROUP_CREATE)
    sc.frame_a = lambda name: log.append(("frame", name)) or WIDE_FILLED
    monkeypatch.setattr(S.Scenario, "group_dialog_open", lambda self, p: False)
    sc.click_menu_item = lambda label: None
    sc.await_text_a = lambda *a, **k: None
    sc.chat_list()
    clicks = [pt for kind, pt in log if kind == "click"]
    assert len(clicks) == 3   # name, invite, then Create
    assert clicks[-1] != S.GROUP_CREATE
    assert 880 <= clicks[-1][0] <= 984 and 484 <= clicks[-1][1] <= 523


def test_group_fields_not_taken_from_lines_that_are_not_a_stack(tmp_path):
    # falsification: one lone bordered box is not the dialog
    img = Image.new("RGB", (1280, 720), (232, 232, 232))
    ImageDraw.Draw(img).rounded_rectangle(
        (529, 259, 750, 307), 10, outline=GREY_BORDER)
    img.save(tmp_path / "one.png")
    with pytest.raises(S.StepFail, match="New Group dialog fields"):
        S.find_group_fields(str(tmp_path / "one.png"))


WIN_FRAMES = "/var/tmp/barechat/frames-win-0127"


@needs_ocr
def test_real_frames_with_a_floated_invite_label_find_all_fields(tmp_path):
    frames = {}
    for n, who in (("s03-chat_list-fail-042740.png", "invite"),
                   ("03a-name-typed-042740.png", "name"),
                   ("03a-invite-focus-1-042740.png", "invite")):
        try:
            with open(os.path.join(WIN_FRAMES, n), "rb") as fh:
                data = fh.read()
        except OSError:
            pytest.skip("real frames not on this host")
        p = tmp_path / n
        p.write_bytes(data)
        frames[str(p)] = who
    for p, who in frames.items():
        f = S.find_group_fields(p)
        assert list(f) == ["name", "topic", "invite"]
        assert f["name"][1] < f["topic"][1] < f["invite"][1]
        assert REAL_FIELD_FOCUSED(p, f[who])
        assert not REAL_FIELD_FOCUSED(p, f["topic"])


def _group_scn(tmp_path, monkeypatch, focused, has_text):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room, sc.ua, sc.ub = "scen-123456", "wa1", "wb1"
    sc.server_domain = lambda: "srv"
    log = []
    sc.click = lambda pt, right=False: log.append(("click", pt))
    sc.type_a = lambda t: log.append(("type", t))
    sc.frame_a = lambda name: log.append(("frame", name)) or name
    monkeypatch.setattr(S, "find_group_fields", lambda p: dict(GROUP_BOXES))
    monkeypatch.setattr(S, "field_focused", lambda p, b: focused(b))
    monkeypatch.setattr(S, "field_has_text", lambda p, b, t: has_text(b))
    monkeypatch.setattr(S, "find_group_create", lambda p: S.GROUP_CREATE)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, log


def test_group_fill_clicks_each_field_confirms_focus_then_types(
        tmp_path, monkeypatch):
    sc, log = _group_scn(tmp_path, monkeypatch, lambda b: True,
                         lambda b: True)
    REAL_FILL_GROUP_DIALOG(sc)
    ev = [e for e in log if e[0] != "frame"]
    assert ev == [("click", S.field_centre(GROUP_BOXES["name"])),
                  ("type", "scen-123456"),
                  ("click", S.field_centre(GROUP_BOXES["invite"])),
                  ("type", "@bc_win_wb1:srv")]
    # focus is confirmed on a frame taken after the click, before typing
    i = log.index(("click", S.field_centre(GROUP_BOXES["name"])))
    assert log[i + 1][0] == "frame" and log[i + 2] == ("type", "scen-123456")


def test_group_fill_retries_the_click_then_types(tmp_path, monkeypatch):
    answers = iter([False, False, True])
    sc, log = _group_scn(tmp_path, monkeypatch,
                         lambda b: b != GROUP_BOXES["name"] or next(answers),
                         lambda b: True)
    REAL_FILL_GROUP_DIALOG(sc)
    clicks = [e for e in log if e == ("click", S.field_centre(
        GROUP_BOXES["name"]))]
    assert len(clicks) == 3


@pytest.mark.parametrize("field,label", [("name", "Room name"),
                                         ("invite", "Invite users")])
def test_group_fill_fails_when_a_field_never_takes_focus(
        tmp_path, monkeypatch, field, label):
    sc, log = _group_scn(tmp_path, monkeypatch,
                         lambda b: b != GROUP_BOXES[field], lambda b: True)
    with pytest.raises(S.StepFail, match=f"{label} field.*did not take focus"):
        REAL_FILL_GROUP_DIALOG(sc)
    assert [e for e in log if e[0] == "click"].count(
        ("click", S.field_centre(GROUP_BOXES[field]))) == S.FOCUS_TRIES
    assert ("type", "@bc_win_wb1:srv") not in log


def test_chat_list_does_not_press_create_when_the_name_is_not_in_the_field(
        tmp_path, monkeypatch):
    sc, log = _group_scn(tmp_path, monkeypatch, lambda b: True,
                         lambda b: False)
    sc.click_menu_item = lambda label: None
    monkeypatch.setattr(S.Scenario, "fill_group_dialog",
                        REAL_FILL_GROUP_DIALOG)
    with pytest.raises(S.StepFail, match="room name is not in the Room name"):
        sc.chat_list()
    assert ("click", S.GROUP_CREATE) not in log
    assert ("frame", "03a-group-dialog") not in log


def _create_press(tmp_path, monkeypatch, dialog_open):
    sc, notes, shots = _a_screens(tmp_path, monkeypatch, ["scen-123456"])
    monkeypatch.setattr(S.Scenario, "group_dialog_open", REAL_GROUP_DIALOG_OPEN)

    def fields(p):
        if dialog_open:
            return dict(GROUP_BOXES)
        raise S.StepFail("New Group dialog fields not found on the frame")
    monkeypatch.setattr(S, "find_group_fields", fields)
    return sc, shots


def test_chat_list_fails_at_once_when_the_dialog_is_still_open_after_create(
        tmp_path, monkeypatch):
    sc, shots = _create_press(tmp_path, monkeypatch, True)
    with pytest.raises(S.StepFail, match="Create press not registered: New "
                       "Group dialog still open after click.*not created"):
        sc.chat_list()
    assert sc.room_attempted is True
    assert "03-chat-list" not in shots   # no waiting for the list


def test_chat_list_goes_on_to_the_list_when_the_dialog_is_gone(
        tmp_path, monkeypatch):
    sc, shots = _create_press(tmp_path, monkeypatch, False)
    sc.chat_list()
    assert sc.room_attempted is True
    assert "03-chat-list" in shots


def _b_list(tmp_path, monkeypatch, texts, tsvs):
    """B's list after the accept: OCR text and TSV per fresh frame."""
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.room = "scen-77"
    texts, tsvs = iter(texts), iter(tsvs)
    lt, lv = [""], [""]
    clicks = []

    def nxt(*a, **k):
        lt[0] = next(texts, lt[0])
        return lt[0]

    def tv(path):
        if path.startswith("06-b-invite"):
            return INVITE_TSV
        lv[0] = next(tsvs, lv[0])
        return lv[0]
    monkeypatch.setattr(S, "ocr", nxt)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    monkeypatch.setattr(sc, "frame_b", lambda name: name)
    monkeypatch.setattr(sc, "click_b", clicks.append)
    monkeypatch.setattr(sc, "tsv_b", tv)
    return sc, clicks


def test_b_room_row_is_clicked_where_the_ocr_found_it(tmp_path, monkeypatch):
    rows = _menu_tsv(("Other", 1, 1, 100, 100, 80, 20),
                     ("scen-77", 2, 1, 300, 500, 100, 40))
    sc, clicks = _b_list(tmp_path, monkeypatch,
                         ["Принять", "scen-77 x", "scen-77 list", "Сообщение"], [rows])
    sc.b_accept_and_open()
    assert clicks == [INVITE_ACCEPT, (175, 260)]


def test_b_active_filter_is_cleared_before_the_row_is_clicked(
        tmp_path, monkeypatch):
    chip = _menu_tsv(("Показано", 1, 1, 100, 100, 80, 20),
                     ("Очистить", 2, 1, 400, 600, 100, 40))
    rows = _menu_tsv(("scen-77", 1, 1, 300, 500, 100, 40))
    sc, clicks = _b_list(
        tmp_path, monkeypatch,
        ["Принять", "scen-77 x", "Показано 0 из 28 Очистить", "scen-77 list",
         "Сообщение"],
        [chip, rows])
    sc.b_accept_and_open()
    assert clicks == [INVITE_ACCEPT, (225, 310), (175, 260)]


def test_b_filter_that_stays_on_fails_and_clicks_no_room(
        tmp_path, monkeypatch):
    chip = _menu_tsv(("Очистить", 1, 1, 400, 600, 100, 40))
    sc, clicks = _b_list(tmp_path, monkeypatch,
                         ["Принять", "scen-77 Очистить", "Очистить"], [chip])
    monkeypatch.setattr(S, "STEP_WAIT", 0)
    with pytest.raises(S.StepFail, match="filter was not cleared"):
        sc.b_accept_and_open()
    assert clicks == [INVITE_ACCEPT, (225, 310)]


def test_b_room_row_absent_is_a_clear_failure(tmp_path, monkeypatch):
    rows = _menu_tsv(("Other", 1, 1, 100, 100, 80, 20))
    sc, clicks = _b_list(tmp_path, monkeypatch,
                         ["Принять", "scen-77 x", "list"], [rows])
    with pytest.raises(S.StepFail, match="no row for scen-77"):
        sc.b_accept_and_open()
    assert clicks == [INVITE_ACCEPT]


def test_b_accept_clicks_the_label_not_the_fixed_point(tmp_path, monkeypatch):
    # (a) the agent row sits above, «Принять» is at y about 295
    sc, clicks = _join_tail(tmp_path, monkeypatch,
                            ["scen-1 Принять", "scen-1 list", "Сообщение"])
    sc.b_accept_and_open()
    assert clicks[0] == INVITE_ACCEPT == (177, 295)
    assert clicks[0] != (152, 223)


def test_b_accept_label_missing_from_the_tsv_fails(tmp_path, monkeypatch):
    # (b) plain OCR sees «принять», the TSV has no such word: no fallback click
    sc, clicks = _join_tail(tmp_path, monkeypatch, ["scen-1 Принять"])
    monkeypatch.setattr(sc, "tsv_b", lambda path: _menu_tsv(
        ("ИИ-агент", 1, 1, 100, 400, 120, 20)))
    with pytest.raises(S.StepFail, match="«Принять» not found"):
        sc.b_accept_and_open()
    assert clicks == []


def test_b_accept_other_page_opened_is_not_accepted(tmp_path, monkeypatch):
    # (c) after the click neither «принять» nor the room name: another page
    sc, clicks = _join_tail(tmp_path, monkeypatch,
                            ["scen-1 Принять", "Добавьте API-ключ"])
    monkeypatch.setattr(S, "STEP_WAIT", 0)
    with pytest.raises(S.StepFail, match="invite was not accepted"):
        sc.b_accept_and_open()
    assert clicks == [INVITE_ACCEPT]


# -- type_and_verify: the one typing step, on drawn frames ---------------------
class _Screen:
    """A drawn New Group dialog that reacts: a click focuses the field under
    it (the first `lose_clicks` clicks are lost), typing writes `modes`[n]
    into the focused field ("ok" the text, "wrong" other text, "lost" nothing,
    "dots" a masked secret)."""

    def __init__(self, tmp_path, sc, modes, lose_clicks=0):
        self.tmp, self.sc, self.modes = tmp_path, sc, list(modes)
        self.lose, self.focused, self.typed, self.dots = lose_clicks, None, {}, set()
        self.n, self.log = 0, []
        sc.click = self.click
        sc.type_a = self.type_a
        sc.frame_a = self.frame_a
        sc.gi = lambda *a, **k: self.log.append(("gi",) + a)

    def click(self, pt, right=False):
        self.log.append(("click", pt))
        if self.lose > 0:
            self.lose -= 1
            return
        for name, b in GROUP_BOXES.items():
            if b[1] <= pt[1] <= b[3]:
                self.focused = name

    def type_a(self, text):
        self.log.append(("type", text))
        mode = self.modes.pop(0) if self.modes else "ok"
        if self.focused is None:
            return
        if mode == "ok":
            self.typed[self.focused] = text
        elif mode == "wrong":
            self.typed[self.focused] = "qqqq wwww"
        elif mode == "dots":
            self.dots.add(self.focused)

    def frame_a(self, name):
        self.n += 1
        p = str(self.tmp / f"{self.n}-{name}.png")
        _group_dialog(p, self.focused, self.typed)
        if self.dots:
            img = Image.open(p)
            d = ImageDraw.Draw(img)
            for name_, b in GROUP_BOXES.items():
                if name_ in self.dots:
                    for i in range(8):
                        cx = b[0] + 30 + i * 16
                        d.ellipse((cx - 4, 285, cx + 4, 293), fill=(20, 20, 20))
            img.save(p)
        return p


def _tv(tmp_path, monkeypatch, modes, lose_clicks=0, text="scen-123456",
        secret=False):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S, "field_focused", REAL_FIELD_FOCUSED)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    scr = _Screen(tmp_path, sc, modes, lose_clicks)
    call = lambda: sc.type_and_verify(
        "Room name field", lambda p: S.find_group_fields(p)["name"], text,
        "t-focus", "t-typed", "text not in the Room name field",
        secret=secret)
    return sc, scr, call


@needs_ocr
def test_type_and_verify_passes_when_the_read_back_matches(tmp_path,
                                                           monkeypatch):
    sc, scr, call = _tv(tmp_path, monkeypatch, ["ok"])
    call()
    assert [e for e in scr.log if e[0] == "type"] == [("type", "scen-123456")]
    assert not [e for e in scr.log if e[0] == "gi"]


@needs_ocr
def test_type_and_verify_retypes_after_a_wrong_read_back(tmp_path,
                                                         monkeypatch):
    sc, scr, call = _tv(tmp_path, monkeypatch, ["wrong", "ok"])
    call()
    assert len([e for e in scr.log if e[0] == "type"]) == 2
    assert ("gi", "key", "Ctrl+A") in scr.log   # the wrong text is replaced
    assert scr.typed["name"] == "scen-123456"


@needs_ocr
def test_type_and_verify_fails_when_the_text_never_reads_back(tmp_path,
                                                              monkeypatch):
    sc, scr, call = _tv(tmp_path, monkeypatch, ["wrong", "lost"])
    with pytest.raises(S.StepFail, match="text not in the Room name field"):
        call()
    assert len([e for e in scr.log if e[0] == "type"]) == S.TYPE_TRIES


def test_type_and_verify_never_types_when_focus_is_never_confirmed(
        tmp_path, monkeypatch):
    sc, scr, call = _tv(tmp_path, monkeypatch, ["ok"], lose_clicks=99)
    with pytest.raises(S.StepFail,
                       match="Room name field did not take focus after 3"):
        call()
    assert not [e for e in scr.log if e[0] == "type"]


def test_type_and_verify_regains_focus_by_clicking_again(tmp_path,
                                                         monkeypatch):
    sc, scr, call = _tv(tmp_path, monkeypatch, ["ok"], lose_clicks=2)
    monkeypatch.setattr(S, "field_has_text", lambda p, b, t: True)
    call()
    assert len([e for e in scr.log if e[0] == "click"]) == 3


def _no_ocr(monkeypatch):
    def boom(*a, **k):
        raise AssertionError("a secret field was read by OCR")
    monkeypatch.setattr(S, "ocr", boom)
    monkeypatch.setattr(S, "tsv_of", boom)


def test_type_and_verify_secret_is_judged_by_dots_and_never_ocred(
        tmp_path, monkeypatch):
    _no_ocr(monkeypatch)
    sc, scr, call = _tv(tmp_path, monkeypatch, ["dots"], text="s3cr3t-value",
                        secret=True)
    call()   # dots present: passes without any OCR


def test_type_and_verify_secret_fails_without_dots_and_does_not_leak(
        tmp_path, monkeypatch):
    _no_ocr(monkeypatch)
    sc, scr, call = _tv(tmp_path, monkeypatch, ["lost", "lost"],
                        text="s3cr3t-value", secret=True)
    with pytest.raises(S.StepFail) as exc:
        call()
    assert "s3cr3t" not in str(exc.value)
    assert len([e for e in scr.log if e[0] == "type"]) == S.TYPE_TRIES


def test_field_has_secret_tells_dots_from_an_empty_field(tmp_path):
    p = _group_dialog(tmp_path / "e.png", focused="name")
    box = S.find_group_fields(p)["name"]
    assert not S.field_has_secret(p, box)
    img = Image.open(p)
    d = ImageDraw.Draw(img)
    for i in range(8):
        d.ellipse((530 + i * 16 - 4, 285, 530 + i * 16 + 4, 293),
                  fill=(20, 20, 20))
    img.save(p)
    assert S.field_has_secret(p, box)


# -- message composer: locator and verified typing -----------------------------
COMPOSER_BOX = (405, 609, 970, 657)
REAL_COMPOSER = "/var/tmp/barechat/frames-composer/s06-b_join-fail-035946.png"


def _composer_frame(path, text=None, present=True, bubble=False):
    """Drawn chat window: page 249, composer pill 226 with the hint or the
    typed text, icons left and a mic right (grey marks near the pill)."""
    img = Image.new("RGB", (1280, 720), (249, 249, 249))
    d = ImageDraw.Draw(img)
    font = ImageFont.truetype(FONT_FILE, 18)
    if bubble:   # a peer bubble in the message area: same grey, higher up
        d.rounded_rectangle((300, 300, 700, 400), 14, fill=(226, 226, 226))
    for cx in (281, 333, 381):
        d.ellipse((cx - 9, 624, cx + 9, 642), fill=(60, 60, 60))
    d.ellipse((990, 622, 1006, 644), fill=(30, 90, 170))
    if present:
        d.rounded_rectangle(COMPOSER_BOX, 24, fill=(226, 226, 226))
        d.text((425, 622), text or "Message...",
               fill=(20, 20, 20) if text else (110, 110, 110), font=font)
    img.save(path)
    return str(path)


@pytest.mark.parametrize("text", [None, "hello from A",
                                  "to edit v1 and a rather long line of text"])
def test_composer_is_found_empty_or_with_text(tmp_path, text):
    x0, y0, x1, y1 = S.find_composer(_composer_frame(tmp_path / "c.png", text))
    assert abs(x0 - 405) <= 14 and abs(x1 - 970) <= 14   # corners round
    assert abs(y0 - 609) <= 3 and abs(y1 - 657) <= 3


def test_composer_is_not_found_without_it_or_in_a_peer_bubble(tmp_path):
    p = _composer_frame(tmp_path / "n.png", present=False, bubble=True)
    assert S.find_composer(p) is None
    with pytest.raises(S.StepFail, match="composer not found"):
        S.composer_box(p)
    # and with the bubble present the composer below it is still the one found
    q = _composer_frame(tmp_path / "b.png", bubble=True)
    assert S.find_composer(q)[1] >= 600


def test_composer_is_found_on_the_real_empty_frame(tmp_path):
    try:
        with open(REAL_COMPOSER, "rb") as fh:
            data = fh.read()
    except OSError:
        pytest.skip("real composer frame not on this host")
    p = tmp_path / "real.png"
    p.write_bytes(data)
    x0, y0, x1, y1 = S.find_composer(str(p))
    assert (x0, y0, x1, y1) == (405, 609, 970, 657) or (
        abs(x0 - 405) <= 3 and abs(x1 - 970) <= 3 and abs(y0 - 609) <= 3
        and abs(y1 - 657) <= 3)


class _CScreen:
    """Drawn chat window that reacts to typing: modes[n] is "ok" (the text
    lands), "wrong" (other text), "lost" (nothing) for the n-th typing; Ctrl+A
    clears the field first."""

    def __init__(self, tmp_path, sc, modes, present=True, start=""):
        self.tmp, self.modes, self.present = tmp_path, list(modes), present
        self.text, self.n, self.log, self.clear = start, 0, [], False
        sc.click = lambda pt, right=False: self.log.append(("click", pt))
        sc.type_a = self.type_a
        sc.frame_a = self.frame_a
        sc.gi = lambda *a, **k: self.log.append(("gi",) + a)

    def type_a(self, text):
        self.log.append(("type", text))
        mode = self.modes.pop(0) if self.modes else "ok"
        if ("gi", "key", "Ctrl+A") in self.log[:-1] and self.clear is False:
            pass
        base = "" if self._cleared() else self.text
        self.text = base + {"ok": text, "wrong": "qqqq wwww", "lost": ""}[mode]

    def _cleared(self):
        # a Ctrl+A directly before this typing replaces the field content
        return len(self.log) >= 2 and self.log[-2] == ("gi", "key", "Ctrl+A")

    def frame_a(self, name):
        self.n += 1
        return _composer_frame(self.tmp / f"{self.n}.png", self.text or None,
                               self.present)


def _ctype(tmp_path, monkeypatch, modes, **kw):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    return sc, _CScreen(tmp_path, sc, modes, **kw)


@needs_ocr
def test_composer_typing_passes_when_the_read_back_matches(tmp_path,
                                                           monkeypatch):
    sc, scr = _ctype(tmp_path, monkeypatch, ["ok"])
    REAL_TYPE_COMPOSER(sc, "hello from A")
    assert [e for e in scr.log if e[0] == "type"] == [("type", "hello from A")]
    assert not [e for e in scr.log if e[0] == "gi"]
    assert [e for e in scr.log if e[0] == "click"]   # the pill was clicked


@needs_ocr
def test_composer_typing_retypes_after_a_mismatch(tmp_path, monkeypatch):
    sc, scr = _ctype(tmp_path, monkeypatch, ["wrong", "ok"])
    REAL_TYPE_COMPOSER(sc, "hello from A")
    assert ("gi", "key", "Ctrl+A") in scr.log
    assert scr.text == "hello from A"


@needs_ocr
def test_send_never_presses_enter_when_the_text_never_reads_back(
        tmp_path, monkeypatch):
    sc, scr = _ctype(tmp_path, monkeypatch, ["wrong", "lost"])
    sc.room_event_ids = lambda: set()
    monkeypatch.setattr(S.Scenario, "type_composer", REAL_TYPE_COMPOSER)
    with pytest.raises(S.StepFail, match="not in the message composer"):
        sc.send_ab()
    assert ("gi", "key", "Enter") not in scr.log


def test_composer_not_on_the_frame_fails_before_any_typing(tmp_path,
                                                           monkeypatch):
    sc, scr = _ctype(tmp_path, monkeypatch, ["ok"], present=False)
    with pytest.raises(S.StepFail, match="composer not found"):
        REAL_TYPE_COMPOSER(sc, "hello from A")
    assert not [e for e in scr.log if e[0] in ("type", "click")]


@needs_ocr
def test_composer_edit_box_is_proven_as_a_whole_without_a_click(
        tmp_path, monkeypatch):
    # the edit box opens holding "to edit"; " v1" is appended, the whole is read
    sc, scr = _ctype(tmp_path, monkeypatch, ["ok"], start="to edit")
    REAL_TYPE_COMPOSER(sc, " v1", click=False, expect="to edit v1")
    assert scr.text == "to edit v1"
    assert not [e for e in scr.log if e[0] == "click"]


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


def test_room_title_is_the_row_not_the_search_field_nor_the_hint():
    c = S.room_title_centre(_lines_tsv(*SEARCH_TSV), SEARCH_ROOM)
    assert c is not None and c[1] == (388 + 10) // 2
    # the old rule took the first word that holds the name: the search field
    old = S.word_centre_from_tsv(_lines_tsv(*SEARCH_TSV), SEARCH_ROOM)
    assert old[1] == (206 + 10) // 2


def test_without_a_row_title_there_is_no_centre_only_search_and_hint():
    tsv = _lines_tsv(*[r for r in SEARCH_TSV if r[0] != 18])
    assert S.room_title_centre(tsv, SEARCH_ROOM) is None


def test_the_lowest_of_several_row_titles_wins_and_quotes_are_stripped():
    tsv = _lines_tsv((9, 206, "scen-045710"), (18, 388, "«Scen-045710»"),
                     (30, 600, "scen-045710"))
    assert S.room_title_centre(tsv, SEARCH_ROOM)[1] == (600 + 10) // 2
    # a longer word that merely holds the name is not the row title
    assert S.room_title_centre(_lines_tsv((18, 388, "scen-0457101")),
                               SEARCH_ROOM) is None


def test_b_room_centre_raises_when_only_search_and_hint_show(tmp_path,
                                                             monkeypatch):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room = SEARCH_ROOM
    sc.frame_b = lambda name: "f.png"
    sc.tsv_b = lambda p: _lines_tsv(*[r for r in SEARCH_TSV if r[0] != 18])
    with pytest.raises(S.StepFail, match="no row for scen-045710"):
        sc.b_room_centre()
    sc.tsv_b = lambda p: _lines_tsv(*SEARCH_TSV)
    assert sc.b_room_centre()[1] == (388 + 10) // 2


B_ROWS_FRAME = "/var/tmp/barechat/frames-win-0157/06e-b-rows-045710.png"


@needs_ocr
def test_real_b_rows_frame_picks_the_row_title_where_the_old_rule_failed(
        tmp_path):
    try:
        with open(B_ROWS_FRAME, "rb") as fh:
            data = fh.read()
    except OSError:
        pytest.skip("real frame not on this host")
    p = tmp_path / "rows.png"
    p.write_bytes(data)
    tsv = S.tsv_of(str(p))
    _, y = S.room_title_centre(tsv, SEARCH_ROOM)
    assert 188 <= y <= 200
    # master's rule: the first word holding the name is the search field
    assert S.word_centre_from_tsv(tsv, SEARCH_ROOM)[1] < S.B_ROW_MIN_Y


# -- composer: a focused (darker) pill with a peer bubble just above ----------
WIN_FRAMES_0233 = "/var/tmp/barechat/frames-win-0233"


def _frame_copy(tmp_path, name):
    try:
        with open(os.path.join(WIN_FRAMES_0233, name), "rb") as fh:
            data = fh.read()
    except OSError:
        pytest.skip("real frame not on this host")
    p = tmp_path / name
    p.write_bytes(data)
    return str(p)


def test_composer_is_found_on_the_real_focused_frame_with_a_bubble_above(
        tmp_path):
    # real run 20261123T053326Z: pill grey 217 (focused), bubble ends 18 px
    # above it; master's locator (fill 226 only) returned None here
    x0, y0, x1, y1 = S.find_composer(
        _frame_copy(tmp_path, "s08-send_ab-fail-053326.png"))
    assert abs(x0 - 405) <= 4 and abs(x1 - 970) <= 4
    assert abs(y0 - 609) <= 2 and abs(y1 - 657) <= 2


def test_no_composer_on_the_real_room_list_frame(tmp_path):
    p = _frame_copy(tmp_path, "06e-b-rows-053326.png")
    assert S.find_composer(p) is None
    with pytest.raises(S.StepFail, match="composer not found"):
        S.composer_box(p)


@pytest.mark.parametrize("fill", [226, 217])
@pytest.mark.parametrize("bubble_bottom", [None, 591])
def test_drawn_composer_in_both_greys_with_a_bubble_just_above(
        tmp_path, fill, bubble_bottom):
    img = Image.new("RGB", (1280, 720), (249, 249, 249))
    d = ImageDraw.Draw(img)
    if bubble_bottom:
        d.rounded_rectangle((306, bubble_bottom - 50, 520, bubble_bottom), 12,
                            fill=(226, 226, 226))
    d.rounded_rectangle(COMPOSER_BOX, 24, fill=(fill,) * 3)
    d.text((425, 622), "Message...", fill=(110, 110, 110),
           font=ImageFont.truetype(FONT_FILE, 18))
    img.save(tmp_path / "w.png")
    x0, y0, x1, y1 = S.find_composer(str(tmp_path / "w.png"))
    assert abs(x0 - 405) <= 14 and abs(x1 - 970) <= 14
    assert abs(y0 - 609) <= 3 and abs(y1 - 657) <= 3


def test_a_grey_bubble_alone_is_not_a_composer(tmp_path):
    img = Image.new("RGB", (1280, 720), (249, 249, 249))
    ImageDraw.Draw(img).rounded_rectangle((306, 541, 700, 591), 12,
                                          fill=(217, 217, 217))
    img.save(tmp_path / "b.png")
    assert S.find_composer(str(tmp_path / "b.png")) is None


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


# --- Cyrillic words are looked for with the Russian pack -------------------
def _rus_only_ocr(phrase, langs):
    """A fake OCR that reads the phrase only when asked with a rus language."""
    def fake(p, box=None, scale=2, lang="eng"):
        langs.append(lang)
        return phrase if "rus" in lang else ""
    return fake


def test_withdraw_view_reports_the_russian_deleted_bubble_on_a_and_b(
        tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    langs = []
    monkeypatch.setattr(S, "ocr", _rus_only_ocr("сообщение удалено", langs))
    out = sc.withdraw_view_problems("t", _wframe(tmp_path, "a.png"),
                                    _wframe(tmp_path, "b.png"), chips=False)
    assert any("bubble on A" in x for x in out)
    assert any("bubble on B" in x for x in out)
    assert langs and all("rus" in x for x in langs)


def test_withdraw_view_reports_nothing_for_a_frame_without_the_words(
        tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    monkeypatch.setattr(S, "ocr", _rus_only_ocr("привет всем", []))
    out = sc.withdraw_view_problems("t", _wframe(tmp_path, "a.png"),
                                    _wframe(tmp_path, "b.png"), chips=False)
    assert not [x for x in out if "bubble" in x]


def test_withdraw_fails_on_a_russian_hang_window(tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    monkeypatch.setattr(S, "ocr", _rus_only_ocr("приложение не отвечает", []))
    with pytest.raises(S.StepFail, match=r"\(b\).*hang or error"):
        sc.e2ee_reaction_withdraw()


def test_withdraw_does_not_fail_on_text_without_hang_words(tmp_path,
                                                           monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    monkeypatch.setattr(S, "ocr", _rus_only_ocr("привет всем", []))
    sc.e2ee_reaction_withdraw()


def test_a_sign_in_error_in_russian_is_read_with_the_russian_pack(
        tmp_path, monkeypatch):
    sc = _wscenario(tmp_path, monkeypatch)
    langs = []
    monkeypatch.setattr(S, "ocr", _rus_only_ocr(
        "http://10.0.0.7:8448 неверный пароль", langs))
    assert S.signin_state("u", sc.body_a("x.png"))[0] == "error"
    assert langs == ["rus+eng"]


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
@pytest.mark.parametrize("user,text,ok", [
    ("anna", "аппа", True),
    ("anna", "АППА", True),
    ("anna", "", False),
    ("anna", "ilya", False),
    ("anna", "anne", False),
    ("bc_win_wb123456", "man be_win_wb123456 naponb", True),
    ("bc_win_wb123456", "man be_win_wb123457 naponb", False),
])
def test_login_in_text_cyrillic_homoglyphs(user, text, ok):
    assert S.login_in_text(user, text) is ok


# ---- password mask check between typing and Enter ----

def _mask_png(path, n, merged=False):
    from PIL import Image, ImageDraw
    img = Image.new("RGB", (1280, 720), "white")
    d = ImageDraw.Draw(img)
    x0, y0, x1, y1 = OLD_LOGIN_PASSWORD_BOX
    y = y1 - 12
    for i in range(n):
        x = x0 + 24 + i * (7 if merged else 14)
        d.ellipse((x, y - 3, x + 7, y + 4), fill="black")
    img.save(path)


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


def test_a_typed_but_empty_password_fails_before_enter(tmp_path, monkeypatch):
    sc, calls, notes = _a_login_masks(tmp_path, monkeypatch, 0)
    with pytest.raises(S.StepFail, match=r"password not in field: 0 masks, "
                                         r"expected 15"):
        sc.login()
    assert not _enter_pressed(calls)


def test_a_typed_and_filled_password_proceeds_to_enter(tmp_path, monkeypatch):
    sc, calls, notes = _a_login_masks(tmp_path, monkeypatch, 15)
    try:
        sc.login()
    except S.StepFail as exc:
        assert "not in field" not in str(exc)
    assert _enter_pressed(calls)
    assert "password masks in field: 15, expected 15" in notes


def test_a_uncertain_mask_count_proceeds_as_unknown(tmp_path, monkeypatch):
    sc, calls, notes = _a_login_masks(tmp_path, monkeypatch, 12, merged=True)
    try:
        sc.login()
    except S.StepFail as exc:
        assert "not in field" not in str(exc)
    assert _enter_pressed(calls)
    assert "password masks in field: unknown, expected 15" in notes


def test_a_secret_never_in_notes_or_messages(tmp_path, monkeypatch):
    sc, calls, notes = _a_login_masks(tmp_path, monkeypatch, 0)
    with pytest.raises(S.StepFail) as exc:
        sc.login()
    assert FAKE_SECRET not in str(exc.value) + " ".join(notes)


def test_signin_timeout_names_an_emptied_password_field(tmp_path, monkeypatch):
    sc, notes, grab = _await(tmp_path, monkeypatch, [FORM])
    png = str(tmp_path / "e.png")
    _mask_png(png, 0)
    with pytest.raises(S.StepFail, match="password field emptied after Enter"):
        sc.await_signin("wa_tester1", grab,
                        masks=lambda: S.count_masks(png, OLD_LOGIN_PASSWORD_BOX))


def test_signin_timeout_names_a_still_filled_password_field(
        tmp_path, monkeypatch):
    sc, notes, grab = _await(tmp_path, monkeypatch, [FORM])
    png = str(tmp_path / "f.png")
    _mask_png(png, 15)
    with pytest.raises(S.StepFail, match=r"password still filled \(15 masks\)"):
        sc.await_signin("wa_tester1", grab,
                        masks=lambda: S.count_masks(png, OLD_LOGIN_PASSWORD_BOX))


def _send_b_scn(tmp_path, monkeypatch, readback):
    sc = S.Scenario.__new__(S.Scenario)
    sc.cfg = {"sync_wait": 1}
    calls = []
    # the readiness gate is the previous test's subject; here it is recorded
    # so the order "ready before typing" can be asserted
    sc.wait_b_room_ready = lambda prefix: calls.append(("ready", prefix))
    sc.click_b = lambda pt: calls.append(("click", pt))
    sc.type_b = lambda text, delay=25: calls.append(("type", text))
    sc.xdo = lambda *a, **k: calls.append(("xdo",) + a)
    sc.frame_b = lambda name: calls.append(("frame", name)) or name
    monkeypatch.setattr(S, "ocr", lambda path, box=None, *a, **k: readback)
    monkeypatch.setattr(S, "FIELD_FOCUS_SETTLE", 0)
    return sc, calls


def test_send_b_clicks_the_send_button_when_the_composer_holds_the_full_text(
        tmp_path, monkeypatch):
    sc, calls = _send_b_scn(tmp_path, monkeypatch, "hello from B")
    REAL_SEND_B(sc, "hello from B")
    assert ("frame", "07-b-typed") in calls
    assert S.B_SEND in [c[1] for c in calls if c[0] == "click"]
    assert ("xdo", "key", "Return") not in calls
    # B's timeline must be ready before anything is typed into the composer
    assert calls.index(("ready", "07")) < calls.index(("type", "hello from B"))


def test_send_b_sends_nothing_on_a_truncated_composer(
        tmp_path, monkeypatch):
    sc, calls = _send_b_scn(tmp_path, monkeypatch, "he")
    with pytest.raises(S.StepFail, match=r"B composer holds 'he', expected "
                       r"'hello from B' before send"):
        REAL_SEND_B(sc, "hello from B", prefix="13")
    assert ("frame", "13-b-typed") in calls
    assert S.B_SEND not in [c[1] for c in calls if c[0] == "click"]
    assert ("xdo", "key", "Return") not in calls
    assert [c for c in calls if c[0] == "type"] == [("type", "hello from B")]


def test_send_b_reads_the_composer_back_with_russian_and_english_models(
        tmp_path, monkeypatch):
    sc, calls = _send_b_scn(tmp_path, monkeypatch, "hello from B")
    langs = []
    monkeypatch.setattr(S, "ocr", lambda path, box=None, *a, **k:
                        langs.append(k.get("lang")) or "hello from B")
    REAL_SEND_B(sc, "hello from B")
    assert langs == ["rus+eng"]


def test_send_b_retypes_slower_when_the_composer_is_provably_empty(
        tmp_path, monkeypatch):
    sc, calls = _send_b_scn(tmp_path, monkeypatch, "")
    delays = []
    sc.type_b = lambda text, delay=25: (delays.append(delay),
                                        calls.append(("type", text)))
    reads = iter(["сообщение", "hello from B"])
    monkeypatch.setattr(S, "ocr", lambda path, box=None, *a, **k: next(reads))
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    sc.say = lambda *a, **k: None
    REAL_SEND_B(sc, "hello from B")
    assert delays == [25, 90]
    assert S.B_SEND in [c[1] for c in calls if c[0] == "click"]


def test_send_b_never_retypes_a_partial_composer(tmp_path, monkeypatch):
    sc, calls = _send_b_scn(tmp_path, monkeypatch, "he")
    delays = []
    sc.type_b = lambda text, delay=25: delays.append(delay)
    with pytest.raises(S.StepFail):
        REAL_SEND_B(sc, "hello from B")
    assert delays == [25]


def test_send_b_accepts_a_cyrillic_confusable_readback(tmp_path, monkeypatch):
    sc, calls = _send_b_scn(tmp_path, monkeypatch,
                            "hello from в hello from в")
    REAL_SEND_B(sc, "hello from B")
    assert S.B_SEND in [c[1] for c in calls if c[0] == "click"]


def test_send_b_still_fails_on_a_truncated_readback_with_confusables(
        tmp_path, monkeypatch):
    sc, calls = _send_b_scn(tmp_path, monkeypatch, "he")
    with pytest.raises(S.StepFail):
        REAL_SEND_B(sc, "hello from B")
    assert S.B_SEND not in [c[1] for c in calls if c[0] == "click"]
    assert ("xdo", "key", "Return") not in calls


# The room settings frame of run 20261202T021748Z (05-encrypted), whose OCR
# is quoted here: the encrypt step was judged OK on it while it still read
# «Эта комната не зашифрована» with the enable button untouched — the false
# positive the evidence predicate now refuses (the words are the real rus+eng
# read of that frame, the tesseract noise is dropped).
ENCRYPT_OFF_FRAME = ("настройки комнаты шифрование эта комната не зашифрована "
                     "— сообщения может прочитать кто угодно включить "
                     "шифрование после включения шифрование остаётся навсегда")
# The ON state's settings block (room_settings.dart, if (_isEncrypted)
# branches): the enabled line, no «не», no button.
ENCRYPT_ON_FRAME = ("шифрование сквозное шифрование эта комната зашифрована "
                    "только подключённые устройства могут читать сообщения")


ENCRYPT_DIALOG_FRAME = ("включить шифрование включить сквозное шифрование "
                        "для этой комнаты? отмена включить")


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


def test_encrypt_passes_when_the_frame_shows_the_enabled_line(
        tmp_path, monkeypatch):
    sc, calls = _encrypt_scn(tmp_path, monkeypatch, [ENCRYPT_ON_FRAME])
    REAL_ENCRYPT(sc)
    assert [c[1] for c in calls if c[0] == "click"].count(
        S.ENABLE_ENCRYPTION) == 1
    assert ("click", S.ENABLE_CONFIRM) in calls
    assert ("click", S.BACK) in calls


def test_encrypt_presses_again_when_the_frame_still_offers_the_button(
        tmp_path, monkeypatch):
    # the run frame above was judged OK by the blind clicks; the first read
    # here is its text, so the step must press the enable button again and
    # log the attempt before passing
    sc, calls = _encrypt_scn(tmp_path, monkeypatch,
                             [ENCRYPT_OFF_FRAME, ENCRYPT_ON_FRAME])
    REAL_ENCRYPT(sc)
    assert [c[1] for c in calls if c[0] == "click"].count(
        S.ENABLE_ENCRYPTION) == 2
    assert ("click", S.BACK) in calls
    assert any(c[0] == "say" and "attempt 1" in c[1] for c in calls)


def test_encrypt_fails_after_three_off_frames(tmp_path, monkeypatch):
    sc, calls = _encrypt_scn(tmp_path, monkeypatch, [ENCRYPT_OFF_FRAME] * 3)
    with pytest.raises(S.StepFail, match="encryption still not enabled"):
        REAL_ENCRYPT(sc)
    assert [c[1] for c in calls if c[0] == "click"].count(
        S.ENABLE_ENCRYPTION) == 3
    assert ("click", S.BACK) not in calls


def test_encrypt_fails_without_a_second_press_on_an_unknown_frame(
        tmp_path, monkeypatch):
    # neither the enabled line nor the button: the screen under the click is
    # unknown, so a re-click could hit something else — fail at once
    sc, calls = _encrypt_scn(tmp_path, monkeypatch, [" совсем другая сцена "])
    with pytest.raises(S.StepFail, match="neither the enabled line"):
        REAL_ENCRYPT(sc)
    assert [c[1] for c in calls if c[0] == "click"].count(
        S.ENABLE_ENCRYPTION) == 1


def test_encrypt_waits_for_a_request_in_flight_and_presses_once(
        tmp_path, monkeypatch):
    sc, calls = _encrypt_scn(tmp_path, monkeypatch,
                             [ENCRYPT_DIALOG_FRAME, ENCRYPT_DIALOG_FRAME,
                              ENCRYPT_ON_FRAME])
    REAL_ENCRYPT(sc)
    clicks = [c[1] for c in calls if c[0] == "click"]
    assert clicks.count(S.ENABLE_ENCRYPTION) == 1
    assert clicks.count(S.ENABLE_CONFIRM) == 1
    assert ("click", S.BACK) in calls


def test_encrypt_presses_again_only_after_the_dialog_is_gone(
        tmp_path, monkeypatch):
    sc, calls = _encrypt_scn(tmp_path, monkeypatch,
                             [ENCRYPT_DIALOG_FRAME, ENCRYPT_OFF_FRAME,
                              ENCRYPT_ON_FRAME])
    REAL_ENCRYPT(sc)
    assert [c[1] for c in calls if c[0] == "click"].count(
        S.ENABLE_CONFIRM) == 2


def test_encrypt_timeout_in_app_log_is_a_stand_slow_failure(
        tmp_path, monkeypatch):
    log = ("ERROR enable_encryption:send_state_event PUT "
           "/state/m.room.encryption/ -> reqwest TimedOut\n")
    sc, calls = _encrypt_scn(tmp_path, monkeypatch,
                             [ENCRYPT_OFF_FRAME] * 3, applog=log)
    with pytest.raises(S.StepFail, match=r"^env: stand did not answer"):
        REAL_ENCRYPT(sc)
    assert [c[1] for c in calls if c[0] == "click"].count(
        S.ENABLE_CONFIRM) == 1


def test_encrypt_never_on_after_the_cap_is_a_step_fail(
        tmp_path, monkeypatch):
    sc, calls = _encrypt_scn(tmp_path, monkeypatch,
                             [ENCRYPT_DIALOG_FRAME] * 30)
    with pytest.raises(S.StepFail, match="did not finish in 45 s"):
        REAL_ENCRYPT(sc)
    assert [c[1] for c in calls if c[0] == "click"].count(
        S.ENABLE_CONFIRM) == 1
    assert ("click", S.BACK) not in calls


def test_encryption_on_refuses_the_frame_that_was_judged_ok():
    assert S.encryption_on(ENCRYPT_ON_FRAME)
    assert not S.encryption_on(ENCRYPT_OFF_FRAME)
    assert not S.encryption_on("")
    # a dropped «не» must not flip the OFF state to ON: the button is on it
    assert not S.encryption_on("комната зашифрована включить шифрование")


def test_encryption_off_button_reads_both_off_markers():
    assert S.encryption_off_button(ENCRYPT_OFF_FRAME)
    assert S.encryption_off_button("включить шифрование")
    assert not S.encryption_off_button(ENCRYPT_ON_FRAME)
    assert not S.encryption_off_button("")


def test_room_name_differs_for_the_same_time_on_different_days():
    day1 = time.strptime("2026-11-20 12:34:56", "%Y-%m-%d %H:%M:%S")
    day2 = time.strptime("2026-11-26 12:34:56", "%Y-%m-%d %H:%M:%S")
    assert S.scenario_room_name(day1) != S.scenario_room_name(day2)


def test_room_name_is_one_token_found_and_not_confused_with_older_day():
    now = time.strptime("2026-11-26 12:34:56", "%Y-%m-%d %H:%M:%S")
    old = time.strptime("2026-11-20 12:34:56", "%Y-%m-%d %H:%M:%S")
    name, other = S.scenario_room_name(now), S.scenario_room_name(old)
    assert len(name.split()) == 1 and name.startswith("scen-")
    assert name[len("scen-"):].isdigit()
    tsv = _tsv((100, 20, "other"), (300, 40, other))
    assert S.row_y_from_tsv(tsv, name) is None
    assert S.room_title_centre(tsv, name, min_y=0) is None
    tsv = _tsv((100, 20, "other"), (300, 40, other), (500, 40, name))
    assert S.row_y_from_tsv(tsv, name) == (500 + 40 // 2) // 2
    assert S.room_title_centre(tsv, name, min_y=0) is not None


# -- recv_ba guards on the real frames of the red run (masked fixtures) --------
# Fixtures under testdata/ are the frames of run 20261127T193809Z's recv_ba
# failure with the room number painted over (scen-123456); tesseract must be
# present: a missing one FAILS, it is never a skip.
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


def test_require_room_a_passes_while_a_shows_the_scenario_room(
        tmp_path, monkeypatch):
    _need_tesseract()
    sc = _recv_sc(tmp_path, monkeypatch,
                  frames=(os.path.join(EVIDENCE, "a_room_chat.png"), None))
    sc.require_room_a("07a")


def test_require_room_a_fails_when_a_sat_on_room_settings(
        tmp_path, monkeypatch):
    _need_tesseract()
    sc = _recv_sc(tmp_path, monkeypatch,
                  frames=(os.path.join(EVIDENCE, "a_room_settings.png"), None))
    with pytest.raises(S.StepFail, match="A left the scenario room"):
        sc.require_room_a("07a", when="recv_ba")


def test_wait_b_room_ready_fails_while_the_timeline_spinner_stands(
        tmp_path, monkeypatch):
    _need_tesseract()
    sc = _recv_sc(tmp_path, monkeypatch)
    sc.frame_b = lambda name: os.path.join(EVIDENCE, "b_timeline_loading.png")
    with pytest.raises(S.StepFail, match="timeline still loading"):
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
    (frame a_room_settings.png) and the old step blamed a missing message."""
    _need_tesseract()
    sc = _recv_sc(tmp_path, monkeypatch, chunks=[
        [{"event_id": "e2", "sender": "@bc_win_b1:localhost"}],
    ], frames=(os.path.join(EVIDENCE, "a_room_settings.png"), None))
    sc.room_event_ids = lambda: ["e1"]
    sc.send_b = lambda text: None
    with pytest.raises(S.StepFail,
                       match="A left the scenario room during recv_ba"):
        sc.recv_ba()
# -- first-sync state of side B's list: «Чаты (N)» + spinner, no rows ----------
SPINNER_FRAME = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                             "testdata", "b_chats0_spinner.png")


def test_real_chats0_spinner_frame_is_syncing_not_a_missing_row():
    """Real frame of side B (1280x800): header Chats (0), a spinner, no rows.
    Real tesseract is required: a missing one FAILS, it is never a skip."""
    assert shutil.which("tesseract") is not None, "tesseract is missing"
    tsv = S.tsv_of(SPINNER_FRAME)
    assert S.list_syncing(tsv)
    assert S.room_title_centre(tsv, "scen-1") is None
    assert not S.list_ready(tsv)


def test_list_with_rows_or_without_header_is_not_syncing():
    head = (1, 60, "Чаты"), (1, 60, "(0)")
    assert S.list_syncing(_lines_tsv(*head))
    assert S.list_syncing(_lines_tsv((1, 60, "Chats"), (1, 60, "(12)")))
    assert not S.list_syncing(_lines_tsv(*head, (5, 400, "scen-1")))
    assert not S.list_syncing(_lines_tsv((1, 60, "Чаты")))
    assert not S.list_syncing(_lines_tsv(*SEARCH_TSV))


def test_list_ready_requires_header_and_a_row_below_it():
    head = (1, 60, "Чаты"), (1, 60, "(0)")
    assert not S.list_ready(_lines_tsv(*head))
    assert S.list_ready(_lines_tsv(*head, (5, 400, "scen-1")))
    # rows without the header: the form is still leaving, not a list
    assert not S.list_ready(_lines_tsv((5, 400, "scen-1")))
    assert not S.list_ready(_lines_tsv())


def _sync_scenario(tmp_path, monkeypatch, frames):
    sc = _scenario(tmp_path, FakeGuest(), monkeypatch)
    sc.room = "scen-1"
    sleeps = []
    monkeypatch.setattr(S.time, "sleep", lambda s: sleeps.append(s))
    sc.frame_b = lambda name: "f.png"
    it = iter(frames)
    sc.tsv_b = lambda p: next(it)
    return sc, sleeps


def test_b_room_centre_waits_through_first_sync_then_finds_the_row(
        tmp_path, monkeypatch):
    spin = _lines_tsv((1, 60, "Чаты"), (1, 60, "(0)"))
    rows = _lines_tsv((1, 60, "Чаты"), (1, 60, "(1)"), (5, 400, "scen-1"))
    sc, sleeps = _sync_scenario(tmp_path, monkeypatch, [spin, spin, rows])
    assert sc.b_room_centre() is not None
    assert sleeps == [S.STEP_POLL, S.STEP_POLL]


def test_b_room_centre_fails_naming_the_state_after_the_deadline(
        tmp_path, monkeypatch):
    spin = _lines_tsv((1, 60, "Чаты"), (1, 60, "(0)"))
    sc, sleeps = _sync_scenario(tmp_path, monkeypatch, [spin] * 100)
    with pytest.raises(S.StepFail,
                       match=f"still first-sync spinner after {S.STEP_WAIT}s"):
        sc.b_room_centre()
    assert sum(sleeps) == S.STEP_WAIT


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


def test_recv_ba_pass_has_no_extra_fields(tmp_path, monkeypatch):
    log = "2027-01-15T08:00:05Z WARN Failed to decrypt event\n"
    sc = _recv_diag_sc(tmp_path, monkeypatch, log, True)
    sc.recv_ba()   # no raise


def test_recv_diagnosis_reads_coloured_log_timestamps():
    # the real app.log wraps the timestamp in ANSI colour codes
    import calendar
    since = calendar.timegm((2026, 1, 2, 10, 0, 0, 0, 0, 0))
    log = ("\x1b[2m2026-01-02T09:59:00.1Z\x1b[0m \x1b[33m WARN\x1b[0m Failed to decrypt a room event\n"
           "\x1b[2m2026-01-02T10:00:05.1Z\x1b[0m \x1b[33m WARN\x1b[0m Failed to decrypt a room event: Can't find the room key\n")
    assert S.recv_diagnosis(log, since, "$ev1", "@user_b:localhost").startswith(
        "decrypt_errors_after_send=1 ")


def test_menu_item_late_click_is_not_clicked_again_on_the_dialog(tmp_path,
                                                                 monkeypatch):
    # The first click is handled after the 11b frame: the next frame differs
    # (the dialog is opening). A second click would hit the dialog's barrier.
    sc, clicks, langs = _menu_scenario(tmp_path, monkeypatch,
                                       [_MENU_FULL, _MENU_FULL])
    from PIL import Image
    n = []

    def frame(name):
        n.append(name)
        path = os.path.join(sc.out, f"m{'2' if name == '11b2-menu' else ''}.png")
        Image.new("RGB", (40, 40), (255, 0, 0) if name == "11b2-menu"
                  else (0, 0, 0)).save(path)
        return path
    sc.frame_a = frame
    sc.click_menu_item("Новая группа")
    assert clicks == [S.MENU, (1160, 160)]


def test_menu_item_click_goes_to_the_settled_label_position(tmp_path,
                                                            monkeypatch):
    # The first frame shows the label still moving; the click must go where
    # the label settled, read from two consecutive frames.
    moving = _menu_tsv(("Настройки", 1, 1, 2200, 700, 200, 40))
    final = _menu_tsv(("Настройки", 1, 1, 2200, 900, 200, 40))
    sc, clicks, langs = _menu_scenario(tmp_path, monkeypatch,
                                       [moving, final, final, _MENU_CLOSED])
    from PIL import Image
    n = []

    def frame(name):
        n.append(name)
        path = os.path.join(sc.out, f"s{len(n)}.png")
        Image.new("RGB", (40, 40), (len(n), 0, 0)).save(path)
        return path
    sc.frame_a = frame
    sc.click_menu_item("Настройки")
    assert clicks == [S.MENU, (1150, 460)]
    assert n[:3] == ["11a-menu", "11a2-menu", "11a3-menu"]


def test_menu_item_never_settling_fails_with_the_frames(tmp_path, monkeypatch):
    tsvs = [_menu_tsv(("Настройки", 1, 1, 2200, 300 + 400 * i, 200, 40))
            for i in range(S.MENU_STABLE_FRAMES)]
    sc, clicks, langs = _menu_scenario(tmp_path, monkeypatch, tsvs)
    from PIL import Image
    n = []

    def frame(name):
        n.append(name)
        path = os.path.join(sc.out, f"s{len(n)}.png")
        Image.new("RGB", (40, 40), (len(n), 0, 0)).save(path)
        return path
    sc.frame_a = frame
    with pytest.raises(S.StepFail, match="never settled"):
        sc.click_menu_item("Настройки")
    assert clicks == [S.MENU]


def test_menu_item_not_delivered_text_names_click_and_label(tmp_path,
                                                            monkeypatch):
    sc, clicks, langs = _menu_scenario(tmp_path, monkeypatch,
                                       [_MENU_FULL, _MENU_FULL, _MENU_FULL])
    with pytest.raises(S.StepFail, match=r"click at \(1150, 460\), label "
                                         r"centre was \(1150, 460\) in m.png"):
        sc.click_menu_item("Настройки")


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
                           "env: stand unreachable from guest (connect 12.0s)")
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
                           "env: guest session locked (LogonUI running)")
    assert launched == [] and len(scripts) == 1
    assert "LogonUI" in scripts[0] and "SessionId -eq 1" in scripts[0]
    text = open(os.path.join(sc.out, "preflight.txt"), encoding="utf-8").read()
    assert "LOCKED=1" in text


def test_reach_lockapp_only_session_fails_as_env_and_app_never_launched(
        tmp_path, monkeypatch):
    # the clock lock screen runs LockApp and no LogonUI: LOCKED=0 was a false
    # "open"; the probe script must also count LockApp in session 1
    sc, scripts, launched, line, rc = _reach_run(
        tmp_path, monkeypatch, "LOCKED=0\nLOCKAPP=1\n200 0.010 0.012")
    assert rc == 1
    assert _bare(line) == ("SCENARIO: FAIL step=stand_reach "
                           "env: guest session locked (LockApp running)")
    assert launched == [] and len(scripts) == 1
    assert "LockApp" in scripts[0] and "SessionId -eq 1" in scripts[0]


def test_reach_open_session_proceeds(tmp_path, monkeypatch):
    sc, scripts, launched, line, rc = _reach_run(
        tmp_path, monkeypatch, "LOCKED=0\n200 0.010 0.012")
    assert (_bare(line), rc) == ("SCENARIO: OK steps=2", 0)


# -- warm-up request right before the sign-in Enter --------------------------
def _warm_login(tmp_path, monkeypatch, ps_answer):
    sc, calls = _a_login(tmp_path, monkeypatch, FORM_OK)
    os.makedirs(sc.out, exist_ok=True)
    with open(os.path.join(sc.out, "preflight.txt"), "w",
              encoding="utf-8") as fh:
        fh.write("2026-01-01T00:00:00Z S1=console 200 0.010 0.012\n")
    order, commands = [], []
    sc.gi = lambda *a, stdin=None: order.append(("gi",) + a)

    def ps(script):
        if "curl.exe" not in script:
            return 0, ""   # field lookups of the form
        order.append(("ps", script))
        commands.append(script)
        if isinstance(ps_answer, Exception):
            raise ps_answer
        return ps_answer
    sc.ps = ps
    reached = []
    sc.await_signin = lambda *a, **k: reached.append(True)
    monkeypatch.setattr(S, "count_masks", lambda *a, **k: len(FAKE_SECRET))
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
    assert "warm-up before sign-in" in open(sc.log, encoding="utf-8").read()


def test_warmup_command_targets_versions_url_with_short_timeout(
        tmp_path, monkeypatch):
    sc, order, commands, reached = _warm_login(
        tmp_path, monkeypatch, (0, "200 0.002 0.004"))
    sc.login()
    cmd = commands[0]
    assert cmd.startswith("curl.exe ")
    assert HS + "/_matrix/client/versions" in cmd and "--max-time 10" in cmd
    assert FAKE_SECRET not in cmd and sc.user(sc.ua) not in cmd
