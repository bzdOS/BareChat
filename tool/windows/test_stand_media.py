# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_MEDIA
# MODULE: test_stand_media.py
# purpose: Behaviour tests of the media_recv_<kind> steps with a fake console
#   binary and fake frame/OCR/bubble helpers.
# input: none (pytest)
# output: pass/fail
# END_TEST_STAND_MEDIA
import hashlib
import os
import stat
import sys

import re

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_media as M  # noqa: E402
import stand_scenario as S  # noqa: E402

FAKE = r'''#!/usr/bin/env python3
import hashlib, json, os, sys
a = sys.argv[1:]
if not a:
    sys.stderr.write("usage: bc-console <%s>\n" % os.environ["FAKE_VERBS"]); sys.exit(2)
pw = sys.stdin.readline().strip()
open(os.environ["FAKE_LOG"], "a").write(json.dumps({"argv": a, "pw": pw}) + "\n")
path = a[4]
sha = hashlib.sha256(open(path, "rb").read()).hexdigest()
if os.environ.get("FAKE_BAD_SHA"):
    sha = "0" * 64
print(json.dumps({"ok": True, "event_id": "$e", "name": os.path.basename(path), "size": 1, "sha256": sha}))
'''


class FakeSc:
    def __init__(self, tmp):
        self.out = str(tmp)
        self.run = "123456"
        self.env = dict(os.environ)
        self.cfg = {"STAND_HOMESERVER": "http://hs.invalid/", "sync_wait": 0}
        self.ub = "b1"
        self.frames = 0
        self.notes = []

    def user(self, s):
        return "bc_win_" + s

    def secret(self, s):
        return "SECRET-PW"

    def _b_room_id(self):
        return "!room:x"

    def frame_a(self, name):
        self.frames += 1
        return f"frame{self.frames}"

    def say(self, t):
        self.notes.append(t)


@pytest.fixture
def env(tmp_path, monkeypatch):
    b = tmp_path / "bc_console"
    b.write_text(FAKE)
    b.chmod(b.stat().st_mode | stat.S_IEXEC)
    monkeypatch.setenv("STAND_CONSOLE_BIN", str(b))
    monkeypatch.setenv("FAKE_LOG", str(tmp_path / "log"))
    monkeypatch.setenv("FAKE_VERBS", "versions|send-file|fetch-media")
    monkeypatch.delenv("FAKE_BAD_SHA", raising=False)
    return tmp_path


def _tnode(semid, name, box):
    return {"id": semid, "type": "Text", "name": name, "box": box,
            "offscreen": False}


def run(env, kind, text="", box_seq=None):
    """text is the accessible name of one node of the UIA read; box_seq is the
    successive bubble box (id chat.message-bubble) each read reports."""
    sc = FakeSc(env)
    boxes = iter(box_seq or [])
    last = [None]

    def nodes():
        try:
            last[0] = next(boxes)
        except StopIteration:
            pass
        out = []
        if text:
            out.append(_tnode("", text, (500, 500, 600, 520)))
        if last[0] is not None:
            out.append(_tnode("chat.message-bubble", "", last[0]))
        return out
    M.recv_step(sc, kind, nodes=nodes, poll=lambda f, t: f())
    return sc


def test_switch_default_on_zero_off_bad_refused():
    assert M.step_names({}) == M.STEP_NAMES
    assert M.step_names({"STAND_MEDIA": "1"}) == M.STEP_NAMES
    assert M.step_names({"STAND_MEDIA": "0"}) == ()
    with pytest.raises(S.StepFail, match="STAND_MEDIA"):
        M.step_names({"STAND_MEDIA": "yes"})
    assert len(M.STEP_NAMES) == 10


@pytest.mark.parametrize("kind", ["file", "archive"])
def test_name_kinds_ok_and_password_not_in_argv(env, kind):
    fx = M.make_fixtures(str(env / "fx"), "123456")
    name = fx[kind]["name"]
    run(env, kind, text="blah " + name)
    rec = [__import__("json").loads(x) for x in open(env / "log")]
    assert rec[0]["pw"] == "SECRET-PW"
    assert "SECRET-PW" not in " ".join(rec[0]["argv"])
    assert rec[0]["argv"][:3] == ["send-file", "bc_win_b1", "-"]


def test_file_fails_when_name_never_shown(env):
    with pytest.raises(S.StepFail, match="did not appear"):
        run(env, "file", text="nothing here", box_seq=[(0, 0, 9, 9), (1, 1, 9, 9)])


@pytest.mark.parametrize("kind", ["image", "images_multi", "video", "voice",
                                  "video_note", "sticker"])
def test_preview_kinds_pass_on_the_name_in_a_tree_without_ids(env, kind):
    fx = M.make_fixtures(str(env / "fx"), "123456")
    names = [it["name"] for it in M.items_for(kind, fx)]
    sc = FakeSc(env)
    M.recv_step(sc, kind, poll=lambda f, t: f(),
                nodes=lambda: [_tnode("", "blah " + n, (500, 500 + 30 * i,
                                                        600, 520 + 30 * i))
                               for i, n in enumerate(names)])


