# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Behaviour tests of wl_media.py with a fake bc_console (a script printing canned JSON)."""
import hashlib
import json
import re
import os
import subprocess
import sys
import zipfile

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


def fake_peer(tmp, mode="ok", src=None, name=None, fetch_usage=True, more=()):
    """Fake console for app-send: timeline lists the app's event (unless mode no_event), fetch-media
    copies src (the bytes 'the app sent') into out-dir; mode tamper flips a byte, strip_exif removes the EXIF."""
    p = tmp / "bc_console"
    p.write_text('''#!/usr/bin/env python3
import sys, json, hashlib, os, shutil
if len(sys.argv) == 1:
    sys.stderr.write("usage: bc-console <send-file|fetch-media|timeline>\\n"); sys.exit(2)
sys.stdin.read()
mode, src, name, more = %r, %r, %r, %r
items = [("$app", src, name)] + [("$app%%d" %% (i + 1), s_, n_) for i, (s_, n_) in enumerate(more)]
cmd = sys.argv[1]
if cmd == "timeline":
    ev = [{"event_id": "$old", "sender": "@bc_lin_app:s", "body": "older.pdf", "origin_server_ts": 1},
          {"event_id": "$peer", "sender": "@bc_lin_peer:s", "body": name, "origin_server_ts": 9}]
    if mode != "no_event" and os.path.exists(os.path.join(os.path.dirname(sys.argv[0]), "app-sent")):
        for k, (eid, _, n_) in enumerate(items):
            if mode == "missing_last" and k == len(items) - 1 and k > 0: continue
            ev.append({"event_id": eid, "sender": "@bc_lin_app:s", "body": n_, "origin_server_ts": 5 + k})
    print(json.dumps({"ok": True, "events": ev})); sys.exit(0)
if cmd == "fetch-media":
    row = [it for it in items if it[0] == sys.argv[5]]
    assert row, sys.argv
    src, name = row[0][1], row[0][2]
    data = open(src, "rb").read()
    if mode == "tamper": data = data[:-1] + bytes([data[-1] ^ 1])
    if mode == "strip_exif":
        i = data.find(b"Exif"); data = data[:i - 4] + data[i - 4 + 2 + int.from_bytes(data[i - 2:i], "big"):]
    out = os.path.join(sys.argv[6], name); open(out, "wb").write(data)
    print(json.dumps({"ok": True, "name": name, **({} if mode == "nopath" else {"path": out}), "sha256": hashlib.sha256(data).hexdigest()})); sys.exit(0)
sys.exit(3)
''' % (mode, src, name, list(more)))
    p.chmod(0o755)
    return str(p)


FILE_ORDER = ["attach", "files", "browse", "submit", "send"]
ORDERS = {
    "images_multi": ["attach", "files", "browse", "submit-multi", "send"],
    "sticker": ["sticker-menu", "sticker-import", "submit", "sticker-name-ok", "sticker-skip", "sticker-tile", "sticker-send"],
    "voice": ["voice-source", "voice-start", "voice-stop"],
    "video_note": ["attach", "video-note-absent", "close-sheet"],
}
IGNORED = ("dialog", "dialog-diag", "sticker-replace")
LAST = {"sticker": "sticker-send", "voice": "voice-stop"}  # the verb after which the app's event exists


def order_for(kind):
    return ORDERS.get(kind, FILE_ORDER)


class FakeUI:
    """The app's screens in order: attach -> files -> browse -> dialog -> submit -> send.
    A verb out of order fails; send after a submit marks the file as sent for the fake peer."""
    def __init__(self, dialog_after=0, fail_verb=None, kind="file"):
        self.calls, self.dialog_after, self.fail_verb, self.n = [], dialog_after, fail_verb, 0
        self.sent_marker = None
        self.ORDER = order_for(kind)
        self.last = LAST.get(kind, "send")

    def __call__(self, verb, *args):
        self.calls.append((verb,) + args)
        if verb == self.fail_verb:
            return False
        if verb == "dialog":
            self.n += 1
            return self.dialog_after is not None and self.n > self.dialog_after
        done = [c[0] for c in self.calls[:-1] if c[0] not in IGNORED]
        if done != self.ORDER[:len(done)] or len(done) >= len(self.ORDER) or self.ORDER[len(done)] != verb:
            return False
        if verb == self.last and self.sent_marker:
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
    fxs = wl_media.app_fixtures(kind, os.path.join(d, "app-send"), run)
    fx = fxs[0]
    binp = fake_peer(tmp, mode, fx["path"], fx["name"], more=[(f["path"], f["name"]) for f in fxs[1:]])
    ui = ui or FakeUI(kind=kind)
    ui.sent_marker = os.path.join(os.path.dirname(binp), "app-sent")
    c = Clock()
    ok, text = wl_media.app_send_kind(kind, APP, "bc_lin_peer", PW, "!r:s", d, run, binp, ui,
                                      sleep=c.sleep, clock=c)
    return ok, text, ui, fx


@pytest.mark.parametrize("kind", wl_media.FILE_KINDS)
def test_app_send_ok_every_kind(tmp_path, kind):
    ok, text, ui, fx = run_app(tmp_path, kind)
    assert ok, text
    assert [c[0] for c in ui.calls if c[0] != "dialog"] == order_for(kind)
    if kind == "images_multi":
        assert ("submit-multi", os.path.dirname(fx["path"]), "3", fx["name"]) in ui.calls
        assert text.count(" && ") == 2 and text.count("sha256") == 3
    else:
        assert ("submit", fx["path"], fx["name"]) in ui.calls
    assert fx["sha"][:12] in text and PW not in text


def test_images_multi_fixture_is_three_distinct_images_in_a_folder_of_their_own(tmp_path):
    fxs = wl_media.app_fixtures("images_multi", str(tmp_path), "5")
    assert len(fxs) == 3 and len({f["sha"] for f in fxs}) == 3
    assert {os.path.dirname(f["path"]) for f in fxs} == {str(tmp_path / "multi")}
    assert sorted(os.listdir(tmp_path / "multi")) == sorted(f["name"] for f in fxs)


