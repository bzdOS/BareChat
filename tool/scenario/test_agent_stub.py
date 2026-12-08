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

HERE = os.path.dirname(os.path.abspath(__file__))
KEY = "stub-secret-0123456789abcdef"


def start(tmp_path, *extra, port="0"):
    kf = tmp_path / "key"
    kf.write_text(KEY)
    log = tmp_path / "log"
    p = subprocess.Popen([sys.executable, os.path.join(HERE, "agent_stub.py"), "--port", port,
                          "--key-file", str(kf), "--log", str(log), *extra], stdout=subprocess.PIPE, text=True)
    line = p.stdout.readline().strip()
    assert line.startswith("PORT "), line
    return p, line.split()[1], log


@pytest.fixture()
def stub(tmp_path):
    p, port, log = start(tmp_path)
    yield "http://127.0.0.1:%s" % port, log
    p.terminate()
    p.wait(5)


@pytest.fixture()
def stub_x(tmp_path):
    """The stub with every optional behaviour on; yields base, log, deny file, detail log."""
    deny, detail = tmp_path / "deny", tmp_path / "detail"
    p, port, log = start(tmp_path, "--gone-model", "stub-gone", "--deny-file", str(deny), "--detail-log", str(detail))
    yield "http://127.0.0.1:%s" % port, log, deny, detail
    p.terminate()
    p.wait(5)


def call(url, key=None, body=None):
    h = {"Content-Type": "application/json"}
    if key is not None:
        h["Authorization"] = "Bearer " + key
    r = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(), headers=h)
    try:
        with urllib.request.urlopen(r, timeout=5) as resp:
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
    p.terminate(); p.wait(5)
    with pytest.raises(urllib.error.URLError):
        chat(base, "stub-free-a")
    p2, port2, _ = start(tmp_path, port=port)
    try:
        assert port2 == port
        st, j = chat(base, "stub-free-a", "after")
        assert st == 200 and j["choices"][0]["message"]["content"].startswith("STUB-REPLY stub-free-a ")
        assert log.read_text().count("status=200") == 2  # the log is appended to, not truncated
    finally:
        p2.terminate(); p2.wait(5)


def test_hang_accepts_chat_but_never_answers_and_leaves_the_rest_alone(tmp_path):
    p, port, log = start(tmp_path, "--hang")
    base = "http://127.0.0.1:%s" % port
    try:
        # models list and the bad key are unchanged
        assert call(base + "/v1/models", KEY)[0] == 200
        assert call(base + "/v1/chat/completions", "wrong", {"model": "stub-free-a", "messages": []})[0] == 401
        # the right key: the request arrives (logged) and no answer comes within the deadline
        r = urllib.request.Request(base + "/v1/chat/completions", headers={
            "Content-Type": "application/json", "Authorization": "Bearer " + KEY},
            data=json.dumps({"model": "stub-free-a", "messages": [{"role": "user", "content": "x"}]}).encode())
        with pytest.raises(Exception) as ei:
            urllib.request.urlopen(r, timeout=1.5)
        assert "timed out" in str(ei.value)
        assert "POST /v1/chat/completions model=stub-free-a status=0" in log.read_text()
    finally:
        p.terminate()
        p.wait(5)
    assert p.returncode is not None  # a hanging handler does not keep the stub alive after it is stopped


def test_default_stub_still_answers_chat_without_hang(stub):
    base, _ = stub
    assert call(base + "/v1/chat/completions", KEY, {"model": "stub-free-a", "messages": []})[0] == 200
