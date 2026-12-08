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
#   kinds: file archive nonlatin image image_exif images_multi video sticker voice video_note. The APP sends:
#   its UI is driven by the command in env WL_MEDIA_UI_CMD (verbs: attach | files | browse | dialog | submit <path> |
#   submit-multi <dir> <n> <first-name> | send | sticker-menu | sticker-import | sticker-name-ok | sticker-skip | sticker-replace |
#   sticker-tile <name> | sticker-send <name> | voice-source | voice-start | voice-stop | video-note-absent | close-sheet; rc 0 = done/seen),
#   then the peer polls the timeline for the app's event (60 s), fetch-media it, compares sha256 (image_exif: Make;
#   every file of images_multi; sticker: m.sticker, decodes, sha256 of the picked file; voice: m.audio with the
#   voice flag, non-empty, audio mime). video_note has no send step: the tile does not exist on Linux (proven).
#   wl_media.py large-send <app-user-part> <peer-user> <room-id> <out-dir> <run-id>   (peer password on stdin; env
#   WL_UPLOAD_LIMIT = server m.upload.size in bytes or empty, WL_LARGE_WAIT_S optional): step media_send_file_large.
#   wl_media.py kinds recv|send   prints the kinds of the media_recv_<kind> / media_send_<kind> steps, in step order (the
#   scenario's loops run exactly these); the lists, names and parameters all come from tool/scenario/media_steps.json.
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

PLATFORM = "linux"
# One source for the media steps of all three stand harnesses: tool/scenario/media_steps.json (names, order, fixture
# names / mimes / sizes, large-file rule, per-platform exceptions with their reasons).
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario", "media_steps.json"),
          encoding="utf-8") as _f:
    SHARED = json.load(_f)
_STEPS = {s["name"]: s for s in SHARED["steps"]}
STEP_ORDER = tuple(SHARED["platform_order"][PLATFORM])


def step_names(large_on=True):
    """The media steps this harness runs, in order; large_on=False leaves out the large-file steps (WL_MEDIA_LARGE=0)."""
    return [n for n in STEP_ORDER if large_on or _STEPS[n].get("optional") != "large"]


def step_kinds(direction):
    """Fixture kinds of the recv / send steps (the large file has its own verb), in the order of the steps."""
    return tuple(_STEPS[n]["kind"] for n in STEP_ORDER
                 if _STEPS[n]["direction"] == direction and _STEPS[n].get("optional") != "large")


def _kind(kind):
    return SHARED["kinds"][kind]


def _name(kind, run, i=1):
    return _kind(kind)["names"][PLATFORM].format(run=run, i=i)


def _args(kind):
    k = _kind(kind)
    out = ["--mime", k["mime"]]
    if "dims" in k:
        out += ["--dims", k["dims"]]
    if "duration_ms" in k:
        out += ["--duration-ms", str(k["duration_ms"])]
    return out


KINDS = step_kinds("recv")
OLD_BINARY = "peer console has no send-file (old binary)"
NO_BIN = "WL_CONSOLE_BIN is not set (media steps need the peer console binary)"
MAKE = SHARED["exif_make"]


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
    if kind not in SHARED["kinds"] or kind == "file_large":
        raise ValueError("unknown media kind: " + kind)
    ck = _kind(kind)["console_kind"]
    if kind in ("file", "nonlatin"):
        n = _name(kind, run)
        minimal_pdf(p(n))
        return [dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=False)]
    if kind == "archive":
        n = _name(kind, run)
        with zipfile.ZipFile(p(n), "w") as z:
            z.writestr("a.txt", "barechat media step " + run)
        return [dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=False)]
    if kind in ("image", "image_exif"):
        n = _name(kind, run)
        _jpeg(p(n), "navy")
        if kind == "image_exif":
            add_exif(p(n))
        return [dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=True)]
    if kind == "images_multi":
        out = []
        for i, c in enumerate(("red", "green", "blue")[:_kind(kind)["count"][PLATFORM]], 1):
            n = _name(kind, run, i)
            _jpeg(p(n), c)
            out.append(dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=True))
        return out
    if kind in ("video", "video_note"):
        n = _name(kind, run)
        _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=320x320:rate=10",
              "-t", "2", "-pix_fmt", "yuv420p", p(n)])
        return [dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=True)]
    if kind == "voice":
        n = _name(kind, run)
        _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
              "-c:a", "libopus", p(n)])
        return [dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=True)]
    if kind == "sticker":
        n = _name(kind, run)
        _run(["convert", "-size", "512x512", "xc:orange", p(n)])
        return [dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=True)]
    raise ValueError("unknown media kind: " + kind)


def console(binpath, args, pw, d, timeout=180):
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
                       capture_output=True, text=True, timeout=timeout)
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