def test_images_multi_fails_when_the_peer_lacks_one_image(tmp_path):
    ok, text, _, fxs = run_app(tmp_path, "images_multi", mode="missing_last")
    assert not ok and "no event from the app named" in text


def test_images_multi_fails_when_selection_fails(tmp_path):
    ok, text, ui, _ = run_app(tmp_path, "images_multi", ui=FakeUI(kind="images_multi", fail_verb="submit-multi"))
    assert not ok and "selecting all 3 files" in text and not any(c[0] == "send" for c in ui.calls)


def test_archive_fixture_is_a_zip_and_is_sent_by_the_file_route(tmp_path):
    fx = wl_media.app_fixture("archive", str(tmp_path), "5")
    assert fx["name"] == "wl-arch-5.zip" and zipfile.is_zipfile(fx["path"])


def test_app_send_nonlatin_name_and_image_has_make(tmp_path):
    ok, text, ui, fx = run_app(tmp_path, "nonlatin")
    assert ok and fx["name"] == "отчёт-тест.pdf"
    # the EXIF Make belongs to image_exif; the plain image carries none (the two kinds are told apart by it)
    fx = wl_media.app_fixture("image_exif", str(tmp_path / "i"), "5")
    assert fx["make"] == wl_media.MAKE and wl_media.exif_make(open(fx["path"], "rb").read()) == wl_media.MAKE
    fx = wl_media.app_fixture("image", str(tmp_path / "j"), "5")
    assert fx["make"] is None and wl_media.exif_make(open(fx["path"], "rb").read()) is None


def test_app_send_dialog_opens_late_still_ok(tmp_path):
    ok, text, ui, _ = run_app(tmp_path, "file", ui=FakeUI(dialog_after=3))
    assert ok, text


@pytest.mark.parametrize("kind", wl_media.FILE_KINDS)
def test_app_send_fail_dialog_never_appears(tmp_path, kind):
    ok, text, ui, _ = run_app(tmp_path, kind, ui=FakeUI(dialog_after=None, kind=kind))
    assert not ok and "file dialog never appeared" in text
    assert not any(c[0] == "submit" for c in ui.calls)


@pytest.mark.parametrize("kind", wl_media.FILE_KINDS)
def test_app_send_fail_no_event_from_app(tmp_path, kind):
    ok, text, _, fx = run_app(tmp_path, kind, mode="no_event")
    assert not ok and "no event from the app" in text and fx["name"] in text


@pytest.mark.parametrize("kind", wl_media.FILE_KINDS)
def test_app_send_fail_sha_mismatch_names_both(tmp_path, kind):
    ok, text, _, fx = run_app(tmp_path, kind, mode="tamper")
    assert not ok and "sha256 mismatch" in text and fx["sha"] in text


def test_app_send_exif_check_reads_the_file_when_fetch_json_has_no_path(tmp_path):
    ok, text, _, fx = run_app(tmp_path, "image_exif", mode="nopath")
    assert ok, text
    assert os.path.exists(os.path.join(str(tmp_path / "o"), "fetched", fx["name"]))


def test_app_send_exif_check_uses_the_reported_path(tmp_path):
    ok, text, _, _ = run_app(tmp_path, "image_exif", mode="ok")
    assert ok, text


def test_app_send_exif_unreadable_names_the_path_tried(tmp_path):
    d = str(tmp_path / "o")
    fx = wl_media.app_fixture("image_exif", os.path.join(d, "app-send"), "5")
    binp = fake_peer(tmp_path, "nopath", fx["path"], fx["name"])
    ui = FakeUI(kind="image_exif")
    ui.sent_marker = os.path.join(os.path.dirname(binp), "app-sent")
    orig = wl_media._fetched_path
    try:
        wl_media._fetched_path = lambda js, outdir: os.path.join(outdir, "nonexistent.jpg")
        c = Clock()
        ok, text = wl_media.app_send_kind("image_exif", APP, "u", PW, "!r:s", d, "5", binp, ui, sleep=c.sleep, clock=c)
    finally:
        wl_media._fetched_path = orig
    assert not ok and "could not be read" in text and "nonexistent.jpg" in text


def test_app_send_fail_image_exif_lost(tmp_path):
    # bytes differ from the fixture too, so use a console that reports the stripped file's own sha: the
    # sha check must fire first, and with the sha check satisfied by a matching fixture the EXIF check fires
    d = str(tmp_path / "o")
    fx = wl_media.app_fixture("image_exif", os.path.join(d, "app-send"), "5")
    plain = tmp_path / "plain.jpg"
    plain.write_bytes(open(wl_media.fixtures("image", str(tmp_path / "p"), "5")[0]["path"], "rb").read())
    binp = fake_peer(tmp_path, "ok", str(plain), fx["name"])
    c = Clock()
    ok, text = wl_media.app_send_kind("image_exif", APP, "u", PW, "!r:s", d, "5", binp, ui_for(binp), sleep=c.sleep, clock=c)
    assert not ok and "sha256 mismatch" in text
    # same bytes as the fixture but the fixture itself claims EXIF: patch the expectation to isolate the EXIF check
    orig = wl_media.app_fixtures
    try:
        def no_make_fixture(kind, dd, run):
            f = orig(kind, dd, run)
            open(f[0]["path"], "wb").write(plain.read_bytes())
            f[0]["sha"] = wl_media.sha256_of(f[0]["path"])
            return f
        wl_media.app_fixtures = no_make_fixture
        c = Clock()
        ok, text = wl_media.app_send_kind("image_exif", APP, "u", PW, "!r:s", d, "5", binp, ui_for(binp), sleep=c.sleep, clock=c)
    finally:
        wl_media.app_fixtures = orig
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


