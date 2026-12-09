# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Tests of the large-file media steps (SCENARIO_MEDIA_LARGE=1): plan, the
# deterministic generator (same bytes as the Android one and as the guest's
# C# generator), the send step with a fake guest/console, E:-only guest paths.
import hashlib
import json
import os
import shutil
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "android_scenario"))
import stand_media as M  # noqa: E402
import stand_scenario as S  # noqa: E402
import guest_agent  # noqa: E402

SMALL = 3 * M.LARGE_CHUNK + 5


def _plan(monkeypatch, large):
    sc = S.Scenario.__new__(S.Scenario)
    sc.rows = []
    monkeypatch.setenv("STAND_AGENT", "0")  # agent steps are covered by test_stand_agent.py
    monkeypatch.delenv("STAND_MEDIA", raising=False)
    if large is None:
        monkeypatch.delenv(M.LARGE_ENV, raising=False)
    else:
        monkeypatch.setenv(M.LARGE_ENV, large)
    return [n for n, _ in sc.steps()]


def test_plan_default_has_both_at_the_end_zero_has_none(monkeypatch):
    base = list(S.STEPS) + list(M.STEP_NAMES) + list(M.SEND_STEP_NAMES) + \
        list(M.OFFLINE_STEP_NAMES)
    large = ["media_recv_file_large", "media_send_file_large"]
    assert _plan(monkeypatch, None) == base + large
    assert _plan(monkeypatch, "") == base + large
    assert _plan(monkeypatch, "1") == base + large
    assert _plan(monkeypatch, "0") == base


def test_media_off_plans_no_large_steps(monkeypatch):
    monkeypatch.setenv("STAND_MEDIA", "0")
    assert not M.large_enabled({"STAND_MEDIA": "0"})
    assert not M.large_enabled({"STAND_MEDIA": "0", M.LARGE_ENV: "1"})
    assert M.large_enabled({})
    assert not M.large_enabled({M.LARGE_ENV: "0"})


def test_constants_match_android():
    import media_fixtures as A
    assert (M.LARGE_SIZE, M.LARGE_CHUNK, M.LARGE_WAIT_S) == \
        (A.LARGE_SIZE, A.LARGE_CHUNK, A.LARGE_WAIT_S)


def test_generator_same_bytes_as_android(tmp_path):
    import media_fixtures as A
    a, b = str(tmp_path / "a"), str(tmp_path / "b")
    assert M.write_large(a, SMALL, M.LARGE_CHUNK) == \
        A.write_large(b, SMALL, A.LARGE_CHUNK)
    assert open(a, "rb").read() == open(b, "rb").read()
    assert os.path.getsize(a) == SMALL


@pytest.mark.skipif(not shutil.which("pwsh"), reason="no pwsh on this host")
def test_guest_csharp_generator_same_bytes_as_python(tmp_path):
    """The script the guest runs, executed by pwsh here (TEMP line dropped)."""
    out = str(tmp_path / "g.bin")
    import guest_csharp
    script = M.guest_gen_script(out, SMALL, M.LARGE_CHUNK)
    # the dll cache of the guest is on E:; here it is a folder of the test
    script = script.replace(guest_csharp.CACHE_DIR, str(tmp_path / "cache"))
    script = "\n".join(script.splitlines()[1:])   # the E: TEMP line is guest-only
    ps = tmp_path / "gen.ps1"
    ps.write_text(script)
    r = subprocess.run(["pwsh", "-NoProfile", "-File", str(ps)],
                       capture_output=True, text=True, timeout=300)
    want = M.write_large(str(tmp_path / "p.bin"), SMALL, M.LARGE_CHUNK)
    assert "SHA256=" + want in r.stdout, r.stdout + r.stderr
    assert open(out, "rb").read() == open(str(tmp_path / "p.bin"), "rb").read()


# ---- the send step with fakes ---------------------------------------------
class FakeSc:
    def __init__(self, tmp):
        self.out = str(tmp)
        self.run = "777"
        self.env = dict(os.environ)
        self.cfg = {"STAND_HOMESERVER": "http://hs.invalid/", "sync_wait": 0}
        self.ua, self.ub = "a1", "b1"
        self.typed = []
        self.notes = []

    def user(self, s):
        return "u_" + s

    def secret(self, s):
        return "PW"

    def server_domain(self):
        return "hs.invalid"

    def _b_room_id(self):
        return "!r:x"

    def frame_a(self, n):
        return "f"

    def say(self, t):
        self.notes.append(t)

    def click(self, pt):
        pass

    def type_a(self, t):
        self.typed.append(t)

    def gi(self, *a):
        pass


