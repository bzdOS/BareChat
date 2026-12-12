# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Behaviour of tool/scenario/media_core.py, the media helpers the three harnesses share.

Fixture bytes are parsed, the verdicts run against stubbed fetch-media answers and event lists, the console call runs
against a stub runner, and Android, Windows and Linux are shown to expose the very function objects of the core.
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_media_core.py
"""
import hashlib
import io
import os
import re
import struct
import sys
import types
import zipfile

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
for sub in ("scenario", "linux", "windows", "android_scenario"):
    sys.path.insert(0, os.path.join(TOOL, sub))
import media_core as core  # noqa: E402
import wl_media  # noqa: E402
import stand_media  # noqa: E402
import media_fixtures as mf  # noqa: E402


# ---- fixture bytes ---------------------------------------------------------------------------------------------

def test_minimal_pdf_has_header_xref_offsets_and_trailer():
    pdf = core.minimal_pdf()
    assert pdf.startswith(b"%PDF-1.4\n") and pdf.endswith(b"%%EOF\n")
    start = int(re.search(rb"startxref\n(\d+)\n", pdf).group(1))
    assert pdf[start:start + 4] == b"xref"
    offs = re.findall(rb"(\d{10}) 00000 n ", pdf)
    assert len(offs) == 3
    for n, off in enumerate(offs, 1):   # every xref entry points at its "<n> 0 obj"
        assert pdf[int(off):].startswith(b"%d 0 obj" % n)
    assert b"/Root 1 0 R" in pdf and b"/Size 4" in pdf


def test_exif_jpeg_roundtrip_and_plain_jpeg_has_no_make():
    soi = b"\xff\xd8\xff\xd9"
    withx = core.with_exif(soi, "CamX", orientation=3)
    assert withx[:2] == b"\xff\xd8" and withx[2:4] == b"\xff\xe1"
    seglen = struct.unpack(">H", withx[4:6])[0]
    assert withx[6:12] == b"Exif\0\0" and withx[2 + 2 + seglen:] == b"\xff\xd9"
    assert core.jpeg_make(withx) == "CamX"
    assert core.jpeg_make(soi) is None
    assert core.jpeg_make(withx.replace(b"CamX", b"CamY")) == "CamY"
    with pytest.raises(ValueError):
        core.with_exif(b"not a jpeg")


def test_orientation_is_written_into_the_ifd():
    seg = core.exif_app1("M", orientation=1)
    tiff = seg[10:]
    n = struct.unpack("<H", tiff[8:10])[0]
    tags = {struct.unpack("<H", tiff[10 + 12 * k:12 + 12 * k])[0]: tiff[10 + 12 * k:22 + 12 * k] for k in range(n)}
    assert struct.unpack("<H", tags[0x0112][8:10])[0] == 1
    assert struct.unpack("<H", core.exif_app1("M")[10:][10 + 12 + 8:10 + 12 + 10])[0] == 6   # default orientation


def test_archive_is_a_real_zip(tmp_path):
    p = str(tmp_path / "a.zip")
    core.write_archive(p, "hello")
    with zipfile.ZipFile(p) as z:
        assert z.namelist() == ["a.txt"] and z.read("a.txt") == b"hello"


def test_large_file_has_exact_size_stable_sha_and_the_seed_matters(tmp_path):
    a, b, c = (str(tmp_path / n) for n in "abc")
    sha = core.write_large(a, 2500, 1000, "seed-")
    assert os.path.getsize(a) == 2500 and sha == core.sha256_file(a) == hashlib.sha256(open(a, "rb").read()).hexdigest()
    assert core.write_large(b, 2500, 1000, "seed-") == sha
    assert core.write_large(c, 2500, 1000, "other-") != sha
    assert core.write_large(str(tmp_path / "d"), 2501, 1000, "seed-") != sha
    first = hashlib.shake_256(b"seed-0").digest(1000)
    assert open(a, "rb").read()[:1000] == first


@pytest.mark.parametrize("limit,want", [(None, 100), ("", 100), ("junk", 100), (0, 100), (-5, 100), (True, 100),
                                        (50, 50), ("50", 50), (500, 100)])
def test_clamp_large_size(limit, want):
    assert core.clamp_large_size(100, limit) == want


def test_run_tool_reports_the_tool_and_stderr_on_failure():
    def runner(cmd, **kw):
        return types.SimpleNamespace(returncode=3, stderr=b"boom")
    with pytest.raises(RuntimeError, match=r"convert failed rc=3: boom"):
        core.run_tool(["convert", "x"], runner=runner)
    core.run_tool(["convert"], runner=lambda cmd, **kw: types.SimpleNamespace(returncode=0, stderr=b""))


# ---- bc_console --------------------------------------------------------------------------------------------------

def test_console_password_is_on_stdin_and_not_in_argv_or_result():
    seen = {}

    def runner(cmd, **kw):
        seen["cmd"], seen["kw"] = cmd, kw
        return types.SimpleNamespace(returncode=0, stdout='{"ok": true}\n', stderr="")
    rc, out, err = core.run_console("/bin/bc", ["send-file", "@u:s", "-", "!r:s", "/f"], "S3cret-pw", {"A": "1"},
                                    timeout=9, runner=runner)
    assert (rc, out, err) == (0, '{"ok": true}\n', "")
    assert seen["cmd"] == ["/bin/bc", "send-file", "@u:s", "-", "!r:s", "/f"]
    assert not any("S3cret-pw" in str(a) for a in seen["cmd"])
    assert seen["kw"]["input"] == "S3cret-pw\n" and seen["kw"]["env"] == {"A": "1"} and seen["kw"]["timeout"] == 9
    assert "S3cret-pw" not in repr((rc, out, err))


def test_console_without_password_sends_no_stdin():
    seen = {}
    core.run_console("b", ["timeline"], None, runner=lambda cmd, **kw: seen.update(kw) or
                     types.SimpleNamespace(returncode=0, stdout="", stderr=""))
    assert seen["input"] is None


def test_clean_env_drops_proxies_and_store_key_is_stable_base64():
    env = core.clean_env({"http_proxy": "x", "HTTPS_PROXY": "y", "KEEP": "1"})
    assert env == {"KEEP": "1"}
    assert core.store_key("a") == core.store_key("a") != core.store_key("b")
    import base64
    assert base64.b64decode(core.store_key("a")) == hashlib.sha256(b"a").digest()


@pytest.mark.parametrize("out,err,want", [("", "usage: bc <send|send-file>", True), ("usage send-file", "", True),
                                          ("", "usage: bc <send>", False)])
def test_has_send_file_reads_the_usage_text(out, err, want):
    run = lambda cmd, **kw: types.SimpleNamespace(stdout=out, stderr=err)
    assert core.has_send_file("b", run=run) is want
    assert core.has_send_file("b", {"E": "1"}, run) is want


def test_has_send_file_false_when_the_binary_cannot_run():
    def run(cmd, **kw):
        raise OSError("no such file")
    assert core.has_send_file("b", run=run) is False


# ---- app media verdicts ------------------------------------------------------------------------------------------

def _ans(**kw):
    return dict({"ok": True, "size": 10}, **kw)


@pytest.fixture
def mimes(monkeypatch):
    box = {"m": "", "wh": (512, 512)}
    monkeypatch.setattr(core, "mime_of", lambda p: box["m"])
    monkeypatch.setattr(core, "image_size", lambda p: box["wh"])
    return box


def test_event_matches_needs_the_flag_of_voice_and_video_note():
    assert core.app_event_matches("voice", _ans(msgtype="m.audio", voice=True))
    assert not core.app_event_matches("voice", _ans(msgtype="m.audio"))
    assert core.app_event_matches("video_note", _ans(msgtype="m.video", video_note=True))
    assert not core.app_event_matches("video_note", _ans(msgtype="m.video"))
    assert not core.app_event_matches("video_note", _ans(msgtype="m.video", video_note=False))
    assert core.app_event_matches("sticker", _ans(msgtype="m.sticker"))
    assert not core.app_event_matches("sticker", {"ok": False, "msgtype": "m.sticker"})
    assert not core.app_event_matches("sticker", _ans(msgtype="m.image"))


def test_check_video_note_flag_and_mime(mimes):
    mimes["m"] = "video/mp4"
    ok = _ans(msgtype="m.video", video_note=True)
    assert core.check_app_media("video_note", ok, "/f") == ""
    assert "no video-note flag" in core.check_app_media("video_note", _ans(msgtype="m.video"), "/f")
    mimes["m"] = "text/plain"
    assert "mime of the downloaded video_note" in core.check_app_media("video_note", ok, "/f")


def test_check_voice_and_size_and_type(mimes):
    mimes["m"] = "audio/ogg"
    assert core.check_app_media("voice", _ans(msgtype="m.audio", voice=True), "/f") == ""
    assert "no voice flag" in core.check_app_media("voice", _ans(msgtype="m.audio"), "/f")
    assert "is m.file, expected m.audio" in core.check_app_media("voice", _ans(msgtype="m.file", voice=True), "/f")
    assert "empty" in core.check_app_media("voice", _ans(msgtype="m.audio", voice=True, size=0), "/f")
    assert "empty" in core.check_app_media("voice", _ans(msgtype="m.audio", voice=True, size="3"), "/f")


@pytest.mark.parametrize("fx", ["want", {"sha256": "want"}, {"sha": "want"}])
def test_check_sticker_sha_accepts_string_and_both_dict_spellings(mimes, fx):
    mimes["m"] = "image/png"
    assert core.check_app_media("sticker", _ans(msgtype="m.sticker", sha256="want"), "/f", fx) == ""
    why = core.check_app_media("sticker", _ans(msgtype="m.sticker", sha256="other"), "/f", fx)
    assert "sticker sha256 mismatch: picked want, peer fetched other" in why
    assert core.check_app_media("sticker", _ans(msgtype="m.sticker", sha256="other"), "/f") == ""   # no fixture, no compare
    mimes["wh"] = (0, 0)
    assert "does not decode" in core.check_app_media("sticker", _ans(msgtype="m.sticker", sha256="want"), "/f", fx)


class Clock:
    def __init__(self):
        self.t = 0.0
        self.sleeps = []

    def now(self):
        return self.t

    def sleep(self, s):
        self.sleeps.append(s)
        self.t += s


def _poll(events, answers, kind, wait_s=5, **kw):
    clk, fetched = Clock(), []

    def fetch(eid):
        fetched.append(eid)
        return answers.get(eid)
    got = core.poll_app_media(lambda: events, fetch, kind, wait_s, now=clk.now, sleep=clk.sleep, **kw)
    return got, fetched, clk


def test_poll_finds_the_video_note_and_skips_the_peers_own_and_redacted_events():
    events = [{"event_id": "$old", "sender": "@app:s"},
              {"event_id": "$mine", "sender": "@peer:s"},
              {"event_id": "$red", "sender": "@app:s", "redacted": True},
              {"event_id": "nodollar", "sender": "@app:s"}]
    answers = {"$old": _ans(msgtype="m.video", video_note=True, name="v.mp4"), "$mine": _ans(msgtype="m.video", video_note=True)}
    got, fetched, _ = _poll(events, answers, "video_note", peer_user="peer")
    assert got["name"] == "v.mp4" and fetched == ["$old"]


def test_poll_reports_a_plain_video_as_the_wrong_kind():
    events = [{"event_id": "$v", "sender": "@app:s"}]
    got, fetched, _ = _poll(events, {"$v": _ans(msgtype="m.video")}, "video_note", peer_user="peer")
    assert got["ok"] is False and got["error"] == "not_found"
    assert "not a video_note" in got["last_error"] and "m.video" in got["last_error"]
    assert fetched == ["$v"]   # an ok answer of another kind is remembered: fetched once, not every poll


def test_poll_retries_a_failed_fetch_then_succeeds():
    events = [{"event_id": "$a", "sender": "@app:s"}]
    calls = []

    def fetch(eid):
        calls.append(eid)
        return {"ok": False, "error": "not decrypted"} if len(calls) < 3 else _ans(msgtype="m.sticker")
    clk = Clock()
    got = core.poll_app_media(lambda: events, fetch, "sticker", 30, "peer", now=clk.now, sleep=clk.sleep)
    assert got["msgtype"] == "m.sticker" and len(calls) == 3 and clk.sleeps == [core.APP_FETCH_POLL_S] * 2


def test_poll_times_out_with_the_last_fetch_error():
    events = [{"event_id": "$a", "sender": "@app:s"}]
    got, _, clk = _poll(events, {"$a": {"ok": False, "error": "boom"}}, "sticker", wait_s=2, peer_user="peer")
    assert got == {"ok": False, "error": "not_found", "last_error": "boom"} and clk.t > 2
    got, _, _ = _poll([], {}, "sticker", wait_s=1, peer_user="peer")
    assert got == {"ok": False, "error": "not_found"}


def test_poll_by_app_part_takes_only_senders_that_contain_it_and_polls_at_the_given_pace():
    events = [{"event_id": "$x", "sender": "@someone:s"}, {"event_id": "$y", "sender": "@bc_app_1:s"}]
    answers = {"$x": _ans(msgtype="m.sticker"), "$y": {"ok": False, "error": "later"}}
    got, fetched, clk = _poll(events, answers, "sticker", wait_s=5, app_part="bc_app", poll_s=2)
    assert fetched and set(fetched) == {"$y"} and got["error"] == "not_found" and set(clk.sleeps) == {2}


# ---- the platforms re-export the core, by identity ---------------------------------------------------------------

SHARED_NAMES = {
    mf: ("minimal_pdf", "exif_app1", "jpeg_make", "sha256_file", "console_has_send_file", "last_json",
         "app_event_matches", "poll_app_media", "mime_of", "image_size", "check_app_media"),
    wl_media: ("exif_make", "sha256_of", "has_send_file", "mime_of", "image_size", "app_event_matches",
               "check_app_media"),
    stand_media: ("minimal_pdf", "exif_make", "sha256_of", "console_has_send_file"),
}
CORE_NAME = {"console_has_send_file": "has_send_file", "exif_make": "jpeg_make", "sha256_of": "sha256_file"}


@pytest.mark.parametrize("mod,name", [(m, n) for m, ns in SHARED_NAMES.items() for n in ns])
def test_platform_exposes_the_function_object_of_the_core(mod, name):
    assert getattr(mod, name) is getattr(core, CORE_NAME.get(name, name))


def test_every_platform_shares_one_media_steps_table():
    assert mf.SHARED is wl_media.SHARED is stand_media.SHARED is core.SHARED


@pytest.mark.parametrize("mod", [mf, wl_media, stand_media])
def test_platform_expectation_tables_are_the_cores_subset(mod):
    for k, v in mod.APP_MSGTYPE.items():
        assert core.APP_MSGTYPE[k] == v and core.APP_MIME_OK[k] == mod.APP_MIME_OK[k]


# ---- the platform wrappers still behave as before, through the core ---------------------------------------------

def test_wrappers_give_the_core_verdicts(mimes):
    mimes["m"] = "video/mp4"
    j = _ans(msgtype="m.video", video_note=True)
    assert mf.check_app_media("video_note", j, "/f") == ""
    assert wl_media.check_app_media("video_note", _ans(msgtype="m.video"), "/f") != ""   # Linux now checks the flag
    mimes["m"] = "image/png"
    st = _ans(msgtype="m.sticker", sha256="abc", path="/f")
    assert stand_media.check_app_media("sticker", st, "abc") == ""
    assert "mismatch" in stand_media.check_app_media("sticker", st, "zzz")
    assert wl_media.check_app_media("sticker", st, "/f", {"sha": "abc"}) == ""
    assert "mismatch" in wl_media.check_app_media("sticker", st, "/f", {"sha": "zzz"})


def test_linux_poll_wrapper_uses_the_app_part_and_two_second_pace():
    events = [{"event_id": "$y", "sender": "@bc_app_1:s"}]
    clk = Clock()
    got = wl_media.poll_app_media(lambda: events, lambda e: {"ok": False, "error": "later"}, "sticker", 5, "bc_app",
                                  now=clk.now, sleep=clk.sleep)
    assert got["error"] == "not_found" and set(clk.sleeps) == {2}


def test_windows_send_file_puts_the_password_on_stdin_only(tmp_path, monkeypatch):
    seen = {}

    def fake_run(cmd, **kw):
        seen["cmd"], seen["kw"] = cmd, kw
        return types.SimpleNamespace(returncode=0, stdout='{"ok": true, "sha256": "s"}\n', stderr="")
    monkeypatch.setattr(stand_media.subprocess, "run", fake_run)
    sc = types.SimpleNamespace(ub="b", secret=lambda who: "PW-xyz", user=lambda who: "bob")
    ans = stand_media.send_file(sc, "/bin/bc", {}, "!r:s", {"path": "/f", "args": ["--kind", "file"]})
    assert ans["ok"] is True
    assert seen["cmd"] == ["/bin/bc", "send-file", "bob", "-", "!r:s", "/f", "--kind", "file"]
    assert "PW-xyz" not in " ".join(seen["cmd"]) and seen["kw"]["input"] == "PW-xyz\n"


def test_linux_console_puts_the_password_on_stdin_only(tmp_path, monkeypatch):
    seen = {}

    def fake_run(cmd, **kw):
        seen["cmd"], seen["kw"] = cmd, kw
        return types.SimpleNamespace(returncode=0, stdout="{}", stderr="")
    monkeypatch.setattr(wl_media.subprocess, "run", fake_run)
    monkeypatch.setenv("http_proxy", "http://p")
    assert wl_media.console("/bin/bc", ["timeline", "u", "-", "!r"], "PW-abc", str(tmp_path)) == (0, "{}", "")
    assert "PW-abc" not in " ".join(seen["cmd"]) and seen["kw"]["input"] == "PW-abc\n"
    assert "http_proxy" not in seen["kw"]["env"] and seen["kw"]["env"]["BARECHAT_DB_PATH"].endswith("peer-store")


def test_fixtures_of_every_platform_come_from_the_core_pdf(tmp_path):
    items = wl_media.fixtures("file", str(tmp_path / "l"), "1")
    assert open(items[0]["path"], "rb").read() == core.minimal_pdf()
    mfx = mf.make_fixture("file", str(tmp_path / "a"))
    assert open(mfx["path"], "rb").read() == core.minimal_pdf() and mfx["sha256"] == core.sha256_file(mfx["path"])


def _check_on(mod, kind, ans):
    if mod is stand_media:
        return mod.check_app_media(kind, dict(ans, path="/f"))
    return mod.check_app_media(kind, ans, "/f")


@pytest.mark.parametrize("mod", [mf, wl_media, stand_media], ids=["android", "linux", "windows"])
def test_every_platform_rejects_a_video_note_without_the_flag_and_accepts_one_with_it(mod, mimes):
    mimes["m"] = "video/mp4"
    assert "no video-note flag" in _check_on(mod, "video_note", _ans(msgtype="m.video"))
    assert _check_on(mod, "video_note", _ans(msgtype="m.video", video_note=True)) == ""


def test_send_file_verdict_ok_failure_with_error_and_garbage():
    assert core.send_file_verdict(0, '{"ok": true, "event_id": "$x"}\n') == (True, "")
    ok, why = core.send_file_verdict(
        1, 'log line\n{"ok": false, "queued": true, "error": "send still queued: no progress for 20 s"}\n')
    assert ok is False and "no progress for 20 s" in why and "queued=True" in why
    ok, why = core.send_file_verdict(1, "x" * 500)
    assert ok is False and why.endswith("x" * 300) and "x" * 301 not in why
    assert core.send_file_verdict(0, "")[0] is False
    assert core.send_file_verdict(0, '{"ok": false}')[0] is False
