# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_MEDIA_OFFLINE
# MODULE: test_stand_media_offline.py
# purpose: Behaviour tests of media_offline_send and media_cancel_upload: a
#   fake guest UI (file dialog route, pending marks, cancel control), a fake
#   network cut/restore and a fake peer console. Each step: pass; control not
#   found; send never leaves after the restore / a cancelled file still arrives.
# input: none (pytest)
# output: pass/fail
# END_TEST_STAND_MEDIA_OFFLINE
import hashlib
import json
import os
import stat
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_media as M  # noqa: E402
import stand_scenario as S  # noqa: E402

FAKE = r'''#!/usr/bin/env python3
import hashlib, json, os, sys
a = sys.argv[1:]
if not a:
    sys.stderr.write("usage: bc-console <versions|send-file|fetch-media>\n"); sys.exit(2)
sys.stdin.readline()
room = os.environ["FAKE_ROOM"]      # json list of events the server holds
evs = json.load(open(room)) if os.path.exists(room) else []
if a[0] == "timeline":
    print(json.dumps({"ok": True, "events": evs}))
elif a[0] == "fetch-media":
    e = [x for x in evs if x["event_id"] == a[4]][0]
    data = open(e["path"], "rb").read()
    if os.environ.get("FAKE_CORRUPT"):
        data += b"x"
    print(json.dumps({"ok": True, "sha256": hashlib.sha256(data).hexdigest(),
                      "path": e["path"]}))
'''


def node(i, box, name=""):
    return {"id": i, "type": "Button", "name": name, "box": box, "offscreen": False}


class FakeSc:
    """The app on the guest. `stuck`: the queue never flushes after restore;
    `ignore_cancel`: Cancel upload takes the bubble out but the file is sent
    anyway after restore; `no_cancel`: no cancel control on the pending bubble;
    `no_pending`: the bubbles show no waiting mark."""

    def __init__(self, tmp, **kw):
        self.out = str(tmp / "out")
        os.makedirs(self.out)
        self.run = "123456"
        self.env = dict(os.environ)
        self.cfg = {"STAND_HOMESERVER": "http://hs.invalid/", "sync_wait": 0}
        self.ua, self.ub = "a1", "b1"
        self.kw = kw
        self.screen, self.typed, self.queue, self.bubbles = "chat", [], [], []
        self.cut, self.log, self.picked = False, [], None
        self.room = os.environ["FAKE_ROOM"]
        self.frames = 0

    user = lambda self, s: "bc_win_" + s
    secret = lambda self, s: "SECRET-PW"
    server_domain = lambda self: "dom"
    _b_room_id = lambda self: "!room:x"

    def say(self, t):
        pass

    def frame_a(self, n):
        return "f"

    # -- network
    def net_cut(self):
        self.cut = True
        self.log.append("cut")

    def net_restore(self):
        self.cut = False
        self.log.append("restore")
        if self.kw.get("restore_fails"):
            raise S.StepFail("rule still there")
        if not self.kw.get("stuck"):
            self.flush()

    def flush(self):
        evs = json.load(open(self.room)) if os.path.exists(self.room) else []
        for q in self.queue:
            evs.append(q)
        self.queue = []
        json.dump(evs, open(self.room, "w"))

    def deliver(self, ev):
        if self.cut and not self.kw.get("leaky"):
            self.queue.append(ev)
            return
        evs = json.load(open(self.room)) if os.path.exists(self.room) else []
        evs.append(ev)
        json.dump(evs, open(self.room, "w"))

    # -- tree
    def tree(self):
        out = []
        if self.screen == "chat":
            out += [node("chat.chat-composer-attach-file", (40, 50, 60, 70)),
                    node("chat.chat-send-button", (340, 350, 360, 370), "Send")]
        elif self.screen == "sheet":
            out.append(node("chat.attach-sheet-files", (140, 150, 160, 170)))
        elif self.screen == "recent":
            out.append(node("chat.recent-files-browse", (240, 250, 260, 270)))
        elif self.screen == "dialog":
            out.append({"id": "", "type": "Edit", "name": "File name:",
                        "box": (300, 400, 700, 430), "offscreen": False})
        elif self.screen == "staged":
            out.append(node("chat.chat-send-button", (340, 350, 360, 370), "Send"))
        if self.screen in ("chat", "staged"):
            for i, (kind, label) in enumerate(self.bubbles):
                y = self.kw.get("y0", 200) + 100 * i
                out.append(node("chat.message-bubble", (0, y, 50, y + 50), label))
                if not self.kw.get("no_pending") and self.cut:
                    out.append(node("", (60, y, 90, y + 20), "Waiting to send…"))
                    if kind == "file" and not self.kw.get("no_cancel"):
                        out.append(node("chat.cancel-upload", (100, y, 120, y + 20), "Cancel upload"))
        # window and chat list last, so click() still hits the control first
        out.append({"id": "", "type": "ControlType.Pane", "name": "BareChat",
                    "box": (0, 0, 1280, 900), "offscreen": False})
        if self.kw.get("list") is not False:
            out.append({"id": "chat.message-list", "type": "ControlType.Group",
                        "name": "", "box": (0, 100, 1280, 800), "offscreen": False})
        return out

    def click(self, pt):
        hit = [n for n in self.tree() if n["box"][0] <= pt[0] < n["box"][2]
               and n["box"][1] <= pt[1] < n["box"][3]]
        if not hit:
            return
        i = hit[0]["id"]
        if i == "chat.chat-composer-attach-file":
            self.screen = "sheet"
        elif i == "chat.attach-sheet-files":
            self.screen = "recent"
        elif i == "chat.recent-files-browse":
            self.screen = "dialog"
        elif i == "chat.chat-send-button" and self.screen == "staged":
            self.screen = "chat"
            name = os.path.basename(self.picked)
            self.bubbles.append(("file", name))
            self.deliver({"event_id": "$f%d" % len(self.bubbles), "sender": "@bc_win_a1:dom",
                          "name": name, "body": name, "path": self.picked})
        elif i == "chat.cancel-upload":
            for k, (kind, label) in enumerate(self.bubbles):
                if kind == "file":
                    del self.bubbles[k]
                    break
            if not self.kw.get("ignore_cancel"):
                self.queue = [q for q in self.queue if "name" not in q]

    def type_a(self, text):
        self.typed.append(text)

    def gi(self, *args):
        if args == ("key", "Enter") and self.screen == "dialog" and os.path.isfile(self.typed[-1]):
            self.picked = self.typed[-1]
            self.screen = "staged"

    def type_composer(self, text):
        self.bubbles.append(("text", text))
        self.deliver({"event_id": "$t%d" % len(self.bubbles), "sender": "@bc_win_a1:dom",
                      "body": text})