# ---- app-send of sticker / voice / video_note: the peer checks msgtype, content and (sticker) the sha ----
def _wav(path, seconds=1):
    import wave
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(8000)
        w.writeframes(b"\x01\x02" * 8000 * seconds)


def fake_media_peer(tmp, mode, kind, src):
    """Fake console for the media kinds: timeline shows an app event once the UI's last verb ran (marker
    app-sent) and fetch-media answers as the real console does (msgtype, voice, size, sha256, path)."""
    p = tmp / "bc_console"
    p.write_text('''#!/usr/bin/env python3
import sys, json, hashlib, os
if len(sys.argv) == 1:
    sys.stderr.write("usage: bc-console <send-file|fetch-media|timeline>\\n"); sys.exit(2)
sys.stdin.read()
mode, kind, src = %r, %r, %r
here = os.path.dirname(sys.argv[0])
cmd = sys.argv[1]
if cmd == "timeline":
    ev = [{"event_id": "$peer", "sender": "@bc_lin_peer:s", "body": "peer text", "origin_server_ts": 9}]
    if mode != "no_event" and os.path.exists(os.path.join(here, "app-sent")):
        ev.append({"event_id": "$m1", "sender": "@bc_lin_app:s", "body": "x", "origin_server_ts": 5})
    print(json.dumps({"ok": True, "events": ev})); sys.exit(0)
if cmd == "fetch-media":
    if sys.argv[5] != "$m1":
        print(json.dumps({"ok": False, "error": "not_media"})); sys.exit(1)
    data = open(src, "rb").read()
    if mode == "tamper": data = data + b"\\0"
    if mode == "empty": data = b""
    if mode == "undecodable": data = data[:40]
    if mode == "bad_mime": data = b"just text, no media at all\\n"
    out = os.path.join(sys.argv[6], "got"); open(out, "wb").write(data)
    mt = {"voice": "m.audio", "sticker": "m.sticker"}[kind]
    if mode == "wrong_type": mt = "m.file"
    print(json.dumps({"ok": True, "msgtype": mt, "name": "got", "size": len(data), "path": out,
                      "sha256": hashlib.sha256(data).hexdigest(), "voice": kind == "voice" and mode != "no_voice_flag",
                      "video_note": False, "has_thumbnail": False})); sys.exit(0)
sys.exit(3)
''' % (mode, kind, src))
    p.chmod(0o755)
    return str(p)


def run_media(tmp, kind, mode="ok", ui=None, run="5"):
    d = str(tmp / "o")
    if kind == "sticker":
        src = wl_media.sticker_fixture(os.path.join(d, "app-send"), run)["path"]
    else:
        src = str(tmp / "rec.wav")
        _wav(src)
    binp = fake_media_peer(tmp, mode, kind, src)
    ui = ui or FakeUI(kind=kind)
    ui.sent_marker = os.path.join(os.path.dirname(binp), "app-sent")
    c = Clock()
    ok, text = wl_media.app_send_kind(kind, APP, "bc_lin_peer", PW, "!r:s", d, run, binp, ui, sleep=c.sleep, clock=c)
    return ok, text, ui


@pytest.mark.parametrize("kind", ["sticker", "voice"])
def test_media_kind_ok_runs_every_verb_in_order(tmp_path, kind):
    ok, text, ui = run_media(tmp_path, kind)
    assert ok, text
    assert [c[0] for c in ui.calls if c[0] not in IGNORED] == order_for(kind)
    assert "m.sticker" in text if kind == "sticker" else "m.audio" in text
    assert PW not in text


def test_sticker_ok_submits_the_fixture_path_and_waits_for_the_named_tile(tmp_path):
    ok, text, ui = run_media(tmp_path, "sticker")
    picked = [c[1] for c in ui.calls if c[0] == "submit"][0]
    assert ok and ("sticker-tile", os.path.basename(picked)) in ui.calls
    assert ("sticker-send", os.path.basename(picked)) in ui.calls, "the tile is tapped: importing alone sends nothing"
    assert wl_media.sha256_of(picked)[:12] in text


def test_sticker_replace_is_pressed_when_skip_is_not_there_yet(tmp_path):
    class DupUI(FakeUI):
        def __init__(self):
            super().__init__(kind="sticker")
            self.skips = 0

        def __call__(self, verb, *args):
            if verb == "sticker-skip":
                self.skips += 1
                if self.skips == 1:
                    self.calls.append((verb,))
                    self.calls.pop()
                    return False
            if verb == "sticker-replace":
                self.calls.append((verb,))
                return True
            return super().__call__(verb, *args)
    ui = DupUI()
    ok, text, ui = run_media(tmp_path, "sticker", ui=ui)
    assert ok, text
    assert ("sticker-replace",) in ui.calls and ui.skips == 2


@pytest.mark.parametrize("verb", ["sticker-menu", "sticker-import", "submit", "sticker-name-ok", "sticker-skip", "sticker-tile",
                                  "sticker-send"])
def test_sticker_control_not_found_names_it(tmp_path, verb):
    ok, text, ui = run_media(tmp_path, "sticker", ui=FakeUI(kind="sticker", fail_verb=verb))
    assert not ok and text
    later = ORDERS["sticker"][ORDERS["sticker"].index(verb) + 1:]
    assert not any(c[0] in later for c in ui.calls), "nothing after the missing control is tried"
    want = {"sticker-menu": "sticker control not found", "sticker-import": "sticker sheet did not open",
            "submit": "typing the path", "sticker-name-ok": "pack name dialog has no Ok",
            "sticker-skip": "background-removal dialog has no Skip", "sticker-tile": "imported sticker tile not found",
            "sticker-send": "could not be tapped to send it"}[verb]
    assert want in text


@pytest.mark.parametrize("verb", ["voice-source", "voice-start", "voice-stop"])
def test_voice_control_not_found_names_it(tmp_path, verb):
    ok, text, ui = run_media(tmp_path, "voice", ui=FakeUI(kind="voice", fail_verb=verb))
    want = {"voice-source": "no audio source", "voice-start": "recording did not start",
            "voice-stop": "Stop recording button could not be pressed"}[verb]
    assert not ok and want in text


