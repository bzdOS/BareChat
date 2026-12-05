# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Behaviour tests of wl_media.py with a fake bc_console (a script printing canned JSON)."""
import hashlib
import json
import re
import os
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import wl_media  # noqa: E402

PW = "pw-Sekret-9f3k"


def fake(tmp, mode="ok", usage=True):
    """Fake console: no args -> usage; else records argv/stdin and prints JSON for the file given."""
    log = tmp / "calls.log"
    p = tmp / "bc_console"
    p.write_text('''#!/usr/bin/env python3
import sys, json, hashlib
log = open(%r, "a")
if len(sys.argv) == 1:
    sys.stderr.write(%r); sys.exit(2)
log.write(json.dumps({"argv": sys.argv[1:], "stdin": sys.stdin.read()}) + "\\n")
mode = %r
path = sys.argv[5]
sha = hashlib.sha256(open(path, "rb").read()).hexdigest()
if mode == "bad_sha": sha = "0" * 64
if mode == "queued":
    print(json.dumps({"ok": False, "queued": True})); sys.exit(1)
print(json.dumps({"ok": True, "event_id": "$e", "sha256": sha}))
''' % (str(log), "usage: bc-console <send-file|x>\n" if usage else "usage: bc-console <send>\n", mode))
    p.chmod(0o755)
    return str(p), log


@pytest.mark.parametrize("kind", wl_media.KINDS)
def test_ok_every_kind_and_password_only_on_stdin(tmp_path, kind):
    binp, log = fake(tmp_path)
    ok, text = wl_media.send_kind(kind, "bc_lin_x", PW, "!r:s", str(tmp_path / "o"), "42", binp)
    assert ok, text
    calls = [json.loads(l) for l in log.read_text().splitlines()]
    assert len(calls) == (3 if kind == "images_multi" else 1)
    for c in calls:
        assert PW not in " ".join(c["argv"])
        assert c["argv"][2] == "-" and c["stdin"].strip() == PW
    assert PW not in text
    assert len(text.split(" && ")) == len(calls)


def test_nonlatin_needle_and_kind_args(tmp_path):
    binp, log = fake(tmp_path)
    ok, text = wl_media.send_kind("nonlatin", "u", PW, "!r:s", str(tmp_path / "o"), "1", binp)
    assert ok and text == "отч[её]т-тест"
    a = json.loads(log.read_text().splitlines()[0])["argv"]
    assert a[a.index("--kind") + 1] == "file"
    ok, vn = wl_media.send_kind("video_note", "u", PW, "!r:s", str(tmp_path / "o"), "1", binp)
    a = json.loads(log.read_text().splitlines()[-1])["argv"]
    assert a[a.index("--kind") + 1] == "video-note" and "320x320" in a
    # the round bubble shows no file name: the needle is its semantics label, not the name
    assert ok and "wl-note" not in vn
    for label in ("Play video message", "Pause video message"):
        assert re.search(vn, label, re.IGNORECASE)
    assert not re.search(vn, "wl-vid-1.mp4 Play video", re.IGNORECASE)
    ok, v = wl_media.send_kind("video", "u", PW, "!r:s", str(tmp_path / "o"), "1", binp)
    assert ok and v == "wl-vid-1"


def test_fail_sha_mismatch(tmp_path):
    binp, _ = fake(tmp_path, "bad_sha")
    ok, text = wl_media.send_kind("file", "u", PW, "!r:s", str(tmp_path / "o"), "1", binp)
    assert not ok and "sha256 mismatch" in text


def test_fail_queued(tmp_path):
    binp, _ = fake(tmp_path, "queued")
    ok, text = wl_media.send_kind("voice", "u", PW, "!r:s", str(tmp_path / "o"), "1", binp)
    assert not ok and "queued=True" in text


def test_fail_old_binary(tmp_path):
    binp, log = fake(tmp_path, usage=False)
    ok, text = wl_media.send_kind("image", "u", PW, "!r:s", str(tmp_path / "o"), "1", binp)
    assert not ok and text == wl_media.OLD_BINARY
    assert log.read_text() == ""


def test_fail_no_binary_env(tmp_path, monkeypatch):
    monkeypatch.delenv("WL_CONSOLE_BIN", raising=False)
    ok, text = wl_media.send_kind("image", "u", PW, "!r:s", str(tmp_path / "o"), "1")
    assert not ok and "WL_CONSOLE_BIN" in text