APP_KINDS = step_kinds("send")
FILE_KINDS = tuple(k for k in APP_KINDS if k not in SHARED["app_flow_kinds"])
NO_UI = "WL_MEDIA_UI_CMD is not set (app-send steps need the UI driver of the scenario)"
OLD_FETCH = "peer console has no fetch-media (old binary)"
RECORD_S = 2.5
STICKER_TILE_WAIT_S = 60  # the import uploads the picture before its tile shows
UI_WAIT_S = 20
FETCH_WAIT_S = 60
APP_MSGTYPE = {k: v["msgtype"] for k, v in SHARED["app_expect"].items() if PLATFORM in v["platforms"]}
APP_MIME_OK = {k: tuple(v["mime_ok"]) for k, v in SHARED["app_expect"].items() if PLATFORM in v["platforms"]}
# Why there is no send step for a video note on Linux: the tile is built only where the image picker has a
# camera delegate (video_note.dart videoNoteSupported -> supportsImageSource(camera), video_note_recorder.dart:21)
# and no lib/ code sets one, image_picker_linux has none: the attach sheet has no "Video message" tile.
VIDEO_NOTE_BY_DESIGN = ("video_note.dart:29 videoNoteSupported() = ImagePicker().supportsImageSource(camera); "
                        "Linux has no camera delegate, so the tile is not built")


def app_fixture(kind, d, run):
    """The first fixture the app sends: {path, name, sha, make} (make: EXIF Make expected for images)."""
    return app_fixtures(kind, d, run)[0]


def app_fixtures(kind, d, run):
    """Every fixture the app sends for a file-route kind. images_multi lives in a directory of its own
    (d/multi) holding exactly those files: the chooser selects every row of it."""
    if kind not in FILE_KINDS:
        raise KeyError(kind)
    src = kind
    if kind == "images_multi":
        d = os.path.join(d, "multi")
    return [dict(path=it["path"], name=it["name"], sha=sha256_of(it["path"]),
                 make=MAKE if kind == "image_exif" else None) for it in fixtures(src, d, run)]


def sticker_fixture(d, run):
    it = fixtures("sticker", d, run)[0]
    return dict(path=it["path"], name=it["name"], sha=sha256_of(it["path"]), make=None)


def _one_line(text, limit=400):
    return " | ".join(l.strip() for l in str(text or "").splitlines() if l.strip())[-limit:]


def make_ui(cmd):
    """UI driver from a shell-style command string: ui(verb, *args) -> bool (rc 0). ui.last_rc keeps the verb's
    exit code (None when it did not run to its end): rc 2 from a check verb means the tree was not read."""
    base = shlex.split(cmd)

    def ui(verb, *args):
        ui.last_output, ui.last_rc = "", None
        try:
            r = subprocess.run(base + [verb] + list(args), capture_output=True, text=True, timeout=120)
        except (OSError, subprocess.TimeoutExpired) as e:
            ui.last_output = "the UI command did not run to its end: %s" % e
            return False
        ui.last_output = ((r.stdout or "") + (r.stderr or "")).strip()
        ui.last_rc = r.returncode
        return r.returncode == 0
    ui.last_output, ui.last_rc = "", None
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


def _why(ui):
    last = _one_line(getattr(ui, "last_output", ""))
    return "; %s" % last if last else ""


def _tree_unread(ui):
    """The last check verb could not read the accessibility tree (rc 2), so its answer says nothing about the app."""
    return getattr(ui, "last_rc", None) == 2


def _wait_ui(ui, verb, args, wait_s, sleep, clock):
    """Repeat one UI verb until it succeeds (rc 0) or wait_s ran out: True when it did."""
    t0 = clock()
    while not ui(verb, *args):
        if clock() - t0 >= wait_s:
            return False
        sleep(2)
    return True


def _open_chooser(ui, sleep, clock, dialog_wait):
    """attach -> Files -> Browse files -> wait for the portal chooser. None when it is up, else the reason."""
    if not ui("attach"):
        return "the attach button could not be pressed in the composer" + _why(ui)
    if not ui("files"):
        return "the Files entry of the attach sheet was not found" + _why(ui)
    if not ui("browse"):
        return "Browse files of the recent files sheet was not found (it opens the dialog)" + _why(ui)
    return _wait_dialog(ui, sleep, clock, dialog_wait)


def _wait_dialog(ui, sleep, clock, dialog_wait):
    t0 = clock()
    while not ui("dialog"):
        if clock() - t0 >= dialog_wait:
            last = _one_line(getattr(ui, "last_output", ""))
            ui("dialog-diag")  # the full registry tree goes to a file; its path comes back as the last line
            diag = _one_line(getattr(ui, "last_output", ""))
            return "file dialog never appeared (portal chooser not shown within %ss)%s%s" % (
                dialog_wait, "; last check: %s" % last if last else "", "; %s" % diag if diag else "")
        sleep(2)
    return None


