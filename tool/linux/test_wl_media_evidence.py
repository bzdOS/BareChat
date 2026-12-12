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
    out = wl_media.offline_evidence(str(tmp_path / "nope.log"), "", SINCE, None, hs_explicit=True)
    assert "server requests unknown: cannot read %s" % (tmp_path / "nope.log") in out
    assert "app core unknown: no log path given" in out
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


def test_unset_server_log_names_the_missing_path(monkeypatch):
    monkeypatch.delenv("WL_HS_LOG", raising=False)
    monkeypatch.setenv("WL_HS_DIR", "/nonexistent-hs-dir")
    monkeypatch.setenv("WL_MEDIA_RESTART_EPOCH", str(SINCE))
    out = wl_media._evidence_from_env()
    assert "not available on the stand" in out and "unknown: no log path given" not in out.split("app core")[0]


def test_stand_mode_missing_derived_log_states_fact_without_path(tmp_path):
    missing = "/opt/barechat-tesths/data/hs.log"
    out = wl_media.offline_evidence(missing, "", SINCE)
    assert "not available on the stand (the stand server writes no per-request log)" in out
    assert "last requests" in out and "/opt/barechat-tesths" not in out and "cannot read" not in out.split("app core")[0]


def test_explicit_missing_log_still_names_the_path(tmp_path):
    out = wl_media.offline_evidence(str(tmp_path / "data" / "hs.log"), "", SINCE, hs_explicit=True)
    assert "cannot read %s" % (tmp_path / "data" / "hs.log") in out


def test_env_explicit_flag_reaches_evidence(monkeypatch, tmp_path):
    monkeypatch.setenv("WL_HS_LOG", str(tmp_path / "x.log"))
    monkeypatch.setenv("WL_HS_LOG_EXPLICIT", "1")
    monkeypatch.setenv("WL_MEDIA_RESTART_EPOCH", str(SINCE))
    assert "cannot read" in wl_media._evidence_from_env()
    monkeypatch.setenv("WL_HS_LOG_EXPLICIT", "0")
    assert "not available on the stand" in wl_media._evidence_from_env()


# The line shapes below are the core's REAL output: tracing_subscriber 0.3.23 fmt layer, default SystemTime timer
# (datetime.rs Display: "%04d-%02d-%02dT%02d:%02d:%02d.%06dZ", always UTC) with ANSI on (logging.rs init_logging builds
# fmt::layer().with_writer(stderr) without with_ansi(false)); the message strings are sync_loop.rs / e2ee_guard.rs ones.
def core_line(ep, msg):
    ts = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(ep)) + ".123456Z"
    return "\x1b[2m%s\x1b[0m \x1b[32m INFO\x1b[0m \x1b[2mbarechat_core::sync_loop\x1b[0m\x1b[2m:\x1b[0m %s" % (ts, msg)


def test_core_utc_ansi_line_parses_in_a_non_utc_zone(monkeypatch):
    monkeypatch.setenv("TZ", "Europe/Moscow")
    time.tzset()
    try:
        got = wl_media._line_epoch(core_line(SINCE + 10, "sync round start first=false round=2 token=some"))
    finally:
        monkeypatch.undo()
        time.tzset()
    assert abs(got - (SINCE + 10 + 0.123456)) < 1e-3


def test_core_lines_counted_after_restart_in_a_non_utc_zone(tmp_path, monkeypatch):
    monkeypatch.setenv("TZ", "Europe/Moscow")
    time.tzset()
    try:
        lines = [core_line(SINCE - 20, "sync round start first=false round=1 token=some"),
                 core_line(SINCE + 4, "sync round start first=false round=2 token=some"),
                 core_line(SINCE + 5, "sync round end first=false round=2 outcome=ok ms=3"),
                 core_line(SINCE + 6, "queue_resume: requests=1 dependent=0 key_discarded=true refresh=ok")]
        out = wl_media.offline_evidence("", write(tmp_path, "a.log", lines), SINCE, 5)
    finally:
        monkeypatch.undo()
        time.tzset()
    assert "queue_resume lines: 1, sync round lines: 2" in out


def _timeline_of(tmp_path, lines, since=SINCE):
    out = wl_media.offline_evidence("", write(tmp_path, "t.log", lines), since)
    return out.split("timeline from the network return")[1].split(": ", 1)[1].rsplit("; no-network drop", 1)[0].split(" | ")