def test_voice_without_source_carries_the_reason_of_the_ui(tmp_path):
    class Why(FakeUI):
        last_output = ""

        def __call__(self, verb, *args):
            r = super().__call__(verb, *args)
            if verb == "voice-source" and not r:
                self.last_output = "the app session has no PulseAudio source"
            return r
    ok, text, _ = run_media(tmp_path, "voice", ui=Why(kind="voice", fail_verb="voice-source"))
    assert not ok and "PulseAudio source (pactl" not in text and "the app session has no PulseAudio source" in text


@pytest.mark.parametrize("kind", ["sticker", "voice"])
def test_media_kind_no_peer_event(tmp_path, kind):
    ok, text, _ = run_media(tmp_path, kind, mode="no_event")
    assert not ok and "peer saw no" in text and "within" in text


@pytest.mark.parametrize("kind", ["sticker", "voice"])
def test_media_kind_wrong_type_is_no_event_of_that_kind(tmp_path, kind):
    ok, text, _ = run_media(tmp_path, kind, mode="wrong_type")
    assert not ok and "peer saw no" in text


def test_voice_without_voice_flag_is_not_a_voice_message(tmp_path):
    ok, text, _ = run_media(tmp_path, "voice", mode="no_voice_flag")
    assert not ok and "peer saw no voice message" in text


def test_voice_empty_and_wrong_mime_fail(tmp_path):
    ok, text, _ = run_media(tmp_path, "voice", mode="empty")
    assert not ok and "empty" in text
    ok, text, _ = run_media(tmp_path / "x" if (tmp_path / "x").mkdir() is None else tmp_path, "voice", mode="bad_mime")
    assert not ok and "mime of the downloaded voice" in text


def test_sticker_sha_mismatch_names_both(tmp_path):
    ok, text, ui = run_media(tmp_path, "sticker", mode="tamper")
    picked = [c[1] for c in ui.calls if c[0] == "submit"][0]
    assert not ok and "sticker sha256 mismatch" in text and wl_media.sha256_of(picked) in text


def test_sticker_that_does_not_decode_fails(tmp_path):
    ok, text, _ = run_media(tmp_path, "sticker", mode="undecodable")
    assert not ok and "does not decode" in text


def test_sticker_wrong_mime_fails(tmp_path):
    ok, text, _ = run_media(tmp_path, "sticker", mode="bad_mime")
    assert not ok and "mime of the downloaded sticker" in text


def test_video_note_sends_nothing_and_proves_the_tile_is_absent(tmp_path):
    ok, text, ui = run_media(tmp_path, "voice")  # any peer: video_note must not touch it
    binp = str(tmp_path / "no-console-needed")
    open(binp, "w").write("#!/bin/sh\nexit 9\n")
    os.chmod(binp, 0o755)
    ui = FakeUI(kind="video_note")
    ok, text = wl_media.app_send_kind("video_note", APP, "u", PW, "!r:s", str(tmp_path / "v"), "1", binp, ui)
    assert ok and "no Video message tile on Linux, by design" in text and "video_note.dart:29" in text
    assert [c[0] for c in ui.calls] == ["attach", "video-note-absent", "close-sheet"]


def test_video_note_fails_when_a_tile_is_offered_and_still_closes_the_sheet(tmp_path):
    ui = FakeUI(kind="video_note", fail_verb="video-note-absent")
    ok, text = wl_media.app_send_kind("video_note", APP, "u", PW, "!r:s", str(tmp_path / "v"), "1", "/bin/true", ui)
    assert not ok and "a send step is needed" in text and ui.calls[-1][0] == "close-sheet"


def test_video_note_fails_when_the_attach_button_is_not_found(tmp_path):
    ui = FakeUI(kind="video_note", fail_verb="attach")
    ok, text = wl_media.app_send_kind("video_note", APP, "u", PW, "!r:s", str(tmp_path / "v"), "1", "/bin/true", ui)
    assert not ok and "attach button" in text and not any(c[0] == "close-sheet" for c in ui.calls)


# ---- offline send and cancelled upload ----
def fake_room_peer(tmp, events_mode="all", sha_bad=False):
    """Fake console for the offline / cancel steps. A file `present` next to it lists what the room holds, one
    'body|eventid' per line (written by the test); fetch-media answers with the sha256 of the offline fixture
    (or a wrong one)."""
    p = tmp / "bc_console"
    present = tmp / "present"
    present.write_text("")
    p.write_text('''#!/usr/bin/env python3
import sys, json, os
sys.stdin.read()
here = os.path.dirname(sys.argv[0])
cmd = sys.argv[1]
if cmd == "timeline":
    ev = []
    for i, l in enumerate(open(os.path.join(here, "present")).read().splitlines()):
        body, eid = l.split("|")
        ev.append({"event_id": eid, "sender": "@bc_lin_app:s", "body": body, "origin_server_ts": i + 1})
    print(json.dumps({"ok": True, "events": ev})); sys.exit(0)
if cmd == "fetch-media":
    print(json.dumps({"ok": True, "name": "x", "path": "x", "sha256": %r})); sys.exit(0)
sys.exit(3)
''' % ("0" * 64 if sha_bad else wl_media.offline_fixture(str(tmp / "o" / "app-send"), "7")["sha"]))
    p.chmod(0o755)
    return str(p), present


class StageUI:
    """verbs of the offline / cancel stages; `missing` makes one verb fail, `ok_after` makes a verb fail n times,
    `unread` keeps the tree unread (rc 2), `unread_once` reads it unread once and then normally."""
    def __init__(self, missing=(), flaky=None, unread=(), unread_once=()):
        self.calls, self.missing, self.flaky = [], set(missing), dict(flaky or {})
        self.unread, self.unread_once = set(unread), set(unread_once)
        self.last_output, self.last_rc = "", None

    def __call__(self, verb, *args):
        self.calls.append(verb)
        if verb in self.unread_once:
            self.unread_once.discard(verb)
            self.last_output, self.last_rc = "stub: %s" % verb, 2
            return False
        self.last_output = "stub: %s" % verb if verb in self.missing | self.unread else ""
        self.last_rc = 2 if verb in self.unread else 1 if verb in self.missing else 0
        return self.last_rc == 0


