# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""agent_stub.py behaviour: started for real on a free port, asked over HTTP.
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_agent_stub.py"""
import hashlib
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request

import pytest

# The stub listens on 127.0.0.1: requests go straight there, never through a proxy
# taken from the environment (http_proxy made every request of these tests fail).
LOOPBACK = urllib.request.build_opener(urllib.request.ProxyHandler({}))


@pytest.fixture(autouse=True)
def _dead_proxy_in_env(monkeypatch):
    """Guard: a dead proxy is configured for every test here, so a request that
    goes through the environment's proxy instead of LOOPBACK fails at once."""
    for k in ("http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY"):
        monkeypatch.setenv(k, "http://127.0.0.1:9")
    for k in ("no_proxy", "NO_PROXY"):
        monkeypatch.delenv(k, raising=False)

HERE = os.path.dirname(os.path.abspath(__file__))
KEY = "stub-secret-0123456789abcdef"


STARTED = []  # every stub process any test here started; _reap_stubs checks them all after the test


def stop(p):
    """The one way a stub is stopped: SIGTERM, wait; on timeout SIGKILL and report that it outlived SIGTERM.
    Returns True when it ended by itself within the wait."""
    p.terminate()
    try:
        p.wait(5)
        return True
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()
        return False


@pytest.fixture(autouse=True)
def _reap_stubs():
    """Teardown of every test: each stub it started is stopped through stop(); one that outlived SIGTERM makes
    the test red (it used to be leaked silently, once per failed run, for a day)."""
    del STARTED[:]
    yield
    leaked = [p.pid for p in STARTED if p.poll() is None and not stop(p)]
    for p in STARTED:
        if p.stdout:
            p.stdout.close()
    del STARTED[:]
    assert not leaked, "stub process(es) %s outlived SIGTERM and had to be killed" % leaked


def start(tmp_path, *extra, port="0", **popen):
    kf = tmp_path / "key"
    kf.write_text(KEY)
    log = tmp_path / "log"
    p = subprocess.Popen([sys.executable, os.path.join(HERE, "agent_stub.py"), "--port", port,
                          "--key-file", str(kf), "--log", str(log), "--exit-with-parent", *extra],
                         stdout=subprocess.PIPE, text=True, **popen)
    STARTED.append(p)
    line = p.stdout.readline().strip()
    assert line.startswith("PORT "), line
    return p, line.split()[1], log


@pytest.fixture()
def stub(tmp_path):
    p, port, log = start(tmp_path)
    return "http://127.0.0.1:%s" % port, log


@pytest.fixture()
def stub_x(tmp_path):
    """The stub with every optional behaviour on; yields base, log, deny file, detail log."""
    deny, detail = tmp_path / "deny", tmp_path / "detail"
    p, port, log = start(tmp_path, "--gone-model", "stub-gone", "--deny-file", str(deny), "--detail-log", str(detail))
    return "http://127.0.0.1:%s" % port, log, deny, detail


