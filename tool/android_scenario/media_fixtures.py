# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_MEDIA_FIXTURES
# purpose: Media steps of the Android scenario (on by default; SCENARIO_MEDIA=0 turns them off): run-time fixtures
#   per kind, the recv steps (peer sends, the phone shows), the send steps (share intent into
#   the app, peer fetches and compares sha256) and the auto-save-to-gallery step.
# input: a Runner-like object `r` with dev (Device), rooms, peer_full(), peer_env.
# output: steps return (ok, evidence_name, note) like every other step.
# sideEffects: fixtures are written under <run dir>/media-fixtures; adb push to /sdcard/Download.
# END_MEDIA_FIXTURES

import hashlib
import json
import re
import shlex
import os
import struct
import subprocess
import time
import zipfile

import scenario_lib as lib

PLATFORM = "android"
# One source for the media steps of all three stand harnesses: tool/scenario/media_steps.json (names, order, fixture
# names / mimes / sizes, large-file rule, per-platform exceptions with their reasons).
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario", "media_steps.json"),
          encoding="utf-8") as _f:
    SHARED = json.load(_f)
_STEPS = {s["name"]: s for s in SHARED["steps"]}
STEP_ORDER = tuple(SHARED["platform_order"][PLATFORM])


def _kinds(direction, large=False, app=None):
    return [_STEPS[n]["kind"] for n in STEP_ORDER if _STEPS[n]["direction"] == direction
            and (_STEPS[n].get("optional") == "large") == large
            and (app is None or (_STEPS[n]["kind"] in SHARED["app_flow_kinds"]) == app)]


KINDS = _kinds("recv")
SEND_KINDS = _kinds("send", app=False)
APP_SEND_KINDS = _kinds("send", app=True)
LARGE_KINDS = _kinds("send", large=True)  # planned by default with the media steps; SCENARIO_MEDIA_LARGE=0 turns them off (moves 200 MiB through the stand)
LARGE_SIZE = SHARED["large"]["size_bytes"]
LARGE_CHUNK = SHARED["large"]["chunk_bytes"]
LARGE_WAIT_S = SHARED["large"]["wait_s"]
LARGE_SEED = SHARED["large"]["seed_prefix"][PLATFORM]


def step_names(large_on=True):
    """The media steps this harness runs, in order; large_on=False leaves out the large-file steps (SCENARIO_MEDIA_LARGE=0).
    Scenario.media_plan builds its plan from exactly this list."""
    return [n for n in STEP_ORDER if large_on or _STEPS[n].get("optional") != "large"]


# kind -> (bc_console --kind, file name, mime)
SPEC = {k: (v["console_kind"], v["names"][PLATFORM].format(run="", i=1), v["mime"])
        for k, v in SHARED["kinds"].items()}
EXIF_MAKE = SHARED["exif_make"]
OLD_BINARY = "peer console has no send-file (old binary)"
APP_ACTIVITY = lib.APP_PKG + "/.MainActivity"
DOWNLOAD = "/sdcard/Download"
# Gal (media_autosave.dart, album 'BareChat') stores photos AND videos under Pictures/BareChat:
# gal 2.3.3 GalPlugin.createContentValues: `isImage || album != null ? DIRECTORY_PICTURES : DIRECTORY_MOVIES`,
# so with album 'BareChat' a VIDEO also lands in Pictures/BareChat (Movies/BareChat is only for album-less saves).
ALBUM_DIRS = {"image": "/sdcard/Pictures/BareChat", "video": "/sdcard/Pictures/BareChat"}
BUBBLE_WAIT_S = 60
FETCH_WAIT_S = 60
AUTOSAVE_WAIT_S = 60
AFTER_REDACT_WAIT_S = 8


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def write_large(path, size=LARGE_SIZE, chunk=LARGE_CHUNK):
    """Deterministic content of exactly `size` bytes, written chunk by chunk (never whole in
    memory): chunk i is SHAKE-256(b"barechat-large-<i>"), so the sha256 is stable between runs.
    Returns the sha256, computed while writing."""
    h, left, i = hashlib.sha256(), size, 0
    with open(path, "wb") as f:
        while left > 0:
            b = hashlib.shake_256((LARGE_SEED + "%d" % i).encode()).digest(min(chunk, left))
            f.write(b)
            h.update(b)
            left -= len(b)
            i += 1
    return h.hexdigest()


# purpose: Bytes of the large fixture: LARGE_SIZE, clamped to the server's upload limit (m.upload.size)
#   when it states one. A missing, zero or malformed limit leaves LARGE_SIZE.
def large_size(limit=None):
    try:
        lim = int(limit) if limit not in (None, "") and not isinstance(limit, bool) else 0
    except (TypeError, ValueError):
        lim = 0
    return min(LARGE_SIZE, lim) if lim > 0 else LARGE_SIZE


# purpose: (size, why) of the large fixture for this run. The peer asks the stand once per run
#   (`peer.py uploadlimit`, its own login, GET /_matrix/media/v3/config) and the answer is kept on the
#   runner. why names the size and the limit; when the limit cannot be read it says so (never a pass
#   dressed up as a measured limit).
def large_plan(r):
    got = getattr(r, "_large_limit", None)
    if got is None:
        ok, out = r.peer_full("uploadlimit")
        j = last_json(out)
        if ok and j.get("ok") is True and "limit" in j:
            got = ("none", None) if j["limit"] in (None, 0) else ("limit", j["limit"])
            if got[0] == "limit" and (not isinstance(got[1], int) or isinstance(got[1], bool) or got[1] < 0):
                got = ("unknown", "malformed limit %r" % (j["limit"],))
        else:
            got = ("unknown", j.get("error") or "peer uploadlimit gave no answer")
        try:
            r._large_limit = got
        except AttributeError:
            pass
    kind, val = got
    if kind == "limit":
        size = large_size(val)
        if size == val:
            return size, "size %d = server limit %d" % (size, val)
        return size, "size %d = LARGE_SIZE, server limit %d is larger" % (size, val)
    if kind == "none":
        return LARGE_SIZE, "size %d = LARGE_SIZE, server states no upload limit" % LARGE_SIZE
    return LARGE_SIZE, "size %d = LARGE_SIZE, server upload limit unknown (%s)" % (LARGE_SIZE, val)


def minimal_pdf():
    objs = [b"<</Type/Catalog/Pages 2 0 R>>", b"<</Type/Pages/Kids[3 0 R]/Count 1>>",
            b"<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>"]
    out, offs = b"%PDF-1.4\n", []
    for i, o in enumerate(objs, 1):
        offs.append(len(out))
        out += b"%d 0 obj\n" % i + o + b"\nendobj\n"
    x = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    out += b"".join(b"%010d 00000 n \n" % o for o in offs)
    return out + b"trailer\n<</Size %d/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)


def exif_app1(make=EXIF_MAKE):
    """APP1 segment: little-endian TIFF, IFD0 with Make (0x010F) and Orientation (0x0112)."""
    mk = make.encode() + b"\0"
    ifd_off = 8
    data_off = ifd_off + 2 + 2 * 12 + 4
    ifd = struct.pack("<H", 2)
    ifd += struct.pack("<HHII", 0x010F, 2, len(mk), data_off)
    ifd += struct.pack("<HHIHH", 0x0112, 3, 1, 6, 0)
    ifd += struct.pack("<I", 0)
    tiff = b"II*\0" + struct.pack("<I", ifd_off) + ifd + mk
    body = b"Exif\0\0" + tiff
    return b"\xff\xe1" + struct.pack(">H", len(body) + 2) + body


def jpeg_make(data):
    """Make string of the first Exif APP1 segment of a JPEG, or None (own parser of the bytes)."""
    i = data.find(b"Exif\0\0")
    if i < 0 or data[:2] != b"\xff\xd8":
        return None
    t = data[i + 6:]
    le = t[:2] == b"II"
    e = "<" if le else ">"
    try:
        off = struct.unpack(e + "I", t[4:8])[0]
        n = struct.unpack(e + "H", t[off:off + 2])[0]
        for k in range(n):
            tag, typ, cnt, val = struct.unpack(e + "HHII", t[off + 2 + k * 12: off + 14 + k * 12])
            if tag == 0x010F:
                raw = t[val:val + cnt] if cnt > 4 else struct.pack(e + "I", val)[:cnt]
                return raw.split(b"\0")[0].decode("latin-1")
    except struct.error:
        return None
    return None


def _run(cmd):
    r = subprocess.run(cmd, capture_output=True, timeout=120)
    if r.returncode != 0:
        raise RuntimeError("%s failed: %s" % (cmd[0], r.stderr.decode("utf-8", "replace")[-200:]))