def stage(fn, tmp, ui, **kw):
    c = Clock()
    return fn(str(tmp / "o"), "7", ui=ui, sleep=c.sleep, clock=c, **kw)


def test_offline_stage_pass_order(tmp_path):
    ui = StageUI()
    ok, text = stage(wl_media.offline_stage, tmp_path, ui)
    assert ok, text
    assert [v for v in ui.calls if v != "dialog"] == [
        "attach", "files", "browse", "submit", "send", "bubble", "has-cancel-control", "not-failed"]


@pytest.mark.parametrize("verb,phrase", [
    ("attach", "attach button"), ("files", "Files entry"), ("browse", "Browse files"),
    ("submit", "typing the path"), ("send", "could not be sent"),
    ("bubble", "not shown while offline"), ("has-cancel-control", "no cancel-upload control"),
    ("not-failed", "not-sent state")])
def test_offline_stage_control_not_found_fails(tmp_path, verb, phrase):
    ok, text = stage(wl_media.offline_stage, tmp_path, StageUI(missing=[verb]))
    assert not ok and phrase in text, text


def test_offline_stage_notsent_check_survives_one_unread_tree(tmp_path):
    ui = StageUI(unread_once=["not-failed"])
    ok, text = stage(wl_media.offline_stage, tmp_path, ui)
    assert ok, text
    assert ui.calls.count("not-failed") == 2


def test_offline_stage_notsent_found_answers_at_once(tmp_path):
    ui = StageUI(missing=["not-failed"])
    ok, text = stage(wl_media.offline_stage, tmp_path, ui)
    assert not ok and "not-sent state" in text, text
    assert ui.calls.count("not-failed") == 1


def test_offline_verify_pass(tmp_path):
    binp, present = fake_room_peer(tmp_path)
    present.write_text("wl-queued-text-7|$t\nwl-off-7.pdf|$f\n")
    c = Clock()
    ok, text = wl_media.offline_verify(APP, "bc_lin_peer", PW, "!r:s", str(tmp_path / "o"), "7", binp, sleep=c.sleep, clock=c)
    assert ok, text
    assert "wl-queued-text-7" in text and "wl-off-7.pdf" in text and PW not in text


@pytest.mark.parametrize("held,lost", [
    ("", "text wl-queued-text-7 and file wl-off-7.pdf"),
    ("wl-queued-text-7|$t\n", "file wl-off-7.pdf"),
    ("wl-off-7.pdf|$f\n", "text wl-queued-text-7")])
def test_offline_verify_message_never_leaves_fails(tmp_path, held, lost):
    binp, present = fake_room_peer(tmp_path)
    present.write_text(held)
    c = Clock()
    ok, text = wl_media.offline_verify(APP, "bc_lin_peer", PW, "!r:s", str(tmp_path / "o"), "7", binp, sleep=c.sleep, clock=c, wait_s=60)
    assert not ok and "never left" in text and lost in text, text
    assert c.t >= 60


def test_offline_verify_sha_mismatch_fails(tmp_path):
    binp, present = fake_room_peer(tmp_path, sha_bad=True)
    present.write_text("wl-queued-text-7|$t\nwl-off-7.pdf|$f\n")
    c = Clock()
    ok, text = wl_media.offline_verify(APP, "bc_lin_peer", PW, "!r:s", str(tmp_path / "o"), "7", binp, sleep=c.sleep, clock=c)
    assert not ok and "sha256 mismatch" in text


def test_cancel_stage_pass_order(tmp_path):
    ui = StageUI()
    ok, text = stage(wl_media.cancel_stage, tmp_path, ui)
    assert ok, text
    assert [v for v in ui.calls if v != "dialog"] == [
        "attach", "files", "browse", "submit", "send", "has-cancel-control", "cancel-control", "bubble-gone"]
    big = os.path.getsize(os.path.join(str(tmp_path / "o"), "app-send", "wl-cancel-7.bin"))
    assert big >= 1024 * 1024


@pytest.mark.parametrize("verb,phrase", [
    ("has-cancel-control", "never shown"), ("cancel-control", "could not be pressed"),
    ("bubble-gone", "still on the screen"), ("send", "could not be sent")])
def test_cancel_stage_control_not_found_fails(tmp_path, verb, phrase):
    ok, text = stage(wl_media.cancel_stage, tmp_path, StageUI(missing=[verb]))
    assert not ok and phrase in text, text


def test_cancel_verify_nothing_arrives_passes_after_the_whole_window(tmp_path):
    binp, present = fake_room_peer(tmp_path)
    present.write_text("something-else.pdf|$x\n")
    c = Clock()
    ok, text = wl_media.cancel_verify(APP, "bc_lin_peer", PW, "!r:s", str(tmp_path / "o"), "7", binp, sleep=c.sleep, clock=c)
    assert ok, text
    assert c.t >= wl_media.CANCEL_WAIT_S


def test_cancel_verify_cancelled_file_arrives_fails(tmp_path):
    binp, present = fake_room_peer(tmp_path)
    present.write_text("wl-cancel-7.bin|$c\n")
    c = Clock()
    ok, text = wl_media.cancel_verify(APP, "bc_lin_peer", PW, "!r:s", str(tmp_path / "o"), "7", binp, sleep=c.sleep, clock=c)
    assert not ok and "cancelled upload reached the room" in text


