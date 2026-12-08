# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_AGENT_MODULE
# MODULE: test_stand_agent.py
# purpose: Offline tests of the agent-chat steps of the Windows scenario (stand_agent.py) and of
#   agent_stub.ps1. The guest is a fake: Scenario.ps / read_shared_copy / guest_write, the UIA tree
#   and the input verb are fakes of a small app model (FakeApp); the stub is the REAL
#   tool/scenario/agent_stub.py behind the fake guest, so the app model talks HTTP to it with the key
#   it was given (a wrong key is a real 401, a wrong model a real different reply).
# input: none (pytest)
# output: pass/fail
# sideEffects: local HTTP server on 127.0.0.1 in a thread; pwsh (when installed) runs agent_stub.ps1
# usedBy: [pytest]
# END_TEST_STAND_AGENT_MODULE
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "scenario"))
sys.path.insert(0, os.path.join(HERE, "..", "scenario", "generated"))
import agent_stub as PYSTUB  # noqa: E402
import guest_agent  # noqa: E402
import stand_agent as A  # noqa: E402
import stand_scenario as S  # noqa: E402
import uia_reader as U  # noqa: E402
from uia_fake import FakeUia  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}
DOT = "\u2022"


# -- the fake guest: the real stub behind Scenario.ps ---------------------------------------
class FakeGuest:
    def __init__(self, tmp_path):
        self.files = {}
        self.scripts = []
        self.server = None
        self.log_path = str(tmp_path / "guest-stub.log")
        self.start_ok = True
        self.stop_word = "STOPPED"
        self.stops = 0

    @property
    def running(self):
        return self.server is not None

    def write(self, path, blob, retries=3):
        self.files[path] = blob

    def ps(self, script):
        self.scripts.append(script)
        if "Invoke-CimMethod" in script:
            if not self.start_ok:
                return 1, "NOPORT\n"
            key = next(v for k, v in self.files.items() if k.endswith("-key.txt")).decode().strip()
            open(self.log_path, "w").close()
            self.server = ThreadingHTTPServer(("127.0.0.1", 0), PYSTUB.make_handler(key, self.log_path))
            threading.Thread(target=self.server.serve_forever, daemon=True).start()
            return 0, f"PORT {self.server.server_address[1]}\n"
        if "Stop-Process" in script:
            self.stops += 1
            if self.stop_word == "STOPPED" and self.server is not None:
                self.server.shutdown()
                self.server.server_close()
                self.server = None
            return 0, self.stop_word + "\n"
        return 0, ""

    def read(self, path):
        with open(self.log_path, "rb") as fh:
            return fh.read()