def make_fixture(kind, outdir, name=None, size=None):
    """Write the fixture of `kind` into outdir. Returns dict(path, name, mime, sha256, kind).
    `size` only applies to file_large (default LARGE_SIZE)."""
    cons_kind, fname, mime = SPEC[kind]
    fname = name or fname
    os.makedirs(outdir, exist_ok=True)
    p = os.path.join(outdir, fname)
    if kind in ("file", "nonlatin"):
        open(p, "wb").write(minimal_pdf())
    elif kind == "file_large":
        write_large(p, LARGE_SIZE if size is None else size)
    elif kind == "archive":
        with zipfile.ZipFile(p, "w") as z:
            z.writestr("a.txt", "media fixture archive\n")
    elif kind in ("image", "image_exif", "images_multi"):
        _run(["convert", "-size", "640x480", "gradient:blue-red", p])
        if kind == "image_exif":
            d = open(p, "rb").read()
            open(p, "wb").write(d[:2] + exif_app1() + d[2:])
    elif kind == "sticker":
        _run(["convert", "-size", "512x512", "xc:green", p])
    elif kind in ("video", "video_note"):
        _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i",
              "testsrc=size=320x320:rate=10", "-t", "2", "-pix_fmt", "yuv420p", p])
    elif kind == "voice":
        _run(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i",
              "sine=frequency=440:duration=2", "-c:a", "libopus", p])
    return {"path": p, "name": fname, "mime": mime, "kind": kind, "cons_kind": cons_kind,
            "sha256": sha256_file(p)}


def fixtures_for(kind, outdir, size=None):
    fx = [make_fixture(kind, outdir, size=size) if size is not None else make_fixture(kind, outdir)]
    if kind == "images_multi":
        for i in range(2, SHARED["kinds"][kind]["count"][PLATFORM] + 1):
            fx.append(make_fixture(kind, outdir, SHARED["kinds"][kind]["names"][PLATFORM].format(run="", i=i)))
    return fx


def console_has_send_file(binary, run=subprocess.run):
    """Usage text of the peer console (printed on stderr with no args) must name send-file."""
    try:
        r = run([binary], capture_output=True, text=True, timeout=30)
    except Exception:
        return False
    return "send-file" in ((r.stderr or "") + (r.stdout or ""))


def last_json(text):
    for line in reversed((text or "").strip().splitlines()):
        if line.strip().startswith("{"):
            try:
                v = json.loads(line)
                if isinstance(v, dict):
                    return v
            except ValueError:
                pass
    return {}


def _marker_count(nodes, kind):
    if kind in ("image", "image_exif", "images_multi"):
        needles = [s.lower() for s in lib.arb_strings(["chatViewViewFullImageLabel"])]
        return sum(1 for n in nodes if lib.visible(n) and any(s in n["desc"].lower() for s in needles))
    if kind == "video_note":
        return sum(1 for n in nodes if "video-note-bubble" in n["rid"])
    return 0


def bubble_state(nodes, kind, names, markers_before):
    """(ok, why): a visible bubble of this kind. Each file name is in a visible node, or (kinds
    whose bubble may not print the name) the kind's marker count grew."""
    missing = [n for n in names
               if not any(lib.visible(x) and (n in x["text"] or n in x["desc"]) for x in nodes)]
    if not missing:
        return True, ""
    if _marker_count(nodes, kind) > markers_before and len(names) == 1:
        return True, ""
    return False, "no %s bubble with file name %s on screen" % (kind, ", ".join(missing))


def _need_new_binary(r):
    binary = r.peer_env.get("BC_CONSOLE_BIN", "")
    return not (binary and console_has_send_file(binary))


def _peer_send(r, key, fx):
    ok, out = r.peer_full("sendfile", key, fx["path"], fx["cons_kind"], fx["mime"])
    j = last_json(out)
    return ok and j.get("ok") is True, j


def step_recv(r, kind, key="enc"):
    if _need_new_binary(r):
        return False, "-", OLD_BINARY
    d = r.dev
    size, size_why = large_plan(r) if kind in LARGE_KINDS else (None, "")
    fixes = fixtures_for(kind, os.path.join(d.outdir, "media-fixtures"), size)
    before = _marker_count(d.nodes(), kind)
    events = []
    for fx in fixes:
        ok, j = _peer_send(r, key, fx)
        if not ok:
            return False, "-", "peer sendfile failed for %s (%s)%s" % (fx["name"], j.get("error", "no ok"),
                                                                       "; " + size_why if size_why else "")
        events.append(j)
    names = [fx["name"] for fx in fixes]
    box = {"why": ""}

    def pred(ns):
        ok, box["why"] = bubble_state(ns, kind, names, before)
        return ok
    ns = d.wait_for(pred, LARGE_WAIT_S if kind in LARGE_KINDS else BUBBLE_WAIT_S)
    blind = lambda n: n == [] and bool(getattr(d, "dump_failures", None))
    for _ in range(3):
        if not blind(ns) or pred(ns):
            break
        time.sleep(3)
        ns = d.nodes()
    name, ns2 = d.evidence("media-recv-" + kind)
    ok = pred(ns2) or pred(ns)
    if not ok:
        if blind(ns2):
            return False, name, "phone screen unreadable: uiautomator dump failed"
        return False, name, box["why"]
    return True, name, "peer sent %s (sha256 %s)%s" % (",".join(names), ",".join(f["sha256"][:12] for f in fixes),
                                                      "; " + size_why if size_why else "")


# --- send: share intent -----------------------------------------------------
def _push(dev, fixture):
    target = "%s/%s" % (DOWNLOAD, fixture["name"])
    dev.adb("push", fixture["path"], target)
    return target


class ShareError(Exception):
    """share_to_app could not hand the fixture to the app; str() is the step's failure reason."""


MEDIA_ID_TRIES = 5
MEDIA_ID_PAUSE_S = 1
# Poll pauses of waits on a file in the album / the saved file (the bound stays the *_WAIT_S one).
AUTOSAVE_POLL_S = 0.5
SAVE_FILE_POLL_S = 0.5
SAVE_RECHECK_S = 3  # pause between the two diagnostic reads of a mismatching saved file


def _settle(d, pred, secs, interval_s=0.4):
    """Read the screen until `pred` holds, at most `secs` (lib.poll_until). Returns (nodes, held)."""
    def fetch():
        try:
            return d.nodes()
        except lib.BlindScreenBudget:
            return []  # d.dump_failures stays set; the poll then ends at once (blind budget spent)

    def ended(n):
        # a blind read with the budget spent ends the wait now: waiting on would re-dump nothing
        return (not n and _budget_spent(d)) or bool(pred(n))
    ns, _ = lib.poll_until(fetch, ended, time.monotonic, lambda t: time.sleep(t), secs, interval_s)
    return ns, bool(ns) and bool(pred(ns))


def _budget_spent(d):
    b = getattr(d, "blind_budget_s", None)
    return b is not None and getattr(d, "blind_spent", 0) >= b


def _media_id_query(name):
    """Remote shell command (ONE string: `adb shell` joins its arguments with spaces and the
    device's sh re-parses them, so the where clause and a non-Latin or spaced name are quoted)."""
    sql_name = name.replace("'", "''")
    where = "_display_name='%s' AND relative_path='Download/'" % sql_name
    return " ".join(["content", "query", "--uri", "content://media/external/file",
                     "--projection", "_id", "--where", shlex.quote(where)])


def media_store_id(dev, name):
    """(id, last query output): the MediaStore _id of Download/<name>, re-queried a bounded number
    of times because the scan may not have indexed the file yet. id is None when never found."""
    out = ""
    for i in range(MEDIA_ID_TRIES):
        out = dev.adb("shell", _media_id_query(name))
        m = re.search(r"^Row:.*?\b_id=(\d+)", out or "", re.M)
        if m:
            return m.group(1), out
        if i < MEDIA_ID_TRIES - 1:
            time.sleep(MEDIA_ID_PAUSE_S)
    return None, out


def share_to_app(dev, fixture):
    """Push the fixture to /sdcard/Download, make MediaStore index it, and fire ACTION_SEND at the
    app with a content://media/external/file/<id> stream uri and a read grant, as real apps do
    (the app has no storage permission, so a file:// uri cannot be opened). Raises ShareError when
    MediaStore never lists the file; there is no file:// fallback."""
    target = _push(dev, fixture)
    media_scan(dev)
    mid, out = media_store_id(dev, fixture["name"])
    if mid is None:
        raise ShareError("MediaStore has no id for %s after %d queries; last `content query` output: %r" % (
            fixture["name"], MEDIA_ID_TRIES, (out or "").strip()))
    # The uri goes in twice: EXTRA_STREAM is what the share plugin reads, and -d (the intent data)
    # is what --grant-read-uri-permission applies to. `am` skips the client-side step that copies
    # EXTRA_STREAM into a grantable clipData, so with the extra alone the app got
    # "SecurityException: ... has no access to content://media/external/file/<id>" and no share.
    uri = "content://media/external/file/" + mid
    dev.adb("shell", "am", "start", "-a", "android.intent.action.SEND", "-d", uri, "-t", fixture["mime"],
            "--eu", "android.intent.extra.STREAM", uri,
            "--grant-read-uri-permission", "-n", APP_ACTIVITY)
    return target