def test_cancel_verify_arrives_late_still_fails(tmp_path):
    binp, present = fake_room_peer(tmp_path)
    c = Clock()
    orig = c.sleep

    def sleep(s):
        orig(s)
        if c.t >= 15:
            present.write_text("wl-cancel-7.bin|$c\n")
    ok, text = wl_media.cancel_verify(APP, "bc_lin_peer", PW, "!r:s", str(tmp_path / "o"), "7", binp, sleep=sleep, clock=c)
    assert not ok and "reached the room" in text


def test_cli_offline_verify_ok_line(tmp_path, monkeypatch, capsys):
    binp, present = fake_room_peer(tmp_path)
    present.write_text("wl-queued-text-7|$t\nwl-off-7.pdf|$f\n")
    monkeypatch.setenv("WL_CONSOLE_BIN", binp)
    monkeypatch.setattr(sys, "stdin", __import__("io").StringIO(PW))
    rc = wl_media.main(["x", "offline-verify", APP, "bc_lin_peer", "!r:s", str(tmp_path / "o"), "7"])
    out = capsys.readouterr().out
    assert rc == 0 and out.startswith("OK ") and PW not in out


# ---- one large file from the app (step media_send_large) ----
@pytest.fixture
def small_large(monkeypatch):
    """The real size is 100 MiB + 1; the tests use a few KiB and chunks smaller than the file."""
    monkeypatch.setattr(wl_media, "LARGE_SIZE", 5000)
    monkeypatch.setattr(wl_media, "LARGE_CHUNK", 1000)


def run_large(tmp, mode="ok", ui=None, limit=None, wait_s=30, run="5"):
    d = str(tmp / "o")
    path = os.path.join(d, "app-send", "wl-large-%s.bin" % run)
    binp = fake_peer(tmp, mode, path, "wl-large-%s.bin" % run)
    ui = ui or FakeUI(kind="file")
    ui.sent_marker = os.path.join(os.path.dirname(binp), "app-sent")
    c = Clock()
    ok, text = wl_media.large_send(APP, "bc_lin_peer", PW, "!r:s", d, run, binp, ui, limit=limit,
                                   sleep=c.sleep, clock=c, wait_s=wait_s)
    return ok, text, ui, d, c


def leftovers(d):
    return [os.path.join(r, f) for r, _, fs in os.walk(d) for f in fs if f.startswith("wl-large-")]


def test_large_defaults_to_android_size_and_wait():
    assert wl_media.LARGE_SIZE == 100 * 1024 * 1024 + 1  # the Android LARGE_SIZE
    assert wl_media.LARGE_WAIT_S == 300  # the Android LARGE_WAIT_S: 3 s per MiB of the biggest file
    assert wl_media.large_size(None) == wl_media.LARGE_SIZE
    assert wl_media.large_size("") == wl_media.LARGE_SIZE
    assert wl_media.large_size("garbage") == wl_media.LARGE_SIZE


def test_large_fixture_is_deterministic_exact_size_and_not_constant(tmp_path):
    a = wl_media.large_fixture(str(tmp_path / "a"), "1", 3_500_001)
    b = wl_media.large_fixture(str(tmp_path / "b"), "1", 3_500_001)
    assert os.path.getsize(a["path"]) == 3_500_001 and a["sha"] == b["sha"] == wl_media.sha256_of(a["path"])
    raw = open(a["path"], "rb").read()
    assert raw[:1 << 20] != raw[1 << 20:2 << 20]  # chunks differ
    assert a["name"] == "wl-large-1.bin"


def test_large_pass(tmp_path, small_large):
    ok, text, ui, d, _ = run_large(tmp_path)
    assert ok, text
    assert [c[0] for c in ui.calls if c[0] != "dialog"] == FILE_ORDER  # the same chooser path as `file`
    assert ("submit", os.path.join(d, "app-send", "wl-large-5.bin"), "wl-large-5.bin") in ui.calls
    assert "wl-large-5.bin 5000 bytes sha256 " in text and PW not in text
    assert leftovers(d) == []  # fixture and the peer's fetched copy are gone after a pass too


def test_large_bubble_never_appears_fails_after_the_wait_and_removes_fixture(tmp_path, small_large):
    ok, text, _, d, c = run_large(tmp_path, mode="no_event", wait_s=45)
    assert not ok and "no event from the app named wl-large-5.bin in the room within 45s" in text
    assert c.t >= 45
    assert leftovers(d) == []


def test_large_sha_mismatch_fails_and_removes_fixture(tmp_path, small_large):
    ok, text, _, d, _ = run_large(tmp_path, mode="tamper")
    assert not ok and "sha256 mismatch" in text
    assert leftovers(d) == []


@pytest.mark.parametrize("limit,want", [("2000", 2000), (2000, 2000), ("999999999", 5000), ("", 5000), (None, 5000), ("0", 5000)])
def test_large_size_is_clamped_to_the_server_limit(tmp_path, small_large, limit, want):
    assert wl_media.large_size(limit) == want
    ok, text, _, d, _ = run_large(tmp_path, limit=limit if limit is not None else "")
    assert ok, text
    assert "wl-large-5.bin %d bytes" % want in text


def test_large_limit_below_android_size_is_used_from_the_env(tmp_path, small_large, monkeypatch):
    monkeypatch.setenv("WL_UPLOAD_LIMIT", "1234")
    d = str(tmp_path / "o")
    binp = fake_peer(tmp_path, "ok", os.path.join(d, "app-send", "wl-large-5.bin"), "wl-large-5.bin")
    ui = FakeUI(kind="file")
    ui.sent_marker = os.path.join(os.path.dirname(binp), "app-sent")
    c = Clock()
    ok, text = wl_media.large_send(APP, "bc_lin_peer", PW, "!r:s", d, "5", binp, ui, sleep=c.sleep, clock=c)
    assert ok and "1234 bytes" in text


@pytest.mark.parametrize("verb", ["attach", "submit", "send"])
def test_large_ui_failure_fails_and_removes_fixture(tmp_path, small_large, verb):
    ok, text, _, d, _ = run_large(tmp_path, ui=FakeUI(kind="file", fail_verb=verb))
    assert not ok
    assert leftovers(d) == []