def test_exif_roundtrip_and_falsified(tmp_path):
    items = wl_media.fixtures("image_exif", str(tmp_path), "7")
    raw = open(items[0]["path"], "rb").read()
    assert wl_media.exif_make(raw) == wl_media.MAKE
    plain = wl_media.fixtures("image", str(tmp_path), "7")
    assert wl_media.exif_make(open(plain[0]["path"], "rb").read()) is None


def test_cli_prints_ok_and_fail_rows_without_password(tmp_path):
    binp, _ = fake(tmp_path)
    env = dict(os.environ, WL_CONSOLE_BIN=binp)
    r = subprocess.run([sys.executable, os.path.join(HERE, "wl_media.py"), "send", "archive", "u", "!r:s",
                        str(tmp_path / "o"), "9"], input=PW + "\n", capture_output=True, text=True, env=env)
    assert r.returncode == 0 and r.stdout.startswith("OK wl-arch-9") and PW not in r.stdout + r.stderr
    binp, _ = fake(tmp_path, "bad_sha")
    env["WL_CONSOLE_BIN"] = binp
    r = subprocess.run([sys.executable, os.path.join(HERE, "wl_media.py"), "send", "archive", "u", "!r:s",
                        str(tmp_path / "o"), "9"], input=PW + "\n", capture_output=True, text=True, env=env)
    assert r.returncode == 1 and r.stdout.startswith("FAIL ") and PW not in r.stdout


# ---- app-send direction: the APP sends through the file dialog, the peer fetches and compares ----
APP = "bc_lin_app"


def fake_peer(tmp, mode="ok", src=None, name=None, fetch_usage=True):
    """Fake console for app-send: timeline lists the app's event (unless mode no_event), fetch-media
    copies src (the bytes 'the app sent') into out-dir; mode tamper flips a byte, strip_exif removes the EXIF."""
    p = tmp / "bc_console"
    p.write_text('''#!/usr/bin/env python3
import sys, json, hashlib, os, shutil
if len(sys.argv) == 1:
    sys.stderr.write("usage: bc-console <send-file|fetch-media|timeline>\\n"); sys.exit(2)
sys.stdin.read()
mode, src, name = %r, %r, %r
cmd = sys.argv[1]
if cmd == "timeline":
    ev = [{"event_id": "$old", "sender": "@bc_lin_app:s", "body": "older.pdf", "origin_server_ts": 1},
          {"event_id": "$peer", "sender": "@bc_lin_peer:s", "body": name, "origin_server_ts": 9}]
    if mode != "no_event" and os.path.exists(os.path.join(os.path.dirname(sys.argv[0]), "app-sent")):
        ev.append({"event_id": "$app", "sender": "@bc_lin_app:s", "body": name, "origin_server_ts": 5})
    print(json.dumps({"ok": True, "events": ev})); sys.exit(0)
if cmd == "fetch-media":
    assert sys.argv[5] == "$app", sys.argv
    data = open(src, "rb").read()
    if mode == "tamper": data = data[:-1] + bytes([data[-1] ^ 1])
    if mode == "strip_exif":
        i = data.find(b"Exif"); data = data[:i - 4] + data[i - 4 + 2 + int.from_bytes(data[i - 2:i], "big"):]
    out = os.path.join(sys.argv[6], name); open(out, "wb").write(data)
    print(json.dumps({"ok": True, "name": name, "path": out, "sha256": hashlib.sha256(data).hexdigest()})); sys.exit(0)
sys.exit(3)
''' % (mode, src, name))
    p.chmod(0o755)
    return str(p)


class FakeUI:
    """The app's screens in order: attach -> files -> browse -> dialog -> submit -> send.
    A verb out of order fails; send after a submit marks the file as sent for the fake peer."""
    ORDER = ["attach", "files", "browse", "submit", "send"]

    def __init__(self, dialog_after=0, fail_verb=None):
        self.calls, self.dialog_after, self.fail_verb, self.n = [], dialog_after, fail_verb, 0
        self.sent_marker = None

    def __call__(self, verb, *args):
        self.calls.append((verb,) + args)
        if verb == self.fail_verb:
            return False
        if verb == "dialog":
            self.n += 1
            return self.dialog_after is not None and self.n > self.dialog_after
        done = [c[0] for c in self.calls[:-1] if c[0] != "dialog"]
        if done != self.ORDER[:len(done)] or self.ORDER[len(done)] != verb:
            return False
        if verb == "send" and self.sent_marker:
            open(self.sent_marker, "w").close()
        return True


