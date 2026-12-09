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
        self.deny_path = str(tmp_path / "guest-stub.deny")
        self.detail_path = str(tmp_path / "guest-stub.detail")
        self.ports = []             # the port of every start of the stub process
        self.halts = 0
        self.key = None
        self.restart_port_shift = False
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
            first = "TcpListener" in script        # the first start picks a free port and fresh files
            m = re.search(r"^\$port = (\d+)$", script, re.M)
            port = 0 if first else int(m.group(1)) + (1 if self.restart_port_shift else 0)
            if first:
                self.key = next(v for k, v in self.files.items() if k.endswith("-key.txt")).decode().strip()
                for path in (self.log_path, self.detail_path):
                    open(path, "w").close()
                if os.path.exists(self.deny_path):
                    os.remove(self.deny_path)
            # the stub's optional modes are on, as the real launch line asks for them
            assert "-GoneModel stub-gone" in script and "-DenyFile" in script and "-DetailLog" in script
            handler = PYSTUB.make_handler(self.key, self.log_path, gone_model="stub-gone",
                                          deny_file=self.deny_path, detail_log=self.detail_path)
            self.server = ThreadingHTTPServer(("127.0.0.1", port), handler)
            threading.Thread(target=self.server.serve_forever, daemon=True).start()
            self.ports.append(self.server.server_address[1])
            return 0, f"PORT {self.server.server_address[1]}\n"
        if "# halt the stub process" in script:
            self.halts += 1
            if self.server is not None:
                self.server.shutdown()
                self.server.server_close()
                self.server = None
            return 0, "STOPPED\n"
        if "# read shared file" in script:
            return 0, self.read("-stub.detail" if "-stub.detail" in script else "-stub.log").decode()
        if "# deny file" in script:
            if "# deny file on" in script:
                open(self.deny_path, "w").close()
            elif os.path.exists(self.deny_path):
                os.remove(self.deny_path)
            return 0, ("PRESENT\n" if os.path.exists(self.deny_path) else "ABSENT\n")
        if "Stop-Process" in script:
            self.stops += 1
            if self.stop_word == "STOPPED" and self.server is not None:
                self.server.shutdown()
                self.server.server_close()
                self.server = None
            return 0, self.stop_word + "\n"
        return 0, ""

    def read(self, path):
        with open(self.detail_path if path.endswith("-stub.detail") else self.log_path, "rb") as fh:
            return fh.read()


# The stubs listen on 127.0.0.1: every request of these tests goes straight there,
# never through a proxy taken from the environment (http_proxy made all of them fail).
LOOPBACK = urllib.request.build_opener(urllib.request.ProxyHandler({}))


@pytest.fixture(autouse=True)
def _dead_proxy_in_env(monkeypatch):
    """Guard: a dead proxy is configured for every test here, so a request that
    goes through the environment's proxy instead of LOOPBACK fails at once."""
    for k in ("http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY"):
        monkeypatch.setenv(k, "http://127.0.0.1:9")
    for k in ("no_proxy", "NO_PROXY"):
        monkeypatch.delenv(k, raising=False)