def _submit_file(ui, fx):
    """Type the path into the chooser and confirm it; the UI verifies chooser gone AND file staged. None when done, else the reason."""
    if not ui("submit", fx["path"], fx["name"]):
        return "typing the path into the file dialog failed or the file was not staged%s" % _why(ui)
    return None


def _send_staged(ui, count=1):
    """Press send and let the UI verify the staged attachment left the composer. None when done, else the reason."""
    if not ui("send"):
        return "the staged file%s could not be sent from the composer%s" % ("s" if count > 1 else "", _why(ui))
    return None


class _Events(list):
    """Timeline events (a plain list) that also carries the console's own device id, when the output had one."""
    device_id = ""


def _timeline_events(binpath, user, pw, room, d):
    rc, out, _ = console(binpath, ["timeline", user, "-", room, "30"], pw, d)
    js = _last_json(out)
    ev = _Events((js.get("events") or []) if js and rc == 0 else [])
    if js and rc == 0:
        ev.device_id = str(js.get("device_id") or "")
    return ev


def _fetch(binpath, user, pw, room, d, event_id, outdir, timeout=180):
    os.makedirs(outdir, exist_ok=True)
    rc, out, _ = console(binpath, ["fetch-media", user, "-", room, str(event_id), outdir], pw, d, timeout=timeout)
    js = _last_json(out)
    return rc, js


def app_events_summary(events, app_part, names, window=30, limit=5):
    """Short diagnosis of the APP's events (sender contains app_part, not redacted) in one timeline read: how many,
    the newest `limit` newest first, and the total of undecrypted ones. Message text is never printed: only the
    msgtype and a name that starts with wl- or equals one of `names`; any other body is shown as its length."""
    mine = [(e.get("origin_server_ts") or 0, i, e) for i, e in enumerate(events or [])
            if app_part in str(e.get("sender", "")) and not e.get("redacted")]
    mine.sort(key=lambda t: (t[0], t[1]), reverse=True)
    undec = sum(1 for _, _, e in mine if e.get("type") == "m.room.encrypted")
    dev = str(getattr(events, "device_id", "") or "")
    tail = "; console device=%s" % dev if dev else ""
    if not mine:
        return "app events in the last %d: none; undecrypted: 0%s" % (window, tail)
    parts = []
    for _, _, e in mine[:limit]:
        typ = str(e.get("type") or "?")
        if typ == "m.room.encrypted":
            enc = e.get("encrypted") or {}
            sid = str(enc.get("session_id") or "")[:8]
            reason = str(enc.get("utd_reason") or "")
            parts.append("%s undecrypted session=%s%s" % (typ, sid or "?", " reason=%s" % reason if reason else ""))
            continue
        label = "%s %s" % (typ, e.get("msgtype") or "msgtype=?")
        text = str(e.get("name") or e.get("body") or "")
        if text and (text.startswith("wl-") or text in names):
            label += " name=%s" % text
        elif text:
            label += " body=<other, %d chars>" % len(text)
        parts.append(label)
    return "app events in the last %d: %d (newest first: %s); undecrypted: %d%s" % (window, len(mine), "; ".join(parts), undec, tail)


def _fetched_path(js, outdir):
    """Where fetch-media wrote the file: its reported path, else (older console) <outdir>/<basename of name>."""
    return js.get("path") or os.path.join(outdir, os.path.basename(str(js.get("name") or "")))