# --- send: several images through the app's own picker ---------------------
# Stock `am` cannot build the ArrayList<Uri> EXTRA_STREAM the share plugin reads, so two images
# go in the way a user sends them: attach -> Files -> Browse files -> DocumentsUI multi-select.
IDS = lib.SEMANTICS_IDS["chat"]
DOCUMENTSUI_PKGS = ("com.google.android.documentsui", "com.android.documentsui")
DOWNLOADS_LABELS = ["Downloads", "Download", "Скачанные", "Загрузки"]
# Confirm button of the multi-select picker: the documents UI's own action id (any locale), else the
# whole text, case-insensitive (English and Russian device locales).
PICKER_CONFIRM_IDS = ("action_menu_select",)
# Glimpse (gallery picker) selection mode: the real confirm is the `done` Button; the toolbar X
# `action_mode_close_button` carries the same desc "Готово" but CANCELS the selection.
GALLERY_CONFIRM_ID = "done"
GALLERY_CLOSE_ID = "action_mode_close_button"
PICKER_CONFIRM_LABELS = ("select", "open", "выбрать", "открыть")
UI_WAIT_S = 25


def media_scan(dev):
    """Make MediaStore list what `adb push` put in /sdcard/Download. Chosen: one scan_volume
    call over external_primary. The per-file MEDIA_SCANNER_SCAN_FILE broadcast is ignored by
    current Android for apps/shell without the legacy permission, and one call covers both files."""
    dev.adb("shell", "content", "call", "--uri", "content://media", "--method", "scan_volume",
            "--arg", "external_primary")


def push_for_picker(dev, fixtures, album=None):
    """Push into Download (documents UI); with `album`, also into /sdcard/Pictures/<album>/ so the
    gallery picker lists them as a folder of exactly these files."""
    targets = [_push(dev, fx) for fx in fixtures]
    if album:
        for fx in fixtures:
            dev.adb("push", fx["path"], "%s/%s/%s" % (GALLERY_ALBUM_ROOT, album, fx["name"]))
    media_scan(dev)
    return targets


def _by_id(nodes, ident):
    for n in nodes:
        if visible_rid(n, ident):
            return n
    return None


def visible_rid(node, ident):
    return lib.visible(node) and node["rid"].split("/")[-1] == ident


def _in_documentsui(nodes):
    return any(n["pkg"] in DOCUMENTSUI_PKGS or n["rid"].split(":")[0] in DOCUMENTSUI_PKGS for n in nodes)


# The app's sticker import fires ACTION_PICK image/*; on the LineageOS emulator that lands in the
# gallery's picker (albums, then thumbnails WITHOUT file names), not in the documents UI.
GALLERY_PICKER_PKGS = ("org.lineageos.glimpse",)
GALLERY_ALBUM_ROOT = "/sdcard/Pictures"


def gallery_album_name(stamp):
    """Name of the one-file album the sticker is copied into for the gallery picker."""
    return "bc_scn_%s" % stamp


def _in_gallery_picker(nodes):
    return any(n["pkg"] in GALLERY_PICKER_PKGS for n in nodes)


def _picker_ready(nodes):
    return _in_documentsui(nodes) or _in_gallery_picker(nodes)


GALLERY_THUMB_RID = "thumbnailImageView"


def _gallery_thumbnail(nodes):
    """First visible thumbnail of the gallery picker: Glimpse's own resource id thumbnailImageView
    (88 px wide on the 400 px emulator screen, so no size rule), else an ImageView at least 100 px
    wide. The album it is looked up in holds exactly the one file the scenario put there."""
    for n in nodes:
        if n["pkg"] in GALLERY_PICKER_PKGS and visible_rid(n, GALLERY_THUMB_RID):
            return n
    for n in nodes:
        x1, y1, x2, y2 = n["bounds"]
        if n["pkg"] in GALLERY_PICKER_PKGS and n["cls"] == "ImageView" and lib.visible(n) and x2 - x1 >= 100:
            return n
    return None


def _inside(inner, outer):
    a, b = inner["bounds"], outer["bounds"]
    return b[0] <= a[0] and b[1] <= a[1] and a[2] <= b[2] and a[3] <= b[3]


def _album_tile_shown(nodes, album):
    """The album list still shows the album's tile: a node named like the album that is not a
    toolbar title (inside the album the toolbar carries the album name as its title)."""
    bars = [n for n in nodes if n["pkg"] in GALLERY_PICKER_PKGS and visible_rid(n, "toolbar")]
    return any(n["pkg"] in GALLERY_PICKER_PKGS and lib.visible(n) and n["text"].strip() == album
               and not any(_inside(n, b) for b in bars) for n in nodes)


def pick_in_gallery_picker(d, album, ns):
    """Gallery picker by semantics: the album tile (text == album name) -> its only thumbnail ->
    (a confirm button when the picker asks for one). Returns '' when the picker is left, else the
    reason."""
    tile = next((n for n in ns if lib.visible(n) and n["pkg"] in GALLERY_PICKER_PKGS and n["text"].strip() == album), None)
    if tile is None:
        return "gallery picker has no album %s (%s)" % (album, _screen_summary(ns))
    d.tap_node(tile)
    ns = _wait(d, lambda n: _gallery_thumbnail(n) is not None and not _album_tile_shown(n, album))
    thumb = _gallery_thumbnail(ns)
    if thumb is None:
        return "gallery picker album %s shows no picture (%s)" % (album, _screen_summary(ns))
    d.tap_node(thumb)
    ns = _wait(d, lambda n: not _in_gallery_picker(n) or _confirm_button(n) is not None)
    confirm = _confirm_button(ns) if _in_gallery_picker(ns) else None
    if confirm is not None:
        # Measured: the picker stays open with the selection active after a first done tap —
        # the action-mode button appears in the dump before it dispatches touches (the picker
        # launches straight out of the cached-app freezer). Settle, re-read fresh bounds, tap,
        # and retry once before giving the picker up as stuck.
        time.sleep(0.8)
        ns = d.nodes()
        confirm = _confirm_button(ns) if _in_gallery_picker(ns) else None
    done_taps = 0
    while confirm is not None and done_taps < 2:
        d.tap_node(confirm)
        done_taps += 1
        ns = _wait(d, lambda n: not _in_gallery_picker(n), secs=8)
        if not _in_gallery_picker(ns):
            break
        time.sleep(1.2)
        ns = d.nodes()
        confirm = _confirm_button(ns) if _in_gallery_picker(ns) else None
    if _in_gallery_picker(ns):
        return "gallery picker did not close after picking (done x%d; %s)" % (
            done_taps, _screen_summary(ns))
    return ""


def _has_names(nodes, names):
    return all(any(lib.visible(x) and (n in x["text"] or n in x["desc"]) for x in nodes) for n in names)


def _gallery_confirm(nodes):
    done = [n for n in nodes if lib.visible(n) and n.get("pkg") in GALLERY_PICKER_PKGS
            and n["rid"].rsplit("/", 1)[-1] == GALLERY_CONFIRM_ID]
    return next((n for n in done if n.get("cls") == "Button"), done[0] if done else None)


def _confirm_button(nodes):
    g = _gallery_confirm(nodes)
    if g is not None:
        return g
    for n in nodes:
        if lib.visible(n) and n["rid"].rsplit("/", 1)[-1] in PICKER_CONFIRM_IDS:
            return n
    for n in nodes:
        if lib.visible(n) and n["text"].strip().lower() in PICKER_CONFIRM_LABELS:
            return n
    return None


def _wait(d, pred, secs=None):
    return d.wait_for(pred, UI_WAIT_S if secs is None else secs)


def pick_and_send_via_app(d, names, open_room=None):
    """Drive the open chat: attach, Files, Browse files, DocumentsUI Downloads, long-press the first
    name, tap the others, confirm, wait for all names staged, tap send. Returns (None, "") on
    success, else (reason naming the screen it stopped on, evidence label)."""
    ns = d.nodes()
    attach = _by_id(ns, IDS["chat-composer-attach-file"])
    if attach is None and open_room is not None:
        ns = open_room()
        attach = _by_id(ns, IDS["chat-composer-attach-file"])
    if attach is None:
        return "attach sheet did not open: attach button %s not on screen" % IDS["chat-composer-attach-file"], "no-attach"
    d.tap_node(attach)
    ns = _wait(d, lambda n: _by_id(n, IDS["attach-sheet-files"]) is not None)
    files = _by_id(ns, IDS["attach-sheet-files"])
    if files is None:
        return "attach sheet did not open: no %s after tapping attach" % IDS["attach-sheet-files"], "no-sheet"
    d.tap_node(files)
    ns = _wait(d, lambda n: _by_id(n, IDS["recent-files-browse"]) is not None)
    browse = _by_id(ns, IDS["recent-files-browse"])
    if browse is None:
        return "Browse files not found: no %s on the recent files sheet" % IDS["recent-files-browse"], "no-browse"
    d.tap_node(browse)
    ns = _wait(d, _in_documentsui)
    if not _in_documentsui(ns):
        return "document picker did not open (no %s window)" % " or ".join(DOCUMENTSUI_PKGS), "no-picker"
    if not _has_names(ns, names[:1]):
        dl = lib.find(ns, DOWNLOADS_LABELS)
        if dl is not None:
            d.tap_node(dl)
    ns = _wait(d, lambda n: _has_names(n, names[:1]))
    first = lib.find(ns, names[0])
    if first is None:
        return "document picker did not show %s" % names[0], "picker-no-first"
    d.long_press(first)
    ns = _wait(d, lambda n: _has_names(n, names[1:]))
    for nm in names[1:]:
        node = lib.find(ns, nm)
        if node is None:
            return "document picker did not show %s" % nm, "picker-no-second"
        d.tap_node(node)
        ns = d.nodes()
    ns = _wait(d, lambda n: _confirm_button(n) is not None)
    confirm = _confirm_button(ns)
    if confirm is None:
        return "picker confirm button not found (looked for %s)" % "/".join(PICKER_CONFIRM_LABELS), "no-confirm"
    d.tap_node(confirm)
    ns = _wait(d, lambda n: not _in_documentsui(n) and _has_names(n, names))
    # wait_for hands back its LAST dump, and that is [] when the last dump failed: an unreadable
    # screen is not a screen without the staged files. Read again (like step_recv does).
    for _ in range(3):
        if ns:
            break
        time.sleep(3)
        ns = d.nodes()
    if not ns:
        return "phone screen unreadable after the picker closed: uiautomator dump failed", "no-staged"
    if not _has_names(ns, names):
        miss = [n for n in names if not _has_names(ns, [n])]
        return "staged files not shown in the composer: missing %s" % ", ".join(miss), "no-staged"
    send = _by_id(ns, IDS["chat-send-button"])
    if send is None:
        return "send button %s not found with the files staged" % IDS["chat-send-button"], "no-send"
    d.tap_node(send)
    return None, ""