def test_large_fetch_timeout_is_the_large_wait(tmp_path, small_large, monkeypatch):
    seen = []
    orig = wl_media.console

    def spy(binpath, args, pw, d, timeout=180):
        seen.append((args[0], timeout))
        return orig(binpath, args, pw, d, timeout=timeout)
    monkeypatch.setattr(wl_media, "console", spy)
    ok, text, _, _, _ = run_large(tmp_path, wait_s=77)
    assert ok, text
    assert ("fetch-media", 77) in seen and all(t == 180 for a, t in seen if a == "timeline")


def test_cli_large_send_row_and_env(tmp_path, small_large, monkeypatch, capsys):
    d = str(tmp_path / "o")
    binp = fake_peer(tmp_path, "ok", os.path.join(d, "app-send", "wl-large-9.bin"), "wl-large-9.bin")
    monkeypatch.setenv("WL_CONSOLE_BIN", binp)
    monkeypatch.setenv("WL_MEDIA_UI_CMD", "x")
    monkeypatch.setenv("WL_UPLOAD_LIMIT", "700")
    ui = FakeUI(kind="file")
    ui.sent_marker = os.path.join(os.path.dirname(binp), "app-sent")
    monkeypatch.setattr(wl_media, "make_ui", lambda cmd: ui)
    monkeypatch.setattr(wl_media.time, "sleep", lambda s: None)
    monkeypatch.setattr(sys, "stdin", __import__("io").StringIO(PW))
    rc = wl_media.main(["x", "large-send", APP, "bc_lin_peer", "!r:s", d, "9"])
    out = capsys.readouterr().out
    assert rc == 0 and out.startswith("OK wl-large-9.bin 700 bytes") and PW not in out


# ---- submit and send are verified by the UI: its reason goes into the step note ----
class ReasonUI(FakeUI):
    """FakeUI whose `fail_verb` fails with a reason on last_output, like media_ui does on stdout."""
    def __init__(self, fail_verb, reason):
        super().__init__(fail_verb=fail_verb)
        self.reason, self.last_output = reason, ""

    def __call__(self, verb, *args):
        r = super().__call__(verb, *args)
        self.last_output = self.reason if (verb == self.fail_verb and not r) else ""
        return r


def test_submit_is_given_the_file_name_so_the_ui_can_prove_it_staged(tmp_path):
    ok, text, ui, fx = run_app(tmp_path, "file")
    assert ok, text
    sub = [c for c in ui.calls if c[0] == "submit"]
    assert sub == [("submit", fx["path"], fx["name"])]


@pytest.mark.parametrize("reason", [
    "the file dialog is still open after the path and Return; tree dump: /ev/17-submit-atspi.txt",
    "the staged file wl-doc-5.pdf is not shown above the composer (no Remove attachment control, no node named like it); tree dump: /ev/17-submit-atspi.txt",
])
def test_submit_not_staged_reason_reaches_the_note_and_nothing_is_sent(tmp_path, reason):
    ui = ReasonUI("submit", reason)
    ok, text, ui, _ = run_app(tmp_path, "file", ui=ui)
    assert not ok and "typing the path into the file dialog failed or the file was not staged" in text
    assert reason in text
    assert not any(c[0] == "send" for c in ui.calls)


def test_send_attachment_still_staged_reason_reaches_the_note(tmp_path):
    reason = "the staged attachment is still above the composer after Return (the send did not go through, or Return went to another window); tree dump: /ev/18-send-atspi.txt"
    ok, text, _, _ = run_app(tmp_path, "file", ui=ReasonUI("send", reason))
    assert not ok and "could not be sent from the composer" in text and reason in text
    assert "no event from the app" not in text


# ---- diagnosis text of the app's events when the peer never sees the named event ----
def _ev(ts, typ="m.room.message", sender="@bc_lin_app:s", **kw):
    return dict({"type": typ, "sender": sender, "origin_server_ts": ts, "redacted": False, "body": ""}, **kw)


def _enc(ts, sid="abcdefgh12345678", **kw):
    return _ev(ts, "m.room.encrypted", encrypted={"algorithm": "m.megolm.v1.aes-sha2", "device_id": "D", "session_id": sid}, **kw)


def test_summary_no_app_events_is_none_and_other_senders_are_ignored():
    other = [_ev(1, sender="@bc_lin_peer:s", msgtype="m.text", body="hi"), _enc(2, sender="@bc_lin_peer:s")]
    for evs in ([], other):
        t = wl_media.app_events_summary(evs, APP, ["wl-x.pdf"])
        assert "app events in the last 30: none" in t and "undecrypted: 0" in t


def test_summary_undecrypted_shows_session_prefix_and_count():
    t = wl_media.app_events_summary([_enc(5)], APP, ["wl-x.pdf"])
    assert "m.room.encrypted undecrypted session=abcdefgh" in t and "abcdefgh1" not in t
    assert ": 1 (" in t and "undecrypted: 1" in t


def test_summary_redacted_app_events_are_not_counted():
    t = wl_media.app_events_summary([_enc(5, redacted=True)], APP, [])
    assert "none" in t and "undecrypted: 0" in t


def test_summary_other_name_is_never_printed_only_its_length():
    ev = _ev(5, msgtype="m.file", body="foo.pdf", name="foo.pdf")
    t = wl_media.app_events_summary([ev], APP, ["wl-x.pdf"])
    assert "m.room.message m.file body=<other, 7 chars>" in t and "foo" not in t


def test_summary_fixture_name_and_wl_prefix_are_printed():
    evs = [_ev(1, msgtype="m.file", body="fixture.bin", name="fixture.bin"), _ev(2, msgtype="m.file", name="wl-doc-1.pdf", body="wl-doc-1.pdf")]
    t = wl_media.app_events_summary(evs, APP, ["fixture.bin"])
    assert "m.file name=wl-doc-1.pdf" in t and "m.file name=fixture.bin" in t