@pytest.fixture
def small(monkeypatch):
    monkeypatch.setattr(M, "_http_get_json", lambda *a, **k: {})
    monkeypatch.setattr(M, "LARGE_SIZE", SMALL)
    monkeypatch.setattr(M, "console_binary", lambda: "/bin/fake")
    monkeypatch.setattr(M, "console_has_send_file", lambda b, e: True)
    monkeypatch.setattr(M, "open_file_dialog", lambda *a, **k: None)
    monkeypatch.setattr(M, "send_pending", lambda *a, **k: None)
    monkeypatch.setattr(guest_agent, "guest_tmp", lambda: "E:\\bc-guest\\tmp")


def _console(monkeypatch, peer_sha, event_comes=True):
    calls = []

    def cj(sc, binary, env, args, timeout=240):
        calls.append((args[0], timeout))
        if args[0] == "fetch-media":
            return 0, {"ok": True, "sha256": peer_sha()}
        return 0, {}
    monkeypatch.setattr(M, "console_json", cj)
    state = {"sent": False}

    def ev(sc, binary, env, room):
        if state["sent"] and event_comes:
            return [{"sender": "@u_a1:hs.invalid", "event_id": "$new",
                     "name": f"large{sc.run}.bin"}]
        return []
    monkeypatch.setattr(M, "app_events", ev)
    return calls, state


def _run(tmp_path, state, gen, waits):
    sc = FakeSc(tmp_path)

    def poll(f, t):
        waits.append(t)
        state["sent"] = True      # the app's send button was pressed before
        return f()
    M.large_send_step(sc, nodes=lambda: [], poll=poll, sleep=lambda s: None,
                      generate=gen)
    return sc


def _gen_ok(paths):
    def gen(gdir, name):
        paths.append(gdir + "\\" + name)
        return gdir + "\\" + name, M.expected_large_sha()
    return gen


def test_send_passes_when_peer_sha_matches_and_wait_is_large_wait(
        tmp_path, small, monkeypatch):
    calls, state = _console(monkeypatch, M.expected_large_sha)
    waits, paths = [], []
    sc = _run(tmp_path, state, _gen_ok(paths), waits)
    assert waits == [M.LARGE_WAIT_S] and M.LARGE_WAIT_S == 300
    assert ("fetch-media", M.LARGE_WAIT_S) in calls
    assert sc.typed == paths     # the path typed into the dialog is the guest's


def test_send_fails_when_peer_sha_differs(tmp_path, small, monkeypatch):
    calls, state = _console(monkeypatch, lambda: "0" * 64)
    with pytest.raises(S.StepFail) as e:
        _run(tmp_path, state, _gen_ok([]), [])
    assert "received sha256" in str(e.value) and "0" * 64 in str(e.value)


def test_send_fails_when_event_never_comes(tmp_path, small, monkeypatch):
    calls, state = _console(monkeypatch, M.expected_large_sha,
                            event_comes=False)
    waits = []
    with pytest.raises(S.StepFail) as e:
        _run(tmp_path, state, _gen_ok([]), waits)
    assert "within 300 s" in str(e.value) and waits == [300]
    assert not any(c[0] == "fetch-media" for c in calls)


def test_send_fails_when_guest_file_has_wrong_sha(tmp_path, small,
                                                  monkeypatch):
    _console(monkeypatch, M.expected_large_sha)
    gen = lambda gdir, name: (gdir + "\\" + name, "1" * 64)
    with pytest.raises(S.StepFail) as e:
        _run(tmp_path, {"sent": False}, gen, [])
    assert "generator differs" in str(e.value)


