#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_MEDIA
# purpose: Media fixtures and the peer's send-file call for the optional media steps of wl_scenario.sh
#   (run unless WL_MEDIA=0): side B sends one media kind into the run's room through bc_console.
# intent: Fixtures are built at run time inside the run's output dir. The password goes to the console
#   on stdin ("-"), never in argv, and is never printed. One output line: "OK <needle> [&& <needle>]"
#   (the needles the scenario waits for in A's chat) or "FAIL <reason>"; exit 0 / 1.
# context: Env WL_CONSOLE_BIN (peer console binary), WL_HS_URL. CLI:
#   wl_media.py send <kind> <user> <room-id> <out-dir> <run-id>   (password on stdin)
#   kinds: file archive nonlatin image image_exif images_multi video voice video_note sticker
#   wl_media.py app-send <kind> <app-user-part> <peer-user> <room-id> <out-dir> <run-id>   (peer password on stdin)
#   kinds: file nonlatin image video. The APP sends: the attach sheet and the portal file chooser are driven
#   by the command in env WL_MEDIA_UI_CMD (verbs: attach | files | dialog | submit <path>; rc 0 = done/seen),
#   then the peer polls the timeline for the app's event (60 s), fetch-media it, compares sha256 (image: Make).
# END_WL_MEDIA
import base64
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import time
import zipfile

KINDS = ("file", "archive", "nonlatin", "image", "image_exif", "images_multi",
         "video", "voice", "video_note", "sticker")
OLD_BINARY = "peer console has no send-file (old binary)"
NO_BIN = "WL_CONSOLE_BIN is not set (media steps need the peer console binary)"
MAKE = "BareChatCam"


def minimal_pdf(path):
    objs = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>"]
    out = b"%PDF-1.4\n"
    offs = []
    for i, o in enumerate(objs, 1):
        offs.append(len(out))
        out += b"%d 0 obj\n" % i + o + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    for o in offs:
        out += b"%010d 00000 n \n" % o
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)
    with open(path, "wb") as f:
        f.write(out)


def add_exif(path, make=MAKE, orientation=6):
    """Insert an APP1 Exif segment (Make + Orientation) right after SOI of a JPEG."""
    mk = make.encode() + b"\0"
    # little-endian TIFF: header, IFD0 with 2 entries (Make 0x010F ASCII, Orientation 0x0112 SHORT)
    ifd_off = 8
    data_off = ifd_off + 2 + 2 * 12 + 4
    ifd = (b"\x02\x00"
           + b"\x0f\x01\x02\x00" + len(mk).to_bytes(4, "little") + data_off.to_bytes(4, "little")
           + b"\x12\x01\x03\x00\x01\x00\x00\x00" + orientation.to_bytes(2, "little") + b"\x00\x00"
           + b"\x00\x00\x00\x00")
    tiff = b"II*\x00" + ifd_off.to_bytes(4, "little") + ifd + mk
    body = b"Exif\0\0" + tiff
    seg = b"\xff\xe1" + (len(body) + 2).to_bytes(2, "big") + body
    with open(path, "rb") as f:
        raw = f.read()
    if raw[:2] != b"\xff\xd8":
        raise ValueError("not a JPEG")
    with open(path, "wb") as f:
        f.write(raw[:2] + seg + raw[2:])


def exif_make(raw):
    """Make string of the first Exif APP1 of JPEG bytes, or None (own parser, for the receiver's check)."""
    i = raw.find(b"Exif\0\0")
    if i < 0:
        return None
    t = raw[i + 6:]
    if t[:2] != b"II":
        return None
    off = int.from_bytes(t[4:8], "little")
    n = int.from_bytes(t[off:off + 2], "little")
    for k in range(n):
        e = t[off + 2 + 12 * k: off + 14 + 12 * k]
        if int.from_bytes(e[0:2], "little") == 0x010F:
            cnt = int.from_bytes(e[4:8], "little")
            vo = int.from_bytes(e[8:12], "little")
            return t[vo:vo + cnt].rstrip(b"\0").decode("latin-1")
    return None


def _run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        raise RuntimeError("%s failed rc=%s" % (cmd[0], r.returncode))


