# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_MEDIA_CORE
# purpose: The media helpers the Android, Windows and Linux scenario harnesses share, written once: the shared
#   media_steps.json, fixture bytes (PDF, EXIF JPEG, zip, large deterministic file, ImageMagick/ffmpeg media), sha and
#   mime, the bc_console call (password on stdin only), has_send_file, and the app-media verdict (app_event_matches,
#   poll_app_media, check_app_media). Platform modules re-export these under their old names.
# input: plain values (paths, kinds, fetch-media answers as dicts) and injectable runners/clocks; no harness state.
# output: bytes, sha256 hex strings, verdict strings ('' = right), fetch-media answers.
# sideEffects: write_* / make_* write the file they are given; run_console and has_send_file run the console binary.
#   This module contains no UI selector (no find, tap or text needle).
# END_MEDIA_CORE

import hashlib
import json
import os
import struct
import subprocess
import time
import zipfile

PROXY_VARS = ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")

# One source for the media steps of all three stand harnesses: tool/scenario/media_steps.json (names, order, fixture
# names / mimes / sizes, large-file rule, per-platform exceptions with their reasons).
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "media_steps.json"), encoding="utf-8") as _f:
    SHARED = json.load(_f)

EXIF_MAKE = SHARED["exif_make"]
LARGE_SIZE = SHARED["large"]["size_bytes"]
LARGE_CHUNK = SHARED["large"]["chunk_bytes"]
LARGE_WAIT_S = SHARED["large"]["wait_s"]
APP_FETCH_POLL_S = 0.5


def app_expect(platform):
    """(kind -> peer msgtype, kind -> accepted mime prefixes/exact) of the app-sent kinds of `platform`.
    m4a/3gp are ISO media: `file` may say video/mp4, so the shared list names both."""
    msgtype = {k: v["msgtype"] for k, v in SHARED["app_expect"].items() if platform in v["platforms"]}
    mime_ok = {k: tuple(v["mime_ok"]) for k, v in SHARED["app_expect"].items() if platform in v["platforms"]}
    return msgtype, mime_ok


# kind -> peer msgtype / accepted mimes for every platform; the checks below take the platform's table as an
# argument when it differs, and default to the union of what the shared file lists.
APP_MSGTYPE = {k: v["msgtype"] for k, v in SHARED["app_expect"].items()}
APP_MIME_OK = {k: tuple(v["mime_ok"]) for k, v in SHARED["app_expect"].items()}


# ---- sha, mime, size -------------------------------------------------------------------------------------------

def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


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


# ---- large fixture ---------------------------------------------------------------------------------------------

def write_large(path, size, chunk, seed):
    """Deterministic content of exactly `size` bytes, written chunk by chunk (never whole in memory): chunk i is
    SHAKE-256(seed + str(i)), so the sha256 is stable between runs. Returns the sha256, computed while writing."""
    h, left, i = hashlib.sha256(), size, 0
    with open(path, "wb") as f:
        while left > 0:
            b = hashlib.shake_256((seed + "%d" % i).encode()).digest(min(chunk, left))
            f.write(b)
            h.update(b)
            left -= len(b)
            i += 1
    return h.hexdigest()


def clamp_large_size(default, limit=None):
    """Bytes of the large fixture: `default`, clamped to the server's upload limit (m.upload.size) when it states
    one. A missing, zero, negative or malformed limit leaves `default`."""
    try:
        lim = int(limit) if limit not in (None, "") and not isinstance(limit, bool) else 0
    except (TypeError, ValueError):
        lim = 0
    return min(default, lim) if lim > 0 else default


# ---- fixture bytes ---------------------------------------------------------------------------------------------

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


def exif_app1(make=EXIF_MAKE, orientation=6):
    """APP1 segment: little-endian TIFF, IFD0 with Make (0x010F) and Orientation (0x0112)."""
    mk = make.encode() + b"\0"
    ifd_off = 8
    data_off = ifd_off + 2 + 2 * 12 + 4
    ifd = struct.pack("<H", 2)
    ifd += struct.pack("<HHII", 0x010F, 2, len(mk), data_off)
    ifd += struct.pack("<HHIHH", 0x0112, 3, 1, orientation, 0)
    ifd += struct.pack("<I", 0)
    tiff = b"II*\0" + struct.pack("<I", ifd_off) + ifd + mk
    body = b"Exif\0\0" + tiff
    return b"\xff\xe1" + struct.pack(">H", len(body) + 2) + body


def with_exif(jpeg, make=EXIF_MAKE, orientation=6):
    """The JPEG bytes with an Exif APP1 segment (Make + Orientation) right after SOI."""
    if jpeg[:2] != b"\xff\xd8":
        raise ValueError("not a JPEG")
    return jpeg[:2] + exif_app1(make, orientation) + jpeg[2:]


def jpeg_make(data):
    """Make string of the first Exif APP1 segment of a JPEG, or None (own parser of the bytes)."""
    i = data.find(b"Exif\0\0")
    if i < 0 or data[:2] != b"\xff\xd8":
        return None
    t = data[i + 6:]
    e = "<" if t[:2] == b"II" else ">"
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


def write_archive(path, text="media fixture archive\n"):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("a.txt", text)