def test_guest_paths_are_on_e(tmp_path, small, monkeypatch):
    """The real _guest_generate runs against a fake guest agent; whatever it
    hands to the guest (dirs, the script's file path, TEMP) is on E:."""
    import re
    _console(monkeypatch, M.expected_large_sha)
    seen, ran, n = {}, {}, [0]

    def ps(script, timeout=1800):
        ran["script"] = script
        ran["path"] = re.search(r"Run\('([^']+)'", script).group(1)
        return 0, "SHA256=" + M.expected_large_sha()
    monkeypatch.setattr(guest_agent, "guest_mkdirs",
                        lambda *d: seen.setdefault("dirs", d))
    monkeypatch.setattr(guest_agent, "guest_ps", ps)

    def ev(sc, binary, env, room):
        n[0] += 1     # first read is the "before" snapshot
        return [] if n[0] == 1 else [{"sender": "@u_a1:hs.invalid",
                                      "event_id": "$n", "name": "large777.bin"}]
    monkeypatch.setattr(M, "app_events", ev)
    sc = FakeSc(tmp_path)
    M.large_send_step(sc, nodes=lambda: [], poll=lambda f, t: f(),
                      sleep=lambda s: None)
    paths = list(seen["dirs"]) + [ran["path"]] + sc.typed
    assert len(paths) == 4 and all(p.upper().startswith("E:\\") for p in paths), paths
    assert "$env:TEMP = 'E:\\" in ran["script"]
    assert "C:\\" not in ran["script"]


def test_recv_waits_large_wait_and_fails_honestly(tmp_path, small, monkeypatch):
    monkeypatch.setattr(M, "send_file", lambda sc, b, e, r, item, extra=(),
                        timeout=240: {"ok": True, "sha256": item["sha256"]})
    waits = []
    sc = FakeSc(tmp_path)
    shown = [True]
    M.large_recv_step(sc, nodes=lambda: [{"id": "", "name": "large777.bin",
                      "box": (0, 0, 5, 5), "offscreen": False}],
                      poll=lambda f, t: waits.append(t) or f())
    assert waits == [300]
    with pytest.raises(S.StepFail) as e:
        M.large_recv_step(sc, nodes=lambda: [], poll=lambda f, t: f())
    assert "within 300 s" in str(e.value)


def test_recv_gives_the_peer_the_step_budget(tmp_path, small, monkeypatch):
    """The console waits 20 s for the echo by default; the large send gets
    --wait LARGE_WAIT_S and a process timeout above it (seen 08.12: a 50 MiB
    send cut at 20 s as 'queued, not confirmed in time')."""
    seen = {}

    def send(sc, b, e, r, item, extra=(), timeout=240):
        seen.update(extra=list(extra), timeout=timeout)
        return {"ok": True, "sha256": item["sha256"]}
    monkeypatch.setattr(M, "send_file", send)
    M.large_recv_step(FakeSc(tmp_path), nodes=lambda: [{"id": "", "name": "large777.bin",
                      "box": (0, 0, 5, 5), "offscreen": False}],
                      poll=lambda f, t: f())
    assert seen["extra"] == ["--wait", str(M.LARGE_WAIT_S)]
    assert seen["timeout"] > M.LARGE_WAIT_S


def test_recv_peer_failure_names_time_and_size(tmp_path, small, monkeypatch):
    def send(sc, b, e, r, item, extra=(), timeout=240):
        raise S.StepFail("peer send-file failed: queued, not confirmed in time")
    monkeypatch.setattr(M, "send_file", send)
    with pytest.raises(S.StepFail) as e:
        M.large_recv_step(FakeSc(tmp_path), nodes=lambda: [], poll=lambda f, t: f())
    msg = str(e.value)
    assert msg.startswith("peer send-file failed: queued, not confirmed in time after ")
    assert " s (" in msg


# --- the size follows the server's m.upload.size ------------------------------------------------------
class _LimSc(FakeSc):
    cfg = {"STAND_HOMESERVER": "http://hs.invalid"}
    b_tok = "TOK"


def _limit(monkeypatch, answer):
    """Fake the HTTP helper: answer is a dict, or an exception to raise. Returns the call log."""
    calls = []

    def get(url, token, timeout=30):
        calls.append((url, token))
        if isinstance(answer, Exception):
            raise answer
        return answer
    monkeypatch.setattr(M, "_http_get_json", get)
    return calls