# -- the fake app: UIA nodes from a state, the input verb moves the state ----------------------
class FakeApp:
    def __init__(self, fu):
        self.fu = fu
        self.saved = {"base": "", "key": "", "model": "", "history": []}
        self.screen = "list"
        self.bug = set()
        self.focus = None
        self.drafts = {"base": "", "key": "", "input": ""}
        self.replace = False
        self.custom_open = False
        self.chat_provider = "Custom (OpenAI-compatible)"
        self.calls = []
        self.restarts = 0
        self.frames = []
        self.dialog_models = []
        fu.on_read = lambda _fu: self.render()

    # state
    def restart(self):
        self.screen, self.focus, self.custom_open = "list", None, False
        self.restarts += 1
        self.drafts = {"base": "", "key": "", "input": ""}
        if "no_persist_key" in self.bug:
            self.saved["key"] = ""
        if "no_history" in self.bug:
            self.saved["history"] = []
        if "no_persist_model" in self.bug:
            self.saved["model"] = ""

    def masked(self):
        k = self.saved["key"]
        return k[:3] + DOT * 6 + k[-4:] if k else ""

    def http(self, method, path, body=None):
        req = urllib.request.Request(
            self.saved["base"] + path, method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": "Bearer " + self.saved["key"], "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            return e.code, {}

    # render
    def render(self):
        fu = self.fu
        fu.clear()
        y = [10]

        def box():
            y[0] += 60
            return (10, y[0], 400, y[0] + 50)
        add = lambda name, **kw: fu.add(name=name, box=box(), type=kw.pop("type", "ControlType.Button"), **kw)
        edit = lambda name, key, value="", secret=None: fu.add(
            name=name, box=box(), type="ControlType.Edit", value=None if secret is not None else value,
            secret=secret, focus=(self.focus == key))
        s = self.screen
        if s == "list":
            fu.add("chatlist.popup-room-options", "More", box())
            prompt = "" if self.saved["key"] else ". Add an API key to chat with the agent"
            add("AI agent" + prompt)
        elif s == "user_settings":
            add("App Settings")
        elif s == "app_settings":
            add("AI agents / API key")
        elif s == "agent_page":
            add("Custom (OpenAI-compatible)")
            if self.custom_open:
                edit("Base URL (https://)", "base", self.drafts["base"] or self.saved["base"])
                edit("API key", "key", secret=len(self.drafts["key"]))
                add("Save key")
            if self.saved["key"] and not ("mask_hidden" in self.bug and self.restarts >= 2):
                add(self.masked(), type="ControlType.Text")
        elif s == "chat":
            add(f"{self.chat_provider} \u00b7 {self.saved['model'] or 'no model'}")
            edit("Message the agent", "input", self.drafts["input"])
            add("Send")
            for h in self.saved["history"]:
                add(h, type="ControlType.Text")
        elif s == "dialog":
            add("Choose model", type="ControlType.Text")
            for m in self.dialog_models:
                add(m)
        elif s == "provider_menu":
            add("Choose model", type="ControlType.Text")
            add("OpenRouter")
            add("Custom (OpenAI-compatible) (no key)")
        elif s == "room":
            fu.add(U.composer_id(), "Message", box(), "ControlType.Edit", value="")
            add("hello from B", type="ControlType.Text")

    # the input verb
    def gi(self, *args, stdin=None):
        self.calls.append((args, stdin))
        if args[0] == "click":
            x, y = int(args[1]), int(args[2])
            hit = [n for n in self.fu.nodes if n["box"][0] <= x <= n["box"][2] and n["box"][1] <= y <= n["box"][3]]
            if hit:
                self.clicked(hit[0])
        elif args[0] == "key":
            if args[1] == "Ctrl+A":
                self.replace = True
            elif args[1] == "Enter" and self.focus == "base":
                self.saved["base"] = self.drafts["base"] or self.saved["base"]
        elif args[0] == "type":
            text = stdin if args[1] == "--stdin" else args[1]
            if self.focus:
                old = "" if self.replace else self.drafts[self.focus]
                self.drafts[self.focus] = old + text
            self.replace = False
        return "OK"

    def clicked(self, node):
        name = node["name"].split("\n")[0]
        low = name.lower()
        self.focus = None
        if "Edit" in node["type"]:
            self.focus = {"base url (https://)": "base", "api key": "key", "message the agent": "input"}[low]
        elif self.screen == "list" and low == "ai agent":
            self.screen = "chat"
            if "other_provider" in self.bug:
                self.chat_provider = "OpenRouter"
        elif self.screen == "user_settings" and low == "app settings":
            self.screen = "app_settings"
        elif self.screen == "app_settings" and low.startswith("ai agents"):
            self.screen = "agent_page"
        elif self.screen == "agent_page" and low.startswith("custom"):
            self.custom_open = True
        elif self.screen == "agent_page" and low == "save key":
            self.saved["key"] = self.drafts["key"]
            self.saved["base"] = self.saved["base"] or self.drafts["base"]
            if "drop_base" in self.bug:
                self.saved["base"] = ""
        elif self.screen == "chat" and " \u00b7 " in name:
            status, data = self.http("GET", "/models")
            self.dialog_models = [m["id"] for m in data.get("data", [])] if status == 200 else []
            self.screen = "provider_menu" if "other_provider" in self.bug and \
                self.chat_provider != "Custom (OpenAI-compatible)" else "dialog"
        elif self.screen == "provider_menu" and low.startswith("custom"):
            self.chat_provider = "Custom (OpenAI-compatible)"
            self.screen = "chat"
        elif self.screen == "dialog" and name in self.dialog_models:
            self.saved["model"] = name
            self.screen = "chat"
        elif self.screen == "chat" and low == "send":
            text, self.drafts["input"] = self.drafts["input"], ""
            sent = "stub-free-a" if "wrong_model" in self.bug else self.saved["model"]
            body = {"model": sent, "messages": [{"role": "user", "content": text + (
                "x" if "wrong_hash" in self.bug else "")}]}
            status, data = self.http("POST", "/chat/completions", body)
            reply = data["choices"][0]["message"]["content"] if status == 200 else "The API key was rejected."
            self.saved["history"] += [text, reply]


def _make(tmp_path, monkeypatch, bug=()):
    for k in ("STAND_AGENT",):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setattr(time, "sleep", lambda s: None)
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    fu = FakeUia()
    app = FakeApp(fu)
    app.bug = set(bug)
    guest = FakeGuest(tmp_path)
    monkeypatch.setattr(guest_agent, "guest_write", guest.write)
    monkeypatch.setattr(guest_agent, "guest_tmp", lambda: "E:\\bc-guest")
    sc.ps = guest.ps
    sc.read_shared_copy = guest.read
    sc.ps1 = fu.ps1
    sc.gi = app.gi
    sc.start_app = app.restart
    sc.click_menu_item = lambda kind: setattr(app, "screen", "user_settings")
    sc.chat_open = lambda: setattr(app, "screen", "room")
    sc.frame_a = lambda name: app.frames.append(name) or name
    sc.notes = []
    sc.say = sc.notes.append
    return sc, app, guest


def _run_agent_steps(sc, names=A.STEP_NAMES):
    steps = [(n, sc.wrapped(i, n, (lambda fn=A.step_runner(n): fn(sc)))) for i, n in enumerate(names)]
    return S.run_steps(steps, on_skip=sc.skip_row)


def _rows(sc):
    return {r[0]: r[1] for r in sc.rows}


# -- behaviour of the steps ---------------------------------------------------------------
def test_happy_path_gives_the_six_rows_in_order_and_stops_the_stub(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    res = _run_agent_steps(sc)
    assert res[0], res
    assert [(r[0], r[1]) for r in sc.rows] == [(n, "OK") for n in A.STEP_NAMES]
    assert not guest.running and guest.stops == 1
    # the app really used the stub: the saved model and the stub's own log
    log = open(guest.log_path).read().splitlines()
    assert "GET /v1/models model=- status=200" in log
    assert "POST /v1/chat/completions model=stub-free-b status=200" in log
    assert app.screen == "room"
    assert os.path.exists(os.path.join(sc.out, "agent-stub.log"))


def test_key_is_only_typed_on_stdin_and_nowhere_else(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    assert _run_agent_steps(sc)[0]
    sc.write_table()
    key = sc.agent_run.key
    assert key.startswith("stub-") and len(key) > 40
    typed = [(a, s) for a, s in app.calls if s == key]
    assert typed == [(("type", "--stdin"), key)]            # once, on stdin, never an argument
    assert not any(key in str(a) for a, _ in app.calls)
    assert not any(key in n for n in sc.notes)
    assert not any(key in f for f in app.frames)
    assert not any(key in s for s in guest.scripts)          # no guest script carries it
    assert any("icacls" in s and "S-1-5-18" in s and "/inheritance:r" in s for s in guest.scripts)
    for name in os.listdir(sc.out):                           # no file of the run but the key file
        if name == "agent-key.txt":
            continue
        with open(os.path.join(sc.out, name), "rb") as fh:
            assert key.encode() not in fh.read(), name
    kf = os.path.join(sc.out, "agent-key.txt")
    assert oct(os.stat(kf).st_mode & 0o777) == "0o600" and open(kf).read() == key


def test_agent_off_gives_no_agent_rows_and_no_stub(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    assert A.agent_step_names({"STAND_AGENT": "0"}) == ()
    assert A.agent_step_names({}) == A.STEP_NAMES
    monkeypatch.setenv("STAND_AGENT", "0")
    names = [n for n, _ in sc.steps()]
    assert not set(names) & set(A.STEP_NAMES)
    assert not guest.scripts and not hasattr(sc, "agent_run")
    monkeypatch.delenv("STAND_AGENT")
    names = [n for n, _ in sc.steps()]
    i = names.index("restart_history")
    assert names[i + 1:i + 7] == list(A.STEP_NAMES) and names[i + 7] == "net_cut"


def test_restart_fails_with_a_clear_reason_when_the_masked_key_is_missing(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=("mask_hidden",))
    res = _run_agent_steps(sc)
    assert not res[0] and res[2] == "agent_restart"
    assert "masked key not shown after the restart" in res[3]
    assert _rows(sc)["agent_setup"] == "OK" and not guest.running   # stub stopped after the failure


def test_restart_fails_when_the_chat_list_asks_for_the_key_again(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=("no_persist_key",))
    res = _run_agent_steps(sc)
    assert res[2] == "agent_restart" and "asks for an API key again" in res[3]
    assert not guest.running


def test_restart_fails_when_the_base_is_not_kept(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=("drop_base",))
    res = _run_agent_steps(sc)
    assert res[2] == "agent_restart" and "base is not kept" in res[3]


@pytest.mark.parametrize("bug", ["wrong_model", "wrong_hash"])
def test_reply_fails_on_the_wrong_model_or_hash_and_the_stub_is_stopped(tmp_path, monkeypatch, bug):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=(bug,))
    res = _run_agent_steps(sc)
    assert not res[0] and res[2] == "agent_reply"
    assert "no reply 'STUB-REPLY stub-free-b " in res[3]
    assert not guest.running and guest.stops >= 1
    assert _rows(sc)["agent_chat_restart"] == "SKIP"          # needs the reply


def test_chat_restart_fails_when_the_per_chat_model_is_lost(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=("no_persist_model",))
    res = _run_agent_steps(sc)
    assert res[2] == "agent_chat_restart" and "per-chat model was not kept" in res[3]
    assert not guest.running


def test_chat_restart_fails_when_the_history_is_lost(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=("no_history",))
    res = _run_agent_steps(sc)
    assert res[2] == "agent_chat_restart" and "previous reply is not shown" in res[3]


def test_pick_goes_through_the_provider_menu_when_the_chat_starts_on_another_provider(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=("other_provider",))
    res = _run_agent_steps(sc, A.STEP_NAMES[:3])
    assert res[0], res
    assert app.saved["model"] == "stub-free-b"


def test_a_bad_key_in_the_app_is_a_real_401_and_the_pick_fails(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    real = app.clicked

    def clicked(node):
        if node["name"] == "Save key":
            app.drafts["key"] = "stub-wrong"
        real(node)
    app.clicked = clicked
    res = _run_agent_steps(sc)
    assert res[2] == "agent_pick_model"       # no model list: the stub answered 401
    assert "the stub never answered a model list request with 200" in res[3] or "did not list" in res[3]
    assert "GET /v1/models model=- status=401" in open(guest.log_path).read()


def test_the_stub_not_starting_is_a_clear_failure(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    guest.start_ok = False
    res = _run_agent_steps(sc)
    assert res[2] == "agent_setup" and "did not start in the guest" in res[3]
    assert _rows(sc)["agent_restart"] == "SKIP"


def test_failure_text_never_carries_the_key(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)

    def boom(sc_, run):
        raise S.StepFail(f"oops {run.key} and {run.masked_for_test}")
    monkeypatch.setitem(A.STEPS, "agent_setup", boom)
    orig = A.Run.__init__

    def init(self, sc_):
        orig(self, sc_)
        self.masked_for_test = self.key[:3] + DOT * 6 + self.key[-4:]
    monkeypatch.setattr(A.Run, "__init__", init)
    res = _run_agent_steps(sc, ("agent_setup",))
    key = sc.agent_run.key
    assert key not in res[3] and key[-4:] not in res[3] and "<key>" in res[3]
    sc.write_table()
    assert key not in open(os.path.join(sc.out, "steps.tsv")).read()


def test_cleanup_stops_a_stub_that_a_step_left_running(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    A._run_of(sc).start()
    assert guest.running
    sc.cleanup()
    assert not guest.running and not sc.cleanup_left


def test_cleanup_reports_a_stub_that_could_not_be_stopped(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    A._run_of(sc).start()
    guest.stop_word = "LEFT"
    sc.cleanup()
    assert sc.cleanup_left == "guest agent stub"
    guest.stop_word = "STOPPED"
    A.stop(sc)                       # tidy the thread
    assert not guest.running


def test_plan_agent_steps_chain_and_return_runs_after_a_failure(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=("wrong_model",))
    res = _run_agent_steps(sc)
    rows = _rows(sc)
    assert [r[0] for r in sc.rows] == list(A.STEP_NAMES)
    assert rows["agent_reply"] == "FAIL" and rows["agent_chat_restart"] == "SKIP"
    assert rows["agent_return"] == "OK"        # always back in the room chat for the outage steps


# -- agent_stub.ps1 vs agent_stub.py --------------------------------------------------------
PS1 = open(os.path.join(HERE, "agent_stub.ps1"), encoding="utf-8").read()
PY = open(os.path.join(HERE, "..", "scenario", "agent_stub.py"), encoding="utf-8").read()


def test_ps1_contract_strings_equal_those_of_the_python_stub():
    py_models = re.search(r"^MODELS = \[(.*?)\]", PY, re.M).group(1)
    ps_models = re.search(r"^\$models = @\((.*?)\)", PS1, re.M).group(1)
    pick = lambda t: re.findall(r"['\"]([^'\"]+)['\"]", t)
    assert pick(py_models) == pick(ps_models) == list(PYSTUB.MODELS)
    # reply, log line, paths, bearer, error text, port line: compared as templates
    assert re.search(r'"STUB-REPLY %s %s"', PY) and re.search(r"'STUB-REPLY \{0\} \{1\}'", PS1)
    assert re.search(r'"%s %s model=%s status=%d\\n"', PY)
    assert re.search(r"'\{0\} \{1\} model=\{2\} status=\{3\}' -f .*\"`n\"", PS1)
    for lit in ("/v1/models", "/v1/chat/completions", "bad key", "not found", "Bearer ", "stub-free", "chatcmpl-stub"):
        assert (lit in PY) == (lit in PS1) or lit == "stub-free", lit
    assert 'print("PORT %d"' in PY and '"PORT $Port' in PS1
    assert "[:8]" in PY and "Substring(0, 8)" in PS1
    assert "127.0.0.1" in PS1 and "127.0.0.1" in PY


def _pwsh_works(tmp_path):
    exe = shutil.which("pwsh")
    if not exe:
        return None
    probe = tmp_path / "probe.ps1"
    probe.write_text("'ok'")
    r = subprocess.run([exe, "-NoProfile", "-File", str(probe)], capture_output=True, text=True, timeout=60)
    return exe if r.stdout.strip() == "ok" else None


def _free_port():
    import socket
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def _ask(base, method, path, key, body=None):
    req = urllib.request.Request(base + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                 headers={"Authorization": "Bearer " + key})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def test_ps1_answers_like_the_python_stub_when_pwsh_is_available(tmp_path):
    exe = _pwsh_works(tmp_path)
    if exe is None:
        pytest.skip("no working pwsh on this host")
    key = "stub-" + "ab12" * 6
    kf, pl, pyl, portf = (tmp_path / n for n in ("k", "ps.log", "py.log", "port"))
    kf.write_text(key)
    ps_port = _free_port()
    proc = subprocess.Popen([exe, "-NoProfile", "-File", os.path.join(HERE, "agent_stub.ps1"), "-Port", str(ps_port),
                             "-KeyFile", str(kf), "-Log", str(pl), "-PortFile", str(portf)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    srv = ThreadingHTTPServer(("127.0.0.1", 0), PYSTUB.make_handler(key, str(pyl)))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        for _ in range(100):
            if portf.exists() and portf.read_text().strip() == f"PORT {ps_port}":
                break
            time.sleep(0.2)
        else:
            pytest.fail("agent_stub.ps1 did not write its PORT line")
        ps_base = f"http://127.0.0.1:{ps_port}"
        py_base = f"http://127.0.0.1:{srv.server_address[1]}"
        msg = {"model": "stub-free-b", "messages": [{"role": "user", "content": "first"},
                                                    {"role": "assistant", "content": "x"},
                                                    {"role": "user", "content": "agent-ping-12"}]}
        parts = {"model": "stub-free-a", "messages": [{"role": "user", "content": [{"type": "text", "text": "ab"},
                                                                                      {"type": "text", "text": "c"}]}]}
        cases = [("GET", "/v1/models", key, None), ("GET", "/v1/models", "bad", None),
                 ("GET", "/v1/other", key, None), ("POST", "/v1/chat/completions", key, msg),
                 ("POST", "/v1/chat/completions", key, parts), ("POST", "/v1/chat/completions", "bad", msg),
                 ("POST", "/v1/nope", key, msg)]
        for method, path, k, body in cases:
            assert _ask(ps_base, method, path, k, body) == _ask(py_base, method, path, k, body), (method, path)
        assert pl.read_text() == pyl.read_text() and "agent-ping" not in pl.read_text()
        assert key not in pl.read_text()
        want = "STUB-REPLY stub-free-b " + hashlib.sha256(b"agent-ping-12").hexdigest()[:8]
        assert _ask(ps_base, "POST", "/v1/chat/completions", key, msg)[1]["choices"][0]["message"]["content"] == want
    finally:
        proc.kill()
        proc.wait()
        srv.shutdown()