@pytest.mark.parametrize("kind", ["image", "images_multi", "sticker"])
def test_moved_bubble_without_the_name_is_no_evidence(env, kind):
    with pytest.raises(S.StepFail, match="did not appear"):
        run(env, kind, text="", box_seq=[(0, 0, 9, 9), (0, 5, 9, 20),
                                         (0, 9, 9, 30)])


def test_miss_lists_the_named_nodes_of_the_last_read(env):
    with pytest.raises(S.StepFail) as exc:
        run(env, "file", text="Long-press to save image\nsome other.jpg",
            box_seq=[(0, 0, 9, 9)])
    assert "named nodes seen: [" in str(exc.value)
    assert "Long-press to save image / some other.jpg" in str(exc.value)


def test_multi_sends_three(env):
    fx = M.make_fixtures(str(env / "fx"), "123456")
    names = " ".join(it["name"] for it in M.items_for("images_multi", fx))
    run(env, "images_multi", text=names)
    assert len(open(env / "log").read().splitlines()) == 3


@pytest.mark.parametrize("kind", [k for k in M.KINDS if k != "images_multi"])
def test_every_kind_sends(env, kind):
    fx = M.make_fixtures(str(env / "fx"), "123456")
    run(env, kind, text=fx[kind]["name"], box_seq=[(0, 0, 1, 1), (0, 2, 1, 3)])


def test_sha_mismatch_fails(env, monkeypatch):
    monkeypatch.setenv("FAKE_BAD_SHA", "1")
    with pytest.raises(S.StepFail, match="sha256"):
        run(env, "file", text="x")


def test_old_binary_fails_with_reason(env, monkeypatch):
    monkeypatch.setenv("FAKE_VERBS", "versions|send")
    with pytest.raises(S.StepFail, match="no send-file"):
        run(env, "file")


def test_unset_binary_fails(env, monkeypatch):
    monkeypatch.delenv("STAND_CONSOLE_BIN")
    monkeypatch.delenv("BC_CONSOLE_BIN", raising=False)
    monkeypatch.delenv("PB_CONSOLE_BIN", raising=False)
    with pytest.raises(S.StepFail) as ei:
        run(env, "file")
    for n in ("STAND_CONSOLE_BIN", "BC_CONSOLE_BIN", "PB_CONSOLE_BIN"):
        assert n in str(ei.value)


def test_console_resolution_order(env, monkeypatch, tmp_path):
    a = tmp_path / "a"
    b = tmp_path / "b"
    for f in (a, b):
        f.write_text("#!/bin/sh\n")
        f.chmod(0o755)
    monkeypatch.setenv("STAND_CONSOLE_BIN", str(a))
    monkeypatch.setenv("BC_CONSOLE_BIN", str(b))
    monkeypatch.setenv("PB_CONSOLE_BIN", "/nonexistent")
    assert M.console_binary() == str(a)
    monkeypatch.delenv("STAND_CONSOLE_BIN")
    assert M.console_binary() == str(b)
    monkeypatch.delenv("BC_CONSOLE_BIN")
    with pytest.raises(S.StepFail, match="PB_CONSOLE_BIN=/nonexistent"):
        M.console_binary()


def test_bc_console_used_when_stand_unset(env, monkeypatch):
    monkeypatch.setenv("BC_CONSOLE_BIN", os.environ["STAND_CONSOLE_BIN"])
    monkeypatch.delenv("STAND_CONSOLE_BIN")
    run(env, "file", text="blah doc123456.pdf")


def test_exif_survives_parser(env):
    fx = M.make_fixtures(str(env / "fx"), "1")
    data = open(fx["image_exif"]["path"], "rb").read()
    assert M.exif_make(data) == M.EXIF_MAKE
    assert M.exif_make(open(fx["image"]["path"], "rb").read()) is None
    assert data[:2] == b"\xff\xd8"


def test_steps_appended_only_when_switch_on(monkeypatch):
    sc = S.Scenario.__new__(S.Scenario)
    sc.rows = []
    monkeypatch.setenv("STAND_AGENT", "0")  # agent steps are covered by test_stand_agent.py
    monkeypatch.setenv("STAND_MEDIA", "0")
    off = [n for n, _ in sc.steps()]
    monkeypatch.delenv("STAND_MEDIA", raising=False)
    on = [n for n, _ in sc.steps()]
    assert off == list(S.STEPS) and on == off + list(M.STEP_NAMES) + list(M.SEND_STEP_NAMES) + list(M.OFFLINE_STEP_NAMES) + list(M.LARGE_STEP_NAMES)


# -- UIA reads run in session 1 (sc.ps1), never through the agent (sc.ps) ----
def _widget_sc():
    class Sc:
        def __init__(self):
            self.logged = []

        def say(self, t):
            self.logged.append(t)

        def tsv_a(self, path):
            return self.tsv
    return Sc()


def _node(semid, box=(10, 20, 30, 40)):
    return {"id": semid, "type": "Button", "name": "", "box": box,
            "offscreen": False}