def _fetch(r, key, fx, wait_s):
    """Peer fetches the app's event by file name: ONE call; peer.py polls the timeline for wait_s
    and gives the download max(180, wait_s). Returns the peer's JSON ({} when nothing came)."""
    _, out = r.peer_full("fetchmedia", key, "name:" + fx["name"], os.path.join(r.dev.outdir, "media-fetched"),
                         str(wait_s), timeout=wait_s + max(180, wait_s) + 60)
    return last_json(out)


def step_send(r, kind, key="enc"):
    if _need_new_binary(r):
        return False, "-", OLD_BINARY
    d = r.dev
    outdir = os.path.join(d.outdir, "media-fixtures")
    fname = "send-%s-%s" % (r.stamp, SPEC[kind][1])
    size, size_why = large_plan(r) if kind in LARGE_KINDS else (None, "")
    first = make_fixture(kind, outdir, fname, size=size) if size is not None else make_fixture(kind, outdir, fname)
    fxs = [first]
    if kind == "images_multi":
        fxs.append(make_fixture(kind, outdir, "send-%s-media-multi-2.jpg" % r.stamp))
    room = r.rooms["names"][key]
    if len(fxs) > 1:
        push_for_picker(d, fxs)
        why, label = pick_and_send_via_app(d, [f["name"] for f in fxs], lambda: r.open_room(room))
        if why:
            name, _ = d.evidence("media-send-%s-%s" % (kind, label))
            return False, name, why
        time.sleep(4)
    else:
        try:
            share_to_app(d, first)
        except ShareError as e:
            name, _ = d.evidence("media-send-%s-no-media-id" % kind)
            lib.ensure_chat_list(d, sleep=time.sleep)
            return False, name, str(e)
        ns, blind = _wait_share_room(d, lambda n: lib.find(n, room, cls=None) is not None)
        node = lib.find(ns, room)
        if node is None:
            name, _ = d.evidence("media-send-%s-no-share-target" % kind)
            lib.ensure_chat_list(d, sleep=time.sleep)
            return False, name, "share target did not list room %r for %s: %s" % (
                room, first["name"], blind or "screen read, room not on it (on screen: %s)" % _screen_summary(ns))
        d.tap_node(node)
        time.sleep(4)
    large = kind in LARGE_KINDS
    wait_s = LARGE_WAIT_S if large else FETCH_WAIT_S
    name, _ = d.evidence("media-send-" + kind)
    for fx in fxs:
        j = _fetch(r, key, fx, wait_s)
        if not j.get("ok"):
            return False, name, "peer found no event named %s from the app within %d s: %s" % (
                fx["name"], wait_s, j.get("error", "not found"))
        if j.get("sha256") != fx["sha256"]:
            return False, name, "sha256 mismatch for %s: sent %s, peer fetched %s" % (
                fx["name"], fx["sha256"], j.get("sha256"))
        if kind == "image_exif":
            # fetchmedia prints no path (peer.py): the console saves the file as OUTDIR/<name>.
            got = os.path.join(r.dev.outdir, "media-fetched", fx["name"])
            try:
                make = jpeg_make(open(got, "rb").read())
            except OSError as e:
                return False, name, "peer fetched %s but its file %s cannot be read: %s" % (fx["name"], got, e)
            if make != EXIF_MAKE:
                return False, name, "EXIF Make lost in %s" % fx["name"]
    return True, name, "app sent %s, peer sha256 equals fixture's %s%s" % (
        ",".join(f["name"] for f in fxs), ",".join(f["sha256"][:12] for f in fxs),
        "; " + size_why if size_why else "")


# --- app-originated voice / video note / sticker -----------------------------
# The phone's own recorder or sticker flow makes the message; the peer must receive it. The emulator's
# mic is silent and its camera virtual, so the content is not compared with a fixture (except the
# sticker, whose source image we pushed): type, voice/video-note flag, size and mime must match.
RECORD_S = 2.5
# kind -> (peer msgtype, mime prefixes/exact accepted for the downloaded file)
APP_MSGTYPE = {k: v["msgtype"] for k, v in SHARED["app_expect"].items() if PLATFORM in v["platforms"]}
APP_MIME_OK = {k: tuple(v["mime_ok"]) for k, v in SHARED["app_expect"].items()  # m4a/3gp are ISO media: `file` may say video/mp4
               if PLATFORM in v["platforms"]}
CAMERA_SHUTTER_IDS = ("shutter_button", "video_shutter_button")
CAMERA_DONE_IDS = ("done_button", "btn_done", "review_ok_button")
APP_FETCH_POLL_S = 0.5
STICKER_TILE_WAIT_S = 60  # import uploads the picture before its tile shows


def app_event_matches(kind, j):
    """Does a fetch-media answer `j` describe the app's message of `kind`?"""
    if not j.get("ok") or j.get("msgtype") != APP_MSGTYPE[kind]:
        return False
    if kind == "voice":
        return j.get("voice") is True
    if kind == "video_note":
        return j.get("video_note") is True
    return True


def poll_app_media(timeline, fetch, kind, wait_s, peer_user, now=time.time, sleep=time.sleep):
    """Peer side: newest event NOT from the peer that fetch-media reads as the app's `kind`.
    timeline() -> list of console events; fetch(event_id) -> fetch-media answer. Events that are not
    media (or other kinds) are remembered and not fetched twice; a failed fetch of the others
    (not decrypted yet) is retried. Returns the answer, or {"ok": False, "error": "not_found"}."""
    deadline, seen, last, mismatch = now() + wait_s, set(), {}, ""
    while True:
        for e in reversed(timeline() or []):
            eid = e.get("event_id", "")
            if not eid.startswith("$") or eid in seen or e.get("redacted") \
                    or e.get("sender", "").startswith("@" + peer_user + ":"):
                continue
            j = fetch(eid) or {}
            if app_event_matches(kind, j):
                return j
            last = j
            if j.get("ok"):
                # a media event of the app that is not this kind: say so in the verdict
                mismatch = "newest app media event is %s voice=%s video_note=%s, not a %s" % (
                    j.get("msgtype"), j.get("voice"), j.get("video_note"), kind)
            if j.get("ok") or j.get("error") == "not_media":
                seen.add(eid)
        if now() > deadline:
            out = {"ok": False, "error": "not_found"}
            if mismatch:
                out["last_error"] = mismatch
            elif last.get("error"):
                out["last_error"] = last["error"]
            return out
        sleep(APP_FETCH_POLL_S)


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


def check_app_media(kind, j, got_path, fx=None):
    """'' when the peer's answer and the downloaded file are right for `kind`, else the reason."""
    want = APP_MSGTYPE[kind]
    if j.get("msgtype") != want:
        return "peer event is %s, expected %s" % (j.get("msgtype"), want)
    if kind == "voice" and j.get("voice") is not True:
        return "m.audio event has no voice flag"
    if kind == "video_note" and j.get("video_note") is not True:
        return "m.video event has no video-note flag"
    if not isinstance(j.get("size"), int) or j["size"] <= 0:
        return "downloaded content is empty (size %r)" % j.get("size")
    mime = mime_of(got_path)
    if not any(mime == m or (m.endswith("/") and mime.startswith(m)) for m in APP_MIME_OK[kind]):
        return "mime of the downloaded %s is %r, expected one of %s" % (kind, mime, "/".join(APP_MIME_OK[kind]))
    if kind == "sticker":
        w, h = image_size(got_path)
        if w <= 0 or h <= 0:
            return "downloaded sticker does not decode as an image"
        if fx is not None and j.get("sha256") != fx["sha256"]:
            return "sticker sha256 mismatch: picked %s, peer fetched %s" % (fx["sha256"], j.get("sha256"))
    return ""