def run_tool(cmd, runner=None):
    """Run a fixture tool (convert, ffmpeg); RuntimeError with the tool name and stderr tail when it fails."""
    r = (runner or subprocess.run)(cmd, capture_output=True, timeout=120)
    if r.returncode != 0:
        err = r.stderr if isinstance(r.stderr, str) else (r.stderr or b"").decode("utf-8", "replace")
        raise RuntimeError("%s failed rc=%s: %s" % (cmd[0], r.returncode, err[-200:]))


def make_jpeg(path, source="gradient:blue-red", size="640x480"):
    """A real JPEG/PNG (by the extension of `path`) of ImageMagick `source`."""
    run_tool(["convert", "-size", size, source, path])


def make_video(path):
    run_tool(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=320x320:rate=10",
              "-t", "2", "-pix_fmt", "yuv420p", path])


def make_voice(path):
    run_tool(["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
              "-c:a", "libopus", path])


def make_sticker(path, color="green"):
    run_tool(["convert", "-size", "512x512", "xc:" + color, path])


# ---- bc_console ------------------------------------------------------------------------------------------------

def clean_env(env):
    """A copy of `env` without proxy variables (the stand is local)."""
    out = dict(env)
    for k in PROXY_VARS:
        out.pop(k, None)
    return out


def store_key(seed):
    """BARECHAT_STORE_KEY of a throwaway peer store: base64 of sha256(seed)."""
    import base64
    return base64.b64encode(hashlib.sha256(seed.encode()).digest()).decode()


def run_console(binary, args, password, env=None, timeout=180, runner=None):
    """One bc_console call. The password goes in through stdin only ("-" in args stands for it), never argv and
    never into anything returned or printed here. Returns (rc, stdout, stderr)."""
    r = (runner or subprocess.run)([binary] + list(args), env=env, input=(password + "\n") if password is not None else None,
               capture_output=True, text=True, timeout=timeout)
    return r.returncode, r.stdout, r.stderr


def send_file_verdict(rc, stdout_json_text, stderr_text=None):
    """The verdict of one console `send-file` call -> (ok, reason). ok only for rc 0 with "ok": true. A failure's
    reason carries the console's own `error` (why the send stayed queued or was refused) and the queued flag; output
    that holds no JSON object gives the first 300 characters of the raw text instead. Raw stdout and stderr are
    included in the reason so the cause can be read from the step log."""
    raw = stdout_json_text or ""
    err = stderr_text or ""
    js = None
    for line in reversed(raw.strip().splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                v = json.loads(line)
            except ValueError:
                continue
            if isinstance(v, dict):
                js = v
                break
    if js is None:
        reason = "send-file rc=%s, unrecognised output: %s" % (rc, raw[:300])
        if err.strip():
            reason += " | stderr: %s" % err.strip()[:300]
        return False, reason
    if rc == 0 and js.get("ok") is True:
        return True, ""
    reason = "send-file rc=%s ok=%s queued=%s" % (rc, js.get("ok"), js.get("queued"))
    if js.get("error"):
        reason += " error: %s" % js["error"]
    if err.strip():
        reason += " | stderr: %s" % err.strip()[:300]
    return False, reason


def has_send_file(binary, env=None, run=None):
    """Usage text of the peer console (printed on stderr with no args) must name send-file."""
    kw = {} if env is None else {"env": env}
    try:
        r = (run or subprocess.run)([binary], capture_output=True, text=True, timeout=30, **kw)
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


# ---- the app's media message, as the peer reads it -------------------------------------------------------------

def app_event_matches(kind, j):
    """Does a fetch-media answer `j` describe the app's message of `kind`?"""
    if not j.get("ok") or j.get("msgtype") != APP_MSGTYPE[kind]:
        return False
    if kind == "voice":
        return j.get("voice") is True
    if kind == "video_note":
        return j.get("video_note") is True
    return True


def poll_app_media(timeline, fetch, kind, wait_s, peer_user=None, now=time.time, sleep=time.sleep,
                   app_part=None, poll_s=APP_FETCH_POLL_S):
    """Peer side: the newest event of the app that fetch-media reads as the app's `kind`. The app's events are the
    ones NOT sent by `peer_user`, or, when `app_part` is given, the ones whose sender contains `app_part`.
    timeline() -> list of console events; fetch(event_id) -> fetch-media answer. Events that are not media (or
    other kinds) are remembered and not fetched twice; a failed fetch of the others (not decrypted yet) is
    retried. Returns the answer, or {"ok": False, "error": "not_found"} (with last_error when a fetch said why)."""
    deadline, seen, last, mismatch = now() + wait_s, set(), {}, ""
    while True:
        for e in reversed(timeline() or []):
            eid = e.get("event_id", "")
            sender = str(e.get("sender", ""))
            theirs = (app_part not in sender) if app_part is not None else sender.startswith("@%s:" % peer_user)
            if not eid.startswith("$") or eid in seen or e.get("redacted") or theirs:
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
        sleep(poll_s)


def _fx_sha(fx):
    """The picked file's sha256 from what a harness keeps: a hex string, or a dict with sha256 (Android) / sha."""
    if isinstance(fx, dict):
        return fx.get("sha256", fx.get("sha"))
    return fx


def check_app_media(kind, j, got_path, fx=None):
    """'' when the peer's answer and the downloaded file are right for `kind`, else the reason. `fx` is the picked
    sticker's sha256 (a string) or a fixture dict carrying sha256 / sha."""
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
        if fx is not None and j.get("sha256") != _fx_sha(fx):
            return "sticker sha256 mismatch: picked %s, peer fetched %s" % (_fx_sha(fx), j.get("sha256"))
    return ""