def test_timeline_order_limits_and_no_dup(tmp_path):
    lines = ["%s sync round %d" % (iso(SINCE - 20 + i), i) for i in range(5)]  # before the return: excluded
    lines += ["%s send_queue: step %02d" % (iso(SINCE + i), i) for i in range(40)]
    lines.insert(7, "%s unrelated chatter" % iso(SINCE + 1))
    tl = _timeline_of(tmp_path, lines)
    assert [t.split("step ")[1] for t in tl] == ["%02d" % i for i in list(range(12)) + list(range(28, 40))]
    assert not any("sync round" in t for t in tl) and not any("chatter" in t for t in tl)
    assert all(iso(SINCE + 0)[:10] in t for t in tl)  # timestamps kept
    few = _timeline_of(tmp_path, ["%s send_queue: step %02d" % (iso(SINCE + i), i) for i in range(8)])
    assert len(few) == 8 and len(set(few)) == 8  # head and tail overlap: no duplicates


def test_timeline_masks_and_caps(tmp_path):
    ts = iso(SINCE + 2)
    lines = [
        "%s ERROR send_queue: room !abc123:hs.test event $Abcdefgh12345 tok syt_AAAA1111 syd_BBBB2222 host 10.1.2.3:8008 " % ts + "y" * 500,
        "\x1b[2m%s\x1b[0m WARN retry: timed out" % ts,
        "%s WARN last requests: PUT send in flight 95000ms (try 3, last status 502); POST upload no response 3ms !r9:hs.test " % ts
        + "ab " * 200,
    ]
    tl = _timeline_of(tmp_path, lines)
    joined = "".join(tl)
    for leak in ("!abc123", "$Abcdefgh", "syt_AAAA", "syd_BBBB", "10.1.2.3", "!r9:hs.test", "\x1b"):
        assert leak not in joined
    assert "<IP>" in joined and "<token>" in joined
    assert len(tl[0]) <= 200 and len(tl[1]) <= 200
    req = [t for t in tl if "last requests: " in t][0]
    assert "in flight 95000ms (try 3, last status 502); POST upload no response 3ms <id>" in req
    assert len(req) <= len(ts) + 1 + 400 and len(req) == len(ts) + 1 + 400  # kept up to 400 chars, not cut at 200


def test_timeline_no_lines_after_return(tmp_path):
    tl = _timeline_of(tmp_path, ["%s send_queue: old" % iso(SINCE - 5), "%s something else" % iso(SINCE + 1)])
    assert tl == ["none"]


def test_timeline_sdk_worker_lines_and_txn_id(tmp_path):
    ts = iso(SINCE + 1)
    lines = ["%s TRACE matrix_sdk::send_queue: %s" % (ts, m) for m in (
        "not enabled, sleeping", "queue is empty, sleeping", "received a request to send! room !r1:hs.test txn_id=txnABC123",
        "shutting down!")]
    lines += ["%s WARN Recoverable error in send queue for !r1:hs.test: network down" % ts, "%s ERROR Unrecoverable error x" % ts]
    tl = _timeline_of(tmp_path, lines)
    assert len(tl) == 6 and "txn_id=txnABC123" in tl[2] and "!r1" not in "".join(tl)
    assert [t for t in tl if "sleeping" in t][1].endswith("queue is empty, sleeping")


def _verify_with_events(tmp_path, monkeypatch, events):
    monkeypatch.setattr(wl_media, "_timeline_events", lambda *a, **k: events)
    return wl_media.offline_verify("bc_lin_a", "u", "pw", "!r:x", str(tmp_path), "r1", binpath="/x/console",
                                   sleep=lambda s: None, clock=iter([0, 100]).__next__, wait_s=60)


def test_offline_timeout_reports_b_side_empty(tmp_path, monkeypatch):
    ok, text = _verify_with_events(tmp_path, monkeypatch, [])
    assert not ok and "queued send never left" in text
    assert "app events in the last 30: none; undecrypted: 0" in text


def test_offline_timeout_reports_undecrypted_count(tmp_path, monkeypatch):
    ev = [{"sender": "@bc_lin_a1:hs.test", "type": "m.room.encrypted", "origin_server_ts": 5,
           "encrypted": {"session_id": "abcdef123456"}}]
    ok, text = _verify_with_events(tmp_path, monkeypatch, ev)
    assert not ok and "queued send never left" in text
    assert "undecrypted: 1" in text and "m.room.encrypted undecrypted session=abcdef12" in text


def test_offline_timeout_does_not_print_other_body(tmp_path, monkeypatch):
    ev = [{"sender": "@bc_lin_a1:hs.test", "type": "m.room.message", "msgtype": "m.text", "origin_server_ts": 5,
           "body": "SECRET-private-words"}]
    ok, text = _verify_with_events(tmp_path, monkeypatch, ev)
    assert not ok and "undecrypted: 0" in text
    assert "SECRET-private-words" not in text and "body=<other, 20 chars>" in text