def _grant_media_permissions(d):
    for perm in ("RECORD_AUDIO", "CAMERA"):
        d.adb("shell", "pm", "grant", lib.APP_PKG, "android.permission." + perm)


def _in_chat(r, key):
    """Nodes of the open chat (composer send button visible), reopening the room once if needed."""
    d = r.dev
    ns = d.nodes()
    if _blind(d, ns):
        return ns  # open_room would only re-dump the same blind screen ~14 times (each dump up to 3 tries)
    if _by_id(ns, IDS["chat-send-button"]) is None:
        ns = r.open_room(r.rooms["names"][key])
    return ns


def _peer_app_media(r, key, kind, wait_s):
    outdir = os.path.join(r.dev.outdir, "media-fetched")
    _, out = r.peer_full("fetchapp", key, kind, outdir, str(wait_s), timeout=wait_s + 240)
    return last_json(out), outdir


def _verdict(r, key, kind, name, fx=None, what=""):
    j, outdir = _peer_app_media(r, key, kind, FETCH_WAIT_S)
    if not j.get("ok"):
        return False, name, "peer saw no %s from the app within %d s: %s" % (
            what or kind, FETCH_WAIT_S, j.get("last_error") or j.get("error", "not found"))
    got = os.path.join(outdir, os.path.basename(str(j.get("name") or "")))
    why = check_app_media(kind, j, got, fx)
    if why:
        return False, name, why
    return True, name, "app sent %s: %s, %d bytes, mime %s" % (kind, APP_MSGTYPE[kind], j["size"], mime_of(got))


def _blind(d, ns):
    """True when the read gave no nodes and the device reports that every dump failed."""
    return not ns and bool(getattr(d, "dump_failures", None))


def _blind_why(d):
    return "the screen could not be read: uiautomator dump failed (%s)" % "; ".join(d.dump_failures)[:300]


def _fail(d, kind, label, why, ns=None):
    """FAIL row with evidence. With `ns` given and unreadable (blind), the note says so instead of
    claiming that a control is absent (the screen was not seen at all)."""
    if ns is not None and _blind(d, ns):
        why = "%s; step stopped at '%s' (no further waits on a screen that cannot be read)" % (_blind_why(d), label)
    name, _ = d.evidence("media-send-%s-%s" % (kind, label))
    return False, name, why


def _node_with_desc(ns, ident, needles):
    low = [x.lower() for x in needles]
    for n in ns:
        if visible_rid(n, ident) and any(x in (n["desc"] + "\n" + n["text"]).lower() for x in low):
            return n
    return None


def step_send_voice(r, key="enc"):
    """The app's record button (semantics id chat-send-button, label 'Record voice message') is
    tapped, ~2 s are recorded, the same button (now 'Stop recording') is tapped; the peer must get
    an m.audio with the voice flag from the app."""
    d = r.dev
    _grant_media_permissions(d)
    rec = lib.arb_strings(["chatInputRecordVoiceTooltip"])
    stop = lib.arb_strings(["chatInputStopRecordingTooltip"])
    ns = _in_chat(r, key)
    btn = _node_with_desc(ns, IDS["chat-send-button"], rec)
    if btn is None:
        return _fail(d, "voice", "no-record", "record button not found: no %s labelled %s on screen (%s)" % (
            IDS["chat-send-button"], "/".join(rec), _screen_summary(ns)), ns)
    rec_btn = btn
    d.tap_node(btn)
    ns, _ = _settle(d, lambda n: _node_with_desc(n, IDS["chat-send-button"], stop) is not None, UI_WAIT_S)
    btn = _node_with_desc(ns, IDS["chat-send-button"], stop)
    if btn is None:
        if not _blind(d, ns):
            # A readable screen without the stop label: the recording did not start, and another
            # tap on the record button would start one.
            return _fail(d, "voice", "no-stop", "recording did not start: no %s labelled %s after tapping record (%s)" % (
                IDS["chat-send-button"], "/".join(stop), _screen_summary(ns)))
        # Unreadable screen: the app may well be recording (its ticking timer is what keeps
        # uiautomator from an idle state). The record/stop button stays in place: tap it once more
        # so no recording is left running into the next steps.
        d.tap_node(rec_btn)
        return _fail(d, "voice", "no-stop", "%s after tapping record; tapped the record/stop button again "
                     "so no recording is left running" % _blind_why(d))
    time.sleep(RECORD_S)
    d.tap_node(btn)
    name, _ = d.evidence("media-send-voice")
    return _verdict(r, key, "voice", name, what="voice message")


def _camera_node(ns, ids):
    for n in ns:
        if lib.visible(n) and n["rid"].split("/")[-1] in ids and n["pkg"] != lib.APP_PKG:
            return n
    return None


_CRASH_PROC = re.compile(r"AndroidRuntime: Process: ([\w.]+),")
_CRASH_LINE = re.compile(r"AndroidRuntime: (\S*(?:Exception|Error)\S*:.*)")
_CAMERA_LAUNCH = re.compile(r"ActivityTaskManager: START .*act=android\.media\.action\.VIDEO_CAPTURE .*\(" + re.escape(lib.APP_PKG) + r"\)")


def camera_crash(d, since):
    """(crashed process, its first exception line, whether the app launched ACTION_VIDEO_CAPTURE)
    from the device log since `since` (device time); crashed process is '' when none but the
    app's own. Read from the log, so a camera app that dies on launch is told from a camera that
    never started."""
    if not lib.stamp_ok(since):
        return "", "", False
    crash = d.adb("logcat", "-d", "-b", "crash", "-T", since) or ""
    main = d.adb("logcat", "-d", "-T", since, "ActivityTaskManager:I", "*:S") or ""
    launched = bool(_CAMERA_LAUNCH.search(main))
    proc = ""
    for line in crash.splitlines():
        m = _CRASH_PROC.search(line)
        if m:
            proc = m.group(1) if m.group(1) != lib.APP_PKG else ""
            continue
        m = _CRASH_LINE.search(line)
        if proc and m:
            return proc, m.group(1).strip(), launched
    return proc, "", launched


def step_send_video_note(r, key="enc"):
    """Attach sheet -> 'Video message' tile (semantics id attach-video-note) -> the system camera
    opened by the app: its shutter_button (uiautomator resource-id) starts, ~2 s later stops, its
    done_button accepts. The peer must get an m.video with the video-note flag from the app."""
    d = r.dev
    _grant_media_permissions(d)
    ns = _in_chat(r, key)
    attach = _by_id(ns, IDS["chat-composer-attach-file"])
    if attach is None:
        return _fail(d, "video_note", "no-attach", "attach button %s not on screen (%s)" % (
            IDS["chat-composer-attach-file"], _screen_summary(ns)), ns)
    d.tap_node(attach)
    ns, _ = _settle(d, lambda n: _by_id(n, IDS["attach-video-note"]) is not None, UI_WAIT_S)
    tile = _by_id(ns, IDS["attach-video-note"])
    if tile is None:
        return _fail(d, "video_note", "no-tile", "video note control not found: no %s in the attach sheet "
                     "(the app hides it where the camera is unsupported) (%s)" % (
                         IDS["attach-video-note"], _screen_summary(ns)), ns)
    since = d.adb("shell", "date", "'+%m-%d %H:%M:%S.000'").strip()
    d.tap_node(tile)
    ns, _ = _settle(d, lambda n: _camera_node(n, CAMERA_SHUTTER_IDS) is not None, UI_WAIT_S)
    shutter = _camera_node(ns, CAMERA_SHUTTER_IDS)
    if shutter is None:
        proc, why, launched = camera_crash(d, since)
        if proc and launched:
            # The app did its part (it fired ACTION_VIDEO_CAPTURE) and the camera app died on
            # this emulator's cameras: nothing of the app's video-note path ran. Not a pass.
            name, _ = d.evidence("media-send-video_note-camera-crash")
            return True, name, lib.SKIP_MARK + (
                "emulator camera unusable, video note NOT exercised: the app launched "
                "ACTION_VIDEO_CAPTURE and %s crashed (%s)" % (proc, why or "see logcat"))
        return _fail(d, "video_note", "no-shutter", "camera did not open: no %s on screen (%s)" % (
            "/".join(CAMERA_SHUTTER_IDS), _screen_summary(ns)), ns)
    d.tap_node(shutter)
    time.sleep(RECORD_S)
    ns = d.nodes()
    shutter = _camera_node(ns, CAMERA_SHUTTER_IDS) or shutter
    d.tap_node(shutter)
    ns, _ = _settle(d, lambda n: _camera_node(n, CAMERA_DONE_IDS) is not None, UI_WAIT_S)
    done = _camera_node(ns, CAMERA_DONE_IDS)
    if done is None:
        return _fail(d, "video_note", "no-done", "camera has no accept button after recording: no %s (%s)" % (
            "/".join(CAMERA_DONE_IDS), _screen_summary(ns)), ns)
    d.tap_node(done)
    name, _ = d.evidence("media-send-video_note")
    return _verdict(r, key, "video_note", name, what="video note")


