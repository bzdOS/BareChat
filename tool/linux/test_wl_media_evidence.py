# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""wl_media.offline_evidence on synthetic fixture logs (no real stand log is read)."""
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import wl_media  # noqa: E402

SINCE = 1_800_000_100.0


def iso(ep):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ep))


def hs_lines(extra=()):
    old, new = SINCE - 50, SINCE + 5
    return [
        "%s INFO PUT /_matrix/client/v3/rooms/!oldroom:hs.test/send/m.room.message/t1 -> 200" % iso(old),
        "%s INFO PUT /_matrix/client/v3/rooms/!r1:hs.test/send/m.room.message/t2 -> 200" % iso(new),
        "%s INFO POST /_matrix/media/v3/upload -> 502" % iso(new + 1),
        "%s INFO GET /_matrix/client/v3/sync -> 200" % iso(new + 2),
    ] + list(extra)


def app_lines():
    old, new = SINCE - 30, SINCE + 3
    return [
        "%s queue_resume: before restart" % iso(old),
        "%s queue_resume: resumed 2 items for @bc_lin_a1:hs.test token=syt_SECRETTOKEN12345" % iso(new),
        "%s sync round 1" % iso(new + 1),
        "%s sync round 2" % iso(new + 2),
        "%s send_queue: waiting room !abc:hs.test " % iso(new + 3) + "x" * 300,
    ]


def write(tmp, name, lines):
    p = tmp / name
    p.write_text("\n".join(lines) + "\n")
    return str(p)


def test_requests_after_restart_counted(tmp_path):
    out = wl_media.offline_evidence(write(tmp_path, "hs.log", hs_lines()), write(tmp_path, "a.log", app_lines()), SINCE, 12)
    assert "PUT /send/: 1, POST /upload: 1" in out
    assert "2xx=1" in out and "5xx=1" in out
    assert "queue_resume lines: 1, sync round lines: 2" in out
    assert "no-network drop 12s after the server start" in out


def test_no_requests_after_restart(tmp_path):
    only_old = hs_lines()[:1] + hs_lines()[3:]
    out = wl_media.offline_evidence(write(tmp_path, "hs.log", only_old), write(tmp_path, "a.log", app_lines()), SINCE, 3)
    assert "PUT /send/: 0, POST /upload: 0 since the restart (status none)" in out


def test_unreadable_logs_say_unknown(tmp_path):
    out = wl_media.offline_evidence(str(tmp_path / "nope.log"), "", SINCE, None)
    assert "server requests unknown: cannot read nope.log" in out
    assert "app core unknown: cannot read no path" in out
    assert "no-network drop unknown: not measured" in out
    assert "unknown: restart time not given" in wl_media.offline_evidence("x", "y", "")


def test_masking_and_cut_to_160(tmp_path):
    out = wl_media.offline_evidence(write(tmp_path, "hs.log", hs_lines()), write(tmp_path, "a.log", app_lines()), SINCE, 1,
                                    secrets=("pw-Sekret-9f3k",))
    for leak in ("syt_SECRETTOKEN12345", "@bc_lin_a1:hs.test", "!abc:hs.test", "!r1:hs.test", "bc_lin_a1"):
        assert leak not in out
    assert max(len(p) for p in out.split(" | ")) < 400
    assert "x" * 200 not in out


def test_time_filter_matters(tmp_path, monkeypatch):
    """Falsification handle: with the cut moved before every line the old entries are counted too."""
    hs, app = write(tmp_path, "hs.log", hs_lines()), write(tmp_path, "a.log", app_lines())
    late = wl_media.offline_evidence(hs, app, SINCE)
    early = wl_media.offline_evidence(hs, app, SINCE - 1000)
    assert "PUT /send/: 1," in late and "PUT /send/: 2," in early
    assert "queue_resume lines: 1," in late and "queue_resume lines: 2," in early


def test_verify_failure_carries_evidence(tmp_path, monkeypatch):
    monkeypatch.setenv("WL_HS_LOG", write(tmp_path, "hs.log", hs_lines()))
    monkeypatch.setenv("WL_MEDIA_APP_LOG", write(tmp_path, "a.log", app_lines()))
    monkeypatch.setenv("WL_MEDIA_RESTART_EPOCH", str(SINCE))
    monkeypatch.setenv("WL_MEDIA_NET_DROP_S", "7")
    console = tmp_path / "bc_console"
    console.write_text('#!/bin/sh\necho "{\\"ok\\": true, \\"events\\": []}"\n')
    console.chmod(0o755)
    ok, text = wl_media.offline_verify("bc_lin_a", "u", "pw", "!r:x", str(tmp_path), "r1", binpath=str(console),
                                       sleep=lambda s: None, clock=iter([0, 100]).__next__, wait_s=60)
    assert not ok and "never left" in text and "PUT /send/: 1" in text and "drop 7s" in text