def _jpeg(path, color):
    _run(["convert", "-size", "640x480", "xc:" + color, path])


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        h.update(f.read())
    return h.hexdigest()


def fixtures(kind, d, run):
    """List of items {path, name, kind, extra args} for one step kind; files are made under d."""
    os.makedirs(d, exist_ok=True)
    p = lambda n: os.path.join(d, n)
    if kind == "file":
        n = "wl-doc-%s.pdf" % run
        minimal_pdf(p(n))
        return [dict(path=p(n), name=n, kind="file", args=["--mime", "application/pdf"], caption=False)]
    if kind == "archive":
        n = "wl-arch-%s.zip" % run
        with zipfile.ZipFile(p(n), "w") as z:
            z.writestr("a.txt", "barechat media step " + run)
        return [dict(path=p(n), name=n, kind="file", args=["--mime", "application/zip"], caption=False)]
    if kind == "nonlatin":
        n = "отчёт-тест.pdf"
        minimal_pdf(p(n))
        return [dict(path=p(n), name=n, kind="file", args=["--mime", "application/pdf"], caption=False)]
    if kind in ("image", "image_exif"):
        n = "wl-img-%s%s.jpg" % (run, "x" if kind == "image_exif" else "")
        _jpeg(p(n), "navy")
        if kind == "image_exif":
            add_exif(p(n))
        return [dict(path=p(n), name=n, kind="image", args=["--mime", "image/jpeg", "--dims", "640x480"], caption=True)]
    if kind == "images_multi":
        out = []
        for i, c in enumerate(("red", "green", "blue"), 1):
            n = "wl-multi%d-%s.jpg" % (i, run)
            _jpeg(p(n), c)
            out.append(dict(path=p(n), name=n, kind="image", args=["--mime", "image/jpeg", "--dims", "640x480"], caption=True))
        return out
    if kind in ("video", "video_note"):
        n = "wl-%s-%s.mp4" % ("vid" if kind == "video" else "note", run)
        _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=320x320:rate=10",
              "-t", "2", "-pix_fmt", "yuv420p", p(n)])
        return [dict(path=p(n), name=n, kind="video" if kind == "video" else "video-note",
                     args=["--mime", "video/mp4", "--dims", "320x320", "--duration-ms", "2000"], caption=True)]
    if kind == "voice":
        n = "wl-voice-%s.ogg" % run
        _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
              "-c:a", "libopus", p(n)])
        return [dict(path=p(n), name=n, kind="voice", args=["--mime", "audio/ogg", "--duration-ms", "2000"], caption=True)]
    if kind == "sticker":
        n = "wl-sticker-%s.png" % run
        _run(["convert", "-size", "512x512", "xc:orange", p(n)])
        return [dict(path=p(n), name=n, kind="sticker", args=["--mime", "image/png", "--dims", "512x512"], caption=True)]
    raise ValueError("unknown media kind: " + kind)


def console(binpath, args, pw, d):
    """Run bc_console with the password on stdin only. Returns (rc, stdout, stderr)."""
    dbdir = os.path.join(d, "peer-store")
    os.makedirs(dbdir, mode=0o700, exist_ok=True)
    os.chmod(dbdir, 0o700)
    key = base64.b64encode(hashlib.sha256(("wl-media-store-" + os.path.basename(d.rstrip("/"))).encode()).digest()).decode()
    env = dict(os.environ, BARECHAT_DB_PATH=dbdir, BARECHAT_STORE_KEY=key,
               BARECHAT_HS=os.environ.get("WL_HS_URL", ""))
    for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"):
        env.pop(k, None)
    r = subprocess.run([binpath] + args, env=env, input=(pw + "\n") if pw is not None else None,
                       capture_output=True, text=True, timeout=180)
    return r.returncode, r.stdout, r.stderr


def has_send_file(binpath):
    try:
        r = subprocess.run([binpath], capture_output=True, text=True, timeout=30)
    except OSError:
        return False
    return "send-file" in (r.stderr or "") + (r.stdout or "")