def _ok_button(nodes):
    """The name dialog's confirm button: a visible node whose whole text or label is 'Ok' (the
    dialog exposes Ok as content-desc with an empty text)."""
    for n in nodes:
        if not lib.visible(n):
            continue
        label = (n["text"].strip() or n["desc"].strip()).lower()
        if label == "ok":
            return n
    return None


def _exact_button(nodes, labels):
    """Visible node whose whole text or description is one of `labels` (case-insensitive): 'Skip'
    must not hit 'Skip all'."""
    low = [x.lower() for x in labels]
    for n in nodes:
        if lib.visible(n) and (n["text"].strip().lower() in low or n["desc"].strip().lower() in low):
            return n
    return None


def step_send_sticker(r, key="enc"):
    """Composer 'Emoji and stickers' (id chat-composer-emoji-stickers) -> Stickers entry -> 'make
    stickers from your photos' (sticker-manager.import-photos) -> picker: our PNG in Downloads ->
    name dialog 'Ok' -> background-removal dialog 'Skip' (so the original bytes are uploaded) ->
    the pack's tile (sticker-manager.sticker-tile whose label has the file name). The peer must get
    an m.sticker from the app whose downloaded bytes equal the picked file's sha256."""
    d = r.dev
    fx = make_fixture("sticker", os.path.join(d.outdir, "media-fixtures"), "send-%s-%s" % (r.stamp, SPEC["sticker"][1]))
    album = gallery_album_name(r.stamp)
    push_for_picker(d, [fx], album=album)
    ns = _in_chat(r, key)
    ent = _by_id(ns, IDS["chat-composer-emoji-stickers"])
    if ent is None:
        return _fail(d, "sticker", "no-entry", "sticker control not found: no %s on screen (%s)" % (
            IDS["chat-composer-emoji-stickers"], _screen_summary(ns)), ns)
    d.tap_node(ent)
    ns, _ = _settle(d, lambda n: _by_id(n, IDS["chat-composer-sticker-entry"]) is not None, UI_WAIT_S)
    st = _by_id(ns, IDS["chat-composer-sticker-entry"])
    if st is None:
        return _fail(d, "sticker", "no-menu", "no %s in the emoji/stickers menu (%s)" % (
            IDS["chat-composer-sticker-entry"], _screen_summary(ns)), ns)
    d.tap_node(st)
    imp_id = lib.SEMANTICS_IDS["sticker-manager"]["import-photos"]
    ns, _ = _settle(d, lambda n: _by_id(n, imp_id) is not None, UI_WAIT_S)
    imp = _by_id(ns, imp_id)
    if imp is None:
        return _fail(d, "sticker", "no-import", "sticker sheet did not open: no %s (%s)" % (imp_id, _screen_summary(ns)), ns)
    d.tap_node(imp)
    ns = _wait(d, _picker_ready)
    if _in_gallery_picker(ns) and not _in_documentsui(ns):
        why = pick_in_gallery_picker(d, album, ns)
        if why:
            return _fail(d, "sticker", "gallery-picker", why)
        ns = _wait(d, lambda n: _ok_button(n) is not None)
    elif not _in_documentsui(ns):
        return _fail(d, "sticker", "no-picker", "photo picker did not open (no %s window)" % " or ".join(
            DOCUMENTSUI_PKGS + GALLERY_PICKER_PKGS))
    else:
        if not _has_names(ns, [fx["name"]]):
            dl = lib.find(ns, DOWNLOADS_LABELS)
            if dl is not None:
                d.tap_node(dl)
        ns = _wait(d, lambda n: _has_names(n, [fx["name"]]))
        pick = lib.find(ns, fx["name"])
        if pick is None:
            return _fail(d, "sticker", "picker-no-file", "picker did not show %s" % fx["name"])
        d.long_press(pick)
        ns = _wait(d, lambda n: _confirm_button(n) is not None)
        confirm = _confirm_button(ns)
        if confirm is None:
            return _fail(d, "sticker", "no-confirm", "picker confirm button not found (looked for %s)" % "/".join(PICKER_CONFIRM_LABELS))
        d.tap_node(confirm)
        ns = _wait(d, lambda n: not _in_documentsui(n) and _ok_button(n) is not None)
    ok_btn = _ok_button(ns)
    if ok_btn is not None:
        d.tap_node(ok_btn)
    else:
        return _fail(d, "sticker", "no-name-dialog", "pack name dialog has no Ok button (%s)" % _screen_summary(ns))
    skip = lib.arb_strings(["skip"])
    replace = lib.arb_strings(["replace"])
    ns = _wait(d, lambda n: _exact_button(n, skip) is not None or _exact_button(n, replace) is not None)
    if _exact_button(ns, skip) is None and _exact_button(ns, replace) is not None:
        # pack name already used by an earlier run: replace it, the removal question follows
        d.tap_node(_exact_button(ns, replace))
        ns = _wait(d, lambda n: _exact_button(n, skip) is not None)
    sk = _exact_button(ns, skip)
    if sk is None:
        return _fail(d, "sticker", "no-bg-dialog", "background-removal dialog has no Skip button (%s)" % _screen_summary(ns))
    d.tap_node(sk)
    tile_id = lib.SEMANTICS_IDS["sticker-manager"]["sticker-tile"]
    ns, _ = _settle(d, lambda n: any(visible_rid(x, tile_id) and fx["name"] in x["desc"] for x in n), STICKER_TILE_WAIT_S)
    tile = next((x for x in ns if visible_rid(x, tile_id) and fx["name"] in x["desc"]), None)
    if tile is None:
        return _fail(d, "sticker", "no-tile", "imported sticker tile not found: no %s labelled with %s (%s)" % (
            tile_id, fx["name"], _screen_summary(ns)))
    d.tap_node(tile)
    name, _ = d.evidence("media-send-sticker")
    return _verdict(r, key, "sticker", name, fx=fx, what="sticker")


APP_SEND_STEPS = {"voice": step_send_voice, "video_note": step_send_video_note, "sticker": step_send_sticker}


# --- auto-save to gallery ---------------------------------------------------
def album_file(dev, kind, fname):
    """Path of the album file for fname (Gal may prefix the temp name), or None."""
    d = ALBUM_DIRS[kind]
    for line in dev.adb("shell", "ls", d).split():
        if line.endswith(fname):
            return d + "/" + line
    return None


def device_sha(dev, path):
    out = dev.adb("shell", "sha256sum", path).split()
    return out[0] if out else ""


def _is_hex_sha(word):
    return len(word) == 64 and all(c in "0123456789abcdef" for c in word.lower())


_SHELL_ERRORS = (b"Permission denied\n", b"No such file or directory\n", b"Is a directory\n")


def _shell_error_text(data):
    """The text of `cat: <path>: <reason>` when exec-out cat's stdout is the shell's own error
    message (adb exec-out merges stderr into stdout), else ''. Hashing that text once produced a
    'device sha' (05.12 run); it must never be taken for file bytes."""
    if data and data.startswith(b"cat: ") and data.endswith(_SHELL_ERRORS) and data.count(b"\n") == 1:
        return data.decode("utf-8", "replace").strip()
    return ""


def device_sha_why(dev, path):
    """(sha256, '') of a device file, or ('', reason). sha256sum first; when it prints nothing, the
    file's bytes are read with `exec-out cat` and hashed here (the shell may be refused one tool but
    not the other). The reason carries the real return code and stderr, never a bare 'not found'."""
    why = []
    full = getattr(dev, "adb_full", None)
    if full is not None:
        rc, out, err = full("shell", "sha256sum", path)
        if rc == 0 and out.split() and _is_hex_sha(out.split()[0]):
            return out.split()[0], ""
        why.append("sha256sum rc=%s stderr=%r" % (rc, (out + err).strip()[:160]))
    else:
        sha = device_sha(dev, path)
        if sha:
            return sha, ""
        why.append("sha256sum printed nothing")
    data = dev.adb("exec-out", "cat", path, binary=True)
    err = _shell_error_text(data)
    if err:
        why.append("exec-out cat printed a shell error, not file bytes: %r" % err)
    elif data:
        return hashlib.sha256(data).hexdigest(), ""
    else:
        why.append("exec-out cat returned no bytes")
    return "", "; ".join(why)


def _enable_autosave(r, key):
    d = r.dev
    for perm in ("READ_MEDIA_IMAGES", "READ_MEDIA_VIDEO", "READ_EXTERNAL_STORAGE", "WRITE_EXTERNAL_STORAGE"):
        d.adb("shell", "pm", "grant", lib.APP_PKG, "android.permission." + perm)
    room = r.rooms["names"][key]
    ns = d.nodes()
    head = lib.find(ns, room)
    if head is None:
        return "room header not found"
    d.tap_node(head)
    needles = lib.arb_strings(["roomSettingsAutoSaveMedia"])
    # Was a fixed 2 s: the details page is up once the switch is listed; same bound.
    _settle(d, lambda ns: lib.find(ns, needles) is not None, 2)
    for _ in range(8):
        ns = d.nodes()
        n = lib.find(ns, needles)
        if n:
            if not n["checked"]:
                d.tap_node(n)
                # Was a fixed 2 s: the switch reads checked once the tap took; same bound.
                ns, _ = _settle(d, lambda x: bool((lib.find(x, needles) or {}).get("checked")), 2)
                n = lib.find(ns, needles)
            return "" if n and n["checked"] else "auto-save switch is not on after the tap"
        d.adb("shell", "input", "swipe", "200", "800", "200", "300", "300")
        time.sleep(0.8)
    return "auto-save switch not found in room details"


