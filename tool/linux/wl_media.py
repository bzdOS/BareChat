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

# The media helpers shared with the Android and Windows harnesses live once in tool/scenario/media_core.py; this
# module re-exports them under their old names.
sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario"))
import media_core as core  # noqa: E402

PLATFORM = "linux"
SHARED = core.SHARED  # tool/scenario/media_steps.json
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
    with open(path, "wb") as f:
        f.write(core.minimal_pdf())


def add_exif(path, make=MAKE, orientation=6):
    """Insert an APP1 Exif segment (Make + Orientation) right after SOI of a JPEG."""
    with open(path, "rb") as f:
        raw = f.read()
    with open(path, "wb") as f:
        f.write(core.with_exif(raw, make, orientation))


exif_make = core.jpeg_make
sha256_of = core.sha256_file
_run = core.run_tool


def _jpeg(path, color):
    core.make_jpeg(path, "xc:" + color)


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
        core.write_archive(p(n), "barechat media step " + run)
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
        core.make_video(p(n))
        return [dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=True)]
    if kind == "voice":
        n = _name(kind, run)
        core.make_voice(p(n))
        return [dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=True)]
    if kind == "sticker":
        n = _name(kind, run)
        core.make_sticker(p(n), "orange")
        return [dict(path=p(n), name=n, kind=ck, args=_args(kind), caption=True)]
    raise ValueError("unknown media kind: " + kind)


def console(binpath, args, pw, d, timeout=180):
    """Run bc_console with the password on stdin only. Returns (rc, stdout, stderr)."""
    dbdir = os.path.join(d, "peer-store")
    os.makedirs(dbdir, mode=0o700, exist_ok=True)
    os.chmod(dbdir, 0o700)
    env = dict(core.clean_env(os.environ), BARECHAT_DB_PATH=dbdir,
               BARECHAT_STORE_KEY=core.store_key("wl-media-store-" + os.path.basename(d.rstrip("/"))),
               BARECHAT_HS=os.environ.get("WL_HS_URL", ""))
    return core.run_console(binpath, args, pw, env, timeout)


has_send_file = core.has_send_file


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


mime_of = core.mime_of
image_size = core.image_size
app_event_matches = core.app_event_matches
check_app_media = core.check_app_media


def poll_app_media(timeline, fetch, kind, wait_s, app_part, now=time.monotonic, sleep=time.sleep):
    """core.poll_app_media over the events whose sender contains `app_part` (the app's), polled every 2 s."""
    return core.poll_app_media(timeline, fetch, kind, wait_s, now=now, sleep=sleep, app_part=app_part, poll_s=2)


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


