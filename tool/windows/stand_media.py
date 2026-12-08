# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_MODULE_STAND_MEDIA
# MODULE: stand_media.py
# purpose: Media steps of the Windows stand scenario: per kind, peer B sends a
#   fixture file through the bc_console `send-file` verb into the run's room
#   and the Windows app's chat must show it. On unless STAND_MEDIA=0.
# input: Scenario object (frame_a, secret, user, ub, _b_room_id, out, run, cfg)
# output: returns on OK, raises StepFail with the reason otherwise
# sideEffects: writes fixtures under <run out>/media-fixtures, runs the console
#   binary from STAND_CONSOLE_BIN with the password on stdin ("-" slot)
# usedBy: [stand_scenario.py]
#   media_send_<kind> (file, nonlatin, image, video): the app's attach button
#   opens the native file dialog; the fixture is copied to the guest, its full
#   path is typed into the dialog's file name box + Enter, the peer finds the
#   app's event in the room timeline and fetch-media's it; sha256 must equal
#   the fixture's (image: the EXIF Make too).
#   archive, image_exif: the same path (one file). images_multi: the dialog is
#   first pointed at the guest folder (path + Enter), then the three names are
#   typed quoted, space separated (the Common Item Dialog multi-select
#   syntax); the peer must get three events, each sha equal to its fixture.
#   voice: the composer button chat.chat-send-button labelled "Record voice
#   message" is clicked, the same id labelled "Stop recording" must appear
#   (else FAIL: the guest has no audio input device / microphone access is
#   denied; record_windows throws on start), ~2.5 s later it is clicked again;
#   the peer must get an m.audio with the voice flag, non-empty, audio mime.
#   sticker: composer chat.chat-composer-emoji-stickers -> chat.chat-composer-
#   sticker-entry -> sticker-manager.import-photos -> file dialog (PNG path) ->
#   name dialog "Ok" -> background dialog "Skip" -> tile sticker-manager.
#   sticker-tile named like the file; the peer must get an m.sticker whose
#   bytes decode as an image and whose sha256 equals the picked PNG's.
# NOT DONE (by design): send of video_note. The attach tile (chat.attach-
#   video-note) exists only if videoNoteSupported() (video_note.dart:29-30)
#   is true, i.e. ImagePicker().supportsImageSource(camera); on Windows
#   image_picker_windows is a CameraDelegatingImagePickerPlatform (camera
#   only with a cameraDelegate, none is set anywhere in lib/), so the app hides
#   the tile (video_note_recorder.dart:21). Receiving is media_recv_video_note.
# END_MODULE_STAND_MEDIA
import base64
import hashlib
import json
import os
import sys
import re
import struct
import subprocess
import time
import urllib.request
import zipfile

PLATFORM = "windows"
# One source for the media steps of all three stand harnesses: tool/scenario/media_steps.json (names, order, fixture
# names / mimes / sizes, large-file rule, per-platform exceptions with their reasons).
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario", "media_steps.json"),
          encoding="utf-8") as _f:
    SHARED = json.load(_f)
_STEPS = {s["name"]: s for s in SHARED["steps"]}
STEP_ORDER = tuple(SHARED["platform_order"][PLATFORM])


def _group(direction, large=False):
    return tuple(n for n in STEP_ORDER if _STEPS[n]["direction"] == direction
                 and (_STEPS[n].get("optional") == "large") == large)


KINDS = tuple(_STEPS[n]["kind"] for n in _group("recv"))
STEP_NAMES = _group("recv")
SEND_KINDS = tuple(_STEPS[n]["kind"] for n in _group("send"))
SEND_STEP_NAMES = _group("send")


def _kind(kind):
    return SHARED["kinds"][kind]


def _name(kind, run, i=1):
    return _kind(kind)["names"][PLATFORM].format(run=run, i=i)


def _args(kind):
    k = _kind(kind)
    out = ["--kind", k["console_kind"], "--mime", k["mime"]]
    if "duration_ms" in k:
        out += ["--duration-ms", str(k["duration_ms"])]
    if "dims" in k:
        out += ["--dims", k["dims"]]
    return out


SEND_FIXTURE = {"image": "image_exif"}   # the sent photo carries EXIF Make
DIALOG_WORDS = ("file name", "имя файла")
SHEET_FILES_IDS = ("chat.attach-sheet-files",)   # ids_g name when it exists
SHEET_FILES_LABELS = ("Файлы", "Files")
BROWSE_IDS = ("chat.recent-files-browse",)
BROWSE_LABELS = ("Browse files",)
ATTACH_WAIT = 20      # seconds for the dialog to show after a click
EVENT_WAIT = 60       # seconds for the app's event to reach the room
OLD_BINARY = "peer console has no send-file (old binary)"
EXIF_MAKE = SHARED["exif_make"]
RECORD_S = 2.5        # seconds the voice recording runs
STOP_TAKE_WAIT = 5    # seconds for the stop click to turn the button back to record
UI_WAIT = 20          # seconds for a dialog/sheet of the sticker flow
STICKER_TILE_WAIT = 60   # the import uploads the picture before its tile shows
# peer msgtype and accepted mime prefixes of what the app sends
APP_MSGTYPE = {k: v["msgtype"] for k, v in SHARED["app_expect"].items() if PLATFORM in v["platforms"]}
APP_MIME_OK = {k: tuple(v["mime_ok"]) for k, v in SHARED["app_expect"].items()   # m4a is ISO media: `file` may say video/mp4
               if PLATFORM in v["platforms"]}
OFFLINE_STEP_NAMES = tuple(n for n in STEP_ORDER if _STEPS[n]["direction"] in ("offline", "cancel"))
OFFLINE_PENDING_WAIT = 20   # seconds for the pending marks to show while cut
OFFLINE_PROBE_S = 10        # peer must NOT see the sends during the cut
CANCEL_BUBBLE_WAIT = 30     # seconds for the cancel control on the pending bubble
CANCEL_GONE_WAIT = 10       # seconds for the cancelled bubble to go
CANCEL_PEER_WAIT = 20       # bounded wait on B's timeline for a file that must not come
CANCEL_SIZE = SHARED["cancel_bytes"][PLATFORM]    # the cut holds the upload; size only costs guest transfer time
# large file (100 MiB + 1), planned by default with the media steps; SCENARIO_MEDIA_LARGE=0 turns it off: it moves
# 200 MiB through the stand. Same constants and content as the Android scenario
# (tool/android_scenario/media_fixtures.py: LARGE_SIZE, LARGE_CHUNK, LARGE_WAIT_S).
LARGE_ENV = "SCENARIO_MEDIA_LARGE"
LARGE_STEP_NAMES = _group("recv", True) + _group("send", True)
LARGE_SIZE = SHARED["large"]["size_bytes"]
LARGE_CHUNK = SHARED["large"]["chunk_bytes"]
LARGE_WAIT_S = SHARED["large"]["wait_s"]
LARGE_SEED = SHARED["large"]["seed_prefix"][PLATFORM]
ARB_FILES = ("intl_en.arb", "intl_ru.arb")
# kinds whose bubble carries the file name as text; the others show a preview
# and the bubble itself is the evidence
NAME_KINDS = ("file", "archive")


def enabled(environ):
    v = environ.get("STAND_MEDIA", "")
    if v not in ("", "0", "1"):
        import stand_scenario as S
        raise S.StepFail("STAND_MEDIA must be unset, 0 (off) or 1 (on), got %r" % v)
    return v != "0"


CONSOLE_VARS = ("STAND_CONSOLE_BIN", "BC_CONSOLE_BIN", "PB_CONSOLE_BIN")


def console_binary():
    """First set of STAND_CONSOLE_BIN, BC_CONSOLE_BIN, PB_CONSOLE_BIN; must be an executable file."""
    import stand_scenario as S
    for name in CONSOLE_VARS:
        path = os.environ.get(name, "")
        if path:
            if not (os.path.isfile(path) and os.access(path, os.X_OK)):
                raise S.StepFail("%s=%s is not an executable file" % (name, path))
            return path
    raise S.StepFail("STAND_MEDIA is on but none of %s is set" % ", ".join(CONSOLE_VARS))