def test_limit_below_large_size_clamps_host_guest_and_sha(tmp_path, monkeypatch):
    import urllib.error
    calls = _limit(monkeypatch, {"m.upload.size": 52428800})
    sc = _LimSc(tmp_path)
    assert M.large_size(sc) == 52428800
    assert M.large_size(sc) == 52428800 and len(calls) == 1   # read once per run
    assert calls[0] == ("http://hs.invalid/_matrix/media/v3/config", "TOK")
    # host fixture
    monkeypatch.setattr(M, "LARGE_CHUNK", 1024 * 1024)
    item = M.large_fixture(str(tmp_path / "fx"), "1", 3 * 1024 * 1024 + 7)
    assert os.path.getsize(item["path"]) == 3 * 1024 * 1024 + 7
    # the send step: guest script size and the expected sha both follow the limit
    sizes = {}
    monkeypatch.setattr(M, "LARGE_SIZE", 3 * 1024 * 1024 + 7)
    sc2 = _LimSc(tmp_path)
    _limit(monkeypatch, {"m.upload.size": 2 * 1024 * 1024 + 3})
    monkeypatch.setattr(M, "console_binary", lambda: "/bin/fake")
    monkeypatch.setattr(M, "console_has_send_file", lambda b, e: True)
    monkeypatch.setattr(M, "open_file_dialog", lambda *a, **k: None)
    monkeypatch.setattr(M, "send_pending", lambda *a, **k: None)
    monkeypatch.setattr(guest_agent, "guest_tmp", lambda: "E:\\bc-guest\\tmp")
    _console(monkeypatch, lambda: M.expected_large_sha(2 * 1024 * 1024 + 3))

    def ps(script, timeout=1800):
        sizes["script"] = script
        return 0, "SHA256=" + M.expected_large_sha(2 * 1024 * 1024 + 3)
    monkeypatch.setattr(guest_agent, "guest_mkdirs", lambda *d: None)
    monkeypatch.setattr(guest_agent, "guest_ps", ps)
    n = [0]

    def ev(sc, binary, env, room):
        n[0] += 1
        return [] if n[0] == 1 else [{"sender": "@u_a1:hs.invalid",
                                      "event_id": "$n", "name": "large777.bin"}]
    monkeypatch.setattr(M, "app_events", ev)
    M.large_send_step(sc2, nodes=lambda: [], poll=lambda f, t: f(), sleep=lambda s: None)
    assert f", {2 * 1024 * 1024 + 3}, " in sizes["script"]
    assert M.expected_large_sha(2 * 1024 * 1024 + 3) != M.expected_large_sha()


def test_recv_step_writes_limit_sized_file_and_message_names_both(tmp_path, monkeypatch):
    _limit(monkeypatch, {"m.upload.size": 1024 * 1024 + 5})
    monkeypatch.setattr(M, "console_binary", lambda: "/bin/fake")
    monkeypatch.setattr(M, "console_has_send_file", lambda b, e: True)
    seen = {}

    def sf(sc, b, e, r, item, extra=(), timeout=240):
        seen["size"] = os.path.getsize(item["path"])
        return {"ok": True, "sha256": item["sha256"]}
    monkeypatch.setattr(M, "send_file", sf)
    with pytest.raises(S.StepFail) as e:
        M.large_recv_step(_LimSc(tmp_path), nodes=lambda: [], poll=lambda f, t: f())
    assert seen["size"] == 1024 * 1024 + 5
    assert "1048581" in str(e.value) and "limit 1048581" in str(e.value)


@pytest.mark.parametrize("answer", [
    {}, {"m.upload.size": None}, {"m.upload.size": 0}, {"m.upload.size": "x"},
    OSError("refused"),
])
def test_unknown_limit_uses_large_size_and_says_so(tmp_path, monkeypatch, answer):
    _limit(monkeypatch, answer)
    sc = _LimSc(tmp_path)
    assert M.large_size(sc) == M.LARGE_SIZE
    assert "unknown" in M.large_note(sc)
    assert any("unknown" in t for t in sc.notes)


def test_http_error_uses_large_size(tmp_path, monkeypatch):
    import urllib.error
    _limit(monkeypatch, urllib.error.HTTPError("u", 401, "no", {}, None))
    sc = _LimSc(tmp_path)
    assert M.large_size(sc) == M.LARGE_SIZE and "unknown" in M.large_note(sc)


def test_limit_above_large_size_keeps_large_size(tmp_path, monkeypatch):
    _limit(monkeypatch, {"m.upload.size": M.LARGE_SIZE * 4})
    sc = _LimSc(tmp_path)
    assert M.large_size(sc) == M.LARGE_SIZE
    assert f"limit {M.LARGE_SIZE * 4}" in M.large_note(sc)