def test_find_widget_hit_is_the_uia_centre_no_ocr(monkeypatch):
    sc = _widget_sc()

    def boom(*a, **k):
        raise AssertionError("frame/OCR search used for an app element")
    pt = M.find_widget(sc, lambda: [_node("chat.attach-sheet-files")],
                       boom, lambda f, t: f(),
                       "attach-sheet-files", "chat.attach-sheet-files",
                       ("Files",))
    assert pt == (20, 30)


def test_find_widget_miss_is_none_logged_no_ocr(monkeypatch):
    sc = _widget_sc()

    def boom(*a, **k):
        raise AssertionError("frame/OCR search used for an app element")
    assert M.find_widget(sc, lambda: [_node("chat.other")], boom,
                         lambda f, t: f(), "attach-sheet-files",
                         "chat.attach-sheet-files", ("Files",)) is None
    assert "attach-sheet-files: UIA missed: id chat.attach-sheet-files" \
        in sc.logged[0]


def test_send_step_default_reader_is_the_session1_runner(tmp_path,
                                                         monkeypatch):
    import test_stand_media_send as T
    import uia_reader
    b = tmp_path / "bc_console"
    b.write_text(T.FAKE)
    b.chmod(0o755)
    monkeypatch.setenv("STAND_CONSOLE_BIN", str(b))
    monkeypatch.setenv("FAKE_STORE", str(tmp_path / "store.json"))
    sc = T.FakeSc(tmp_path, True, True)
    sc.no_browse = False

    def ps(script):
        raise AssertionError("agent ps (session 0) used for UIA")
    sc.ps = ps
    sc.ps1 = lambda script: (0, script)
    readers = []
    monkeypatch.setattr(uia_reader, "read_tree",
                        lambda p, log=None: (readers.append(p),
                                              sc.screen_nodes())[1])
    gdir = tmp_path / "guest"
    gdir.mkdir()

    def put(name, blob):
        (gdir / name).write_bytes(blob)
        return str(gdir / name)
    M.send_step(sc, "file", nodes=None, poll=lambda f, t: f(),
                put=put, sleep=lambda s: None)
    assert readers and all(r == sc.ps1 for r in readers)


def test_dialog_shown_reads_uia_names_both_locales_case_insensitive():
    def n(name, off=False):
        return {"id": "", "type": "Edit", "name": name,
                "box": (1, 1, 9, 9), "offscreen": off}
    assert M.dialog_shown([n("FILE NAME:")])
    assert M.dialog_shown([n("Имя файла:")])
    assert not M.dialog_shown([n("Search"), n("")])
    assert not M.dialog_shown([])


# --- send_file: the failure reason carries the measured cause ---------------------------------------
class _SendSc:
    ub = "b1"

    def secret(self, s):
        return "hunter2pw"

    def user(self, s):
        return "u_" + s


def _send_with(monkeypatch, rc, out, err):
    def run(cmd, **kw):
        assert "hunter2pw" not in " ".join(cmd)
        return type("R", (), {"returncode": rc, "stdout": out, "stderr": err})()
    monkeypatch.setattr(M.subprocess, "run", run)
    with pytest.raises(S.StepFail) as e:
        M.send_file(_SendSc(), "bc", {}, "!r:x", {"path": "/p", "args": []})
    return str(e.value)


def test_send_file_reason_has_stderr_cause(monkeypatch):
    msg = _send_with(monkeypatch, 1, "", "noise\nerror: login failed: M_FORBIDDEN\n\n")
    assert msg.startswith("peer send-file failed: rc=1")
    assert "M_FORBIDDEN" in msg


def test_send_file_reason_never_holds_the_password_or_tokens(monkeypatch):
    msg = _send_with(monkeypatch, 1, "", "login hunter2pw failed token syt_abcDEF_123 end")
    assert "hunter2pw" not in msg and "syt_abcDEF_123" not in msg
    assert "<pw>" in msg and "<T>" in msg


def test_send_file_reason_has_json_error(monkeypatch):
    msg = _send_with(monkeypatch, 1, 'x\n{"ok":false,"error":"upload: 413"}\n', "other")
    assert "upload: 413" in msg and "other" not in msg


def test_send_file_reason_cause_cut_to_200(monkeypatch):
    msg = _send_with(monkeypatch, 1, "", "e" * 500)
    assert msg.count("e") < 230 and "e" * 200 in msg and "e" * 201 not in msg.replace("peer send-file failed", "")


def test_send_file_queued_names_the_wait_and_the_console_cause(monkeypatch):
    msg = _send_with(monkeypatch, 1, '{"ok":false,"queued":true,"error":"echo not seen"}',
                     "sync slow syt_abcDEF_123")
    assert re.fullmatch(r"peer send-file failed: queued, not confirmed in time "
                        r"\(\d+\.\d s, rc=1: echo not seen\)", msg), msg


def test_send_file_queued_without_json_error_takes_stderr(monkeypatch):
    msg = _send_with(monkeypatch, 1, '{"ok":false,"queued":true}',
                     "noise\nwaited 20 s for the echo, token syt_abcDEF_123\n")
    assert msg.startswith("peer send-file failed: queued, not confirmed in time (")
    assert "waited 20 s for the echo" in msg and "syt_abcDEF_123" not in msg