def large_enabled(environ):
    if not enabled(environ):
        return False
    v = environ.get(LARGE_ENV, "")
    if v not in ("", "0", "1"):
        import stand_scenario as S
        raise S.StepFail("%s must be unset, 0 (off) or 1 (on), got %r" % (LARGE_ENV, v))
    return v != "0"


def large_step_names(environ):
    return LARGE_STEP_NAMES if large_enabled(environ) else ()


def media_step_names(environ):
    """Every media step this harness runs, in order (STAND_MEDIA=0 none, SCENARIO_MEDIA_LARGE=0 no large steps):
    what Scenario.steps in stand_scenario.py appends."""
    if not enabled(environ):
        return ()
    big = large_enabled(environ)
    return tuple(n for n in STEP_ORDER if big or n not in LARGE_STEP_NAMES)


def step_runner(name):
    """fn(sc) running the media step `name`; the module functions are looked up at call time."""
    st = _STEPS[name]
    if name not in STEP_ORDER:
        raise KeyError(name)
    if name in LARGE_STEP_NAMES:
        return (lambda sc: large_recv_step(sc)) if st["direction"] == "recv" else (lambda sc: large_send_step(sc))
    if st["direction"] == "recv":
        return lambda sc, kind=st["kind"]: recv_step(sc, kind)
    if st["direction"] == "send":
        return lambda sc, kind=st["kind"]: send_step(sc, kind)
    if st["direction"] == "offline":
        return lambda sc: offline_step(sc)
    return lambda sc: cancel_step(sc)


def _http_get_json(url, token, timeout=30):
    """GET url with B's bearer token -> parsed JSON (no proxy, like stand_scenario.api)."""
    req = urllib.request.Request(url, method="GET")
    req.add_header("Authorization", "Bearer " + token)
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with op.open(req, timeout=timeout) as resp:
        return json.loads(resp.read() or b"{}")


def large_size(sc):
    """Bytes of the large fixture: LARGE_SIZE, clamped to m.upload.size of the stand
    homeserver (/_matrix/media/v3/config, read with B's token) when it states one.
    Read once per run and kept on sc. Same rule as large_size in tool/linux/wl_media.py.
    Returns the size; the note naming size and limit is large_note(sc)."""
    kept = getattr(sc, "_large_size_kept", None)
    if kept is not None:
        return kept[0]
    limit, why = None, ""
    try:
        base = sc.cfg["STAND_HOMESERVER"].rstrip("/")
        tok = getattr(sc, "b_tok", None) or sc._b_login()
        js = _http_get_json(base + "/_matrix/media/v3/config", tok)
        v = js.get("m.upload.size")
        if isinstance(v, int) and not isinstance(v, bool) and v > 0:
            limit = v
        else:
            why = "the server states no m.upload.size"
    except Exception as exc:
        why = f"cannot read it: {exc}"
    size = min(LARGE_SIZE, limit) if limit else LARGE_SIZE
    if limit:
        note = f"size {size} bytes, server upload limit {limit} bytes"
    else:
        note = f"size {size} bytes, server upload limit unknown ({why})"
    sc._large_size_kept = (size, note)
    getattr(sc, "say", lambda t: None)("large file: " + note)
    return size


def large_note(sc):
    large_size(sc)
    return sc._large_size_kept[1]


def write_large(path, size=LARGE_SIZE, chunk=LARGE_CHUNK):
    """Deterministic content of exactly `size` bytes, chunk by chunk. Copy of
    write_large in tool/android_scenario/media_fixtures.py: chunk i is
    SHAKE-256(b"barechat-large-<i>"). Returns the sha256, computed while writing."""
    h, left, i = hashlib.sha256(), size, 0
    with open(path, "wb") as f:
        while left > 0:
            b = hashlib.shake_256((LARGE_SEED + "%d" % i).encode()).digest(min(chunk, left))
            f.write(b)
            h.update(b)
            left -= len(b)
            i += 1
    return h.hexdigest()


def step_names(environ):
    return STEP_NAMES if enabled(environ) else ()


def sha256_of(path):
    with open(path, "rb") as fh:
        return hashlib.sha256(fh.read()).hexdigest()


def minimal_pdf():
    body = b"%PDF-1.4\n"
    offs = []
    for obj in (b"<< /Type /Catalog /Pages 2 0 R >>",
                b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>"):
        offs.append(len(body))
        body += b"%d 0 obj\n%s\nendobj\n" % (len(offs), obj)
    xref = len(body)
    body += b"xref\n0 4\n0000000000 65535 f \n"
    for o in offs:
        body += b"%010d 00000 n \n" % o
    body += b"trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % xref
    return body


def exif_segment(make=EXIF_MAKE):
    """An APP1 Exif segment with Orientation=1 and a Make tag."""
    mk = make.encode() + b"\0"
    # TIFF header (big endian), IFD0 with 2 entries: Make(0x010f), Orientation
    ifd_off = 8
    n = 2
    data_off = ifd_off + 2 + n * 12 + 4
    ifd = struct.pack(">H", n)
    ifd += struct.pack(">HHII", 0x010F, 2, len(mk), data_off)
    ifd += struct.pack(">HHIHH", 0x0112, 3, 1, 1, 0)
    ifd += struct.pack(">I", 0)
    tiff = b"MM\0\x2a" + struct.pack(">I", ifd_off) + ifd + mk
    payload = b"Exif\0\0" + tiff
    return b"\xff\xe1" + struct.pack(">H", len(payload) + 2) + payload


def with_exif(jpeg, make=EXIF_MAKE):
    return jpeg[:2] + exif_segment(make) + jpeg[2:]


def exif_make(data):
    """The Make string of the Exif APP1 segment in JPEG bytes, or None."""
    i = data.find(b"Exif\0\0")
    if i < 0:
        return None
    m = re.search(rb"([ -~]{3,40})\0", data[i + 6:i + 600])
    return m.group(1).decode() if m else None


def _run(cmd):
    res = subprocess.run(cmd, capture_output=True, timeout=120)
    if res.returncode != 0:
        raise RuntimeError(f"{cmd[0]} failed")


def make_fixtures(outdir, tag):
    """kind -> dict(path, name, args) of every fixture, written under outdir."""
    os.makedirs(outdir, mode=0o700, exist_ok=True)
    p = lambda n: os.path.join(outdir, n)
    fx = {}

    def add(kind, name, args, data=None):
        path = p(name)
        if data is not None:
            with open(path, "wb") as fh:
                fh.write(data)
        fx[kind] = {"path": path, "name": name, "args": args}
    add("file", _name("file", tag), _args("file"), minimal_pdf())
    zpath = p(_name("archive", tag))
    with zipfile.ZipFile(zpath, "w") as z:
        z.writestr("a.txt", "bare " + tag)
    add("archive", _name("archive", tag), _args("archive"))
    add("nonlatin", _name("nonlatin", tag), _args("nonlatin"), minimal_pdf())
    _run(["convert", "-size", "640x480", "gradient:red-blue", p("plain.jpg")])
    with open(p("plain.jpg"), "rb") as fh:
        plain = fh.read()
    os.remove(p("plain.jpg"))
    add("image", _name("image", tag), _args("image"), plain)
    add("image_exif", _name("image_exif", tag), _args("image_exif"),
        with_exif(plain))
    for i in range(1, _kind("images_multi")["count"][PLATFORM] + 1):
        add(f"images_multi{i}", _name("images_multi", tag, i),
            _args("images_multi"),
            plain + bytes([i]))   # distinct bytes, still a decodable JPEG
    _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i",
          "testsrc=size=320x320:rate=10", "-t", "2", "-pix_fmt", "yuv420p",
          p(_name("video", tag))])
    add("video", _name("video", tag), _args("video"))
    add("video_note", _name("video_note", tag), _args("video_note"))
    _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i",
          "sine=frequency=440:duration=2", "-c:a", "libopus",
          p(_name("voice", tag))])
    add("voice", _name("voice", tag), _args("voice"))
    _run(["convert", "-size", "512x512", "xc:green", p(_name("sticker", tag))])
    add("sticker", _name("sticker", tag), _args("sticker"))
    return fx


