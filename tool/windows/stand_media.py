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
# NOT DONE: send of archive/image_exif/images_multi/voice/video_note/sticker.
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
import zipfile

KINDS = ("file", "archive", "nonlatin", "image", "image_exif", "images_multi",
         "video", "voice", "video_note", "sticker")
STEP_NAMES = tuple("media_recv_" + k for k in KINDS)
SEND_KINDS = ("file", "nonlatin", "image", "video")
SEND_STEP_NAMES = tuple("media_send_" + k for k in SEND_KINDS)
SEND_FIXTURE = {"image": "image_exif"}   # the sent photo carries EXIF Make
DIALOG_WORDS = ("file name", "имя файла")
SHEET_FILES_IDS = ("chat.attach-sheet-files",)   # ids_g name when it exists
SHEET_FILES_LABELS = ("Файлы", "Files")
BROWSE_IDS = ("chat.recent-files-browse",)
BROWSE_LABELS = ("Browse files",)
ATTACH_WAIT = 20      # seconds for the dialog to show after a click
EVENT_WAIT = 60       # seconds for the app's event to reach the room
OLD_BINARY = "peer console has no send-file (old binary)"
EXIF_MAKE = "BareChatCam"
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
    add("file", f"doc{tag}.pdf", ["--kind", "file", "--mime", "application/pdf"],
        minimal_pdf())
    zpath = p(f"pack{tag}.zip")
    with zipfile.ZipFile(zpath, "w") as z:
        z.writestr("a.txt", "bare " + tag)
    add("archive", f"pack{tag}.zip", ["--kind", "file", "--mime",
                                      "application/zip"])
    add("nonlatin", "отчёт-тест.pdf", ["--kind", "file", "--mime",
                                      "application/pdf"], minimal_pdf())
    _run(["convert", "-size", "640x480", "gradient:red-blue", p("plain.jpg")])
    with open(p("plain.jpg"), "rb") as fh:
        plain = fh.read()
    os.remove(p("plain.jpg"))
    add("image", f"photo{tag}.jpg", ["--kind", "image", "--mime", "image/jpeg",
                                     "--dims", "640x480"], plain)
    add("image_exif", f"exif{tag}.jpg", ["--kind", "image", "--mime",
                                         "image/jpeg", "--dims", "640x480"],
        with_exif(plain))
    for i in (1, 2, 3):
        add(f"images_multi{i}", f"multi{tag}{i}.jpg",
            ["--kind", "image", "--mime", "image/jpeg", "--dims", "640x480"],
            plain + bytes([i]))   # distinct bytes, still a decodable JPEG
    _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i",
          "testsrc=size=320x320:rate=10", "-t", "2", "-pix_fmt", "yuv420p",
          p(f"clip{tag}.mp4")])
    add("video", f"clip{tag}.mp4", ["--kind", "video", "--mime", "video/mp4",
                                    "--duration-ms", "2000",
                                    "--dims", "320x320"])
    add("video_note", f"clip{tag}.mp4", ["--kind", "video-note", "--mime",
                                         "video/mp4", "--duration-ms", "2000",
                                         "--dims", "320x320"])
    _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i",
          "sine=frequency=440:duration=2", "-c:a", "libopus",
          p(f"voice{tag}.ogg")])
    add("voice", f"voice{tag}.ogg", ["--kind", "voice", "--mime", "audio/ogg",
                                     "--duration-ms", "2000"])
    _run(["convert", "-size", "512x512", "xc:green", p(f"sticker{tag}.png")])
    add("sticker", f"sticker{tag}.png", ["--kind", "sticker", "--mime",
                                         "image/png", "--dims", "512x512"])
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


def send_file(sc, binary, env, room_id, item, extra=()):
    """One send-file call as B -> the parsed JSON line. The password goes in
    through stdin, never argv, and is cut out of anything kept."""
    pw = sc.secret(sc.ub)
    cmd = [binary, "send-file", sc.user(sc.ub), "-", room_id, item["path"],
           *item["args"], *extra]
    res = subprocess.run(cmd, input=pw + "\n", capture_output=True, text=True,
                         env=env, timeout=240)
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
        return [fx[f"images_multi{i}"] for i in (1, 2, 3)]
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
                             + ")")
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