def _send_file_route(kind, app_part, user, pw, room, d, run, binpath, ui, sleep, clock, dialog_wait, event_wait):
    try:
        fxs = app_fixtures(kind, os.path.join(d, "app-send"), run)
    except (RuntimeError, ValueError, OSError) as e:
        return False, "fixture for %s: %s" % (kind, e)
    bad = _open_chooser(ui, sleep, clock, dialog_wait)
    if bad:
        return False, bad
    if kind == "images_multi":
        folder = os.path.dirname(fxs[0]["path"])
        # the first file's name lets the UI verify the selection was staged above the composer before send
        if not ui("submit-multi", folder, str(len(fxs)), fxs[0]["name"]):
            return False, "selecting all %d files of %s in the file dialog failed or they were not staged%s" % (
                len(fxs), folder, _why(ui))
    else:
        bad = _submit_file(ui, fxs[0])
        if bad:
            return False, bad
    bad = _send_staged(ui, len(fxs))
    if bad:
        return False, bad
    t0 = clock()
    done = []
    for fx in fxs:
        ev = None
        while ev is None:
            seen = _timeline_events(binpath, user, pw, room, d)
            ev = newest_app_event(seen, app_part, fx["name"])
            if ev is None:
                if clock() - t0 >= event_wait:
                    return False, "no event from the app named %s in the room within %ss; %s" % (
                        fx["name"], event_wait, app_events_summary(seen, app_part, [f["name"] for f in fxs]))
                sleep(3)
        outdir = os.path.join(d, "fetched")
        rc, js = _fetch(binpath, user, pw, room, d, ev.get("event_id"), outdir)
        if js is None or rc != 0 or not js.get("ok"):
            return False, "fetch-media of the app's event rc=%s: %s" % (rc, (js or {}).get("error", "no JSON"))
        if js.get("sha256") != fx["sha"]:
            return False, "sha256 mismatch: received %s fixture %s" % (js.get("sha256"), fx["sha"])
        if fx["make"]:
            tried = _fetched_path(js, outdir)
            try:
                got = exif_make(open(tried, "rb").read())
            except OSError as e:
                return False, "received image could not be read for the EXIF check (path tried: %s: %s)" % (tried, e)
            if got != fx["make"]:
                return False, "EXIF Make lost: received %r expected %r" % (got, fx["make"])
        done.append("%s sha256 %s" % (fx["name"], fx["sha"][:12]))
    return True, " && ".join(done)


def mime_of(path):
    """MIME type of a file's bytes (`file --mime-type`), '' when it cannot be told."""
    r = subprocess.run(["file", "--mime-type", "-b", path], capture_output=True, timeout=30)
    return r.stdout.decode("utf-8", "replace").strip() if r.returncode == 0 else ""


def image_size(path):
    """(width, height) of an image file by ImageMagick, (0, 0) when it does not decode."""
    r = subprocess.run(["identify", "-format", "%w %h", path + "[0]"], capture_output=True, timeout=30)
    try:
        w, h = r.stdout.decode().split()[:2]
        return int(w), int(h)
    except (ValueError, OSError):
        return 0, 0


def app_event_matches(kind, j):
    """Does a fetch-media answer `j` describe the app's message of `kind` (voice / sticker)?"""
    if not j.get("ok") or j.get("msgtype") != APP_MSGTYPE[kind]:
        return False
    return j.get("voice") is True if kind == "voice" else True


def poll_app_media(timeline, fetch, kind, wait_s, app_part, now=time.monotonic, sleep=time.sleep):
    """Peer side: the newest event OF THE APP that fetch-media reads as `kind`. timeline() -> events,
    fetch(event_id) -> fetch-media answer. Events that are media of another kind are remembered and not
    fetched twice; a failed fetch (not decrypted yet) is retried. The answer, or {"ok": False, "error":
    "not_found"} (with last_error when a fetch failed)."""
    deadline, seen, last = now() + wait_s, set(), {}
    while True:
        for e in reversed(timeline() or []):
            eid = e.get("event_id", "")
            if not eid.startswith("$") or eid in seen or e.get("redacted") or app_part not in str(e.get("sender", "")):
                continue
            j = fetch(eid) or {}
            if app_event_matches(kind, j):
                return j
            last = j
            if j.get("ok") or j.get("error") == "not_media":
                seen.add(eid)
        if now() > deadline:
            out = {"ok": False, "error": "not_found"}
            if last.get("error"):
                out["last_error"] = last["error"]
            return out
        sleep(2)


def check_app_media(kind, j, got_path, fx=None):
    """'' when the peer's answer and the downloaded file are right for `kind`, else the reason."""
    if j.get("msgtype") != APP_MSGTYPE[kind]:
        return "peer event is %s, expected %s" % (j.get("msgtype"), APP_MSGTYPE[kind])
    if kind == "voice" and j.get("voice") is not True:
        return "m.audio event has no voice flag"
    if not isinstance(j.get("size"), int) or j["size"] <= 0:
        return "downloaded content is empty (size %r)" % j.get("size")
    mime = mime_of(got_path)
    if not any(mime == m or (m.endswith("/") and mime.startswith(m)) for m in APP_MIME_OK[kind]):
        return "mime of the downloaded %s is %r, expected one of %s" % (kind, mime, "/".join(APP_MIME_OK[kind]))
    if kind == "sticker":
        w, h = image_size(got_path)
        if w <= 0 or h <= 0:
            return "downloaded sticker does not decode as an image"
        if fx is not None and j.get("sha256") != fx["sha"]:
            return "sticker sha256 mismatch: picked %s, peer fetched %s" % (fx["sha"], j.get("sha256"))
    return ""