# -- the fake app: UIA nodes from a state, the input verb moves the state ----------------------
class FakeApp:
    def __init__(self, fu):
        self.fu = fu
        self.saved = {"base": "", "key": "", "model": "", "history": [], "effort": ""}
        self.screen = "list"
        self.bug = set()
        self.focus = None
        self.drafts = {"base": "", "key": "", "input": "", "search": ""}
        self.replace = False
        self.msaa = False           # True: the MSAA proxy, no node carries an AutomationId
        self.custom_open = False
        self.chat_provider = "Custom (OpenAI-compatible)"
        self.calls = []
        self.restarts = 0
        self.cleared = False    # a conversation was cleared: what follows belongs to the new one
        self.error = ""         # the transient error text of the last failed send
        self.busy = False       # the 'agent is working' spinner
        self.dead = False       # bug dead_after_error: the composer takes nothing after an error
        self.frames = []
        self.dialog_models = []
        self.fold = 0           # scroll verbs the user-settings page needs before App Settings is built
        self.scrolls = 0
        self.clicked_ids = []
        self.cleared_search = False
        self.entry_name = "AI agent"   # the visible name of the agent row
        self.searched = []      # every text typed into the search field
        fu.on_read = lambda _fu: self.render()

    # state
    def restart(self):
        self.screen, self.focus, self.custom_open = "list", None, False
        self.restarts += 1
        self.error, self.busy, self.dead = "", False, False
        self.drafts = {"base": "", "key": "", "input": "", "search": ""}
        if "no_persist_effort" in self.bug:
            self.saved["effort"] = ""
        if "lose_new_conv_history" in self.bug and self.cleared:
            self.saved["history"] = []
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
            with LOOPBACK.open(req, timeout=10) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            return e.code, {}
        except (urllib.error.URLError, ConnectionError):
            return 0, {}

    # render
    def render(self):
        fu = self.fu
        fu.clear()
        y = [10]

        def box():
            y[0] += 60
            return (10, y[0], 400, y[0] + 50)
        add = lambda name, **kw: fu.add(name=name, box=box(), type=kw.pop("type", "ControlType.Button"),
                                       msaa=self.msaa, **kw)
        edit = lambda name, key, value="", secret=None, id="": fu.add(
            name=name, box=box(), type="ControlType.Edit", value=None if secret is not None else value,
            secret=secret, focus=(self.focus == key), id=id)
        s = self.screen
        if s == "list":
            fu.add("chatlist.popup-room-options", "More", box())
            prompt = "" if self.saved["key"] else ". Add an API key to chat with the agent"
            edit("Search rooms\u2026", "search", self.drafts["search"], id="chatlist.search-field")
            query = self.drafts["search"]
            if query and "search_not_applied" not in self.bug:
                add(f'0 rooms match "{query}"', type="ControlType.Text", id="chatlist.search-summary")
            hidden = bool(query) or ("search_never_clears" in self.bug and self.cleared_search)
            if not hidden or "search_keeps_agent" in self.bug:
                add(self.entry_name + prompt, id="agent-list-entry." + (
                    "agent-list-entry" if self.saved["key"] else "agent-list-entry-setup"))
        elif s == "user_settings":
            fu.add("user-settings.profile", "Profile", box(), "ControlType.Text")
            if self.scrolls >= self.fold:
                add("App Settings", id="user-settings.app-settings")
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
            add(f"{self.chat_provider} \u00b7 {self.saved['model'] or 'no model'}", id="agent-chat.agent-model-chip")
            edit("Message the agent", "input", self.drafts["input"])
            add("Send")
            add("Clear conversation")
            if not self.saved["history"]:
                add("Say hello to your agent.", type="ControlType.Text", id="agent-chat.agent-empty-chat")
            for h in self.saved["history"]:
                # the app tags the agent's own bubbles, not the user's
                add(h, type="ControlType.Text",
                    **({"id": "agent-chat.agent-reply"} if h.lower().startswith("stub-reply") else {}))
            if self.busy:
                add("The agent is working\u2026", type="ControlType.Text", id="agent-chat.agent-typing")
            if self.error:
                add(self.error, type="ControlType.Text", id="agent-chat.agent-error")
        elif s == "dialog":
            add("Choose model", type="ControlType.Text", id="agent-chat.agent-model-picker")
            if "no_effort_control" not in self.bug:
                add(self.saved["effort"] or "Default", id="agent-chat.agent-effort-select")
            for m in self.dialog_models:
                add(m)
        elif s == "effort_menu":
            add("Choose model", type="ControlType.Text", id="agent-chat.agent-model-picker")
            add("Default", id="agent-chat.agent-effort-option-auto")
            add("High", id="agent-chat.agent-effort-option-high")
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
        if args[0] == "scroll":
            self.scrolls += 1
        elif args[0] == "click":
            x, y = int(args[1]), int(args[2])
            hit = [n for n in self.fu.nodes if n["box"][0] <= x <= n["box"][2] and n["box"][1] <= y <= n["box"][3]]
            if hit:
                self.clicked_ids.append(hit[0]["id"])
                self.clicked(hit[0])
        elif args[0] == "key":
            if args[1] == "Ctrl+A":
                self.replace = True
            elif args[1] == "Enter" and self.focus == "base":
                self.saved["base"] = self.drafts["base"] or self.saved["base"]
            elif args[1] == "Backspace" and self.focus:
                self.drafts[self.focus] = "" if self.replace else self.drafts[self.focus][:-1]
                self.replace = False
                if self.focus == "search":
                    self.cleared_search = True
        elif args[0] == "type":
            text = stdin if args[1] == "--stdin" else args[1]
            if self.focus == "search":
                self.searched.append(text)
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
            self.focus = {"base url (https://)": "base", "api key": "key", "message the agent": "input",
                          "search rooms\u2026": "search"}[low]
        elif self.screen == "list" and low.startswith(("ai agent", "ии-агент")):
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
            if "switch_drops_history" in self.bug and name == "stub-free-a" and self.saved["history"]:
                self.saved["history"] = []
            self.screen = "chat"
        elif self.screen == "dialog" and low in ("default", "high"):
            self.screen = "effort_menu"
        elif self.screen == "effort_menu" and low in ("default", "high"):
            self.saved["effort"] = "" if low == "default" else "High"
            self.screen = "dialog"
        elif self.screen == "chat" and low == "clear conversation":
            if "clear_keeps_history" not in self.bug:
                self.saved["history"] = []
            self.cleared = True
        elif self.screen == "chat" and low == "send":
            text, self.drafts["input"] = self.drafts["input"], ""
            if self.dead:
                return
            self.error = ""
            sent = "stub-free-a" if "wrong_model" in self.bug else self.saved["model"]
            if "switch_sends_b" in self.bug and sent == "stub-free-a":
                sent = "stub-free-b"
            body = {"model": sent, "messages": [{"role": "user", "content": text + (
                "x" if "wrong_hash" in self.bug else "")}]}
            if self.saved["effort"] and "effort_not_sent" not in self.bug:
                body["reasoning_effort"] = self.saved["effort"].lower()
            if "double_send_a" in self.bug and self.cleared:     # the old conversation still sends too
                self.http("POST", "/chat/completions", {**body, "model": "stub-free-a"})
            status, data = self.http("POST", "/chat/completions", body)
            if status == 200:
                self.saved["history"] += [text, data["choices"][0]["message"]["content"]]
                return
            self.saved["history"] += [text]
            shown = {401: "The API key was rejected. Check or replace it in settings.",
                     404: "The service returned an error (HTTP 404). Try again later.",
                     0: "Network error. Check your connection and try again."}[status]
            if "no_error_shown" not in self.bug:
                self.error = shown
            self.busy = "spinner_stuck" in self.bug
            self.dead = "dead_after_error" in self.bug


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