def node_centre(nodes, semid):
    """Centre of the one on-screen node with this AutomationId, else None."""
    hit = [n for n in nodes if n["id"] == semid and not n["offscreen"]
           and n["box"][2] > n["box"][0] and n["box"][3] > n["box"][1]]
    if len(hit) != 1:
        return None
    b = hit[0]["box"]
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
    return res.returncode, ans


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
    ignored, kept for the callers' signature)."""
    semid = _ids_chat(name, default)
    hit = {}

    def seen():
        hit["pt"] = node_centre(nodes(), semid)
        return hit["pt"] is not None
    if poll(seen, wait):
        return hit["pt"]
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
                   "in the app's UI tree")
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


def send_step(sc, kind, nodes=None, poll=None, put=None, sleep=None,
              guest_dir=None):
    """media_send_<kind>: the app sends a fixture through the native file
    dialog, B fetches it from the app's event and compares sha256."""
    import stand_scenario as S
    poll = poll or S.poll
    sleep = sleep or time.sleep
    binary = console_binary()
    base = os.path.join(sc.out, "media")
    cdir = os.path.join(base, "console")
    os.makedirs(cdir, mode=0o700, exist_ok=True)
    env = console_env(sc, cdir)
    if not console_has_send_file(binary, env):
        raise S.StepFail(OLD_BINARY)
    fx = make_fixtures(os.path.join(base, "fixtures"), sc.run)
    item = fx[SEND_FIXTURE.get(kind, kind)]
    want = sha256_of(item["path"])
    room_id = sc._b_room_id()
    if nodes is None:
        import uia_reader
        nodes = lambda: uia_reader.read_tree(sc.ps1, getattr(sc, "say", None))
    if put is None:
        import guest_agent
        gdir = guest_dir or guest_agent.guest_tmp().rstrip("\\") + "\\media-send"
        guest_agent.guest_mkdirs(gdir)

        def put(name, blob):
            guest_agent.guest_write(gdir + "\\" + name, blob)
            return gdir + "\\" + name
    with open(item["path"], "rb") as fh:
        gpath = put(item["name"], fh.read())
    sender = f"@{sc.user(sc.ua)}:{sc.server_domain()}"
    before = {e.get("event_id") for e in app_events(sc, binary, env, room_id)}
    open_file_dialog(sc, nodes, sc.frame_a, poll, sleep)
    sc.type_a(gpath)          # Unicode typing: the Cyrillic name goes as is
    sc.gi("key", "Enter")
    sleep(2)
    send_pending(sc, nodes, sc.frame_a, poll)
    found = {}

    def arrived():
        for e in app_events(sc, binary, env, room_id):
            if e.get("sender") == sender and e.get("event_id") not in before \
                    and item["name"] in (e.get("name"), e.get("body")):
                found["id"] = e["event_id"]
                return True
        return False
    if not poll(arrived, EVENT_WAIT):
        raise S.StepFail(f"no event from the app named {item['name']} in the "
                         "room (the file dialog took the path but nothing "
                         "was sent)")
    outdir = os.path.join(base, "received-" + kind)
    os.makedirs(outdir, mode=0o700, exist_ok=True)
    rc, ans = console_json(sc, binary, env, ["fetch-media", room_id,
                                             found["id"], outdir])
    if rc != 0 or not ans.get("ok"):
        raise S.StepFail(f"peer fetch-media of the app's event failed: rc={rc}")
    if ans.get("sha256") != want:
        raise S.StepFail(f"{item['name']}: received sha256 {ans.get('sha256')}"
                         f" differs from the fixture's {want}")
    if kind == "image":
        with open(ans.get("path") or "", "rb") as fh:
            got = exif_make(fh.read())
        if got != EXIF_MAKE:
            raise S.StepFail(f"EXIF Make of the received photo is {got!r}, "
                             f"the fixture's is {EXIF_MAKE!r}")
    try:
        sc.frame_a(f"m-send-{kind}-bubble")   # the app's bubble, for the record
    except Exception:  # noqa: BLE001
        pass