def step_autosave_gallery(r, key="enc"):
    if _need_new_binary(r):
        return False, "-", OLD_BINARY
    d = r.dev
    fx = {k: make_fixture(k, os.path.join(d.outdir, "media-fixtures"), "autosave-%s-%s" % (r.stamp, SPEC[k][1]))
          for k in ("image", "video")}
    why = _enable_autosave(r, key)
    if why:
        name, _ = d.evidence("media-autosave-switch")
        return False, name, why
    events = {}
    for k, f in fx.items():
        ok, j = _peer_send(r, key, f)
        if not ok:
            return False, "-", "peer sendfile failed for %s file" % k
        events[k] = j.get("event_id", "")
    paths = {}
    end = time.time() + AUTOSAVE_WAIT_S
    while time.time() < end:
        paths = {k: album_file(d, k, f["name"]) for k, f in fx.items()}
        if all(paths.values()):
            break
        time.sleep(AUTOSAVE_POLL_S)  # was 3 s; the bound is AUTOSAVE_WAIT_S, as before
    name, _ = d.evidence("media-autosave")
    for k, f in fx.items():
        if not paths.get(k):
            return False, name, "%s file %s not in album %s" % (k, f["name"], ALBUM_DIRS[k])
        if device_sha(d, paths[k]) != f["sha256"]:
            return False, name, "%s file in album has a different sha256 than the sent one" % k
    for k in fx:
        ok, out = r.peer_full("redactev", key, events[k])
        if not ok:
            return False, name, "peer could not redact the %s event" % k
    time.sleep(AFTER_REDACT_WAIT_S)
    for k, f in fx.items():
        if device_sha(d, paths[k]) != f["sha256"]:
            return False, name, "%s file in album gone or changed after the event was redacted" % k
    return True, name, "image and video saved to the album, sha256 equal, kept after redaction"


# --- offline send, cancel upload, saved-file sha ----------------------------
OFFLINE_WAIT_S = 15
OFFLINE_PROBE_S = 10
CANCEL_WAIT_S = 20
CANCEL_BUBBLE_WAIT_S = 30
SAVE_WAIT_S = 30
SAVE_FILE_WAIT_S = 10
# message_bubble.dart long-press sheet entry "Save file" copies the decrypted file to
# the PUBLIC Downloads collection (MainActivity channel im.barechat/public_downloads, MediaStore;
# /storage/emulated/0/Download/BareChat/<name>; the older app-private .../files/Download is not
# readable by adb shell) and shows the snackbar "Saved to <path>"; the step reads the path from it.
SAVE_DIR_FALLBACK = "/storage/emulated/0/Download/BareChat"
NOT_FOUND = "not_found"


# share_target_page.dart AppBar title (l10n shareTargetPageTitle, en and ru).
N_SHARE_TITLE = ["Share to...", "Поделиться в..."]


def _share_title(nodes):
    return lib.find(nodes, N_SHARE_TITLE) if nodes else None


def _room_in_share_list(nodes, room):
    """The room node inside the share page's list: the first one below the page title."""
    title = _share_title(nodes)
    if title is None:
        return None
    for n in nodes:
        if n is not title and lib.visible(n) and n["bounds"][1] >= title["bounds"][3] \
                and lib.find([n], room) is not None:
            return n
    return None


def _screen_summary(nodes):
    texts = [(n["text"] or n["desc"]).strip().replace("\n", " ") for n in (nodes or []) if lib.visible(n)]
    texts = [t for t in texts if t][:6]
    return "; ".join(texts) if texts else "no readable screen"


def _wait_share_room(d, pred, secs=20):
    """Poll for the room on the share page within the same bound as before. When every dump failed
    (uiautomator never saw the app idle), return (nodes, reason) naming the failed dumps instead of
    calling the screen one without the room; the wait is not extended (a screen that never settles is
    a finding, not something to wait out)."""
    ns = d.wait_for(pred, secs)
    if pred(ns):
        return ns, ""
    if not ns and getattr(d, "dump_failures", None):
        return ns, "the screen could not be read: uiautomator dump failed (%s)" % "; ".join(d.dump_failures)[:300]
    return ns, ""


def _share_into_room(r, fx, key):
    """Share fx into the app and pick the room. Returns '' or the reason it stopped."""
    d = r.dev
    room = r.rooms["names"][key]
    try:
        share_to_app(d, fx)
    except ShareError as e:
        lib.ensure_chat_list(d, sleep=time.sleep)
        return str(e)
    # The open chat's header also carries the room name, so the room alone proves nothing: first
    # wait for the share target page itself (its title, share_target_page.dart, l10n
    # shareTargetPageTitle; the page has no semantics id), then take the room node below it.
    ns = d.wait_for(lambda n: _share_title(n) is not None, 20)
    title = _share_title(ns)
    if title is None:
        seen = _screen_summary(ns)
        lib.ensure_chat_list(d, sleep=time.sleep)
        return "share page did not open for %s (screen on: %s)" % (fx["name"], seen)
    ns, blind = _wait_share_room(d, lambda n: _room_in_share_list(n, room) is not None)
    node = _room_in_share_list(ns, room)
    if node is None:
        lib.ensure_chat_list(d, sleep=time.sleep)
        return "share target did not list room %r for %s: %s" % (
            room, fx["name"], blind or "screen read, room not on it (on screen: %s)" % _screen_summary(ns))
    d.tap_node(node)
    time.sleep(4)
    # A refused share does not leave the page: share_target_page.dart keeps the picker open and
    # shows l10n shareTargetFailedToShare. Report that text, and back out of the picker.
    err = _share_error(d.nodes())
    if err:
        lib.ensure_chat_list(d, sleep=time.sleep)
        return "app refused the share into %r and stayed on the share page: %s" % (room, err)
    return ""


def _share_error(nodes):
    """The app's 'Failed to share: <error>' text on the share page (any shipped locale), or ''."""
    if not nodes or _share_title(nodes) is None:
        return ""
    for pat in lib.arb_strings(["shareTargetFailedToShare"]):
        head = pat.split("{error}")[0]
        for n in nodes:
            for text in (n["text"], n["desc"]):
                if head and text.startswith(head):
                    return text
    return ""


def _with_network_cut(r, body):
    """Cut the app's network, run body(), restore ALWAYS (finally). body returns None to go on or
    a failing (ok, evidence, note). Returns that failure, a restore failure, or None."""
    res = None
    try:
        ok, name, note = r.s_net_cut()
        if not ok:
            res = (False, name, "app network was not cut: %s" % note)
        else:
            res = body()
    finally:
        rok, rname, rnote = r.s_net_restore()
    if not rok:
        return False, rname, "app network was not restored after the step: %s" % rnote
    return res


def _near(ns):
    """What the dump had: its first visible texts and descriptions (for a miss report)."""
    return _screen_summary(ns)


def _guard_room(r, ns, key):
    """'' when the dump shows the room open, else the reason (Runner.room_guard)."""
    return r.room_guard(ns, key)


def _send_in_chat(r, fx, key, label):
    """In-chat send of ONE staged file (attach -> system picker -> staged -> Send), the path that
    queues offline and shows the pending bubble. Not the share intent page: that uploads directly
    and has neither a queue nor a bubble. Checks first, through the dump, that the room is open.
    Returns None on success, else a failing (False, evidence, reason)."""
    d = r.dev
    room = r.rooms["names"][key]
    bad = _guard_room(r, d.nodes(), key)
    if bad:
        name, _ = d.evidence("media-%s-not-in-room" % label)
        return False, name, bad
    why, stage = pick_and_send_via_app(d, [fx["name"]], lambda: r.open_room(room))
    if why:
        name, _ = d.evidence("media-%s-%s" % (label, stage))
        return False, name, why
    return None


def _end_in_room(r, key, run):
    """Run the step and leave the app in the room, pass or fail (verified through the dump)."""
    room = r.rooms["names"][key]

    def back():
        return _guard_room(r, r.open_room(room), key)
    try:
        res = run()
    except BaseException:
        try:
            back()
        except Exception:
            pass
        raise
    bad = back()
    if bad:
        ok, name, note = res
        if ok:
            return False, name, "step passed but the app was not left in the room: %s" % bad
        return False, name, "%s; and the app was not left in the room: %s" % (note, bad)
    return res


def step_send_offline(r, key="enc"):
    if _need_new_binary(r):
        return False, "-", OLD_BINARY
    return _end_in_room(r, key, lambda: _send_offline(r, key))