def ui_for(binp, **kw):
    ui = FakeUI(**kw)
    ui.sent_marker = os.path.join(os.path.dirname(binp), "app-sent")
    return ui


class Clock:
    def __init__(self):
        self.t = 0

    def __call__(self):
        return self.t

    def sleep(self, s):
        self.t += s


def run_app(tmp, kind, mode="ok", ui=None, run="5"):
    d = str(tmp / "o")
    fx = wl_media.app_fixture(kind, os.path.join(d, "app-send"), run)
    binp = fake_peer(tmp, mode, fx["path"], fx["name"])
    ui = ui or FakeUI()
    ui.sent_marker = os.path.join(os.path.dirname(binp), "app-sent")
    c = Clock()
    ok, text = wl_media.app_send_kind(kind, APP, "bc_lin_peer", PW, "!r:s", d, run, binp, ui,
                                      sleep=c.sleep, clock=c)
    return ok, text, ui, fx


@pytest.mark.parametrize("kind", wl_media.APP_KINDS)
def test_app_send_ok_every_kind(tmp_path, kind):
    ok, text, ui, fx = run_app(tmp_path, kind)
    assert ok, text
    assert [c[0] for c in ui.calls if c[0] != "dialog"] == ["attach", "files", "browse", "submit", "send"]
    assert ("submit", fx["path"]) in ui.calls
    assert fx["sha"][:12] in text and PW not in text


def test_app_send_nonlatin_name_and_image_has_make(tmp_path):
    ok, text, ui, fx = run_app(tmp_path, "nonlatin")
    assert ok and fx["name"] == "отчёт-тест.pdf"
    fx = wl_media.app_fixture("image", str(tmp_path / "i"), "5")
    assert fx["make"] == wl_media.MAKE and wl_media.exif_make(open(fx["path"], "rb").read()) == wl_media.MAKE


def test_app_send_dialog_opens_late_still_ok(tmp_path):
    ok, text, ui, _ = run_app(tmp_path, "file", ui=FakeUI(dialog_after=3))
    assert ok, text


@pytest.mark.parametrize("kind", wl_media.APP_KINDS)
def test_app_send_fail_dialog_never_appears(tmp_path, kind):
    ok, text, ui, _ = run_app(tmp_path, kind, ui=FakeUI(dialog_after=None))
    assert not ok and "file dialog never appeared" in text
    assert not any(c[0] == "submit" for c in ui.calls)


@pytest.mark.parametrize("kind", wl_media.APP_KINDS)
def test_app_send_fail_no_event_from_app(tmp_path, kind):
    ok, text, _, fx = run_app(tmp_path, kind, mode="no_event")
    assert not ok and "no event from the app" in text and fx["name"] in text


@pytest.mark.parametrize("kind", wl_media.APP_KINDS)
def test_app_send_fail_sha_mismatch_names_both(tmp_path, kind):
    ok, text, _, fx = run_app(tmp_path, kind, mode="tamper")
    assert not ok and "sha256 mismatch" in text and fx["sha"] in text


def test_app_send_fail_image_exif_lost(tmp_path):
    # bytes differ from the fixture too, so use a console that reports the stripped file's own sha: the
    # sha check must fire first, and with the sha check satisfied by a matching fixture the EXIF check fires
    d = str(tmp_path / "o")
    fx = wl_media.app_fixture("image", os.path.join(d, "app-send"), "5")
    plain = tmp_path / "plain.jpg"
    plain.write_bytes(open(wl_media.fixtures("image", str(tmp_path / "p"), "5")[0]["path"], "rb").read())
    binp = fake_peer(tmp_path, "ok", str(plain), fx["name"])
    c = Clock()
    ok, text = wl_media.app_send_kind("image", APP, "u", PW, "!r:s", d, "5", binp, ui_for(binp), sleep=c.sleep, clock=c)
    assert not ok and "sha256 mismatch" in text
    # same bytes as the fixture but the fixture itself claims EXIF: patch the expectation to isolate the EXIF check
    orig = wl_media.app_fixture
    try:
        def no_make_fixture(kind, dd, run):
            f = orig(kind, dd, run)
            open(f["path"], "wb").write(plain.read_bytes())
            f["sha"] = wl_media.sha256_of(f["path"])
            return f
        wl_media.app_fixture = no_make_fixture
        c = Clock()
        ok, text = wl_media.app_send_kind("image", APP, "u", PW, "!r:s", d, "5", binp, ui_for(binp), sleep=c.sleep, clock=c)
    finally:
        wl_media.app_fixture = orig
    assert not ok and "EXIF Make lost" in text