# ---- evidence for a failed offline-verify: where did the queued send stop? ----
# Log paths (as the harness writes them): the homeserver's own log is the file tool/linux/tesths/start.sh redirects the
# server's output to, $TESTHS_DATA/hs.log; start.sh recreates it (">") at every start, so it holds the requests since the
# restart. wl_scenario.sh knows the server dir as $WL_HS_DIR (data under $WL_HS_DIR/data), so the candidates are
# $WL_HS_LOG, resolved ONCE by hs_log_path() in wl_scenario.sh (WL_HS_LOG, else $TESTHS_DATA/hs.log) and exported; no guess
# list here. A's app log during these steps is the log of the app instance running at that moment (app_log_cur, set by
# app_start: app-a1.log before the restart step, app-a2.log after it, and the media steps run after it), exported as
# WL_MEDIA_APP_LOG. The core logs to stderr (tracing fmt, UTC "...Z" stamps, ANSI colours), which app_start redirects there. WL_MEDIA_RESTART_EPOCH is the epoch second of the server start and
# WL_MEDIA_NET_DROP_S the seconds media_net_restore waited until the app dropped its no-network state.
_TS_RE = re.compile(r"(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2}:\d{2})(\.\d+)?(Z|[+-]\d{2}:?\d{2})?")
_REQ_RE = re.compile(r"\b(PUT|POST)\b\S*\s+\S*?(/send/|/upload)")
_STATUS_RE = re.compile(r"(?<![\w./:-])([1-5]\d\d)(?![\w.:-])")
_APP_RE = re.compile(r"send_queue|SendQueue|queue_resume|media_send|e2ee_guard")
# Timeline lines (the step's chronological cut of the core log): the above plus what the HTTP observer and the sync loop say.
_TL_RE = re.compile(r"send_queue|SendQueue|queue_resume|media_send|e2ee_guard|room_key_share|last requests|sync round|send queue|retry|timed out|(?i:error)|not enabled, sleeping|queue is empty, sleeping|received a request to send|shutting down|Recoverable error|Unrecoverable error|Checking if a room key needs to be shared|doesn't need to be shared|Created a to-device request carrying room keys|Created batch of to-device messages|carrying a room key or a withheld|m\.room_key and withheld|group session recipients|Rotating (?:a )?room key|Encrypting content of type|Received a `/keys/claim`|Collected user/device pairs that are missing an Olm session|Established new Olm sessions|claim left devices|recipient_refresh|held rooms|woke after budget|matrix_sdk_crypto::identities::manager")
# Lines that answer "why did the key go to nobody": never dropped by the TL_MAX cut (sync round noise and the rest still are).
_TL_KEEP_RE = re.compile(r"recipient_refresh|queue_resume|room_key_share|held rooms|woke after budget|matrix_sdk_crypto::identities::manager")
_ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
TL_MAX, TL_LINE_MAX, TL_REQ_MAX = 24, 200, 400  # all matching lines after the return, at most TL_MAX: first half + last half on overflow
_MASKS = (
    (re.compile(r"(?i)(access_token|token|password|authorization)([=:\"' ]+)(Bearer )?[^\s&\"',}]+"), r"\1\2<secret>"),
    (re.compile(r"\bsy[td]_[A-Za-z0-9_\-.]+"), "<token>"),
    (re.compile(r"[@!$#][A-Za-z0-9._=/+\-]+:[A-Za-z0-9.:\-]+"), "<id>"),
    (re.compile(r"\$[A-Za-z0-9_+/\-]{8,}"), "<id>"),
    (re.compile(r"\bb[ce]_[a-z]+_[a-z0-9]+"), "<login>"),
    (re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b"), "<IP>"),
    (re.compile(r"\"[A-Z0-9]{8,12}\""), "\"<dev>\""),  # quoted Matrix device ids in {:?} lists (Debug quotes them)
    (re.compile(r"\b[A-Za-z0-9_\-]{32,}\b"), "<blob>"),
)


def mask_evidence(text, secrets=()):
    """Mask ids, logins, tokens, IPs and long opaque strings of one log line; each secret in `secrets` too."""
    for sec in secrets:
        if sec:
            text = text.replace(sec, "<secret>")
    for rx, rep in _MASKS:
        text = rx.sub(rep, text)
    return text


def _line_epoch(line):
    """Epoch seconds of the ISO timestamp the line carries (naive = local time), or None."""
    m = _TS_RE.search(line)
    if not m:
        return None
    try:
        base = time.strptime(m.group(1) + " " + m.group(2), "%Y-%m-%d %H:%M:%S")
        frac = float(m.group(3) or 0)
        tz = m.group(4)
        if not tz:
            return time.mktime(base) + frac
        import calendar
        off = 0 if tz == "Z" else (1 if tz[0] == "+" else -1) * (int(tz[1:3]) * 3600 + int(tz[-2:]) * 60)
        return calendar.timegm(base) - off + frac
    except (ValueError, OverflowError):
        return None


def _read_lines(path):
    """(lines, None) or (None, why)."""
    if not path:
        return None, "no log path given (the scenario resolved none: WL_HS_LOG / TESTHS_DATA unset, or no app log)"
    try:
        with open(path, "r", errors="replace") as f:
            return f.read().splitlines(), None
    except (OSError, TypeError) as e:
        return None, "cannot read %s (%s)" % (path, getattr(e, "strerror", None) or "unreadable")


STAND_NO_SERVER_LOG = ("not available on the stand (the stand server writes no per-request log); "
                       "see the app's own 'last requests' tail in the app core line")


def _server_part(hs_log, since_epoch, explicit=False):
    # Stand mode: no log the scenario's own test server wrote (no path, or the derived path has no file, and WL_HS_LOG was
    # not given explicitly). The stand server is a systemd unit behind nginx; no file exists to name.
    if not explicit and not (hs_log and os.path.exists(hs_log)):
        return STAND_NO_SERVER_LOG
    lines, why = _read_lines(hs_log)
    if lines is None:
        return "unknown: " + why
    n_send = n_up = untimed = 0
    classes = {}
    for ln in lines:
        m = _REQ_RE.search(ln)
        if not m:
            continue
        ep = _line_epoch(ln)
        if ep is None:
            untimed += 1
        elif ep < since_epoch:
            continue
        if m.group(2) == "/send/":
            n_send += 1
        else:
            n_up += 1
        st = _STATUS_RE.findall(ln[m.end():])
        k = (st[-1][0] + "xx") if st else "no-status"
        classes[k] = classes.get(k, 0) + 1
    cls = ", ".join("%s=%d" % kv for kv in sorted(classes.items())) or "none"
    out = "PUT /send/: %d, POST /upload: %d since the restart (status %s)" % (n_send, n_up, cls)
    if untimed:
        out += "; %d of them untimed, counted" % untimed
    return out


def _app_part(app_log, since_epoch):
    lines, why = _read_lines(app_log)
    if lines is None:
        return "unknown: " + why
    timed = [(ln, _line_epoch(ln)) for ln in lines]
    if not any(e is not None for _, e in timed):
        return "unknown: app log has no timestamps, cannot cut at the restart"
    after = [ln for ln, e in timed if e is not None and e >= since_epoch]
    qr = sum(1 for ln in after if "queue_resume:" in ln)
    sr = sum(1 for ln in after if "sync round" in ln)
    tl = _timeline([ln for ln, e in timed if e is not None and e >= since_epoch])
    return "queue_resume lines: %d, sync round lines: %d; timeline from the network return (all matching, max %d, first+last half on overflow): %s" % (
        qr, sr, TL_MAX, " | ".join(tl) or "none")


def _timeline_line(ln):
    """One masked event: <=200 chars; a `last requests: ...` tail is kept whole up to 400 chars, after its timestamp."""
    ln = _ANSI_RE.sub("", ln).strip()
    i = ln.find("last requests")
    if i >= 0:
        m = _TS_RE.search(ln)
        ts = (m.group(0) + " ") if m and m.start() < i else ""
        return mask_evidence(ts + ln[i:])[:len(ts) + TL_REQ_MAX]
    return mask_evidence(ln)[:TL_LINE_MAX]


def _timeline(after):
    """All matching lines of `after` (already cut at the network return). Key-hand-out lines (_TL_KEEP_RE) are all kept;
    the other matching lines are cut over TL_MAX to the first TL_MAX/2 + last TL_MAX/2. Chronological order is kept."""
    hits = [ln for ln in after if _TL_RE.search(_ANSI_RE.sub("", ln))]
    keep = [bool(_TL_KEEP_RE.search(_ANSI_RE.sub("", ln))) for ln in hits]
    rest = [i for i, k in enumerate(keep) if not k]
    if len(rest) > TL_MAX:
        drop = set(rest[TL_MAX // 2:len(rest) - TL_MAX // 2])
        hits = [ln for i, ln in enumerate(hits) if i not in drop]
    return [_timeline_line(ln) for ln in hits]


def offline_evidence(hs_log, app_log, since_epoch, drop_s=None, secrets=(), hs_explicit=False):
    """Short, masked facts about where a queued send stopped after the server restart. Never raises."""
    try:
        since = float(since_epoch)
    except (TypeError, ValueError):
        why = "unknown: restart time not given"
        return "evidence: server requests %s; app core %s; no-network drop %s" % (why, why, why)
    try:
        srv = _server_part(hs_log, since, hs_explicit)
    except Exception as e:  # evidence must never hide the real failure
        srv = "unknown: %s" % type(e).__name__
    try:
        app = _app_part(app_log, since)
    except Exception as e:
        app = "unknown: %s" % type(e).__name__
    try:
        drop = "%.0fs after the server start" % float(drop_s)
    except (TypeError, ValueError):
        drop = "unknown: not measured"
    return mask_evidence("evidence: server requests %s; app core %s; no-network drop %s" % (srv, app, drop), secrets)


def _evidence_from_env(pw=""):
    hs = os.environ.get("WL_HS_LOG", "")
    return offline_evidence(hs, os.environ.get("WL_MEDIA_APP_LOG", ""), os.environ.get("WL_MEDIA_RESTART_EPOCH", ""),
                            os.environ.get("WL_MEDIA_NET_DROP_S", ""), (pw,),
                            hs_explicit=os.environ.get("WL_HS_LOG_EXPLICIT", "") == "1")


def offline_verify(app_part, user, pw, room, d, run, binpath=None, sleep=time.sleep, clock=time.monotonic,
                   wait_s=FETCH_WAIT_S):
    """Server back, no user action: the peer must get the text and the file, sha256 equal to the fixture."""
    binpath = binpath if binpath is not None else os.environ.get("WL_CONSOLE_BIN", "")
    if not binpath:
        return False, NO_BIN
    fx = offline_fixture(os.path.join(d, "app-send"), run)
    text = offline_text(run)
    t0, tev, fev, events = clock(), None, None, None
    while True:
        events = _timeline_events(binpath, user, pw, room, d)
        tev = tev or newest_app_event(events, app_part, text)
        fev = fev or newest_app_event(events, app_part, fx["name"])
        if tev and fev:
            break
        if clock() - t0 >= wait_s:
            lost = [n for n, e in (("text " + text, tev), ("file " + fx["name"], fev)) if not e]
            side_b = (app_events_summary(events, app_part, [text, fx["name"]]) if events is not None
                      else "B timeline unreadable")
            return False, "queued send never left after the reconnect within %ss: %s not in the room; %s; B side: %s" % (
                wait_s, " and ".join(lost), _evidence_from_env(pw), side_b)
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
            return False, "cancelled upload reached the room: peer timeline has %s (%s); %s" % (name, ev.get("event_id"), _evidence_from_env(pw))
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
    return core.clamp_large_size(LARGE_SIZE, limit)


def large_fixture(d, run, size):
    """wl-large-<run>.bin of exactly `size` deterministic pseudo-random bytes (chunk i = SHAKE-256 of a counter),
    written chunk by chunk, sha256 computed while writing. {path, name, sha, size}."""
    os.makedirs(d, exist_ok=True)
    n = _name("file_large", run)
    path = os.path.join(d, n)
    sha = core.write_large(path, size, LARGE_CHUNK, SHARED["large"]["seed_prefix"][PLATFORM])
    return dict(path=path, name=n, sha=sha, size=size)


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