def call(url, key=None, body=None):
    h = {"Content-Type": "application/json"}
    if key is not None:
        h["Authorization"] = "Bearer " + key
    r = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(), headers=h)
    try:
        with LOOPBACK.open(r, timeout=5) as resp:
            return resp.status, json.loads(resp.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_models_list(stub):
    base, _ = stub
    st, j = call(base + "/v1/models", KEY)
    assert st == 200 and [m["id"] for m in j["data"]] == ["stub-free-a", "stub-free-b"]


def test_good_key_reply_names_model_and_message_hash(stub):
    base, _ = stub
    msg = "agent-ping-42"
    body = {"model": "stub-free-b", "messages": [
        {"role": "system", "content": "x"}, {"role": "user", "content": "older"},
        {"role": "assistant", "content": "r"}, {"role": "user", "content": msg}]}
    st, j = call(base + "/v1/chat/completions", KEY, body)
    want = "STUB-REPLY stub-free-b " + hashlib.sha256(msg.encode()).hexdigest()[:8]
    assert st == 200 and j["choices"][0]["message"]["content"] == want


def test_bad_key_is_401(stub):
    base, _ = stub
    body = {"model": "stub-free-a", "messages": [{"role": "user", "content": "hi"}]}
    assert call(base + "/v1/chat/completions", "wrong", body)[0] == 401
    assert call(base + "/v1/chat/completions", None, body)[0] == 401
    assert call(base + "/v1/models", "wrong")[0] == 401


def test_log_has_requests_and_no_key(stub):
    base, log = stub
    call(base + "/v1/models", KEY)
    call(base + "/v1/chat/completions", KEY, {"model": "stub-free-b", "messages": [{"role": "user", "content": "q"}]})
    call(base + "/v1/chat/completions", "wrong-key-value", {"model": "stub-free-a", "messages": []})
    t = log.read_text()
    assert "POST /v1/chat/completions model=stub-free-b status=200" in t
    assert "POST /v1/chat/completions model=stub-free-a status=401" in t
    assert "GET /v1/models" in t
    assert KEY not in t and "wrong-key-value" not in t


def chat(base, model, text="hi", key=KEY, extra=None):
    body = {"model": model, "messages": [{"role": "user", "content": text}]}
    body.update(extra or {})
    return call(base + "/v1/chat/completions", key, body)


def test_default_stub_has_no_gone_model(stub):
    base, _ = stub
    assert "stub-gone" not in [m["id"] for m in call(base + "/v1/models", KEY)[1]["data"]]
    assert chat(base, "stub-gone")[0] == 200  # without the flag it is an ordinary model name


def test_gone_model_is_listed_but_chat_is_404(stub_x):
    base, log, _, _ = stub_x
    assert [m["id"] for m in call(base + "/v1/models", KEY)[1]["data"]] == ["stub-free-a", "stub-free-b", "stub-gone"]
    st, j = chat(base, "stub-gone")
    assert st == 404 and j == {"error": {"message": "model not found"}}
    assert chat(base, "stub-free-a")[0] == 200  # the others are untouched
    assert "POST /v1/chat/completions model=stub-gone status=404" in log.read_text()


def test_gone_model_with_a_bad_key_is_401_not_404(stub_x):
    base, _, _, _ = stub_x
    assert chat(base, "stub-gone", key="wrong")[0] == 401


def test_deny_file_makes_everything_401_until_removed(stub_x):
    base, log, deny, _ = stub_x
    assert chat(base, "stub-free-a")[0] == 200
    deny.write_text("")  # empty: no key in it
    assert chat(base, "stub-free-a")[0] == 401
    assert call(base + "/v1/models", KEY)[0] == 401
    deny.unlink()
    st, j = chat(base, "stub-free-a", "again")
    assert st == 200 and j["choices"][0]["message"]["content"].startswith("STUB-REPLY stub-free-a ")
    t = log.read_text()
    assert "model=stub-free-a status=401" in t and KEY not in t


def test_detail_log_records_effort_and_status(stub_x):
    base, _, _, detail = stub_x
    chat(base, "stub-free-b", extra={"reasoning_effort": "high"})
    chat(base, "stub-free-a")
    chat(base, "stub-gone")
    assert detail.read_text().splitlines() == [
        "model=stub-free-b effort=high status=200", "model=stub-free-a effort=- status=200",
        "model=stub-gone effort=- status=404"]
    assert KEY not in detail.read_text()


def test_stopped_stub_refuses_and_restarts_on_the_same_port(tmp_path):
    p, port, log = start(tmp_path)
    base = "http://127.0.0.1:%s" % port
    assert chat(base, "stub-free-a")[0] == 200
    assert stop(p)
    with pytest.raises(urllib.error.URLError):
        chat(base, "stub-free-a")
    p2, port2, _ = start(tmp_path, port=port)
    assert port2 == port
    st, j = chat(base, "stub-free-a", "after")
    assert st == 200 and j["choices"][0]["message"]["content"].startswith("STUB-REPLY stub-free-a ")
    assert log.read_text().count("status=200") == 2  # the log is appended to, not truncated


def test_hang_accepts_chat_but_never_answers_and_leaves_the_rest_alone(tmp_path):
    p, port, log = start(tmp_path, "--hang")
    base = "http://127.0.0.1:%s" % port
    # models list and the bad key are unchanged
    assert call(base + "/v1/models", KEY)[0] == 200
    assert call(base + "/v1/chat/completions", "wrong", {"model": "stub-free-a", "messages": []})[0] == 401
    # the right key: the request arrives (logged) and no answer comes within the deadline
    r = urllib.request.Request(base + "/v1/chat/completions", headers={
        "Content-Type": "application/json", "Authorization": "Bearer " + KEY},
        data=json.dumps({"model": "stub-free-a", "messages": [{"role": "user", "content": "x"}]}).encode())
    with pytest.raises(Exception) as ei:
        LOOPBACK.open(r, timeout=1.5)
    assert "timed out" in str(ei.value)
    assert "POST /v1/chat/completions model=stub-free-a status=0" in log.read_text()
    assert stop(p)  # a hanging handler does not keep the stub alive after it is stopped


def _idle_conn(port):
    import socket
    s = socket.create_connection(("127.0.0.1", int(port)), timeout=5)
    s.sendall(b"GET /v1/models HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer " + KEY.encode() + b"\r\n\r\n")
    s.recv(4096)  # answered; the keep-alive connection now stays open and idle
    return s


def _wait_exit(p, secs):
    try:
        p.wait(secs)
        return True
    except subprocess.TimeoutExpired:
        return False


def test_sigterm_ends_the_stub_within_2s_with_an_idle_client_connection(tmp_path):
    p, port, _ = start(tmp_path)
    s = _idle_conn(port)
    try:
        p.terminate()
        assert _wait_exit(p, 2), "stub still alive 2 s after SIGTERM"
    finally:
        s.close()


def test_sigterm_ends_the_stub_within_2s_with_a_hung_handler(tmp_path):
    p, port, _ = start(tmp_path, "--hang")
    s = _idle_conn(port)
    body = json.dumps({"model": "stub-free-a", "messages": []}).encode()
    s.sendall(b"POST /v1/chat/completions HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: %d\r\n"
              b"Authorization: Bearer %s\r\n\r\n%s" % (len(body), KEY.encode(), body))
    try:
        p.terminate()
        assert _wait_exit(p, 2), "stub still alive 2 s after SIGTERM"
    finally:
        s.close()


def test_sigterm_ends_a_stub_that_inherited_sigterm_as_ignored(tmp_path):
    """The leak seen on the host: a stub started from a context that ignores SIGTERM never reacted to it."""
    import signal
    p, _, _ = start(tmp_path, preexec_fn=lambda: signal.signal(signal.SIGTERM, signal.SIG_IGN))
    p.terminate()
    assert _wait_exit(p, 2), "stub ignored SIGTERM"


@pytest.mark.parametrize("flags", [["--exit-with-parent"], []], ids=["old-flag", "no-flag"])
def test_stub_exits_when_its_parent_is_killed(tmp_path, flags):
    """A run killed with SIGKILL cannot run its teardown; the stub must not outlive it, with or without the old flag
    (the Android harness never passed it, and a stub of a killed run stayed for four days)."""
    import signal
    import time
    kf = tmp_path / "key"
    kf.write_text(KEY)
    code = ("import subprocess,sys;p=subprocess.Popen([sys.executable,%r,'--port','0','--key-file',%r,'--log',%r]+%r,"
            "stdout=subprocess.PIPE,text=True);print(p.pid,p.stdout.readline().strip(),flush=True);"
            "import time;time.sleep(60)" % (os.path.join(HERE, "agent_stub.py"), str(kf), str(tmp_path / "log"), flags))
    mid = subprocess.Popen([sys.executable, "-c", code], stdout=subprocess.PIPE, text=True)
    pid = int(mid.stdout.readline().split()[0])
    try:
        os.kill(mid.pid, signal.SIGKILL)
        mid.wait(5)
        end = time.time() + 3
        while time.time() < end:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.1)
        os.kill(pid, signal.SIGKILL)
        pytest.fail("stub outlived its killed parent")
    finally:
        mid.stdout.close()


def test_default_stub_still_answers_chat_without_hang(stub):
    base, _ = stub
    assert call(base + "/v1/chat/completions", KEY, {"model": "stub-free-a", "messages": []})[0] == 200