# A received video note is a round player with no file name drawn or announced (the Android check
# falls back to the bubble's semantics id for the same reason); Linux AT-SPI carries no semantics id,
# so the needle is the bubble's own semantics label (video_note_bubble.dart, play or pause state).
VIDEO_NOTE_NEEDLE = "(play|pause) video message|(воспроизвести|пауза).{0,20}видеосообщени"


def needle(name):
    """Regex the scenario's OCR wait looks for: the file name's stem, e/yo tolerant."""
    stem = re.sub(r"\.[A-Za-z0-9]+$", "", name).lower().replace("ё", "[её]")
    return stem


def send_kind(kind, user, pw, room, d, run, binpath=None):
    """Returns (ok, text): text is the needle chain on OK, the reason on FAIL."""
    binpath = binpath if binpath is not None else os.environ.get("WL_CONSOLE_BIN", "")
    if not binpath:
        return False, NO_BIN
    if not has_send_file(binpath):
        return False, OLD_BINARY
    try:
        items = fixtures(kind, d, run)
    except (RuntimeError, ValueError, OSError) as e:
        return False, "fixture for %s: %s" % (kind, e)
    needles = []
    for it in items:
        args = ["send-file", user, "-", room, it["path"], "--kind", it["kind"]] + it["args"]
        if it["caption"]:
            args += ["--caption", it["name"]]
        rc, out, _ = console(binpath, args, pw, d)
        try:
            js = json.loads((out or "").strip().splitlines()[-1])
        except (ValueError, IndexError):
            return False, "send-file rc=%s printed no JSON" % rc
        if rc != 0 or not js.get("ok"):
            return False, "send-file rc=%s ok=%s queued=%s" % (rc, js.get("ok"), js.get("queued"))
        want = sha256_of(it["path"])
        if js.get("sha256") != want:
            return False, "sha256 mismatch: console %s fixture %s" % (str(js.get("sha256"))[:12], want[:12])
        needles.append(VIDEO_NOTE_NEEDLE if it["kind"] == "video-note" else needle(it["name"]))
    return True, " && ".join(needles)


APP_KINDS = ("file", "nonlatin", "image", "video")
NO_UI = "WL_MEDIA_UI_CMD is not set (app-send steps need the UI driver of the scenario)"
OLD_FETCH = "peer console has no fetch-media (old binary)"


def app_fixture(kind, d, run):
    """The one fixture the app sends: {path, name, sha, make} (make: EXIF Make expected for images)."""
    src = {"file": "file", "nonlatin": "nonlatin", "image": "image_exif", "video": "video"}[kind]
    it = fixtures(src, d, run)[0]
    return dict(path=it["path"], name=it["name"], sha=sha256_of(it["path"]),
                make=MAKE if kind == "image" else None)


def _one_line(text, limit=400):
    return " | ".join(l.strip() for l in str(text or "").splitlines() if l.strip())[-limit:]


def make_ui(cmd):
    """UI driver from a shell-style command string: ui(verb, *args) -> bool (rc 0)."""
    base = shlex.split(cmd)

    def ui(verb, *args):
        ui.last_output = ""
        try:
            r = subprocess.run(base + [verb] + list(args), capture_output=True, text=True, timeout=120)
        except (OSError, subprocess.TimeoutExpired) as e:
            ui.last_output = "the UI command did not run to its end: %s" % e
            return False
        ui.last_output = ((r.stdout or "") + (r.stderr or "")).strip()
        return r.returncode == 0
    ui.last_output = ""
    return ui


def newest_app_event(events, app_part, name):
    """Newest event of the app's account whose body or name equals the fixture name, or None."""
    best = None
    for i, e in enumerate(events):
        if app_part not in str(e.get("sender", "")):
            continue
        if name not in (e.get("body"), e.get("name"), (e.get("content") or {}).get("body")):
            continue
        key = (e.get("origin_server_ts") or 0, i)
        if best is None or key >= best[0]:
            best = (key, e)
    return best[1] if best else None


def _last_json(out):
    try:
        return json.loads((out or "").strip().splitlines()[-1])
    except (ValueError, IndexError):
        return None