def store_key(run):
    return base64.b64encode(
        hashlib.sha256(("stand-media-store-" + run).encode()).digest()).decode()


def console_env(sc, console_dir):
    env = dict(sc.env)
    for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY",
              "ALL_PROXY", "all_proxy"):
        env.pop(k, None)
    env.update(BARECHAT_DB_PATH=console_dir, BARECHAT_STORE_KEY=store_key(sc.run),
               BARECHAT_HS=sc.cfg["STAND_HOMESERVER"].rstrip("/"))
    return env


def console_has_send_file(binary, env):
    res = subprocess.run([binary], capture_output=True, text=True, env=env,
                         timeout=30)
    return "send-file" in (res.stdout + res.stderr)


def send_file(sc, binary, env, room_id, item, extra=(), timeout=240):
    """One send-file call as B -> the parsed JSON line. The password goes in
    through stdin, never argv, and is cut out of anything kept."""
    pw = sc.secret(sc.ub)
    cmd = [binary, "send-file", sc.user(sc.ub), "-", room_id, item["path"],
           *item["args"], *extra]
    res = subprocess.run(cmd, input=pw + "\n", capture_output=True, text=True,
                         env=env, timeout=timeout)
    last = (res.stdout or "").strip().splitlines()
    try:
        ans = json.loads(last[-1]) if last else {}
    except ValueError:
        ans = {}
    if res.returncode != 0 or not ans.get("ok"):
        why = "queued, not confirmed in time" if ans.get("queued") \
            else f"rc={res.returncode}"
        raise_fail(f"peer send-file failed: {why}")
    return ans


def raise_fail(reason):
    import stand_scenario
    raise stand_scenario.StepFail(reason)


def items_for(kind, fx):
    if kind == "images_multi":
        return [fx[f"images_multi{i}"]
                for i in range(1, _kind("images_multi")["count"][PLATFORM] + 1)]
    return [fx[kind]]


def bubble_boxes(nodes):
    """Boxes of the message bubbles on screen (id chat.message-bubble,
    message_bubble.dart:2936): a new message changes the set."""
    sid = _ids_chat("message-bubble", "chat.message-bubble")
    return frozenset(n["box"] for n in nodes if n["id"] == sid
                     and not n["offscreen"]
                     and n["box"][2] > n["box"][0]
                     and n["box"][3] > n["box"][1])


def name_shown(nodes, name):
    """Some on-screen node of the app carries the file's name in its
    accessible name (case-insensitive)."""
    want = name.lower()
    return any(want in n["name"].lower() for n in nodes
               if not n["offscreen"] and n["box"][2] > n["box"][0]
               and n["box"][3] > n["box"][1])


def recv_step(sc, kind, nodes=None, poll=None):
    """media_recv_<kind>: B sends, the app's chat must show it. Read through
    UI Automation only: the file's name in a node's accessible name, or (for
    kinds that print no name) a changed set of message bubbles; nodes() -> the
    UIA node list of a fresh read."""
    import stand_scenario as S
    import uia_reader
    nodes = nodes or (lambda: sc.uia_nodes(f"media_recv_{kind}"))
    poll = poll or S.poll
    binary = console_binary()
    base = os.path.join(sc.out, "media")
    cdir = os.path.join(base, "console")
    os.makedirs(cdir, mode=0o700, exist_ok=True)
    env = console_env(sc, cdir)
    if not console_has_send_file(binary, env):
        raise S.StepFail(OLD_BINARY)
    fx = make_fixtures(os.path.join(base, "fixtures"), sc.run)
    room_id = sc._b_room_id()
    notes = []
    for item in items_for(kind, fx):
        before = bubble_boxes(nodes())
        ans = send_file(sc, binary, env, room_id, item)
        want = sha256_of(item["path"])
        if ans.get("sha256") != want:
            raise S.StepFail(f"{item['name']}: sha256 the peer reports "
                             f"differs from the fixture's")
        seen = {}

        def shown(item=item, before=before):
            ns = nodes()
            seen["last"] = ns
            if name_shown(ns, item["name"]):
                seen["how"] = "name"
                return True
            if kind not in NAME_KINDS and bubble_boxes(ns) != before:
                seen["how"] = "bubble"
                return True
            return False
        if not poll(shown, sc.cfg["sync_wait"] * 2):
            raise S.StepFail(f"{item['name']} did not appear in the app's "
                             "chat (UIA: no node named like it"
                             + ("" if kind in NAME_KINDS else
                                ", no new message bubble")
                             + "); named nodes seen: ["
                             + uia_reader.visible_names(seen.get("last", []), width=120)
                             + "]")
        notes.append(seen["how"])
    if "bubble" in notes:
        sc.say(f"media_recv_{kind}: evidence is the new message bubble, not "
               "the file name (preview bubbles carry no name)")


# -- send direction: the app sends, the peer fetches -------------------------
def _ids_chat(name, default):
    """Semantics id of a `chat` widget from ids_g.py, or the default."""
    try:
        import uia_reader
        import importlib.util
        spec = importlib.util.spec_from_file_location("ids_g", uia_reader.IDS_PATH)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.SEMANTICS_IDS["chat"].get(name, default)
    except Exception:  # noqa: BLE001
        return default


LAST_MISS = ""   # why the latest node_centre missed + the read's counts