def _send_offline(r, key):
    d = r.dev
    room = r.rooms["names"][key]
    fx = make_fixture("file", os.path.join(d.outdir, "media-fixtures"), "offline-%s-%s" % (r.stamp, SPEC["file"][1]))
    # Chosen: open the room and push the file BEFORE the cut. DocumentsUI reads local storage and
    # needs no network, so staging could also happen offline; the cut only has to be in place when
    # Send is tapped (s_net_cut opens the room again, so the attach flow starts inside the cut).
    bad = _guard_room(r, r.open_room(room), key)
    if bad:
        name, _ = d.evidence("media-offline-not-in-room")
        return False, name, bad
    push_for_picker(d, [fx])

    def offline():
        res = _send_in_chat(r, fx, key, "offline")
        if res:
            return res
        time.sleep(OFFLINE_WAIT_S)
        ns = d.wait_for(lambda n: _has_names(n, [fx["name"]]), 10)
        j = _fetch(r, key, fx, OFFLINE_PROBE_S)
        name, ns = d.evidence("media-offline-send")
        if j.get("ok"):
            return False, name, "%s was sent while the network was cut" % fx["name"]
        if j.get("error") != NOT_FOUND:
            return False, name, "peer probe for %s failed with %r, not %s" % (fx["name"], j.get("error"), NOT_FOUND)
        if not _has_names(ns or [], [fx["name"]]):
            return False, name, "pending bubble of %s not shown while offline (screen had: %s)" % (
                fx["name"], _near(ns))
        return None
    res = _with_network_cut(r, offline)
    if res:
        return res
    j = _fetch(r, key, fx, FETCH_WAIT_S)
    name, _ = d.evidence("media-offline-after-restore")
    if not j.get("ok"):
        return False, name, "queued send did not go out after the network came back within %d s: %s" % (
            FETCH_WAIT_S, j.get("error", "not found"))
    if j.get("sha256") != fx["sha256"]:
        return False, name, "sha256 mismatch for queued %s: sent %s, peer fetched %s" % (
            fx["name"], fx["sha256"], j.get("sha256"))
    return True, name, "pending bubble shown and nothing reached the room while offline; after restore the peer fetched %s, sha256 %s" % (
        fx["name"], fx["sha256"][:12])


def step_cancel_upload(r, key="enc"):
    if _need_new_binary(r):
        return False, "-", OLD_BINARY
    return _end_in_room(r, key, lambda: _cancel_upload(r, key))


def _cancel_upload(r, key):
    d = r.dev
    room = r.rooms["names"][key]
    fx = make_fixture("file", os.path.join(d.outdir, "media-fixtures"), "cancel-%s-%s" % (r.stamp, SPEC["file"][1]))
    cancel_id = IDS["cancel-upload"]
    bad = _guard_room(r, r.open_room(room), key)
    if bad:
        name, _ = d.evidence("media-cancel-not-in-room")
        return False, name, bad
    push_for_picker(d, [fx])

    def cancel():
        res = _send_in_chat(r, fx, key, "cancel")
        if res:
            return res
        ns = d.wait_for(lambda n: _by_id(n, cancel_id) is not None, CANCEL_BUBBLE_WAIT_S)
        ctl = _by_id(ns, cancel_id)
        if ctl is None:
            name, _ = d.evidence("media-cancel-no-control")
            return False, name, "cancel control %s never shown on the pending bubble of %s (searched resource-id %s; screen had: %s)" % (
                cancel_id, fx["name"], cancel_id, _near(ns))
        d.tap_node(ctl)
        time.sleep(2)
        return None
    res = _with_network_cut(r, cancel)
    if res:
        return res
    j = _fetch(r, key, fx, CANCEL_WAIT_S)
    d.wait_for(lambda n: bool(n) and not _has_names(n, [fx["name"]]), 10)
    name, ns2 = d.evidence("media-cancel-upload")
    if j.get("ok"):
        return False, name, "cancelled upload reached the room: peer fetched %s" % fx["name"]
    if j.get("error") != NOT_FOUND:
        return False, name, "peer probe for %s failed with %r, not %s" % (fx["name"], j.get("error"), NOT_FOUND)
    if not ns2:
        return False, name, "phone screen unreadable after the cancel: uiautomator dump failed"
    if _has_names(ns2, [fx["name"]]):
        return False, name, "bubble of cancelled %s is still on the screen" % fx["name"]
    return True, name, "cancel tapped offline; after restore the peer found no %s and the bubble is gone" % fx["name"]


def _saved_path(nodes):
    """Path from the 'Saved to <path>' snackbar (any shipped locale), or ''."""
    for pat in lib.arb_strings(["imagePreviewSavedTo"]):
        head = pat.split("{path}")[0]
        for n in nodes:
            for text in (n["text"], n["desc"]):
                if head and head in text:
                    tail = text.split(head, 1)[1].strip()
                    if tail:
                        return tail
    return ""


def _mismatch_facts(dev, path, fx, shell_sha):
    """What the device file really is when its sha256 is not the peer's: a second, independent read
    (exec-out cat) with its own sha256, size, first 32 bytes in hex, whether the peer's fixture starts
    the same way, and the same read again after a pause (a file still being flushed changes between the
    two). The bytes are kept next to the evidence as media-saved-device-file.bin."""
    reads = []
    for i in range(2):
        data = dev.adb("exec-out", "cat", path, binary=True) or b""
        reads.append(data)
        if i == 0:
            time.sleep(SAVE_RECHECK_S)
    first, second = reads
    try:
        with open(fx["path"], "rb") as fh:
            sent = fh.read()
    except OSError:
        sent = b""
    try:
        with open(os.path.join(dev.outdir, "media-saved-device-file.bin"), "wb") as fh:
            fh.write(first)
    except (OSError, AttributeError):
        pass
    cat_sha = hashlib.sha256(first).hexdigest()
    return ("exec-out cat sha256 %s (%s the shell sha256sum), size %d bytes vs %d sent, first 32 bytes %s vs sent %s, "
            "second read after pause %s the first" % (
                cat_sha, "equals" if cat_sha == shell_sha else "differs from", len(first), len(sent),
                first[:32].hex(), sent[:32].hex(), "equals" if second == first else "differs from"))


def step_recv_saved_sha(r, key="enc"):
    if _need_new_binary(r):
        return False, "-", OLD_BINARY
    d = r.dev
    fx = make_fixture("nonlatin", os.path.join(d.outdir, "media-fixtures"), "saved-%s-%s" % (r.stamp, SPEC["nonlatin"][1]))
    ok, j = _peer_send(r, key, fx)
    if not ok:
        return False, "-", "peer sendfile failed for %s (%s)" % (fx["name"], j.get("error", "no ok"))
    # The step before may have left the app elsewhere (the share picker, room details): go to the
    # room first, the bubble is looked for inside it.
    r.open_room(r.rooms["names"][key])
    ns = d.wait_for(lambda n: _has_names(n, [fx["name"]]), BUBBLE_WAIT_S)
    if not _has_names(ns, [fx["name"]]):
        name, _ = d.evidence("media-saved-no-bubble")
        return False, name, "no bubble with file name %s on screen to save from" % fx["name"]
    if r.open_menu_for(fx["name"]) is None:
        name, _ = d.evidence("media-saved-no-menu")
        return False, name, "message menu for %s did not open" % fx["name"]
    save = r.menu_item(lib.arb_strings(["saveFile"]))
    if save is None:
        name, _ = d.evidence("media-saved-no-entry")
        return False, name, "menu entry 'Save file' not found for %s" % fx["name"]
    d.tap_node(save)
    box = {}

    def snack(ns):
        box["path"] = _saved_path(ns)
        return bool(box["path"])
    d.wait_for(snack, SAVE_WAIT_S)
    path = box.get("path", "")
    name, _ = d.evidence("media-saved-file")
    if not path:
        return False, name, "saved file not found: no 'Saved to <path>' confirmation within %d s (looked in %s)" % (
            SAVE_WAIT_S, SAVE_DIR_FALLBACK)
    got, why = "", ""
    end = time.time() + SAVE_FILE_WAIT_S
    while True:
        got, why = device_sha_why(d, path)
        if got or time.time() >= end:
            break
        time.sleep(SAVE_FILE_POLL_S)  # was 2 s; the bound is SAVE_FILE_WAIT_S, as before
    if not got:
        return False, name, "app reported 'Saved to %s' but the file is not readable from the shell within %d s: %s" % (
            path, SAVE_FILE_WAIT_S, why)
    if got != fx["sha256"]:
        return False, name, "saved file sha256 mismatch at %s: peer sent %s, device has %s; %s" % (
            path, fx["sha256"], got, _mismatch_facts(d, path, fx, got))
    return True, name, "saved %s to %s, sha256 equals the sent %s" % (fx["name"], path, fx["sha256"][:12])


def step_runner(name):
    """fn(r) running the media step `name` of this harness's plan (the step functions are looked up at call time)."""
    st = _STEPS[name]
    if name not in STEP_ORDER:
        raise KeyError(name)
    k = st["kind"]
    if st["direction"] == "recv":
        return lambda r: step_recv(r, k)
    if st["direction"] == "send":
        return (lambda r: APP_SEND_STEPS[k](r)) if k in APP_SEND_STEPS else (lambda r: step_send(r, k))
    return lambda r: {"media_autosave_gallery": step_autosave_gallery, "media_offline_send": step_send_offline,
                      "media_cancel_upload": step_cancel_upload, "media_saved_file_sha": step_recv_saved_sha}[name](r)
