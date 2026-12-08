# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_MEDIA_SEND_APP
# MODULE: test_stand_media_send_app.py
# purpose: Behaviour tests of media_send_<archive|image_exif|images_multi|
#   voice|sticker>: a fake guest UI tree (clicks move between screens, typing
#   and Enter drive the file dialog) and a fake peer console that reports what
#   the "app" sent. Each step: pass; control not found; no event at the peer;
#   wrong type / wrong sha.
# input: none (pytest)
# output: pass/fail
# END_TEST_STAND_MEDIA_SEND_APP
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
store = os.environ["FAKE_STORE"]     # json list of what the app sent
sent = json.load(open(store)) if os.path.exists(store) else []
if a[0] == "timeline":
    evs = [{"type": "m.room.message", "sender": "@wb:x", "body": "old", "event_id": "$old"}]
    if not os.environ.get("FAKE_NO_EVENT"):
        for i, s in enumerate(sent):
            evs.append({"type": "m.room.message", "sender": "@bc_win_a1:dom",
                        "name": s["name"], "body": s["name"], "event_id": "$new%d" % i})
    print(json.dumps({"ok": True, "events": evs}))
elif a[0] == "fetch-media":
    if a[4] == "$old":
        print(json.dumps({"ok": False, "error": "not_media"})); sys.exit(0)
    s = sent[int(a[4][4:])]
    data = open(s["path"], "rb").read()
    if os.environ.get("FAKE_CORRUPT"):
        data = data + b"x"
    out = os.path.join(a[5], s["name"])
    open(out, "wb").write(data)
    mt = os.environ.get("FAKE_MSGTYPE") or s["msgtype"]
    print(json.dumps({"ok": True, "path": out, "sha256": hashlib.sha256(data).hexdigest(),
                      "msgtype": mt, "name": s["name"], "size": len(data),
                      "voice": s["msgtype"] == "m.audio" and not os.environ.get("FAKE_NO_VOICE_FLAG"),
                      "video_note": False} if not os.environ.get("FAKE_NO_PATH") else
                     {"ok": True, "sha256": hashlib.sha256(data).hexdigest(), "msgtype": mt,
                      "name": s["name"], "size": len(data), "video_note": False,
                      "voice": s["msgtype"] == "m.audio"}))