@pytest.fixture
def env(tmp_path, monkeypatch):
    b = tmp_path / "bc_console"
    b.write_text(FAKE)
    b.chmod(b.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STAND_CONSOLE_BIN", str(b))
    monkeypatch.setenv("FAKE_ROOM", str(tmp_path / "room.json"))
    monkeypatch.delenv("FAKE_CORRUPT", raising=False)
    return tmp_path


def drive(env, fn, poll=None, hook=None, **kw):
    sc = FakeSc(env, **kw)
    if hook:
        hook(sc)
    gdir = env / "guest"
    gdir.mkdir(exist_ok=True)

    def put(name, blob):
        p = gdir / name
        p.write_bytes(blob)
        return str(p)
    # a poll that tries once per call but lets restore-time work run
    fn(sc, nodes=sc.tree, poll=poll or (lambda f, t: f()), put=put,
       sleep=lambda s: None)
    return sc


# --- media_offline_send --------------------------------------------------------
def test_offline_ok(env):
    sc = drive(env, M.offline_step)
    assert sc.log == ["cut", "restore"]
    got = os.listdir(env / "out" / "media" / "fixtures")
    assert got == ["offline123456.pdf"]


def test_offline_plan_lists_both_steps(monkeypatch):
    monkeypatch.setenv("STAND_MEDIA", "1")
    monkeypatch.setenv(M.LARGE_ENV, "0")   # the large steps (default on) come after these
    sc = S.Scenario.__new__(S.Scenario)
    names = [n for n, _ in S.Scenario.steps(sc)]
    assert names[-2:] == ["media_offline_send", "media_cancel_upload"]


def test_offline_control_not_found(env):
    with pytest.raises(S.StepFail, match="attach button .* not found") as e:
        sc = FakeSc(env)
        sc.tree = lambda: []
        M.offline_step(sc, nodes=sc.tree, poll=lambda f, t: f(),
                       put=lambda n, b: "x", sleep=lambda s: None)
    assert sc.log == ["cut", "restore"]   # restored even though the step failed
    # the reason says why the id missed (0 hits, not several) and the read's counts
    assert "[id chat.chat-composer-attach-file: 0 hits" in str(e.value)


def test_attach_two_hits_named_in_reason(env):
    """Two visible nodes with the attach id are a miss, and the reason says so."""
    two = [{"id": "chat.chat-composer-attach-file", "name": "Attach",
            "type": "ControlType.Button", "box": (0, 0, 10, 10), "offscreen": False},
           {"id": "chat.chat-composer-attach-file", "name": "Attach",
            "type": "ControlType.Button", "box": (20, 0, 30, 10), "offscreen": False}]
    with pytest.raises(S.StepFail, match="attach button") as e:
        M.open_file_dialog(FakeSc(env), lambda: two, None,
                           lambda f, t: f(), lambda s: None)
    assert "id chat.chat-composer-attach-file: 2 hits" in str(e.value)


def test_offline_no_pending_mark(env):
    with pytest.raises(S.StepFail, match="did not both show as waiting"):
        drive(env, M.offline_step, no_pending=True)


def test_offline_never_leaves_after_restore(env):
    with pytest.raises(S.StepFail, match="did not go out by itself"):
        drive(env, M.offline_step, stuck=True)


def test_offline_sha_mismatch(env, monkeypatch):
    monkeypatch.setenv("FAKE_CORRUPT", "1")
    with pytest.raises(S.StepFail, match="sha256 .* differs"):
        drive(env, M.offline_step)


def test_offline_restore_failure_is_raised(env):
    with pytest.raises(S.StepFail, match="rule still there"):
        drive(env, M.offline_step, restore_fails=True)


def test_offline_fails_when_message_leaks_during_cut(env):
    with pytest.raises(S.StepFail, match="reached the room while A's network"):
        drive(env, M.offline_step, leaky=True)


# --- media_cancel_upload -------------------------------------------------------
def test_cancel_ok(env):
    sc = drive(env, M.cancel_step)
    assert sc.log == ["cut", "restore"]
    fx = env / "out" / "media" / "fixtures" / "cancel123456.bin"
    assert fx.stat().st_size == M.CANCEL_SIZE
    assert not os.path.exists(env / "room.json") or json.load(open(env / "room.json")) == []


def test_cancel_control_not_found(env):
    with pytest.raises(S.StepFail, match=r"cancel control \(chat.cancel-upload\) not found") as e:
        drive(env, M.cancel_step, no_cancel=True)
    assert "[id chat.cancel-upload: 0 hits" in str(e.value)


def test_cancel_file_still_arrives_fails(env):
    with pytest.raises(S.StepFail, match="cancelled upload reached the room"):
        drive(env, M.cancel_step, ignore_cancel=True)


def test_cancel_control_below_list_fails_without_click(env):
    """The tree lists the control (not flagged offscreen) but below the chat
    list and window: a named failure, and no click, scroll or retry."""
    clicks = []
    orig = FakeSc.click
    FakeSc.click = lambda self, pt: (clicks.append(pt), orig(self, pt))[1]
    try:
        with pytest.raises(S.StepFail,
                           match=r"cancel control of cancel123456.bin is outside the "
                                 r"visible (chat list|window) .*did not scroll to the "
                                 r"new pending bubble") as e:
            drive(env, M.cancel_step, y0=1000)
        assert "chat list" in str(e.value) or "window" in str(e.value)
        cancel_clicks = [c for c in clicks if c[1] >= 800]
        assert cancel_clicks == []
    finally:
        FakeSc.click = orig


def test_cancel_control_below_list_inside_window_names_list(env):
    """Inside the window (y 850) but below the list box: the list is named."""
    with pytest.raises(S.StepFail, match=r"outside the visible chat list"):
        drive(env, M.cancel_step, y0=820)


# --- media_cancel_upload: click only a settled point ---------------------------
def _looping_poll(tries):
    def poll(f, t):
        return any(f() for _ in range(tries))
    return poll


def _shifting_hook(reads_before_settle, shift, clicks):
    """The cancel control sits `shift` px lower for the first reads that see
    it (the offline banner still moving the list), then stays. A click on the
    stale spot hits nothing, as on the guest it hit the reply action."""
    def hook(sc):
        orig_tree, orig_click = sc.tree, sc.click
        seen = {"n": 0}

        def tree():
            ns = orig_tree()
            if any(n["id"] == "chat.cancel-upload" for n in ns):
                seen["n"] += 1
                if seen["n"] <= reads_before_settle:
                    for n in ns:
                        if n["id"] == "chat.cancel-upload":
                            x0, y0, x1, y1 = n["box"]
                            n["box"] = (x0, y0 + shift, x1, y1 + shift)
            return ns
        sc.tree = tree

        def click(pt):
            clicks.append(pt)
            orig_click(pt)
        sc.click = click
    return hook


def test_cancel_clicks_the_settled_point_not_the_first_read(env):
    clicks = []
    # first read moved by 60 px, every later read at the final position
    sc = drive(env, M.cancel_step, poll=_looping_poll(5),
               hook=_shifting_hook(1, 60, clicks))
    cancel = [c for c in clicks if c[0] == 110]   # x centre of the control
    assert cancel == [(110, 210)], clicks         # final y 200..220, never 260..280
    assert sc.bubbles == []


def test_cancel_tree_that_never_settles_fails_clearly(env):
    clicks = []
    n = {"v": 0}

    def hook(sc):
        orig = sc.tree

        def tree():
            ns = orig()
            for m in ns:
                if m["id"] == "chat.cancel-upload":
                    n["v"] += 1
                    x0, y0, x1, y1 = m["box"]
                    m["box"] = (x0, y0 + 10 * n["v"], x1, y1 + 10 * n["v"])
            return ns
        sc.tree = tree
        oc = sc.click
        sc.click = lambda pt: (clicks.append(pt), oc(pt))[1]
    with pytest.raises(S.StepFail, match=r"position never settled .* within "
                                         r"%d s" % M.CANCEL_BUBBLE_WAIT):
        drive(env, M.cancel_step, poll=_looping_poll(6), hook=hook)
    assert [c for c in clicks if c[0] == 110] == []