def node_centre(nodes, semid):
    """Centre of the one on-screen node of this widget (AutomationId, else
    its accessible name under MSAA: uia_reader.unique_node_by_id), else None."""
    import uia_reader
    global LAST_MISS
    node, why = uia_reader.unique_node_by_id(nodes, semid)
    if node is None:
        LAST_MISS = f"{why}; {getattr(uia_reader, 'LAST_STATS', '')}"
        return None
    b = node["box"]
    return ((b[0] + b[2]) // 2, (b[1] + b[3]) // 2)


def dialog_shown(nodes):
    """The native file dialog is up: a node of the app's process (the Common
    Item Dialog is a window of it) is named "File name" / "Имя файла"."""
    return any(w in n["name"].lower() for n in nodes for w in DIALOG_WORDS)


def console_json(sc, binary, env, args, timeout=240):
    """One console verb as B, password on stdin -> (rc, last JSON line)."""
    cmd = [binary, args[0], sc.user(sc.ub), "-", *args[1:]]
    res = subprocess.run(cmd, input=sc.secret(sc.ub) + "\n",
                         capture_output=True, text=True, env=env,
                         timeout=timeout)
    last = (res.stdout or "").strip().splitlines()
    try:
        ans = json.loads(last[-1]) if last else {}
    except ValueError:
        ans = {}
    global LAST_CONSOLE_ERR
    err = (res.stderr or "").strip().splitlines()
    LAST_CONSOLE_ERR = console_err_note(ans, err[-1] if err else "")
    return res.returncode, ans


LAST_CONSOLE_ERR = ""   # the latest console verb's error, masked, for reasons


def console_err_note(ans, stderr_last):
    """' error=<answer's error> stderr=<last stderr line>' of a console verb,
    whitespace collapsed, each cut to 160 chars, then IPv4 addresses (<ip>),
    room/user/event ids (<id>) and logins masked; '' when neither is there."""
    import stand_scenario
    out = ""
    for key, val in (("error", ans.get("error") if isinstance(ans, dict)
                      else None), ("stderr", stderr_last)):
        if val:
            val = " ".join(str(val).split())[:160]
            val = re.sub(r"\b\d{1,3}(\.\d{1,3}){3}\b", "<ip>", val)
            val = re.sub(r"[!@$][A-Za-z0-9_=+/-]{6,}(:[^\s,;)\]]+)?", "<id>",
                         val)
            out += f" {key}={stand_scenario.mask_app_log(val)}"
    return out


def app_events(sc, binary, env, room_id):
    rc, ans = console_json(sc, binary, env, ["timeline", room_id, "40"])
    if rc != 0 or not ans.get("ok"):
        raise_fail(f"peer timeline failed: rc={rc}")
    return ans.get("events", [])


def _say(sc, text):
    say = getattr(sc, "say", None)
    if say:
        say(text)


def find_widget(sc, nodes, frame, poll, name, default, labels, wait=10):
    """Centre of a `chat` widget to click, by its UIA id only (a sheet may
    still be animating in, so the id is polled up to `wait` s). None on a miss:
    the caller fails the step; no frame/OCR search (labels and frame are
    ignored, kept for the callers' signature).

    A miss over a collapsed reader tree (uia_reader.tree_collapsed: a few
    nodes under a live window while the UI stays drawn) is named as such in
    LAST_MISS, so the step reason tells a dead accessibility tree from a
    missing widget. No relaunch: an app whose tree dies is a defect a screen
    reader user meets, and the step must fail on it."""
    global LAST_MISS
    semid = _ids_chat(name, default)
    hit = {}

    def seen():
        hit["nodes"] = nodes()
        hit["pt"] = node_centre(hit["nodes"], semid)
        return hit["pt"] is not None
    if poll(seen, wait):
        return hit["pt"]
    import uia_reader
    last = hit.get("nodes") or ()
    if uia_reader.tree_collapsed(last):
        LAST_MISS = (f"reader tree collapsed: {len(last)} node(s) under a "
                     f"live window; {LAST_MISS}")
    _say(sc, f"{name}: UIA missed: id {semid} not found "
             f"[{getattr(sys.modules.get('uia_reader'), 'LAST_STATS', '')}]")
    return None


def open_file_dialog(sc, nodes, frame, poll, sleep):
    """The app's route to the native dialog: attach button -> attach sheet
    "Files" -> recent-files sheet "Browse files…" -> Common Item Dialog.
    Each widget by its UIA id; raises naming the first one missing."""
    attach = find_widget(sc, nodes, frame, poll, "chat-composer-attach-file",
                         "chat.chat-composer-attach-file", ())
    if attach is None:
        raise_fail("attach button (chat.chat-composer-attach-file) not found "
                   f"in the app's UI tree [{LAST_MISS}]")
    sc.click(attach)
    sleep(1)
    files = find_widget(sc, nodes, frame, poll, "attach-sheet-files",
                        SHEET_FILES_IDS[0], SHEET_FILES_LABELS)
    if files is None:
        raise_fail("Files entry (chat.attach-sheet-files) not found in the "
                   "attach sheet")
    sc.click(files)
    sleep(1)
    browse = find_widget(sc, nodes, frame, poll, "recent-files-browse",
                         BROWSE_IDS[0], BROWSE_LABELS)
    if browse is None:
        raise_fail("Browse files (chat.recent-files-browse) not found in the "
                   "recent files sheet")
    sc.click(browse)
    if not poll(lambda: dialog_shown(nodes()), ATTACH_WAIT):
        raise_fail("file dialog never opened after Browse files")


def send_pending(sc, nodes, frame, poll):
    """The picked file is staged above the composer; the send button sends it."""
    pt = find_widget(sc, nodes, frame, poll, "chat-send-button",
                     "chat.chat-send-button", ())
    if pt is None:
        raise_fail("send button (chat.chat-send-button) not found after the "
                   "file dialog closed")
    sc.click(pt)


def arb_strings(keys, root=None):
    """The app's own label per key in the English and Russian arb files."""
    root = root or os.path.dirname(os.path.dirname(os.path.dirname(
        os.path.abspath(__file__))))
    out = []
    for f in ARB_FILES:
        with open(os.path.join(root, "lib", "l10n", f), encoding="utf-8") as fh:
            arb = json.load(fh)
        out += [arb[k] for k in keys]
    return out


def _visible(n):
    return (not n["offscreen"] and n["box"][2] > n["box"][0]
            and n["box"][3] > n["box"][1])


def named_node(nodes, labels, semid=None, exact=False):
    """First on-screen node (of AutomationId semid when given) whose accessible
    name is one of / contains one of labels, case-insensitive; None on a miss.
    exact: the whole name must equal a label ("Skip" must not hit "Skip all").
    Under MSAA no node carries any AutomationId: when none carries semid, a
    non-empty label matches by name alone (a Button-type hit first, else the
    first hit), and labels [""] (id-only lookup) go to
    uia_reader.unique_node_by_id (NAME_SPECS name, exactly one hit)."""
    low = [x.lower() for x in labels]
    by_id = semid is not None and any(
        _visible(n) and n["id"] == semid for n in nodes)
    if semid is not None and not by_id and not any(low):
        import uia_reader
        return uia_reader.unique_node_by_id(nodes, semid)[0]
    hits = []
    for n in nodes:
        if not _visible(n) or (by_id and n["id"] != semid):
            continue
        nm = n["name"].strip().lower()
        if any(nm == x if exact else x in nm for x in low):
            hits.append(n)
    if semid is not None and not by_id:
        # by name alone for a control: a text node with the same name (a hover
        # tooltip's bubble, which the Windows tree can keep after the overlay
        # is gone) is not the control; a click there misses it (07.12 voice)
        buttons = [n for n in hits if "Button" in n.get("type", "")]
        if buttons:
            return buttons[0]
    return hits[0] if hits else None


def _centre(n):
    b = n["box"]
    return ((b[0] + b[2]) // 2, (b[1] + b[3]) // 2)


def _screen_summary(nodes, limit=8):
    """A few on-screen ids/names, to say in a failure what the app showed."""
    seen = [(n["id"] or n["name"])[:40] for n in nodes
            if _visible(n) and (n["id"] or n["name"])]
    return ", ".join(seen[:limit]) or "nothing named"


def wait_node(nodes, poll, labels, semid=None, exact=False, wait=UI_WAIT):
    """Poll the UIA tree until a node matches (named_node); it or None."""
    hit = {}

    def seen():
        hit["n"] = named_node(nodes(), labels, semid, exact)
        return hit["n"] is not None
    poll(seen, wait)
    return hit.get("n")


def check_app_media(kind, ans, fx=None):
    """'' when the peer's fetch-media answer for the app's event is right for
    voice/sticker, else the reason (type, voice flag, size, mime, decode, sha)."""
    want = APP_MSGTYPE[kind]
    if ans.get("msgtype") != want:
        return "peer event is %s, expected %s" % (ans.get("msgtype"), want)
    if kind == "voice" and ans.get("voice") is not True:
        return "m.audio event has no voice flag"
    if not isinstance(ans.get("size"), int) or ans["size"] <= 0:
        return "downloaded content is empty (size %r)" % ans.get("size")
    path = ans.get("path") or ""
    mime = subprocess.run(["file", "--mime-type", "-b", path],
                          capture_output=True, text=True,
                          timeout=30).stdout.strip()
    if not any(mime == m or (m.endswith("/") and mime.startswith(m))
               for m in APP_MIME_OK[kind]):
        return "mime of the downloaded %s is %r, expected one of %s" % (
            kind, mime, "/".join(APP_MIME_OK[kind]))
    if kind == "sticker":
        r = subprocess.run(["identify", "-format", "%w %h", path + "[0]"],
                           capture_output=True, text=True, timeout=30)
        try:
            w, h = (int(x) for x in r.stdout.split()[:2])
        except ValueError:
            w = h = 0
        if w <= 0 or h <= 0:
            return "downloaded sticker does not decode as an image"
        if fx is not None and ans.get("sha256") != fx:
            return "sticker sha256 mismatch: picked %s, peer fetched %s" % (
                fx, ans.get("sha256"))
    return ""


def peer_app_media(sc, binary, env, room_id, sender, before, kind, poll,
                   outdir, wait=EVENT_WAIT):
    """Peer side: the first event of the app (sender) not in `before` that
    fetch-media reads as the app's `kind` (m.audio+voice / m.sticker). Events
    that are another kind are not fetched twice; a failed fetch (not decrypted
    yet) is retried. The fetch-media answer, or None."""
    os.makedirs(outdir, mode=0o700, exist_ok=True)
    seen, found, last = set(), {}, {}

    def got():
        for e in app_events(sc, binary, env, room_id):
            eid = e.get("event_id") or ""
            if e.get("sender") != sender or eid in before or eid in seen \
                    or not eid.startswith("$"):
                continue
            rc, ans = console_json(sc, binary, env,
                                   ["fetch-media", room_id, eid, outdir])
            if rc == 0 and ans.get("ok") and \
                    ans.get("msgtype") == APP_MSGTYPE[kind]:
                found["ans"] = dict(ans, path=fetched_path(ans, outdir))
                return True
            last.update(ans if isinstance(ans, dict) else {})
            if rc == 0 and ans.get("ok") or ans.get("error") == "not_media":
                seen.add(eid)
        return False
    poll(got, wait)
    if "ans" not in found and last.get("error"):
        _say(sc, f"media_send_{kind}: last peer fetch error: {last['error']}")
    return found.get("ans")


def _setup(sc, kind):
    import stand_scenario as S
    binary = console_binary()
    base = os.path.join(sc.out, "media")
    cdir = os.path.join(base, "console")
    os.makedirs(cdir, mode=0o700, exist_ok=True)
    env = console_env(sc, cdir)
    if not console_has_send_file(binary, env):
        raise S.StepFail(OLD_BINARY)
    fx = make_fixtures(os.path.join(base, "fixtures"), sc.run)
    return binary, env, base, fx


def _guest_put(guest_dir):
    import guest_agent
    gdir = guest_dir or guest_agent.guest_tmp().rstrip("\\") + "\\media-send"
    guest_agent.guest_mkdirs(gdir)

    def put(name, blob):
        guest_agent.guest_write(gdir + "\\" + name, blob)
        return gdir + "\\" + name
    return put


def _split_path(path):
    """(folder, name) of a guest path with either separator."""
    i = max(path.rfind("\\"), path.rfind("/"))
    return path[:i], path[i + 1:]


def send_step(sc, kind, nodes=None, poll=None, put=None, sleep=None,
              guest_dir=None):
    """media_send_<kind>: the app sends and B fetches it from the app's event.
    File kinds go through the native file dialog (images_multi: three names at
    once) and sha256 is compared with the fixture's; voice and sticker use the
    app's own recorder / sticker flow."""
    import stand_scenario as S
    poll = poll or S.poll
    sleep = sleep or time.sleep
    binary, env, base, fx = _setup(sc, kind)
    room_id = sc._b_room_id()
    if nodes is None:
        import uia_reader
        nodes = lambda: uia_reader.read_tree(sc.ps1, getattr(sc, "say", None))
    sender = f"@{sc.user(sc.ua)}:{sc.server_domain()}"
    before = {e.get("event_id") for e in app_events(sc, binary, env, room_id)}
    outdir = os.path.join(base, "received-" + kind)
    if kind == "voice":
        send_voice(sc, nodes, poll, sleep)
        ans = peer_app_media(sc, binary, env, room_id, sender, before, kind,
                             poll, outdir)
        verdict_app(kind, ans, None)
    elif kind == "sticker":
        item = fx["sticker"]
        gpath = put_fixture(item, put, guest_dir)
        send_sticker(sc, nodes, poll, sleep, gpath, item["name"])
        ans = peer_app_media(sc, binary, env, room_id, sender, before, kind,
                             poll, outdir)
        verdict_app(kind, ans, sha256_of(item["path"]))
    else:
        send_files(sc, kind, nodes, poll, sleep, put, guest_dir, fx, binary,
                   env, room_id, sender, before, outdir)
    try:
        sc.frame_a(f"m-send-{kind}-bubble")   # the app's bubble, for the record
    except Exception:  # noqa: BLE001
        pass


def fetched_path(ans, outdir):
    """Where fetch-media wrote the file: its reported path, else (a console
    older than the path field, which writes <outdir>/<name>) that file."""
    return ans.get("path") or os.path.join(
        outdir, _split_path(str(ans.get("name") or ""))[1])


def put_fixture(item, put, guest_dir):
    put = put or _guest_put(guest_dir)
    with open(item["path"], "rb") as fh:
        return put(item["name"], fh.read())


def verdict_app(kind, ans, want_sha):
    import stand_scenario as S
    if ans is None:
        raise S.StepFail(f"peer saw no {kind} from the app within {EVENT_WAIT}"
                         " s (no event of the app that fetch-media reads as "
                         f"{APP_MSGTYPE[kind]})")
    why = check_app_media(kind, ans, want_sha)
    if why:
        raise S.StepFail(why)


def send_voice(sc, nodes, poll, sleep):
    """Record button -> stop button -> (the peer checks). Fails with the
    audio-device reason when the recorder never starts."""
    import stand_scenario as S
    rec = arb_strings(["chatInputRecordVoiceTooltip"])
    stop = arb_strings(["chatInputStopRecordingTooltip"])
    sid = _ids_chat("chat-send-button", "chat.chat-send-button")
    btn = wait_node(nodes, poll, rec, sid, wait=10)
    if btn is None:
        raise S.StepFail("record button not found: no %s labelled %s in the "
                         "app's UI tree (%s)" % (sid, "/".join(rec),
                                                 _screen_summary(nodes())))
    sc.click(_centre(btn))
    btn = wait_node(nodes, poll, stop, sid)
    if btn is None:
        ns = nodes()
        hints = [n["name"][:80] for n in ns if _visible(n) and any(
            w in n["name"].lower() for w in ("microph", "audio", "record",
                                             "error", "микроф", "ошибк"))]
        raise S.StepFail(
            "recording did not start: no %s labelled %s after clicking record"
            " - the guest has no audio input device (or microphone access is "
            "denied); record_windows throws on start. App shows: %s" % (
                sid, "/".join(stop), "; ".join(hints) or _screen_summary(ns)))
    sleep(RECORD_S)
    btn = named_node(nodes(), stop, sid) or btn
    at = _centre(btn)
    sc.click(at)
    if wait_node(nodes, poll, rec, sid, wait=STOP_TAKE_WAIT) is None:
        raise S.StepFail(
            "stop click did not take: %s still labelled %s %d s after "
            "clicking it at (%d,%d); the app kept recording" % (
                sid, "/".join(stop), STOP_TAKE_WAIT, at[0], at[1]))


def send_sticker(sc, nodes, poll, sleep, gpath, name):
    """Composer sticker entry -> import from photo -> the PNG -> name dialog ->
    skip background removal -> the pack's tile is clicked (sends it)."""
    import stand_scenario as S
    steps = [("sticker control", "chat-composer-emoji-stickers",
              "chat.chat-composer-emoji-stickers"),
             ("Stickers menu entry", "chat-composer-sticker-entry",
              "chat.chat-composer-sticker-entry")]
    for what, key, default in steps:
        semid = _ids_chat(key, default)
        n = wait_node(nodes, poll, [""], semid, wait=10)
        if n is None:
            raise S.StepFail("%s not found: no %s in the app's UI tree (%s)"
                             % (what, semid, _screen_summary(nodes())))
        sc.click(_centre(n))
        sleep(1)
    imp_id = _sticker_id("import-photos")
    imp = wait_node(nodes, poll, [""], imp_id)
    if imp is None:
        # The lookup's own verdict (hits by id, hits by name) and every named
        # node with its type: a sheet that opened but whose button the name
        # lookup refused says why, instead of a bare "did not open".
        import uia_reader
        ns = nodes()
        why = uia_reader.unique_node_by_id(ns, imp_id)[1] or "found on re-read"
        raise S.StepFail("import-photos control not found: %s; named nodes: "
                         "[%s]" % (why, uia_reader.visible_names(ns, width=60)))
    sc.click(_centre(imp))
    if not poll(lambda: dialog_shown(nodes()), ATTACH_WAIT):
        raise S.StepFail("file dialog never opened after import from photo")
    sc.type_a(gpath)
    sc.gi("key", "Enter")
    ok = wait_node(nodes, poll, ["Ok"], exact=True)
    if ok is None:
        raise S.StepFail("pack name dialog has no Ok button (%s)" % (
            _screen_summary(nodes())))
    sc.click(_centre(ok))
    skip = arb_strings(["skip"])
    replace = arb_strings(["replace"])
    ns = []

    def dialog_up():
        ns[:] = nodes()
        return named_node(ns, skip, exact=True) or \
            named_node(ns, replace, exact=True)
    poll(dialog_up, UI_WAIT)
    if named_node(ns, skip, exact=True) is None and \
            named_node(ns, replace, exact=True) is not None:
        # the pack name is taken by an earlier run: replace, the question follows
        sc.click(_centre(named_node(ns, replace, exact=True)))
    sk = wait_node(nodes, poll, skip, exact=True)
    if sk is None:
        raise S.StepFail("background-removal dialog has no Skip button (%s)"
                         % _screen_summary(nodes()))
    sc.click(_centre(sk))
    tile = wait_node(nodes, poll, [name], _sticker_id("sticker-tile"),
                     wait=STICKER_TILE_WAIT)
    if tile is None:
        raise S.StepFail("imported sticker tile not found: no %s named like "
                         "%s (%s)" % (_sticker_id("sticker-tile"), name,
                                      _screen_summary(nodes())))
    sc.click(_centre(tile))


def _sticker_id(name):
    """Semantics id of a `sticker-manager` widget from ids_g.py, or the default."""
    default = "sticker-manager." + name
    try:
        import uia_reader
        import importlib.util
        spec = importlib.util.spec_from_file_location("ids_g", uia_reader.IDS_PATH)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod.SEMANTICS_IDS["sticker-manager"].get(name, default)
    except Exception:  # noqa: BLE001
        return default


def send_files(sc, kind, nodes, poll, sleep, put, guest_dir, fx, binary, env,
               room_id, sender, before, outdir):
    """File kinds: pick through the native dialog, send, the peer fetches each
    event and compares sha256 (image kinds: the EXIF Make too)."""
    import stand_scenario as S
    items = items_for(SEND_FIXTURE.get(kind, kind), fx)
    put = put or _guest_put(guest_dir)
    gpaths = []
    for item in items:
        with open(item["path"], "rb") as fh:
            gpaths.append(put(item["name"], fh.read()))
    open_file_dialog(sc, nodes, sc.frame_a, poll, sleep)
    if len(gpaths) == 1:
        sc.type_a(gpaths[0])      # Unicode typing: the Cyrillic name goes as is
        sc.gi("key", "Enter")
    else:
        # multi-select: point the dialog at the folder, then quoted names
        folder = _split_path(gpaths[0])[0]
        sc.type_a(folder)
        sc.gi("key", "Enter")
        sleep(1)
        sc.type_a(" ".join('"%s"' % _split_path(g)[1] for g in gpaths))
        sc.gi("key", "Enter")
    sleep(2)
    send_pending(sc, nodes, sc.frame_a, poll)
    os.makedirs(outdir, mode=0o700, exist_ok=True)
    for item in items:
        want = sha256_of(item["path"])
        found = {}

        def arrived(item=item, found=found):
            for e in app_events(sc, binary, env, room_id):
                if e.get("sender") == sender and \
                        e.get("event_id") not in before and \
                        item["name"] in (e.get("name"), e.get("body")):
                    found["id"] = e["event_id"]
                    return True
            return False
        if not poll(arrived, EVENT_WAIT):
            raise S.StepFail(f"no event from the app named {item['name']} in "
                             "the room (the file dialog took the path but "
                             "nothing was sent)")
        rc, ans = console_json(sc, binary, env, ["fetch-media", room_id,
                                                 found["id"], outdir])
        if rc != 0 or not ans.get("ok"):
            raise S.StepFail("peer fetch-media of the app's event failed: "
                             f"rc={rc}{LAST_CONSOLE_ERR}")
        if ans.get("sha256") != want:
            raise S.StepFail(f"{item['name']}: received sha256 "
                             f"{ans.get('sha256')} differs from the "
                             f"fixture's {want}")
        if kind in ("image", "image_exif"):
            with open(fetched_path(ans, outdir), "rb") as fh:
                got = exif_make(fh.read())
            if got != EXIF_MAKE:
                raise S.StepFail(f"EXIF Make of the received photo is "
                                 f"{got!r}, the fixture's is {EXIF_MAKE!r}")


# --- offline send and cancelled upload -------------------------------------
def offline_fixture(base, run, kind):
    """A file only this step sends: kind "offline" (a few KB, a PDF) or
    "cancel" (CANCEL_SIZE bytes of a stable pseudo-random stream)."""
    os.makedirs(base, mode=0o700, exist_ok=True)
    if kind == "offline":
        name = SHARED["offline_names"][PLATFORM]["offline"].format(run=run)
        data = minimal_pdf() + b"%% offline " + run.encode() + b"\n"
    else:
        name = SHARED["offline_names"][PLATFORM]["cancel"].format(run=run)
        data = b"".join(hashlib.shake_256(b"cancel-%d" % i).digest(65536)
                        for i in range(CANCEL_SIZE // 65536))
    path = os.path.join(base, name)
    with open(path, "wb") as fh:
        fh.write(data)
    return {"path": path, "name": name, "args": ["--kind", "file"]}


def _pending_labels():
    return [x.rstrip("\u2026.").strip()
            for x in arb_strings(["chatViewWaitingToSend"])]


def _failed_labels():
    return [x.rstrip("\u2026.").strip()
            for x in arb_strings(["chatViewNotSentTapToRetry"])]


def _count_named(nodes, labels):
    low = [x.lower() for x in labels]
    return sum(1 for n in nodes if _visible(n)
               and any(x in n["name"].lower() for x in low))


def _cut_around(sc, body):
    """net_cut, body(), net_restore ALWAYS. A body failure wins over a
    restore failure (that one is only said)."""
    import stand_scenario as S
    sc.net_cut()
    try:
        body()
    except BaseException:
        try:
            sc.net_restore()
        except Exception as exc:  # noqa: BLE001
            _say(sc, f"net_restore after a failed step also failed: {exc}")
        raise
    sc.net_restore()


def _pick_and_send(sc, nodes, poll, sleep, gpath):
    open_file_dialog(sc, nodes, sc.frame_a, poll, sleep)
    sc.type_a(gpath)
    sc.gi("key", "Enter")
    sleep(2)
    send_pending(sc, nodes, sc.frame_a, poll)


def _peer_has(sc, binary, env, room_id, sender, before, item=None, text=None):
    """The event of A not in `before` with the file's name / the text, or None."""
    for e in app_events(sc, binary, env, room_id):
        if e.get("sender") != sender or e.get("event_id") in before:
            continue
        if item is not None and item["name"] in (e.get("name"), e.get("body")):
            return e
        if text is not None and e.get("body") == text:
            return e
    return None


def _offline_setup(sc, kind):
    import stand_scenario as S
    binary = console_binary()
    base = os.path.join(sc.out, "media")
    cdir = os.path.join(base, "console")
    os.makedirs(cdir, mode=0o700, exist_ok=True)
    env = console_env(sc, cdir)
    if not console_has_send_file(binary, env):
        raise S.StepFail(OLD_BINARY)
    fx = offline_fixture(os.path.join(base, "fixtures"), sc.run, kind)
    return binary, env, base, fx


def offline_step(sc, nodes=None, poll=None, put=None, sleep=None,
                 guest_dir=None):
    """media_offline_send: with A's network cut, A sends a text and a small
    file; both show as waiting (not failed), the peer sees neither during the
    cut; after net_restore both reach B by themselves, the file's sha256 equals
    the fixture's."""
    import stand_scenario as S
    poll = poll or S.poll
    sleep = sleep or time.sleep
    binary, env, base, fx = _offline_setup(sc, "offline")
    room_id = sc._b_room_id()
    if nodes is None:
        import uia_reader
        nodes = lambda: uia_reader.read_tree(sc.ps1, getattr(sc, "say", None))
    sender = f"@{sc.user(sc.ua)}:{sc.server_domain()}"
    before = {e.get("event_id") for e in app_events(sc, binary, env, room_id)}
    text = f"offline text {sc.run}"
    gpath = put_fixture(fx, put, guest_dir)

    def offline():
        _pick_and_send(sc, nodes, poll, sleep, gpath)
        sc.type_composer(text)
        sc.gi("key", "Enter")
        pend = _pending_labels()

        def shown():
            ns = nodes()
            return (name_shown(ns, fx["name"]) and name_shown(ns, text)
                    and _count_named(ns, pend) >= 2)
        if not poll(shown, OFFLINE_PENDING_WAIT):
            ns = nodes()
            raise S.StepFail(
                "while offline the text and the file did not both show as "
                f"waiting to send (screen had: {_screen_summary(ns)})")
        if _count_named(nodes(), _failed_labels()):
            raise S.StepFail("a message shows as failed (Not sent) while "
                             "offline: it must stay queued")
        if poll(lambda: _peer_has(sc, binary, env, room_id, sender, before,
                                  fx, text) is not None, OFFLINE_PROBE_S):
            raise S.StepFail("a message reached the room while A's network "
                             "was cut")
    _cut_around(sc, offline)
    found = {}

    def arrived():
        for key, kw in (("file", {"item": fx}), ("text", {"text": text})):
            if key not in found:
                e = _peer_has(sc, binary, env, room_id, sender, before, **kw)
                if e:
                    found[key] = e
        return len(found) == 2
    if not poll(arrived, EVENT_WAIT):
        missing = [k for k in ("text", "file") if k not in found]
        raise S.StepFail("queued send did not go out by itself after the "
                         f"network came back within {EVENT_WAIT} s: "
                         f"{' and '.join(missing)} never reached the room")
    outdir = os.path.join(base, "received-offline")
    os.makedirs(outdir, mode=0o700, exist_ok=True)
    rc, ans = console_json(sc, binary, env, ["fetch-media", room_id,
                                             found["file"]["event_id"], outdir])
    if rc != 0 or not ans.get("ok"):
        raise S.StepFail(f"peer fetch-media of the queued file failed: rc={rc}")
    want = sha256_of(fx["path"])
    if ans.get("sha256") != want:
        raise S.StepFail(f"{fx['name']}: received sha256 {ans.get('sha256')} "
                         f"differs from the fixture's {want}")


def cancel_step(sc, nodes=None, poll=None, put=None, sleep=None,
                guest_dir=None):
    """media_cancel_upload: A sends a CANCEL_SIZE file with the network cut
    (the upload cannot finish: the bubble stays pending), cancels it with the
    bubble's own control, the bubble goes, and after net_restore B gets no
    event for that file within CANCEL_PEER_WAIT s."""
    import stand_scenario as S
    poll = poll or S.poll
    sleep = sleep or time.sleep
    binary, env, base, fx = _offline_setup(sc, "cancel")
    room_id = sc._b_room_id()
    if nodes is None:
        import uia_reader
        nodes = lambda: uia_reader.read_tree(sc.ps1, getattr(sc, "say", None))
    sender = f"@{sc.user(sc.ua)}:{sc.server_domain()}"
    before = {e.get("event_id") for e in app_events(sc, binary, env, room_id)}
    gpath = put_fixture(fx, put, guest_dir)

    def cancelling():
        _pick_and_send(sc, nodes, poll, sleep, gpath)
        cid = _ids_chat("cancel-upload", "chat.cancel-upload")
        hit = {}

        def ctl():
            hit["ns"] = nodes()
            hit["pt"] = node_centre(hit["ns"], cid)
            return hit["pt"] is not None
        if not poll(ctl, CANCEL_BUBBLE_WAIT):
            raise S.StepFail(f"cancel control ({cid}) not found on the "
                             f"pending bubble of {fx['name']} [{LAST_MISS}] "
                             f"(screen had: "
                             f"{_screen_summary(nodes())})")
        # The tree lists cache-extent items the MSAA bridge does not flag
        # offscreen: a control below the chat list is "found" but a click
        # there does nothing. That is the app not showing its newest own
        # message, so fail with that reason (no scrolling, no retry).
        import uia_reader
        bounds = uia_reader.viewport_bounds(
            hit["ns"], _ids_chat("message-list", "chat.message-list"))
        out = uia_reader.outside_bounds(hit["pt"], bounds)
        if out is not None:
            raise S.StepFail(
                f"cancel control of {fx['name']} is outside the visible "
                f"{out[0]} (centre {hit['pt']}, {out[0]} box {tuple(out[1])}): "
                f"the chat did not scroll to the new pending bubble")
        sc.click(hit["pt"])
        if not poll(lambda: not name_shown(nodes(), fx["name"]),
                    CANCEL_GONE_WAIT):
            raise S.StepFail(f"the bubble of {fx['name']} is still shown "
                             f"{CANCEL_GONE_WAIT} s after Cancel upload")
    _cut_around(sc, cancelling)
    if poll(lambda: _peer_has(sc, binary, env, room_id, sender, before,
                              fx) is not None, CANCEL_PEER_WAIT):
        raise S.StepFail(f"cancelled upload reached the room: the peer "
                         f"sees {fx['name']}")


# --- large file (on by default; SCENARIO_MEDIA_LARGE=0 turns it off) -----------------------------------
def large_fixture(base, run, size=None):
    """The 100 MiB + 1 file (or the server's smaller upload limit) on the host (peer side); item like make_fixtures'."""
    os.makedirs(base, mode=0o700, exist_ok=True)
    name = _name("file_large", run)
    path = os.path.join(base, name)
    sha = write_large(path, LARGE_SIZE if size is None else size, LARGE_CHUNK)
    return {"path": path, "name": name, "sha256": sha,
            "args": _args("file_large")}


def large_recv_step(sc, nodes=None, poll=None):
    """media_recv_file_large: B sends the large file; the app's chat must show
    a node named like it within LARGE_WAIT_S (UIA only; the same check as
    recv_step "file", a longer wait only)."""
    import stand_scenario as S
    nodes = nodes or (lambda: sc.uia_nodes("media_recv_file_large"))
    poll = poll or S.poll
    binary = console_binary()
    base = os.path.join(sc.out, "media")
    cdir = os.path.join(base, "console")
    os.makedirs(cdir, mode=0o700, exist_ok=True)
    env = console_env(sc, cdir)
    if not console_has_send_file(binary, env):
        raise S.StepFail(OLD_BINARY)
    size = large_size(sc)
    item = large_fixture(os.path.join(base, "fixtures"), sc.run, size)
    # the console waits only MEDIA_SEND_WAIT (20 s) for the server's echo unless --wait says
    # otherwise; a large upload gets the step's own budget, and the process a little more
    t0 = time.monotonic()
    try:
        ans = send_file(sc, binary, env, sc._b_room_id(), item,
                        extra=("--wait", str(LARGE_WAIT_S)),
                        timeout=LARGE_WAIT_S + 60)
    except S.StepFail as e:
        raise S.StepFail(f"{e} after {time.monotonic() - t0:.1f} s "
                         f"({large_note(sc)})") from None
    getattr(sc, "say", lambda t: None)(
        f"peer sent {item['name']} in {time.monotonic() - t0:.1f} s")
    if ans.get("sha256") != item["sha256"]:
        raise S.StepFail(f"{item['name']}: sha256 the peer reports differs "
                         "from the fixture's")
    if not poll(lambda: name_shown(nodes(), item["name"]), LARGE_WAIT_S):
        raise S.StepFail(f"{item['name']} ({large_note(sc)}) did not appear "
                         f"in the app's chat within {LARGE_WAIT_S} s (UIA: no "
                         "node named like it)")


# SHAKE-256 (Keccak-f[1600]) in C# for the guest: it has no python, and the
# file must be made there (100 MiB is not pushed through the agent).
GUEST_GEN_CS = r"""
using System; using System.IO; using System.Text; using System.Security.Cryptography;
public static class BcLarge {
  static readonly ulong[] RC = {0x0000000000000001UL,0x0000000000008082UL,0x800000000000808aUL,0x8000000080008000UL,0x000000000000808bUL,0x0000000080000001UL,0x8000000080008081UL,0x8000000000008009UL,0x000000000000008aUL,0x0000000000000088UL,0x0000000080008009UL,0x000000008000000aUL,0x000000008000808bUL,0x800000000000008bUL,0x8000000000008089UL,0x8000000000008003UL,0x8000000000008002UL,0x8000000000000080UL,0x000000000000800aUL,0x800000008000000aUL,0x8000000080008081UL,0x8000000000008080UL,0x0000000080000001UL,0x8000000080008008UL};
  static readonly int[] ROT = {1,3,6,10,15,21,28,36,45,55,2,14,27,41,56,8,25,43,62,18,39,61,20,44};
  static readonly int[] PI = {10,7,11,17,18,3,5,16,8,21,24,4,15,23,19,13,12,2,20,14,22,9,6,1};
  static ulong Rol(ulong x, int n) { return (x << n) | (x >> (64 - n)); }
  static void F(ulong[] st) {
    ulong[] bc = new ulong[5];
    for (int r = 0; r < 24; r++) {
      for (int i = 0; i < 5; i++) bc[i] = st[i] ^ st[i+5] ^ st[i+10] ^ st[i+15] ^ st[i+20];
      for (int i = 0; i < 5; i++) { ulong t = bc[(i+4)%5] ^ Rol(bc[(i+1)%5], 1); for (int j = 0; j < 25; j += 5) st[j+i] ^= t; }
      ulong u = st[1];
      for (int i = 0; i < 24; i++) { int j = PI[i]; ulong b0 = st[j]; st[j] = Rol(u, ROT[i]); u = b0; }
      for (int j = 0; j < 25; j += 5) { for (int i = 0; i < 5; i++) bc[i] = st[j+i]; for (int i = 0; i < 5; i++) st[j+i] ^= (~bc[(i+1)%5]) & bc[(i+2)%5]; }
      st[0] ^= RC[r];
    }
  }
  static byte[] Shake(byte[] msg, int n) {
    byte[] blk = new byte[136]; Array.Copy(msg, blk, msg.Length); blk[msg.Length] ^= 0x1f; blk[135] ^= 0x80;
    ulong[] st = new ulong[25];
    for (int i = 0; i < 17; i++) st[i] = BitConverter.ToUInt64(blk, i * 8);
    byte[] outb = new byte[n]; int o = 0;
    while (true) {
      F(st);
      for (int i = 0; i < 136 && o < n; i++) outb[o++] = (byte)(st[i / 8] >> (8 * (i % 8)));
      if (o >= n) return outb;
    }
  }
  public static string Run(string path, long size, int chunk) {
    using (SHA256 h = SHA256.Create())
    using (FileStream f = new FileStream(path, FileMode.Create, FileAccess.Write)) {
      long left = size; long i = 0;
      while (left > 0) {
        int n = (int)Math.Min((long)chunk, left);
        byte[] b = Shake(Encoding.ASCII.GetBytes("__SEED__" + i), n);
        f.Write(b, 0, n); h.TransformBlock(b, 0, n, null, 0);
        left -= n; i++;
      }
      h.TransformFinalBlock(new byte[0], 0, 0);
      return BitConverter.ToString(h.Hash).Replace("-", "").ToLower();
    }
  }
}
"""


def guest_gen_script(gpath, size=None, chunk=LARGE_CHUNK):
    """PowerShell for the guest: compile the generator into E: (TEMP), write
    the file at gpath (an E:\\ path), print `SHA256=<hex>`."""
    import guest_agent
    size = LARGE_SIZE if size is None else size
    return (guest_agent.SESSION1_TEMP_PS + "\n$ErrorActionPreference = 'Stop'\n"
            "Add-Type -TypeDefinition @'\n" + GUEST_GEN_CS.replace("__SEED__", LARGE_SEED).strip() + "\n'@\n"
            "$sha = [BcLarge]::Run(" + guest_agent.ps_quote(gpath) +
            f", {size}, {chunk})\n"
            "Write-Output \"SHA256=$sha\"\n")


def _guest_generate(gdir, name, size=None, chunk=LARGE_CHUNK):
    """Make the deterministic file in the guest folder gdir -> (path, sha256
    the guest computed). Raises StepFail when the script fails."""
    import stand_scenario as S
    import guest_agent
    guest_agent.guest_mkdirs(guest_agent.SESSION1_TEMP, gdir)
    gpath = gdir + "\\" + name
    rc, text = guest_agent.guest_ps(guest_gen_script(gpath, size, chunk),
                                    timeout=600)
    m = re.search(r"SHA256=([0-9a-f]{64})", text or "")
    if rc != 0 or not m:
        raise S.StepFail("generating the large file on the guest failed: "
                         f"rc={rc} {' '.join((text or '').split())[-200:]}")
    return gpath, m.group(1)


def large_send_step(sc, nodes=None, poll=None, sleep=None, generate=None,
                    guest_dir=None):
    """media_send_file_large: the file is generated ON the guest (E:), the app
    sends it through the file dialog, the peer fetches the event and its
    sha256 must equal the deterministic one (also the guest's own sha)."""
    import stand_scenario as S
    import guest_agent
    poll = poll or S.poll
    sleep = sleep or time.sleep
    binary = console_binary()
    base = os.path.join(sc.out, "media")
    cdir = os.path.join(base, "console")
    os.makedirs(cdir, mode=0o700, exist_ok=True)
    env = console_env(sc, cdir)
    if not console_has_send_file(binary, env):
        raise S.StepFail(OLD_BINARY)
    room_id = sc._b_room_id()
    if nodes is None:
        import uia_reader
        nodes = lambda: uia_reader.read_tree(sc.ps1, getattr(sc, "say", None))
    name = _name("file_large", sc.run)
    size = large_size(sc)
    want = expected_large_sha(size)
    gdir = guest_dir or guest_agent.guest_tmp().rstrip("\\") + "\\media-send"
    gpath, gsha = (generate or (lambda g, n: _guest_generate(g, n, size)))(gdir, name)
    if not gpath.upper().startswith("E:\\"):
        raise S.StepFail(f"large file would be on {gpath}, not on E:")
    if gsha != want:
        raise S.StepFail(f"the guest's large file ({large_note(sc)}) has sha256 {gsha}, "
                         f"expected {want}: generator differs")
    sender = f"@{sc.user(sc.ua)}:{sc.server_domain()}"
    before = {e.get("event_id") for e in app_events(sc, binary, env, room_id)}
    open_file_dialog(sc, nodes, sc.frame_a, poll, sleep)
    sc.type_a(gpath)
    sc.gi("key", "Enter")
    sleep(2)
    send_pending(sc, nodes, sc.frame_a, poll)
    found = {}

    def arrived():
        for e in app_events(sc, binary, env, room_id):
            if e.get("sender") == sender and e.get("event_id") not in before \
                    and name in (e.get("name"), e.get("body")):
                found["id"] = e["event_id"]
                return True
        return False
    if not poll(arrived, LARGE_WAIT_S):
        raise S.StepFail(f"no event from the app named {name} in the room "
                         f"within {LARGE_WAIT_S} s")
    outdir = os.path.join(base, "received-file_large")
    os.makedirs(outdir, mode=0o700, exist_ok=True)
    rc, ans = console_json(sc, binary, env,
                           ["fetch-media", room_id, found["id"], outdir],
                           timeout=LARGE_WAIT_S)
    if rc != 0 or not ans.get("ok"):
        raise S.StepFail("peer fetch-media of the app's large event failed: "
                         f"rc={rc}")
    if ans.get("sha256") != want:
        raise S.StepFail(f"{name}: received sha256 {ans.get('sha256')} "
                         f"differs from the sent file's {want}")


_EXPECTED = {}


def expected_large_sha(size=None):
    """sha256 of the deterministic file of `size` bytes (default LARGE_SIZE), computed on the host (not written)."""
    size = LARGE_SIZE if size is None else size
    key = (size, LARGE_CHUNK)
    if key not in _EXPECTED:
        h, left, i = hashlib.sha256(), size, 0
        while left > 0:
            b = hashlib.shake_256((LARGE_SEED + "%d" % i).encode()).digest(
                min(LARGE_CHUNK, left))
            h.update(b)
            left -= len(b)
            i += 1
        _EXPECTED[key] = h.hexdigest()
    return _EXPECTED[key]