def _peer_app_media(kind, app_part, user, pw, room, d, binpath, sleep, clock, wait_s, fx=None):
    outdir = os.path.join(d, "fetched")
    os.makedirs(outdir, exist_ok=True)
    j = poll_app_media(lambda: _timeline_events(binpath, user, pw, room, d),
                       lambda eid: (_fetch(binpath, user, pw, room, d, eid, outdir)[1]),
                       kind, wait_s, app_part, now=clock, sleep=sleep)
    what = "voice message" if kind == "voice" else "sticker"
    if not j.get("ok"):
        return False, "peer saw no %s from the app within %ss: %s" % (what, wait_s, j.get("last_error") or j.get("error", "not found"))
    got = j.get("path") or os.path.join(outdir, os.path.basename(str(j.get("name") or "")))
    why = check_app_media(kind, j, got, fx)
    if why:
        return False, why
    return True, "app sent %s: %s, %d bytes, mime %s%s" % (kind, APP_MSGTYPE[kind], j["size"], mime_of(got),
                                                            ", sha256 %s" % j["sha256"][:12] if fx else "")


def _send_voice(app_part, user, pw, room, d, binpath, ui, sleep, clock, event_wait):
    if not ui("voice-source"):
        return False, "no audio source for the recorder (the Linux recorder is parecord + ffmpeg and needs a PulseAudio source)%s" % _why(ui)
    if not ui("voice-start"):
        return False, "recording did not start: record button or Stop recording control not found%s" % _why(ui)
    sleep(RECORD_S)
    if not ui("voice-stop"):
        return False, "the Stop recording button could not be pressed%s" % _why(ui)
    return _peer_app_media("voice", app_part, user, pw, room, d, binpath, sleep, clock, event_wait)


def _send_sticker(app_part, user, pw, room, d, run, binpath, ui, sleep, clock, dialog_wait, event_wait):
    try:
        fx = sticker_fixture(os.path.join(d, "app-send"), run)
    except (RuntimeError, ValueError, OSError) as e:
        return False, "fixture for sticker: %s" % e
    if not ui("sticker-menu"):
        return False, "sticker control not found: Emoji and stickers button or its Stickers entry%s" % _why(ui)
    if not _wait_ui(ui, "sticker-import", (), UI_WAIT_S, sleep, clock):
        return False, "sticker sheet did not open: no make-stickers-from-photos button%s" % _why(ui)
    bad = _wait_dialog(ui, sleep, clock, dialog_wait)
    if bad:
        return False, bad
    if not ui("submit", fx["path"]):
        return False, "typing the path into the file dialog failed"
    if not _wait_ui(ui, "sticker-name-ok", (), UI_WAIT_S, sleep, clock):
        return False, "pack name dialog has no Ok button%s" % _why(ui)
    t0 = clock()
    while not ui("sticker-skip"):  # a pack name used by an earlier run asks Replace first, the removal question follows
        ui("sticker-replace")
        if clock() - t0 >= UI_WAIT_S:
            return False, "background-removal dialog has no Skip button%s" % _why(ui)
        sleep(2)
    if not _wait_ui(ui, "sticker-tile", (fx["name"],), STICKER_TILE_WAIT_S, sleep, clock):
        return False, "imported sticker tile not found: no Sticker: %s tile%s" % (fx["name"], _why(ui))
    # importing only adds the tile to the sheet; tapping the tile is what sends the sticker into the chat
    if not ui("sticker-send", fx["name"]):
        return False, "the imported sticker tile could not be tapped to send it: Sticker: %s%s" % (fx["name"], _why(ui))
    return _peer_app_media("sticker", app_part, user, pw, room, d, binpath, sleep, clock, event_wait, fx)


def _video_note(ui):
    """No send step by design: proves it instead. The attach sheet is opened and must have its Files entry
    but no Video message tile; either way the sheet is closed again."""
    if not ui("attach"):
        return False, "the attach button could not be pressed in the composer" + _why(ui)
    absent = ui("video-note-absent")
    why = _why(ui)
    ui("close-sheet")
    if not absent:
        return False, "the attach sheet is not as expected (no Files entry, or a Video message tile IS offered on Linux: " \
                      "then a send step is needed)%s" % why
    return True, "no Video message tile on Linux, by design (%s)" % VIDEO_NOTE_BY_DESIGN


def app_send_kind(kind, app_part, user, pw, room, d, run, binpath=None, ui=None,
                  sleep=time.sleep, clock=time.monotonic, dialog_wait=20, event_wait=60):
    """The app sends one fixture through its own UI; the peer fetches it and compares. (ok, text)."""
    binpath = binpath if binpath is not None else os.environ.get("WL_CONSOLE_BIN", "")
    if not binpath:
        return False, NO_BIN
    if ui is None:
        cmd = os.environ.get("WL_MEDIA_UI_CMD", "")
        if not cmd:
            return False, NO_UI
        ui = make_ui(cmd)
    if kind == "video_note":
        return _video_note(ui)
    if not has_send_file(binpath):
        return False, OLD_BINARY
    if kind == "voice":
        return _send_voice(app_part, user, pw, room, d, binpath, ui, sleep, clock, event_wait)
    if kind == "sticker":
        return _send_sticker(app_part, user, pw, room, d, run, binpath, ui, sleep, clock, dialog_wait, event_wait)
    return _send_file_route(kind, app_part, user, pw, room, d, run, binpath, ui, sleep, clock, dialog_wait, event_wait)