def test_timeline_keeps_room_key_share_counts_and_masks_ids(tmp_path):
    ts = iso(SINCE + 2)
    lines = [
        "%s WARN room_key_share: devices_pre=3 members=2 post=[S1/W0/N0,S0/W2/N1] user @bc_lin_b1:hs.test dev ABCDEFGHIJ syt_KEY12345" % ts,
        "%s INFO unrelated chatter" % iso(SINCE + 3),
    ]
    tl = _timeline_of(tmp_path, lines)
    assert len(tl) == 1 and "room_key_share: devices_pre=3 members=2 post=[S1/W0/N0,S0/W2/N1]" in tl[0]
    for leak in ("@bc_lin_b1", "hs.test", "syt_KEY12345"):
        assert leak not in tl[0]
    many = ["%s send_queue: step %02d" % (iso(SINCE + i), i) for i in range(40)]
    assert len(_timeline_of(tmp_path, many + lines)) == wl_media.TL_MAX + 1  # the room_key_share line is outside the cut


def test_timeline_keeps_megolm_key_share_lines_and_masks_ids(tmp_path):
    ts = iso(SINCE + 2)
    lines = [
        "%s  INFO matrix_sdk_crypto::session_manager::group_sessions: Created batch of to-device messages of type m.room.encrypted "
        "request_id=\"txnK1\" message_list=[(\"msgid1\", \"@bc_lin_b1:hs.test\", \"ABCDEFGHIJ\")]" % ts,
        "%s TRACE matrix_sdk_crypto::session_manager::group_sessions: Created a to-device request carrying room keys recipient_count=1 "
        "transaction_id=\"%s\"" % (ts, "T" * 40),
        "%s  INFO matrix_sdk_crypto::olm::group_sessions::outbound: Marking to-device request carrying a room key or a withheld as sent "
        "recipients={\"@bc_lin_b1:hs.test\": {\"ABCDEFGHIJ\"}} session=%s" % (ts, "s" * 43),
        "%s DEBUG matrix_sdk_crypto::session_manager::group_sessions: The room key doesn't need to be shared with anyone. Marking as shared." % ts,
        "%s TRACE matrix_sdk_crypto::session_manager::group_sessions::share_strategy: Done calculating group session recipients" % ts,
        "%s INFO unrelated chatter" % iso(SINCE + 3),
    ]
    tl = _timeline_of(tmp_path, lines)
    assert len(tl) == 5
    for want in ("Created batch of to-device messages", "carrying room keys", "carrying a room key or a withheld", "doesn't need to be shared", "group session recipients"):
        assert any(want in t for t in tl), want
    joined = "".join(tl)
    for leak in ("@bc_lin_b1", "hs.test", "ABCDEFGHIJ", "T" * 40, "s" * 43):
        assert leak not in joined, leak
    assert "<id>" in joined and "<dev>" in joined and "<blob>" in joined


def test_timeline_keeps_every_key_diagnostic_line_beyond_the_cap(tmp_path):
    n = wl_media.TL_MAX + 10
    keys = []
    for i in range(n):
        keys.append("%s INFO barechat_core::e2ee_guard: recipient_refresh: member=0 query=ok devices_before=1 devices_after=0 read=ok #%d" % (iso(SINCE + 1 + i // 2), i))
        keys.append("%s INFO barechat_core::e2ee_guard: queue_resume: held rooms=1 woke after budget" % iso(SINCE + 1 + i // 2))
        keys.append("%s DEBUG matrix_sdk_crypto::identities::manager: Handling a `/keys/query` response users={\"@bc_lin_b1:hs.test\"}" % iso(SINCE + 1 + i // 2))
    noise = ["%s send_queue: step %02d" % (iso(SINCE + 1 + i), i) for i in range(60)]
    noise += ["%s INFO sync round start first=false round=%d" % (iso(SINCE + 1 + i), i) for i in range(60)]
    tl = _timeline_of(tmp_path, keys + noise)
    assert sum("recipient_refresh" in t for t in tl) == n
    assert sum("woke after budget" in t for t in tl) == n
    assert sum("identities::manager" in t for t in tl) == n
    assert sum("send_queue: step" in t or "sync round" in t for t in tl) == wl_media.TL_MAX  # noise is still cut
    assert "@bc_lin_b1" not in "".join(tl)
