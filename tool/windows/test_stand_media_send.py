# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_MEDIA_SEND
# MODULE: test_stand_media_send.py
# purpose: Behaviour tests of media_send_<kind>: fake guest (file copy, UIA
#   tree, typing, OCR) and a fake peer console that sees what the "app" sent.
# input: none (pytest)
# output: pass/fail
# END_TEST_STAND_MEDIA_SEND
import hashlib
import json
import os
import shutil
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
store = os.environ["FAKE_STORE"]          # json {name, path} of what the app sent
sent = json.load(open(store)) if os.path.exists(store) else None
if a[0] == "timeline":
    evs = [{"type": "m.room.message", "sender": "@wb:x", "body": "old", "event_id": "$old"}]
    if sent and not os.environ.get("FAKE_NO_EVENT"):
        evs.append({"type": "m.room.message", "sender": "@bc_win_a1:dom", "name": sent["name"],
                    "body": sent["name"], "event_id": "$new"})
    print(json.dumps({"ok": True, "events": evs}))
elif a[0] == "fetch-media":
    if os.environ.get("FAKE_FETCH_FAIL"):
        sys.stderr.write("fetch failed: GET http://192.168.7.9:8448/_matrix/media "
                         "for $evAbCdEf12345 in !roomAbCdEf:dom by @bc_win_b1:dom\n")
        print(json.dumps({"ok": False, "error": "download error: 502 Bad   Gateway"}))
        sys.exit(1)
    out = os.path.join(a[5], sent["name"])
    data = open(sent["path"], "rb").read()
    if os.environ.get("FAKE_CORRUPT"):
        data = data + b"x"
    open(out, "wb").write(data)
    ans = {"ok": True, "name": sent["name"], "path": out, "sha256": hashlib.sha256(data).hexdigest()}
    if os.environ.get("FAKE_NO_PATH"):
        del ans["path"]                   # a console older than the path field
    print(json.dumps(ans))