# ---- offline send and cancelled upload (steps media_offline_send, media_cancel_upload) ----
# The scenario cuts the server (stop.sh) around these; this side drives the app's file send and reads what the peer sees.
CANCEL_WAIT_S = 30  # how long the peer is watched for a cancelled file (it must never show up)
CANCEL_BYTES = SHARED["cancel_bytes"][PLATFORM]


def offline_text(run):
    return SHARED["offline_names"][PLATFORM]["text"].format(run=run)


def offline_fixture(d, run):
    """The small file A sends while the server is away: {path, name, sha}."""
    os.makedirs(d, exist_ok=True)
    n = SHARED["offline_names"][PLATFORM]["offline"].format(run=run)
    path = os.path.join(d, n)
    minimal_pdf(path)
    return dict(path=path, name=n, sha=sha256_of(path))


def cancel_fixture(d, run):
    """A file big enough to be a real upload (3 MiB of random bytes): {path, name, sha}."""
    os.makedirs(d, exist_ok=True)
    n = SHARED["offline_names"][PLATFORM]["cancel"].format(run=run)
    path = os.path.join(d, n)
    with open(path, "wb") as f:
        f.write(os.urandom(CANCEL_BYTES))
    return dict(path=path, name=n, sha=sha256_of(path))


def _stage_file(fx, ui, sleep, clock, dialog_wait):
    """Attach fx through the chooser and press send. None when done, else the reason."""
    bad = _open_chooser(ui, sleep, clock, dialog_wait)
    if bad:
        return bad
    bad = _submit_file(ui, fx)
    if bad:
        return bad
    return _send_staged(ui)


def offline_stage(d, run, ui=None, sleep=time.sleep, clock=time.monotonic, dialog_wait=20, ui_wait=UI_WAIT_S):
    """Server away: A's app sends the small file. Its bubble must show with the cancel control (the
    queued/sending state) and not as failed. (ok, text)."""
    ui = ui or make_ui(os.environ.get("WL_MEDIA_UI_CMD", ""))
    try:
        fx = offline_fixture(os.path.join(d, "app-send"), run)
    except (RuntimeError, ValueError, OSError) as e:
        return False, "fixture: %s" % e
    bad = _stage_file(fx, ui, sleep, clock, dialog_wait)
    if bad:
        return False, bad
    if not _wait_ui(ui, "bubble", [fx["name"]], ui_wait, sleep, clock):
        return False, "bubble of %s not shown while offline%s" % (fx["name"], _why(ui))
    if not _wait_ui(ui, "has-cancel-control", [], ui_wait, sleep, clock):
        return False, "bubble of %s shows no cancel-upload control, so it is not pending%s" % (fx["name"], _why(ui))
    # the not-failed check reads the tree too; one slow or stalled read (scn-053855: a single 6 s
    # timeout killed the whole step while the sibling checks answered) is retried until the same
    # ui_wait budget; a read tree answers at once, a read tree with the not-sent node fails at once
    not_failed = False
    t0 = clock()
    while True:
        not_failed = ui("not-failed")
        if not_failed or not _tree_unread(ui):
            break
        if clock() - t0 >= ui_wait:
            break
        sleep(2)
    if not not_failed:
        if _tree_unread(ui):
            return False, "the accessibility tree could not be read for the not-sent check while offline%s" % _why(ui)
        return False, "bubble shows the permanent not-sent state while offline%s" % _why(ui)
    return True, "%s shown as pending (cancel control present, not failed)" % fx["name"]