# -- an element below the fold is scrolled to -------------------------------------------------
def _scroll_verbs(app):
    return [a for a, _ in app.calls if a[0] == "scroll"]


def test_open_settings_scrolls_until_app_settings_is_built(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    app.fold = 2
    A.open_settings(sc, "agent_setup", "t")
    assert len(_scroll_verbs(app)) == 2
    # the wheel goes over the page column (x 10-400 in the fake), never the fixed 640
    assert all(v[1] == 205 and v[1] != 640 for v in _scroll_verbs(app))
    assert app.clicked_ids[0] == "user-settings.app-settings"
    assert app.screen == "agent_page"


def test_open_settings_does_not_scroll_when_app_settings_is_visible(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    A.open_settings(sc, "agent_setup", "t")
    assert _scroll_verbs(app) == []
    assert app.clicked_ids[0] == "user-settings.app-settings"


def test_open_settings_fails_when_app_settings_never_appears(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    app.fold = 10 ** 9
    monkeypatch.setattr(A, "POLL", 1)
    real_wait = A.wait      # WAIT is a default argument bound at definition: shorten it per call
    monkeypatch.setattr(A, "wait", lambda sc, frame, step, ok, why, timeout=3: real_wait(
        sc, frame, step, ok, why, timeout=3))
    with pytest.raises(S.StepFail, match="the App Settings button is not shown after Settings"):
        A.open_settings(sc, "agent_setup", "t")
    assert len(_scroll_verbs(app)) == A.REVEAL_SCROLLS


# -- behaviour of the steps ---------------------------------------------------------------
def test_happy_path_gives_every_row_in_order_and_stops_the_stub(tmp_path, monkeypatch):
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


def test_happy_path_with_empty_automation_ids_msaa(tmp_path, monkeypatch):
    """Windows MSAA proxy: every node has an EMPTY AutomationId and only its name. The reply, the error,
    the chip, the empty chat, the picker and the agent row are found by their ids through NAME_SPECS
    (static l10n label) or, for dynamic text, by the name the caller then compares."""
    sc, app, guest = _make(tmp_path, monkeypatch)
    app.msaa = True
    res = _run_agent_steps(sc)
    assert res[0], res
    assert [(r[0], r[1]) for r in sc.rows] == [(n, "OK") for n in A.STEP_NAMES]
    assert not [n for n in app.fu.nodes if n["id"].startswith(("agent-", "chatlist."))]


def test_msaa_text_only_node_with_wrong_text_is_not_a_reply():
    import uia_reader as U
    node = lambda name: {"id": "", "name": name, "box": (0, 0, 9, 9), "type": "ControlType.Text",
                         "off": False, "offscreen": False, "focus": False, "value": None, "secret": None,
                         "msaa": True}
    assert A.has_id_text([node("STUB-REPLY stub-free-b abc")], A.ID_REPLY, "stub-reply stub-free-b abc")
    assert not A.has_id_text([node("something else")], A.ID_REPLY, "stub-reply stub-free-b abc")
    assert not A.has_id_text([], A.ID_REPLY, "stub-reply")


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
    n = len(A.STEP_NAMES)
    assert names[i + 1:i + 1 + n] == list(A.STEP_NAMES) and names[i + 1 + n] == "net_cut"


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


# -- the seven steps after agent_chat_restart -----------------------------------------------------
NEW_STEPS = ("agent_switch_mid_chat", "agent_model_missing", "agent_bad_key", "agent_no_network",
             "agent_two_chats", "agent_effort_restart", "agent_search")


def test_the_new_steps_sit_between_chat_restart_and_return_in_the_linux_order():
    i = A.STEP_NAMES.index("agent_chat_restart")
    assert A.STEP_NAMES[i + 1:i + 8] == NEW_STEPS and A.STEP_NAMES[i + 8] == "agent_return"
    assert set(A.STEPS) == set(A.STEP_NAMES)


def test_new_steps_run_against_the_stub_with_its_optional_modes(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    assert _run_agent_steps(sc)[0]
    log = open(guest.log_path).read().splitlines()
    for want in ("POST /v1/chat/completions model=stub-free-a status=200",
                 "POST /v1/chat/completions model=stub-gone status=404",
                 "POST /v1/chat/completions model=stub-free-a status=401"):
        assert want in log, want
    assert log.count("POST /v1/chat/completions model=stub-gone status=404") == 2
    detail = open(guest.detail_path).read().splitlines()
    assert "model=stub-free-b effort=high status=200" in detail and "model=stub-free-b effort=- status=200" in detail
    assert guest.halts == 1 and len(guest.ports) == 2 and guest.ports[0] == guest.ports[1]   # SAME port again
    assert not os.path.exists(guest.deny_path)            # the deny file was removed again
    assert not guest.running and guest.stops == 1          # stopped once, after agent_search
    assert os.path.exists(os.path.join(sc.out, "agent-stub.detail"))


def test_the_stub_is_left_alive_until_agent_search_ends(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    res = _run_agent_steps(sc, A.STEP_NAMES[:A.STEP_NAMES.index("agent_search")])
    assert res[0] and guest.running                        # agent_chat_restart no longer stops it


def test_no_network_never_touches_the_guest_network(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    assert _run_agent_steps(sc)[0]
    for script in guest.scripts:
        assert not re.search(r"netsh|New-NetFirewallRule|Disable-NetAdapter|Set-NetFirewall", script)


@pytest.mark.parametrize("bug,step,reason", [
    ("switch_sends_b", "agent_switch_mid_chat", "no reply 'STUB-REPLY stub-free-a "),
    ("switch_drops_history", "agent_switch_mid_chat", "earlier stub-free-b reply is gone"),
    ("no_error_shown", "agent_model_missing", "no visible error about a model the provider answers 404 for"),
    ("spinner_stuck", "agent_model_missing", "spinner is still"),
    ("dead_after_error", "agent_model_missing", "did not take a second message"),
    ("lose_new_conv_history", "agent_two_chats", "own model/history was not kept"),
    ("clear_keeps_history", "agent_two_chats", "not empty after Clear conversation"),
    ("double_send_a", "agent_two_chats", "still sent stub-free-a requests"),
    ("no_effort_control", "agent_effort_restart", "no Reasoning effort control"),
    ("no_persist_effort", "agent_effort_restart", "effort was not kept"),
    ("effort_not_sent", "agent_effort_restart", "did not carry reasoning_effort=high"),
    ("search_not_applied", "agent_search", "search was not applied"),
    ("search_keeps_agent", "agent_search", "agent row is still listed"),
    ("search_never_clears", "agent_search", "not back in the chat list"),
])
def test_each_new_step_fails_on_its_defect(tmp_path, monkeypatch, bug, step, reason):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=(bug,))
    res = _run_agent_steps(sc)
    assert not res[0]
    assert res[2] == step, res
    assert reason in res[3], res[3]
    assert not guest.running                                # the stub is stopped after a failure
    assert _rows(sc)["agent_return"] == "OK"


@pytest.mark.parametrize("step", ["agent_bad_key", "agent_no_network"])
def test_bad_key_and_no_network_fail_when_the_chat_stays_stuck_after_the_error(tmp_path, monkeypatch, step):
    # the app is healthy up to the step under test, then stops taking messages after its error
    sc, app, guest = _make(tmp_path, monkeypatch)
    before = A.STEP_NAMES[:A.STEP_NAMES.index(step)]
    assert _run_agent_steps(sc, before)[0]
    app.bug = {"dead_after_error"}
    res = _run_agent_steps(sc, (step,))
    assert not res[0] and res[2] == step, res
    assert "the chat is stuck after the" in res[3], res[3]
    assert not guest.running


def test_error_with_the_spinner_still_shown_fails_even_when_the_error_text_is_there(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch, bug=("spinner_stuck",))
    res = _run_agent_steps(sc)
    assert res[2] == "agent_model_missing" and "the 'agent is working' spinner is still there" in res[3]


def test_restart_on_another_port_is_a_failure(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    guest.restart_port_shift = True
    res = _run_agent_steps(sc)
    assert res[2] == "agent_no_network" and "not on the same port" in res[3]


def test_the_needles_come_from_the_arb_files():
    for rx, texts in ((A.ERR_KEY, ("the API key was rejected. Check", "API-ключ отклонён. Проверьте")),
                      (A.ERR_NET, ("Network error. Check", "Ошибка сети. Проверьте")),
                      (A.WORKING, ("The agent is working", "Агент работает")),
                      (A.ERR_HTTP_404, ("The service returned an error (HTTP 404). Try", "Сервис вернул ошибку (HTTP 404). Повт")),
                      (A.EMPTY_CHAT, ("Say hello to your agent.", "Поздоровайтесь с агентом."))):
        for t in texts:
            assert re.search(rx, t.lower()), (rx, t)
    assert not re.search(A.ERR_HTTP_404, "the service returned an error (http 500). try")
    assert re.search(A.EFFORT_HIGH, "high") and not re.search(A.EFFORT_HIGH, "higher")


@pytest.mark.parametrize("shape", ["\u0418\u0418-\u0430\u0433\u0435\u043d\u0442: {n}",
                                   "AI agent: {n}",
                                   "AI agent: {n}\nSTUB-REPLY stub-free-b 1a2b3c4d",
                                   # the Windows UIA name: ONE line, label, name, preview, model, id (09.12 red run)
                                   "\u0418\u0418-\u0430\u0433\u0435\u043d\u0442: {n} stub-reply stub-free-b f6351b0f"])
def test_search_types_the_agents_own_name_not_the_label(tmp_path, monkeypatch, shape):
    sc, app, guest = _make(tmp_path, monkeypatch)
    own = f"agent-two-{sc.run}"
    app.entry_name = shape.format(n=own)
    res = _run_agent_steps(sc)
    assert res[0], res
    assert app.searched == [own]


def test_search_clear_that_does_not_clear_fails_naming_the_field(tmp_path, monkeypatch):
    """Ctrl+A + Backspace that leaves the text in the field: the step says the field still holds the query,
    never 'the agent row is not back' (the 09.12 red run); the clear ran once."""
    sc, app, guest = _make(tmp_path, monkeypatch)
    orig = sc.gi

    def gi(*args, **k):
        if args[:2] == ("key", "Backspace"):
            return None                      # the key is lost: the field keeps its text
        return orig(*args, **k)
    sc.gi = gi
    res = _run_agent_steps(sc)
    assert not res[0] and res[2] == "agent_search", res
    assert "select-all had no effect: field holds" in res[3] and "foreground layout 0419" in res[3], res[3]


def test_search_clear_focuses_the_field_before_the_keys(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    app.focus = None
    res = _run_agent_steps(sc)
    assert res[0], res
    assert app.cleared_search


def test_agent_search_goes_through_agent_query_and_the_shared_clear(tmp_path, monkeypatch):
    """Guard: drive agent_search with the shared helpers replaced; both must be called."""
    import search_clear
    seen = []
    real_q, real_c = A.typing_core.agent_query, search_clear.clear_search
    monkeypatch.setattr(A.typing_core, "agent_query", lambda *a, **k: seen.append("query") or real_q(*a, **k))
    monkeypatch.setattr(search_clear, "clear_search", lambda *a, **k: seen.append("clear") or real_c(*a, **k))
    sc, app, guest = _make(tmp_path, monkeypatch)
    res = _run_agent_steps(sc)
    assert res[0], res
    assert seen == ["query", "clear"]


def test_search_field_is_found_by_its_automation_id_never_by_its_name():
    def edit(name, ident):
        return {"id": ident, "type": "ControlType.Edit", "name": name, "value": "",
                "box": (10, 10, 400, 60), "offscreen": False}
    named = edit("Search rooms\u2026", "")
    ided = edit("", A.ID_SEARCH_FIELD)
    assert A.ID_SEARCH_FIELD == "chatlist.search-field"
    assert A._pick_by_id(A.ID_SEARCH_FIELD)([named])[0] is None
    assert A._pick_by_id(A.ID_SEARCH_FIELD)([named, ided])[0] is ided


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
        with LOOPBACK.open(req, timeout=20) as r:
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


def test_ps1_has_the_optional_modes_of_the_python_stub():
    for ps, py in (("-GoneModel", "--gone-model"), ("-DenyFile", "--deny-file"), ("-DetailLog", "--detail-log")):
        assert ps in PS1 and py in PY
    assert "model not found" in PS1 and "model not found" in PY
    assert "model={0} effort={1} status={2}" in PS1 and "model=%s effort=%s status=%d" in PY


def test_ps1_modes_answer_like_the_python_stub_when_pwsh_is_available(tmp_path):
    exe = _pwsh_works(tmp_path)
    if exe is None:
        pytest.skip("no working pwsh on this host")
    key = "stub-" + "cd34" * 6
    kf, portf = tmp_path / "k", tmp_path / "port"
    pl, pyl, pd, pyd = (tmp_path / n for n in ("ps.log", "py.log", "ps.detail", "py.detail"))
    pdeny, pydeny = tmp_path / "ps.deny", tmp_path / "py.deny"
    kf.write_text(key)
    ps_port = _free_port()
    proc = subprocess.Popen([exe, "-NoProfile", "-File", os.path.join(HERE, "agent_stub.ps1"), "-Port", str(ps_port),
                             "-KeyFile", str(kf), "-Log", str(pl), "-PortFile", str(portf), "-GoneModel", "stub-gone",
                             "-DenyFile", str(pdeny), "-DetailLog", str(pd)],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    srv = ThreadingHTTPServer(("127.0.0.1", 0), PYSTUB.make_handler(
        key, str(pyl), gone_model="stub-gone", deny_file=str(pydeny), detail_log=str(pyd)))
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
        chat = lambda model, **extra: {"model": model, "messages": [{"role": "user", "content": "hi"}], **extra}
        cases = [("GET", "/v1/models", key, None),
                 ("POST", "/v1/chat/completions", key, chat("stub-gone")),
                 ("POST", "/v1/chat/completions", key, chat("stub-free-b", reasoning_effort="high")),
                 ("POST", "/v1/chat/completions", key, chat("stub-free-a")),
                 ("POST", "/v1/chat/completions", "bad", chat("stub-free-a"))]
        got_all = []
        for method, path, k, body in cases:
            got_all.append(_ask(ps_base, method, path, k, body))
            assert got_all[-1] == _ask(py_base, method, path, k, body), (method, path, body)
        assert [m["id"] for m in got_all[0][1]["data"]] == ["stub-free-a", "stub-free-b", "stub-gone"]
        assert got_all[1][0] == 404 and got_all[2][0] == 200 and got_all[4][0] == 401
        # the deny file: every request is 401, also for the right key and the model list; removed -> normal again
        pdeny.write_text("")
        pydeny.write_text("")
        for method, path, body in (("GET", "/v1/models", None), ("POST", "/v1/chat/completions", chat("stub-free-a"))):
            got = _ask(ps_base, method, path, key, body)
            assert got[0] == 401 and got == _ask(py_base, method, path, key, body)
        pdeny.unlink()
        pydeny.unlink()
        assert _ask(ps_base, "POST", "/v1/chat/completions", key, chat("stub-free-a"))[0] == 200
        _ask(py_base, "POST", "/v1/chat/completions", key, chat("stub-free-a"))
        assert pl.read_text() == pyl.read_text()
        assert pd.read_text() == pyd.read_text()
        assert "model=stub-free-b effort=high status=200" in pd.read_text()
        assert "model=stub-gone effort=- status=404" in pd.read_text()
        assert "model=stub-free-a effort=- status=401" in pd.read_text()
        assert key not in pl.read_text() + pd.read_text()
    finally:
        proc.kill()
        proc.wait()
        srv.shutdown()


def test_column_point_is_the_list_column_of_a_wide_window_not_the_fixed_640():
    # d068b7ed: window 1280 wide, list column x 72-415, an empty pane to its right
    win = {"id": "", "type": "ControlType.Pane", "name": "", "box": (8, 31, 1272, 664),
           "offscreen": False}
    lst = dict(win, type="ControlType.List", box=(72, 40, 415, 660))
    right = dict(win, type="ControlType.Text", box=(430, 300, 1200, 340))
    x, y = A.column_point([win, lst, right])
    assert 72 <= x < 415 and 31 <= y < 664
    assert A.column_point([]) == (640, 400)