'''

REC, STOP = "Record voice message", "Stop recording"


def node(i, box, name=""):
    return {"id": i, "type": "Button", "name": name, "box": box,
            "offscreen": False}


class FakeSc:
    """Screens: chat; file route chat>sheet>recent>dialog>staged; voice route
    chat>recording; sticker route chat>menu>manager>dialog>named>bg>tiles."""

    def __init__(self, tmp, **kw):
        self.out = str(tmp / "out")
        os.makedirs(self.out)
        self.run, self.env = "123456", dict(os.environ)
        self.cfg = {"STAND_HOMESERVER": "http://hs.invalid/", "sync_wait": 0}
        self.ua, self.ub = "a1", "b1"
        self.screen, self.kw = "chat", kw
        self.clicks, self.typed, self.keys = [], [], []
        self.route, self.dir, self.picked, self.n = None, None, [], 0

    user = lambda self, s: "bc_win_" + s
    secret = lambda self, s: "SECRET-PW"
    server_domain = lambda self: "dom"
    _b_room_id = lambda self: "!room:x"

    def frame_a(self, name):
        self.n += 1
        return f"frame{self.n}"

    def say(self, text):
        pass

    # click targets: id -> (box, next screen, route)
    def tree(self):
        k = self.kw
        scr = self.screen
        out = []
        if scr == "chat":
            out += [node("chat.chat-composer-attach-file", (40, 50, 60, 70)),
                    node("chat.chat-send-button", (340, 350, 360, 370),
                         "" if k.get("no_record") else REC)]
            if not k.get("no_sticker"):
                out.append(node("chat.chat-composer-emoji-stickers", (1, 2, 11, 12)))
        elif scr == "sheet":
            out.append(node("chat.attach-sheet-files", (140, 150, 160, 170)))
        elif scr == "recent":
            out.append(node("chat.recent-files-browse", (240, 250, 260, 270)))
        elif scr == "staged":
            out.append(node("chat.chat-send-button", (340, 350, 360, 370), "Send"))
        elif scr == "recording":
            out.append(node("chat.chat-send-button", (340, 350, 360, 370), STOP))
        elif scr == "menu":
            out.append(node("chat.chat-composer-sticker-entry", (21, 22, 31, 32)))
        elif scr == "manager":
            out.append(node("sticker-manager.import-photos", (41, 42, 51, 52)))
        elif scr in ("dialog", "sdialog") and not k.get("no_dialog"):
            out.append({"id": "", "type": "Edit", "name": "File name:",
                        "box": (300, 400, 700, 430), "offscreen": False})
        elif scr == "named":
            out.append(node("", (61, 62, 71, 72), "Ok"))
        elif scr == "bg":
            out += [node("", (81, 82, 91, 92), "Skip all"),
                    node("", (101, 102, 111, 112), "Skip")]
        elif scr == "tiles" and not k.get("no_tile"):
            out.append(node("sticker-manager.sticker-tile", (121, 122, 131, 132),
                            os.path.basename(self.picked[0])))
        return out

    def click(self, pt):
        self.clicks.append(pt)
        hit = [n for n in self.tree() if n["box"][0] <= pt[0] < n["box"][2]
               and n["box"][1] <= pt[1] < n["box"][3]]
        if not hit:
            return
        i, nm, scr = hit[0]["id"], hit[0]["name"], self.screen
        if i == "chat.chat-composer-attach-file":
            self.screen = "sheet"
        elif i == "chat.attach-sheet-files":
            self.screen = "recent"
        elif i == "chat.recent-files-browse":
            self.screen = "dialog"
        elif i == "chat.chat-send-button" and scr == "chat" and nm == REC:
            if not self.kw.get("no_mic"):
                self.screen = "recording"
        elif i == "chat.chat-send-button" and scr == "recording":
            self.screen = "chat"
            self.sent([("voice", self.kw["fixtures"]["voice"], "m.audio")])
        elif i == "chat.chat-send-button" and scr == "staged":
            self.screen = "chat"
            self.sent([(None, p, "m.file") for p in self.picked])
        elif i == "chat.chat-composer-emoji-stickers":
            self.screen = "menu"
        elif i == "chat.chat-composer-sticker-entry":
            self.screen = "manager"
        elif i == "sticker-manager.import-photos":
            self.screen = "sdialog"
        elif nm == "Ok":
            self.screen = "bg"
        elif nm == "Skip":
            self.screen = "tiles"
        elif i == "sticker-manager.sticker-tile":
            self.screen = "chat"
            self.sent([(None, self.picked[0], "m.sticker")])

    def type_a(self, text):
        self.typed.append(text)

    def gi(self, *args):
        self.keys.append(args)
        if args != ("key", "Enter") or not self.typed:
            return
        t = self.typed[-1]
        if self.screen == "dialog" and os.path.isdir(t):
            self.dir = t               # navigated, nothing staged yet
        elif self.screen in ("dialog", "sdialog"):
            if t.startswith('"'):      # multi-select: names in the folder
                assert self.dir, "names typed before the folder"
                self.picked = [os.path.join(self.dir, x.strip('"'))
                               for x in t.replace('" "', '"\n"').split("\n")]
            elif os.path.isfile(t):
                self.picked = [t]
            else:
                return
            self.screen = "staged" if self.screen == "dialog" else "named"

    def sent(self, items):
        evs = []
        for _, path, mt in items:
            evs.append({"name": os.path.basename(path), "path": path,
                        "msgtype": mt})
        with open(os.environ["FAKE_STORE"], "w") as fh:
            json.dump(evs, fh)


@pytest.fixture
def env(tmp_path, monkeypatch):
    b = tmp_path / "bc_console"
    b.write_text(FAKE)
    b.chmod(b.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STAND_CONSOLE_BIN", str(b))
    monkeypatch.setenv("FAKE_STORE", str(tmp_path / "store.json"))
    for k in ("FAKE_NO_EVENT", "FAKE_CORRUPT", "FAKE_MSGTYPE",
              "FAKE_NO_VOICE_FLAG", "FAKE_NO_PATH"):
        monkeypatch.delenv(k, raising=False)
    return tmp_path


def run(env, kind, **kw):
    fixtures = M.make_fixtures(str(env / "fx"), "123456")
    kw["fixtures"] = {k: v["path"] for k, v in fixtures.items()}
    sc = FakeSc(env, **kw)
    gdir = env / "guest"
    gdir.mkdir(exist_ok=True)

    def put(name, blob):
        p = gdir / name
        p.write_bytes(blob)
        return str(p)
    M.send_step(sc, kind, nodes=sc.tree, poll=lambda f, t: f(), put=put,
                sleep=lambda s: None)
    return sc


def test_plan_lists_every_new_kind():
    for k in ("archive", "image_exif", "images_multi", "voice", "sticker"):
        assert "media_send_" + k in M.SEND_STEP_NAMES
    assert "media_send_video_note" not in M.SEND_STEP_NAMES   # hidden on Windows


def test_scenario_plan_has_send_steps(env, monkeypatch):
    monkeypatch.setenv("STAND_MEDIA", "1")
    sc = S.Scenario.__new__(S.Scenario)
    names = [n for n, _ in S.Scenario.steps(sc)]
    for k in ("archive", "image_exif", "images_multi", "voice", "sticker"):
        assert "media_send_" + k in names


# --- archive, image_exif: one file through the dialog ------------------------
@pytest.mark.parametrize("kind", ["archive", "image_exif"])
def test_single_file_ok(env, kind):
    sc = run(env, kind)
    assert sc.clicks[:3] == [(50, 60), (150, 160), (250, 260)]
    assert os.path.isfile(sc.typed[0])


@pytest.mark.parametrize("kind", ["archive", "image_exif", "images_multi"])
def test_file_no_event(env, monkeypatch, kind):
    monkeypatch.setenv("FAKE_NO_EVENT", "1")
    with pytest.raises(S.StepFail, match="no event from the app"):
        run(env, kind)


@pytest.mark.parametrize("kind", ["archive", "image_exif", "images_multi"])
def test_file_wrong_sha(env, monkeypatch, kind):
    monkeypatch.setenv("FAKE_CORRUPT", "1")
    with pytest.raises(S.StepFail, match="sha256 .* differs"):
        run(env, kind)


@pytest.mark.parametrize("kind", ["archive", "image_exif", "images_multi"])
def test_file_dialog_missing(env, kind):
    with pytest.raises(S.StepFail, match="dialog never opened"):
        run(env, kind, no_dialog=True)


def test_image_exif_fails_when_exif_lost(env, monkeypatch):
    monkeypatch.setitem(M.SEND_FIXTURE, "image_exif", "image")
    with pytest.raises(S.StepFail, match="EXIF Make"):
        run(env, "image_exif")


def test_image_exif_keeps_exif(env):
    run(env, "image_exif")
    got = (env / "out" / "media" / "received-image_exif" /
           ("exif123456.jpg")).read_bytes()
    assert M.exif_make(got) == M.EXIF_MAKE


# --- images_multi ------------------------------------------------------------
def test_multi_ok_three_images_each_sha(env):
    sc = run(env, "images_multi")
    folder, quoted = sc.typed[0], sc.typed[1]
    assert os.path.isdir(folder)
    assert quoted == " ".join('"multi123456%d.jpg"' % i for i in (1, 2, 3))
    got = sorted(os.listdir(env / "out" / "media" / "received-images_multi"))
    assert got == ["multi1234561.jpg", "multi1234562.jpg", "multi1234563.jpg"]
    for i in (1, 2, 3):
        fx = M.make_fixtures(str(env / "fx2"), "123456")[f"images_multi{i}"]
        recv = env / "out" / "media" / "received-images_multi" / fx["name"]
        assert hashlib.sha256(recv.read_bytes()).hexdigest() == M.sha256_of(fx["path"])


def test_multi_fails_when_only_two_arrive(env, monkeypatch):
    # the app took only two of the three: the third has no event
    orig = FakeSc.sent

    def two(self, items):
        orig(self, items[:2])
    monkeypatch.setattr(FakeSc, "sent", two)
    with pytest.raises(S.StepFail, match="no event from the app named multi1234563"):
        run(env, "images_multi")


# --- voice -------------------------------------------------------------------
def test_voice_ok(env):
    sc = run(env, "voice")
    assert sc.clicks == [(350, 360), (350, 360)]   # record, stop


def test_voice_no_record_button(env):
    with pytest.raises(S.StepFail, match="record button not found"):
        run(env, "voice", no_record=True)


def test_voice_no_audio_device_fails_with_reason(env):
    with pytest.raises(S.StepFail, match="no audio input device"):
        run(env, "voice", no_mic=True)


def test_voice_no_event(env, monkeypatch):
    monkeypatch.setenv("FAKE_NO_EVENT", "1")
    with pytest.raises(S.StepFail, match="saw no voice from the app"):
        run(env, "voice")


def test_voice_wrong_type(env, monkeypatch):
    monkeypatch.setenv("FAKE_MSGTYPE", "m.file")
    with pytest.raises(S.StepFail, match="saw no voice from the app"):
        run(env, "voice")


def test_voice_missing_voice_flag(env, monkeypatch):
    monkeypatch.setenv("FAKE_NO_VOICE_FLAG", "1")
    with pytest.raises(S.StepFail, match="no voice flag"):
        run(env, "voice")


@pytest.mark.parametrize("kind", ["voice", "sticker", "image_exif"])
def test_ok_when_console_omits_path(env, monkeypatch, kind):
    # the stand's fixed console predates fetch-media's path field: the checks
    # read the file it wrote as <outdir>/<name>
    monkeypatch.setenv("FAKE_NO_PATH", "1")
    run(env, kind)


# --- sticker -----------------------------------------------------------------
def test_sticker_ok(env):
    sc = run(env, "sticker")
    # emoji/stickers, Stickers entry, import from photo, Ok, Skip (not Skip all), tile
    assert sc.clicks == [(6, 7), (26, 27), (46, 47), (66, 67), (106, 107),
                         (126, 127)]
    assert sc.typed[0].endswith("sticker123456.png")


@pytest.mark.parametrize("flag", ["no_sticker"])
def test_sticker_control_missing(env, flag):
    with pytest.raises(S.StepFail, match="sticker control not found"):
        run(env, "sticker", **{flag: True})


def test_sticker_tile_missing(env):
    with pytest.raises(S.StepFail, match="sticker tile not found"):
        run(env, "sticker", no_tile=True)


def test_sticker_no_event(env, monkeypatch):
    monkeypatch.setenv("FAKE_NO_EVENT", "1")
    with pytest.raises(S.StepFail, match="saw no sticker from the app"):
        run(env, "sticker")


def test_sticker_wrong_type(env, monkeypatch):
    monkeypatch.setenv("FAKE_MSGTYPE", "m.image")
    with pytest.raises(S.StepFail, match="saw no sticker from the app"):
        run(env, "sticker")


def test_sticker_wrong_sha(env, monkeypatch):
    monkeypatch.setenv("FAKE_CORRUPT", "1")
    with pytest.raises(S.StepFail, match="sticker (sha256 mismatch|does not decode)"):
        run(env, "sticker")