@pytest.mark.parametrize("verb", ["attach", "files", "browse", "submit", "send"])
def test_app_send_fail_ui_verbs(tmp_path, verb):
    ok, text, _, _ = run_app(tmp_path, "file", ui=FakeUI(fail_verb=verb))
    assert not ok and text


def test_app_send_fail_old_binary_and_no_ui(tmp_path, monkeypatch):
    binp, _ = fake(tmp_path, usage=False)
    ok, text = wl_media.app_send_kind("file", APP, "u", PW, "!r:s", str(tmp_path / "o"), "1", binp, FakeUI())
    assert not ok and text == wl_media.OLD_BINARY
    binp, _ = fake(tmp_path)
    monkeypatch.delenv("WL_MEDIA_UI_CMD", raising=False)
    ok, text = wl_media.app_send_kind("file", APP, "u", PW, "!r:s", str(tmp_path / "o"), "1", binp)
    assert not ok and "WL_MEDIA_UI_CMD" in text


def test_make_ui_runs_command_with_verb_and_reports_rc(tmp_path):
    ui_sh = tmp_path / "ui.sh"
    ui_sh.write_text('#!/bin/bash\necho "$@" >>%s/ui.log\n[ "$1" != dialog ]\n' % tmp_path)
    ui_sh.chmod(0o755)
    ui = wl_media.make_ui(str(ui_sh))
    assert ui("attach") is True and ui("submit", "/x/y z.pdf") is True and ui("dialog") is False
    assert (tmp_path / "ui.log").read_text().splitlines() == ["attach", "submit /x/y z.pdf", "dialog"]


def test_make_ui_keeps_the_last_output(tmp_path):
    ui_sh = tmp_path / "ui.sh"
    ui_sh.write_text('#!/bin/bash\necho "reason for $1"; echo "more" >&2; exit 2\n')
    ui_sh.chmod(0o755)
    ui = wl_media.make_ui(str(ui_sh))
    assert ui("dialog") is False
    assert ui.last_output.splitlines() == ["reason for dialog", "more"]


class DiagUI(FakeUI):
    """A dialog that never shows: says why (rc 2 reason) and writes a dump when asked."""
    def __init__(self, reason, dump):
        super().__init__(dialog_after=None)
        self.reason, self.dump, self.last_output = reason, dump, ""

    def __call__(self, verb, *args):
        r = super().__call__(verb, *args)
        if verb == "dialog":
            self.last_output = self.reason
        elif verb == "dialog-diag":
            self.last_output = "tree dump: %s (12 lines)" % self.dump
        return r


def test_app_send_dialog_miss_carries_reason_and_tree_dump(tmp_path):
    ui = DiagUI("accessibility tree unavailable (rc 2): UNAVAILABLE no accessibility application named /x/", "/ev/16-dialog-atspi.txt")
    ok, text, _, _ = run_app(tmp_path, "file", ui=ui)
    assert not ok and "file dialog never appeared" in text
    assert "last check: accessibility tree unavailable (rc 2): UNAVAILABLE no accessibility application named /x/" in text
    assert "tree dump: /ev/16-dialog-atspi.txt" in text
    assert [c[0] for c in ui.calls].count("dialog-diag") == 1 and ui.calls[-1][0] == "dialog-diag"


def test_app_send_cli_row(tmp_path):
    d = str(tmp_path / "o")
    fx = wl_media.app_fixture("file", os.path.join(d, "app-send"), "3")
    binp = fake_peer(tmp_path, "ok", fx["path"], fx["name"])
    ui_sh = tmp_path / "ui.sh"
    marker = os.path.join(os.path.dirname(binp), "app-sent")
    ui_sh.write_text("#!/bin/bash\n[ \"$1\" = send ] && touch %s\nexit 0\n" % marker); ui_sh.chmod(0o755)
    env = dict(os.environ, WL_CONSOLE_BIN=binp, WL_MEDIA_UI_CMD=str(ui_sh))
    r = subprocess.run([sys.executable, os.path.join(HERE, "wl_media.py"), "app-send", "file", APP, "bc_lin_peer",
                        "!r:s", d, "3"], input=PW + "\n", capture_output=True, text=True, env=env)
    assert r.returncode == 0 and r.stdout.startswith("OK wl-doc-3.pdf") and PW not in r.stdout + r.stderr