def offline_verify(app_part, user, pw, room, d, run, binpath=None, sleep=time.sleep, clock=time.monotonic,
                   wait_s=FETCH_WAIT_S):
    """Server back, no user action: the peer must get the text and the file, sha256 equal to the fixture."""
    binpath = binpath if binpath is not None else os.environ.get("WL_CONSOLE_BIN", "")
    if not binpath:
        return False, NO_BIN
    fx = offline_fixture(os.path.join(d, "app-send"), run)
    text = offline_text(run)
    t0, tev, fev = clock(), None, None
    while True:
        events = _timeline_events(binpath, user, pw, room, d)
        tev = tev or newest_app_event(events, app_part, text)
        fev = fev or newest_app_event(events, app_part, fx["name"])
        if tev and fev:
            break
        if clock() - t0 >= wait_s:
            lost = [n for n, e in (("text " + text, tev), ("file " + fx["name"], fev)) if not e]
            return False, "queued send never left after the reconnect within %ss: %s not in the room" % (wait_s, " and ".join(lost))
        sleep(3)
    rc, js = _fetch(binpath, user, pw, room, d, fev.get("event_id"), os.path.join(d, "fetched"))
    if js is None or rc != 0 or not js.get("ok"):
        return False, "fetch-media of the queued file rc=%s: %s" % (rc, (js or {}).get("error", "no JSON"))
    if js.get("sha256") != fx["sha"]:
        return False, "sha256 mismatch for the queued file: sent %s, peer fetched %s" % (fx["sha"], js.get("sha256"))
    return True, "after reconnect B got %s and %s sha256 %s" % (text, fx["name"], fx["sha"][:12])


def cancel_stage(d, run, ui=None, sleep=time.sleep, clock=time.monotonic, dialog_wait=20, ui_wait=UI_WAIT_S):
    """Server away: A sends the big file, then cancels it from the bubble's control. (ok, text)."""
    ui = ui or make_ui(os.environ.get("WL_MEDIA_UI_CMD", ""))
    try:
        fx = cancel_fixture(os.path.join(d, "app-send"), run)
    except (RuntimeError, ValueError, OSError) as e:
        return False, "fixture: %s" % e
    bad = _stage_file(fx, ui, sleep, clock, dialog_wait)
    if bad:
        return False, bad
    if not _wait_ui(ui, "has-cancel-control", [], ui_wait, sleep, clock):
        return False, "cancel-upload control never shown on the pending bubble of %s%s" % (fx["name"], _why(ui))
    if not ui("cancel-control"):
        return False, "the cancel-upload control could not be pressed%s" % _why(ui)
    if not _wait_ui(ui, "bubble-gone", [fx["name"]], ui_wait, sleep, clock):
        if _tree_unread(ui):
            return False, "the accessibility tree could not be read to see the cancelled %s go%s" % (fx["name"], _why(ui))
        return False, "bubble of the cancelled %s is still on the screen%s" % (fx["name"], _why(ui))
    return True, "cancel pressed, bubble of %s gone" % fx["name"]


def cancel_verify(app_part, user, pw, room, d, run, binpath=None, sleep=time.sleep, clock=time.monotonic,
                  wait_s=CANCEL_WAIT_S):
    """Server back: the peer is watched for wait_s; the cancelled file must never appear. (ok, text)."""
    binpath = binpath if binpath is not None else os.environ.get("WL_CONSOLE_BIN", "")
    if not binpath:
        return False, NO_BIN
    name = "wl-cancel-%s.bin" % run
    t0 = clock()
    while True:
        ev = newest_app_event(_timeline_events(binpath, user, pw, room, d), app_part, name)
        if ev:
            return False, "cancelled upload reached the room: peer timeline has %s (%s)" % (name, ev.get("event_id"))
        if clock() - t0 >= wait_s:
            return True, "peer timeline had no %s during %ss after the reconnect" % (name, wait_s)
        sleep(3)


# ---- one large file from the app (step media_send_file_large) ----
# Same size as the Android scenario's file_large (tool/android_scenario/media_fixtures.py LARGE_SIZE: 100 MiB + 1 byte,
# one byte over the round 100 MiB so no chunk boundary hides an off-by-one), but never above the server's own
# m.upload.size (env WL_UPLOAD_LIMIT, bytes; empty = the server states none).
LARGE_SIZE = SHARED["large"]["size_bytes"]
LARGE_CHUNK = SHARED["large"]["chunk_bytes"]
# Seconds the peer waits for the app's event, and then again for the fetch. Sized from the file: the bytes cross the
# stand twice (the app uploads them, the peer downloads them), and the slowest link we accept is 1/3 MiB/s, i.e. 3 s per
# MiB of the biggest file this step makes: 100 MiB -> 300 s, the same figure as the Android LARGE_WAIT_S. A clamped,
# smaller file only finishes sooner. The scenario's own bubble wait uses the same number (LARGE_WAIT_S in wl_scenario.sh;
# env WL_LARGE_WAIT_S overrides both sides). No other timeout is raised for it.
LARGE_WAIT_S = SHARED["large"]["wait_s"]


def large_wait_s():
    try:
        return int(os.environ.get("WL_LARGE_WAIT_S", "") or LARGE_WAIT_S)
    except ValueError:
        return LARGE_WAIT_S


def large_size(limit=None):
    """Bytes of the large fixture: LARGE_SIZE, clamped to the server's upload limit when it states one."""
    try:
        lim = int(limit) if limit not in (None, "") else 0
    except (TypeError, ValueError):
        lim = 0
    return min(LARGE_SIZE, lim) if lim > 0 else LARGE_SIZE