def test_summary_newest_first_at_most_five_total_counts_all():
    evs = [_ev(ts, msgtype="m.text", body="t%d" % ts) for ts in (3, 9, 1, 7, 5, 8, 2)] + [_enc(4)]
    t = wl_media.app_events_summary(evs, APP, [])
    assert "app events in the last 30: 8 (" in t and "undecrypted: 1" in t
    shown = t.split("newest first: ")[1].split(");")[0].split("; ")
    assert len(shown) == 5
    assert shown == ["m.room.message m.text body=<other, 2 chars>"] * 3 + ["m.room.message m.text body=<other, 2 chars>",
                                                                           "m.room.encrypted undecrypted session=abcdefgh"]


def _route_timeout_text(tmp, events):
    d = str(tmp / "o")
    binp = tmp / "bc_console"
    binp.write_text('#!/usr/bin/env python3\nimport sys, json\n'
                    'if len(sys.argv) == 1:\n    sys.stderr.write("usage: send-file timeline\\n"); sys.exit(2)\nsys.stdin.read()\n'
                    'print(json.dumps({"ok": True, "events": %r}))\n' % (events,))
    binp.chmod(0o755)
    ui = FakeUI(kind="file")
    c = Clock()
    ok, text = wl_media.app_send_kind("file", APP, "bc_lin_peer", PW, "!r:s", d, "5", str(binp), ui,
                                      sleep=c.sleep, clock=c)
    assert not ok
    return text


def test_route_timeout_names_undecrypted_app_event(tmp_path):
    text = _route_timeout_text(tmp_path, [_enc(5), _ev(4, msgtype="m.file", body="foo.pdf", name="foo.pdf")])
    assert "no event from the app named" in text
    assert "app events in the last 30: 2 (newest first: m.room.encrypted undecrypted session=abcdefgh; " in text
    assert "m.file body=<other, 7 chars>" in text and "foo" not in text and "undecrypted: 1" in text


def test_route_timeout_without_app_events_says_none(tmp_path):
    text = _route_timeout_text(tmp_path, [_ev(1, sender="@bc_lin_peer:s", msgtype="m.text", body="x")])
    assert "app events in the last 30: none" in text


def test_large_timeout_carries_the_same_summary(tmp_path, small_large):
    d = str(tmp_path / "o")
    binp = fake_peer(tmp_path, "no_event", "x", "x")
    ui = FakeUI(kind="file")
    c = Clock()
    ok, text = wl_media.large_send(APP, "bc_lin_peer", PW, "!r:s", d, "5", binp, ui, sleep=c.sleep, clock=c, wait_s=10)
    assert not ok and "bytes); app events in the last 30: 1 (" in text and "body=<other, 9 chars>" in text


# ---- UTD reason and the console's device id in the summary ----
def _summary_via_console(monkeypatch, timeline):
    out = "log line\n" + json.dumps(timeline) + "\n"
    monkeypatch.setattr(wl_media, "console", lambda *a, **k: (0, out, ""))
    evs = wl_media._timeline_events("bin", "u", "pw", "!r:s", "d")
    return wl_media.app_events_summary(evs, APP, [])


def _enc_reason(ts, reason):
    e = _enc(ts)
    e["encrypted"]["utd_reason"] = reason
    return e


def test_summary_shows_reason_and_console_device(monkeypatch):
    t = _summary_via_console(monkeypatch, {"ok": True, "device_id": "ABCDEF", "events": [_enc_reason(5, "missing_session withheld=m.unverified")]})
    assert t == ("app events in the last 30: 1 (newest first: m.room.encrypted undecrypted session=abcdefgh "
                 "reason=missing_session withheld=m.unverified); undecrypted: 1; console device=ABCDEF")


def test_summary_old_output_without_reason_or_device_keeps_old_text(monkeypatch):
    t = _summary_via_console(monkeypatch, {"ok": True, "events": [_enc(5)]})
    assert t == "app events in the last 30: 1 (newest first: m.room.encrypted undecrypted session=abcdefgh); undecrypted: 1"


def test_summary_device_without_reason_and_empty_device(monkeypatch):
    t = _summary_via_console(monkeypatch, {"ok": True, "device_id": "XY", "events": [_enc(5)]})
    assert t.endswith("undecrypted: 1; console device=XY") and "reason=" not in t
    t = _summary_via_console(monkeypatch, {"ok": True, "device_id": "", "events": []})
    assert t == "app events in the last 30: none; undecrypted: 0"
    t = _summary_via_console(monkeypatch, {"ok": True, "device_id": "XY", "events": []})
    assert t == "app events in the last 30: none; undecrypted: 0; console device=XY"


@pytest.mark.parametrize("fn,verb,said,not_said", [
    (wl_media.offline_stage, "not-failed", "could not be read for the not-sent check", "permanent not-sent"),
    (wl_media.cancel_stage, "bubble-gone", "could not be read to see the cancelled", "still on the screen")])
def test_stage_unread_tree_is_not_reported_as_app_state(tmp_path, fn, verb, said, not_said):
    ok, text = stage(fn, tmp_path, StageUI(unread=[verb]))
    assert not ok and said in text and not_said not in text, text


def test_make_ui_keeps_the_verb_exit_code(tmp_path):
    cmd = tmp_path / "verb.sh"
    cmd.write_text('#!/bin/sh\ncase "$1" in ok) exit 0 ;; miss) echo gone; exit 1 ;; *) echo unread; exit 2 ;; esac\n')
    cmd.chmod(0o755)
    ui = wl_media.make_ui(str(cmd))
    assert ui.last_rc is None
    assert ui("ok") and ui.last_rc == 0
    assert not ui("miss") and ui.last_rc == 1 and ui.last_output == "gone"
    assert not ui("x") and ui.last_rc == 2 and wl_media._tree_unread(ui)
    bad = wl_media.make_ui(str(tmp_path / "absent"))
    assert not bad("ok") and bad.last_rc is None and not wl_media._tree_unread(bad)