'''


class FakeSc:
    def __init__(self, tmp, dialog=True, send=True):
        self.out = str(tmp / "out")
        os.makedirs(self.out)
        self.run = "123456"
        self.env = dict(os.environ)
        self.cfg = {"STAND_HOMESERVER": "http://hs.invalid/", "sync_wait": 0}
        self.ua, self.ub = "a1", "b1"
        self.tmp, self.dialog, self.send = tmp, dialog, send
        self.clicks, self.typed, self.keys, self.n = [], [], [], 0
        self.screen, self.no_browse = "chat", False
        self.attached = False

    def user(self, s):
        return "bc_win_" + s

    def secret(self, s):
        return "SECRET-PW"

    def server_domain(self):
        return "dom"

    def _b_room_id(self):
        return "!room:x"

    def frame_a(self, name):
        self.n += 1
        return f"frame{self.n}"

    # the app's screens: chat -> attach sheet -> recent files sheet -> dialog;
    # after the dialog's Enter the file is staged and the send button sends it
    def click(self, pt):
        self.clicks.append(pt)
        nxt = {"chat": ((50, 60), "sheet"), "sheet": ((150, 160), "recent"),
               "recent": ((250, 260), "dialog")}.get(self.screen)
        if nxt and pt == nxt[0]:
            self.screen = nxt[1]
        if self.screen == "staged" and pt == (350, 360) and self.send:
            self.app_sends()

    def screen_nodes(self):
        node = lambda i, box: {"id": i, "type": "Button", "name": "",
                               "box": box, "offscreen": False}
        ids = {"chat": [], "sheet": [("chat.attach-sheet-files", (140, 150, 160, 170))],
               "recent": [] if self.no_browse else [("chat.recent-files-browse", (240, 250, 260, 270))],
               "staged": [("chat.chat-send-button", (340, 350, 360, 370))]}.get(self.screen, [])
        out = [node("chat.chat-composer-attach-file", (40, 50, 60, 70))] + \
            [node(i, b) for i, b in ids]
        if self.screen == "dialog" and self.dialog:
            # the native Common Item Dialog is a window of the app's process
            out.append({"id": "", "type": "Edit", "name": "File name:",
                        "box": (300, 400, 700, 430), "offscreen": False})
        return out

    def tsv_a(self, path):
        return ""

    def type_a(self, text):
        self.typed.append(text)

    def gi(self, *args):
        self.keys.append(args)
        if args == ("key", "Enter") and self.screen == "dialog" and self.typed:
            self.screen = "staged"   # the dialog's Enter only stages the file

    def app_sends(self):
        path = self.typed[-1]
        with open(os.environ["FAKE_STORE"], "w") as fh:
            json.dump({"name": os.path.basename(path), "path": path}, fh)


@pytest.fixture
def env(tmp_path, monkeypatch):
    b = tmp_path / "bc_console"
    b.write_text(FAKE)
    b.chmod(b.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STAND_CONSOLE_BIN", str(b))
    monkeypatch.setenv("FAKE_STORE", str(tmp_path / "store.json"))
    for k in ("FAKE_NO_EVENT", "FAKE_CORRUPT", "FAKE_NO_PATH", "FAKE_FETCH_FAIL"):
        monkeypatch.delenv(k, raising=False)
    return tmp_path


def run(env, kind, dialog=True, send=True, no_browse=False):
    sc = FakeSc(env, dialog, send)
    sc.no_browse = no_browse
    gdir = env / "guest"
    gdir.mkdir(exist_ok=True)

    def put(name, blob):
        p = gdir / name
        p.write_bytes(blob)
        return str(p)
    M.send_step(sc, kind, nodes=sc.screen_nodes, poll=lambda f, t: f(),
                put=put, sleep=lambda s: None)
    return sc


# the other kinds (multi, voice, sticker) have their own fake in test_stand_media_send_app.py
@pytest.mark.parametrize("kind", ["file", "nonlatin", "image", "video", "archive", "image_exif"])
def test_ok_per_kind(env, kind):
    sc = run(env, kind)
    # attach, Files, Browse files, then the send button, each by its id
    assert sc.clicks[:3] == [(50, 60), (150, 160), (250, 260)]
    assert sc.clicks[-1] == (350, 360)
    assert sc.keys[0] == ("key", "Enter")
    assert os.path.isabs(sc.typed[0]) or sc.typed[0][1] == ":" or "/" in sc.typed[0]


def test_nonlatin_types_cyrillic_name(env):
    sc = run(env, "nonlatin")
    assert "отчёт-тест.pdf" in sc.typed[0]


def test_wired_names():
    assert M.SEND_STEP_NAMES[:4] == ("media_send_file", "media_send_nonlatin",
                                 "media_send_image", "media_send_video")


def test_fail_dialog_never_appears(env):
    with pytest.raises(S.StepFail, match="dialog never opened"):
        run(env, "file", dialog=False)


def test_fail_browse_missing(env):
    with pytest.raises(S.StepFail, match="Browse files .* not found"):
        run(env, "file", no_browse=True)


def test_fail_no_event_from_app(env):
    with pytest.raises(S.StepFail, match="no event from the app"):
        run(env, "file", send=False)


def test_fail_sha_mismatch(env, monkeypatch):
    monkeypatch.setenv("FAKE_CORRUPT", "1")
    with pytest.raises(S.StepFail, match="sha256 .* differs"):
        run(env, "video")


def test_fail_fetch_media_names_peer_error(env, monkeypatch):
    """A failed fetch-media names the console's own error and its last stderr
    line in the reason, with the address, ids and login masked."""
    monkeypatch.setenv("FAKE_FETCH_FAIL", "1")
    with pytest.raises(S.StepFail, match="peer fetch-media .* failed") as e:
        run(env, "archive")
    why = str(e.value)
    assert "rc=1 error=download error: 502 Bad Gateway" in why
    assert "stderr=fetch failed: GET http://<ip>:8448/_matrix/media for <id> in <id> by <id>" in why
    for leak in ("192.168", "$evAbCdEf", "!roomAbCdEf", "bc_win_b1"):
        assert leak not in why


def test_image_fails_when_exif_lost(env, monkeypatch):
    # app strips EXIF: the sent bytes differ, so sha fails first; with equal
    # sha but a plain fixture the Make check is what fails
    fx = M.make_fixtures(str(env / "fx"), "1")
    plain = open(fx["image"]["path"], "rb").read()
    assert M.exif_make(plain) is None
    monkeypatch.setitem(M.SEND_FIXTURE, "image", "image")
    with pytest.raises(S.StepFail, match="EXIF Make"):
        run(env, "image")


@pytest.mark.parametrize("kind", ["image", "image_exif"])
def test_image_ok_when_console_omits_path(env, monkeypatch, kind):
    # the stand's fixed console predates the path field: the EXIF check reads
    # the file fetch-media wrote as <outdir>/<name>
    monkeypatch.setenv("FAKE_NO_PATH", "1")
    run(env, kind)


def test_image_without_path_still_checks_exif(env, monkeypatch):
    monkeypatch.setenv("FAKE_NO_PATH", "1")
    monkeypatch.setitem(M.SEND_FIXTURE, "image", "image")
    with pytest.raises(S.StepFail, match="EXIF Make"):
        run(env, "image")


def test_old_binary_fails(env, monkeypatch):
    b = env / "old"
    b.write_text('#!/usr/bin/env python3\nimport sys\nsys.stderr.write("usage: x <send|sync>\\n")\n')
    b.chmod(0o755)
    monkeypatch.setenv("STAND_CONSOLE_BIN", str(b))
    with pytest.raises(S.StepFail, match="no send-file"):
        run(env, "file")


class CollapsedSc(FakeSc):
    """While `collapsed`, the tree is the stub a dead accessibility bridge
    serves (a window plus a few groups, no ids); `padded` adds nameless
    groups to a healthy tree."""

    def __init__(self, tmp, collapsed=False, padded=False):
        super().__init__(tmp)
        self.collapsed, self.padded = collapsed, padded

    def screen_nodes(self):
        if self.collapsed:
            stub = [{"id": "", "type": "ControlType.Pane", "name": "BareChat",
                     "box": (0, 0, 10, 10), "offscreen": False}]
            return stub + [{"id": "", "type": "ControlType.Group", "name": "",
                            "box": (0, 2 * i, 5, 5), "offscreen": False}
                           for i in range(1, 5)]
        out = super().screen_nodes()
        if self.padded:
            out += [{"id": "", "type": "ControlType.Group", "name": f"f{i}",
                     "box": (0, 600 + i, 20, 620 + i), "offscreen": False}
                    for i in range(9)]
        return out


def run_sc(env, sc, kind):
    gdir = env / "guest"
    gdir.mkdir(exist_ok=True)

    def put(name, blob):
        p = gdir / name
        p.write_bytes(blob)
        return str(p)
    M.send_step(sc, kind, nodes=sc.screen_nodes, poll=lambda f, t: f(),
                put=put, sleep=lambda s: None)
    return sc


def test_collapsed_reader_tree_fails_named_no_relaunch(env):
    # FakeSc has no reset_to_known: a relaunch attempt would raise
    # AttributeError instead of the StepFail below.
    sc = CollapsedSc(env, collapsed=True)
    with pytest.raises(S.StepFail,
                       match=r"reader tree collapsed: 5 node\(s\) under a live window"):
        run_sc(env, sc, "video")
    assert sc.clicks == []


def test_missing_widget_on_healthy_tree_not_called_collapsed(env):
    sc = CollapsedSc(env, padded=True)
    sc.no_browse = True
    with pytest.raises(S.StepFail, match="Browse files .* not found") as e:
        run_sc(env, sc, "file")
    assert "collapsed" not in str(e.value)