def large_fixture(d, run, size):
    """wl-large-<run>.bin of exactly `size` deterministic pseudo-random bytes (chunk i = SHAKE-256 of a counter),
    written chunk by chunk, sha256 computed while writing. {path, name, sha, size}."""
    os.makedirs(d, exist_ok=True)
    n = _name("file_large", run)
    path = os.path.join(d, n)
    h, left, i = hashlib.sha256(), size, 0
    with open(path, "wb") as f:
        while left > 0:
            b = hashlib.shake_256((SHARED["large"]["seed_prefix"][PLATFORM] + "%d" % i).encode()).digest(min(LARGE_CHUNK, left))
            f.write(b)
            h.update(b)
            left -= len(b)
            i += 1
    return dict(path=path, name=n, sha=h.hexdigest(), size=size)


def large_send(app_part, user, pw, room, d, run, binpath=None, ui=None, limit=None, sleep=time.sleep,
               clock=time.monotonic, dialog_wait=20, wait_s=None):
    """A's app sends the large file through the same chooser path as `file`; the peer finds the event, fetches it, and
    the sha256 must equal the fixture's. The fixture (and the peer's fetched copy) is deleted pass or fail. (ok, text)."""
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
    wait_s = large_wait_s() if wait_s is None else wait_s
    limit = os.environ.get("WL_UPLOAD_LIMIT", "") if limit is None else limit
    size = large_size(limit)
    sdir = os.path.join(d, "app-send")
    fx, fetched = None, None
    try:
        try:
            fx = large_fixture(sdir, run, size)
        except (OSError, ValueError) as e:
            return False, "large fixture: %s" % e
        bad = _open_chooser(ui, sleep, clock, dialog_wait)
        if bad:
            return False, bad
        bad = _submit_file(ui, fx) or _send_staged(ui)
        if bad:
            return False, bad
        t0, ev = clock(), None
        while ev is None:
            seen = _timeline_events(binpath, user, pw, room, d)
            ev = newest_app_event(seen, app_part, fx["name"])
            if ev is None:
                if clock() - t0 >= wait_s:
                    return False, "no event from the app named %s in the room within %ss (%d bytes); %s" % (
                        fx["name"], wait_s, size, app_events_summary(seen, app_part, [fx["name"]]))
                sleep(3)
        outdir = os.path.join(d, "fetched")
        rc, js = _fetch(binpath, user, pw, room, d, ev.get("event_id"), outdir, timeout=wait_s)
        if js and js.get("ok"):
            fetched = _fetched_path(js, outdir)
        if js is None or rc != 0 or not js.get("ok"):
            return False, "fetch-media of the app's event rc=%s: %s" % (rc, (js or {}).get("error", "no JSON"))
        if js.get("sha256") != fx["sha"]:
            return False, "sha256 mismatch: received %s fixture %s" % (js.get("sha256"), fx["sha"])
        return True, "%s %d bytes sha256 %s" % (fx["name"], size, fx["sha"][:12])
    finally:
        for p in (fx["path"] if fx else None, fetched):
            if p:
                try:
                    os.remove(p)
                except OSError:
                    pass


def main(argv):
    if len(argv) == 3 and argv[1] == "kinds" and argv[2] in ("recv", "send"):
        print(" ".join(step_kinds(argv[2])))
        return 0
    if len(argv) == 8 and argv[1] == "app-send" and argv[2] in APP_KINDS:
        pw = sys.stdin.read().strip()
        ok, text = app_send_kind(argv[2], argv[3], argv[4], pw, argv[5], argv[6], argv[7])
        if pw:
            text = text.replace(pw, "<password>")
        print(("OK " if ok else "FAIL ") + text)
        return 0 if ok else 1
    if len(argv) == 7 and argv[1] == "large-send":
        pw = sys.stdin.read().strip()
        ok, text = large_send(argv[2], argv[3], pw, argv[4], argv[5], argv[6])
        if pw:
            text = text.replace(pw, "<password>")
        print(("OK " if ok else "FAIL ") + text)
        return 0 if ok else 1
    if len(argv) == 4 and argv[1] in ("offline-stage", "cancel-stage"):
        fn = offline_stage if argv[1] == "offline-stage" else cancel_stage
        ok, text = fn(argv[2], argv[3])
        print(("OK " if ok else "FAIL ") + text)
        return 0 if ok else 1
    if len(argv) == 7 and argv[1] in ("offline-verify", "cancel-verify"):
        pw = sys.stdin.read().strip()
        fn = offline_verify if argv[1] == "offline-verify" else cancel_verify
        ok, text = fn(argv[2], argv[3], pw, argv[4], argv[5], argv[6])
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