def app_send_kind(kind, app_part, user, pw, room, d, run, binpath=None, ui=None,
                  sleep=time.sleep, clock=time.monotonic, dialog_wait=20, event_wait=60):
    """The app sends one fixture through its file dialog; the peer fetches it and compares. (ok, text)."""
    binpath = binpath if binpath is not None else os.environ.get("WL_CONSOLE_BIN", "")
    if not binpath:
        return False, NO_BIN
    if ui is None:
        cmd = os.environ.get("WL_MEDIA_UI_CMD", "")
        if not cmd:
            return False, NO_UI
        ui = make_ui(cmd)
    if not has_send_file(binpath):
        return False, OLD_BINARY
    try:
        fx = app_fixture(kind, os.path.join(d, "app-send"), run)
    except (RuntimeError, ValueError, OSError) as e:
        return False, "fixture for %s: %s" % (kind, e)
    if not ui("attach"):
        return False, "the attach button could not be pressed in the composer"
    if not ui("files"):
        return False, "the Files entry of the attach sheet was not found"
    if not ui("browse"):
        return False, "Browse files of the recent files sheet was not found (it opens the dialog)"
    t0 = clock()
    while not ui("dialog"):
        if clock() - t0 >= dialog_wait:
            last = _one_line(getattr(ui, "last_output", ""))
            ui("dialog-diag")  # the full registry tree goes to a file; its path comes back as the last line
            diag = _one_line(getattr(ui, "last_output", ""))
            return False, "file dialog never appeared (portal chooser not shown within %ss)%s%s" % (
                dialog_wait, "; last check: %s" % last if last else "", "; %s" % diag if diag else "")
        sleep(2)
    if not ui("submit", fx["path"]):
        return False, "typing the path into the file dialog failed"
    if not ui("send"):
        return False, "the staged file could not be sent from the composer"
    ev = None
    t0 = clock()
    while ev is None:
        rc, out, _ = console(binpath, ["timeline", user, "-", room, "30"], pw, d)
        js = _last_json(out)
        if js and rc == 0:
            ev = newest_app_event(js.get("events") or [], app_part, fx["name"])
        if ev is None:
            if clock() - t0 >= event_wait:
                return False, "no event from the app named %s in the room within %ss" % (fx["name"], event_wait)
            sleep(3)
    outdir = os.path.join(d, "fetched")
    os.makedirs(outdir, exist_ok=True)
    rc, out, _ = console(binpath, ["fetch-media", user, "-", room, str(ev.get("event_id")), outdir], pw, d)
    js = _last_json(out)
    if js is None or rc != 0 or not js.get("ok"):
        return False, "fetch-media of the app's event rc=%s: %s" % (rc, (js or {}).get("error", "no JSON"))
    if js.get("sha256") != fx["sha"]:
        return False, "sha256 mismatch: received %s fixture %s" % (js.get("sha256"), fx["sha"])
    if fx["make"]:
        try:
            got = exif_make(open(js["path"], "rb").read())
        except (OSError, KeyError):
            return False, "received image could not be read for the EXIF check"
        if got != fx["make"]:
            return False, "EXIF Make lost: received %r expected %r" % (got, fx["make"])
    return True, "%s sha256 %s" % (fx["name"], fx["sha"][:12])


def main(argv):
    if len(argv) == 8 and argv[1] == "app-send" and argv[2] in APP_KINDS:
        pw = sys.stdin.read().strip()
        ok, text = app_send_kind(argv[2], argv[3], argv[4], pw, argv[5], argv[6], argv[7])
        if pw:
            text = text.replace(pw, "<password>")
        print(("OK " if ok else "FAIL ") + text)
        return 0 if ok else 1
    if len(argv) != 7 or argv[1] != "send" or argv[2] not in KINDS:
        print("FAIL usage: wl_media.py send <kind> <user> <room-id> <out-dir> <run-id> (kinds: %s)" % " ".join(KINDS))
        return 1
    pw = sys.stdin.read().strip()
    ok, text = send_kind(argv[2], argv[3], pw, argv[4], argv[5], argv[6])
    if pw:
        text = text.replace(pw, "<password>")
    print(("OK " if ok else "FAIL ") + text)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
