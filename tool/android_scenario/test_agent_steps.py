# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_AGENT_STEPS
# purpose: Offline tests of the Android agent steps (agent_steps.py) with a fake adb/uiautomator device and a fake app
#   that makes REAL HTTP calls to the REAL tool/scenario/agent_stub.py started by the steps: the thirteen rows in order,
#   STAND_AGENT=0 gives none, adb reverse added and removed (success, failure, kill), the key absent from every adb
#   argv, log, evidence file and the table, a clear reason when the masked key is missing after a restart, and a
#   failure on a wrong model or a wrong message hash in the reply.
# input: none. output: unittest result. sideEffects: a local stub process on 127.0.0.1 per test, temp dirs.
# END_TEST_AGENT_STEPS

import json
import os
import re
import shutil
import sys
import tempfile
import unittest
import unittest.mock
import urllib.error
import urllib.request
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import agent_steps as ag  # noqa: E402
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

# The stub listens on 127.0.0.1: requests go straight there, never through a proxy
# taken from the environment (http_proxy made every request of these tests fail).
LOOPBACK = urllib.request.build_opener(urllib.request.ProxyHandler({}))


# Guard: a dead proxy is configured for every test here, so a request that goes
# through the environment's proxy instead of LOOPBACK fails at once.
_PROXY_ENV = unittest.mock.patch.dict(os.environ, {k: "http://127.0.0.1:9" for k in (
    "http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY")})


def setUpModule():
    _PROXY_ENV.start()
    for k in ("no_proxy", "NO_PROXY"):
        os.environ.pop(k, None)


def tearDownModule():
    _PROXY_ENV.stop()

CUSTOM = "Custom (OpenAI-compatible)"
ROOM = "bc_and enc 1"


def node(cls, text="", desc="", rid="", y=0):
    return dict(cls=cls, text=text, desc=desc, rid=rid, pkg="im.barechat", bounds=(0, y, 400, y + 90),
                focused=False, checked=False)


def rid(ident):
    return "im.barechat:id/" + ident


class FakeApp:
    """The app, reduced to what the agent steps touch. Screens: list, menu, settings, appset, agentset, chat, picker, room."""

    def __init__(self, dev):
        self.dev = dev
        self.screen = "room"
        self.persist = {"key": None, "base": "", "model": None, "history": [], "provider_active": False,
                        "effort": None, "cleared": 0}
        self.error, self.locked, self.query, self.effort_menu, self.sent_first = None, False, "", False, None
        self.spinner = False
        self.defect = set()
        self.http_errors = []
        self.field_text = {}
        self.row_open = False
        self.settings_scrolled = False
        # the visible name of the agent row of a conversation: "<label>: <title>" (a ru device shows the ru label)
        self.entry_label = "AI agent: {n}"
        self.run_stamp = "0"   # the run id of the Runner under test (set by the test base)

    # -- the network the app has: only what adb reverse gives it --
    def http(self, method, path, body=None):
        m = re.match(r"^(http://127\.0\.0\.1:(\d+)/v1)$", self.persist["base"] or "")
        if not m:
            raise RuntimeError("base not usable: %r" % self.persist["base"])
        if int(m.group(2)) not in self.dev.reverse:
            raise ConnectionRefusedError("no adb reverse for port %s" % m.group(2))
        req = urllib.request.Request(m.group(1) + path, method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={"Authorization": "Bearer " + self.persist["key"],
                                              "Content-Type": "application/json"})
        with LOOPBACK.open(req, timeout=10) as r:
            return json.loads(r.read())

    def restart(self):
        self.screen, self.row_open = "list", False
        self.error, self.locked, self.query, self.effort_menu = None, False, "", False
        if "drop_key_on_restart" in self.defect:
            self.persist["key"] = None
        if "effort_lost" in self.defect:
            self.persist["effort"] = None
        if "reopen_blank" in self.defect and self.persist["cleared"]:
            self.persist["history"] = []

    def chip(self):
        return "%s · %s" % (CUSTOM, self.persist["model"] or "no model")

    def nodes(self):
        s, p = self.screen, self.persist
        ns = []
        if s == "room":
            ns = [node("Button", desc="Back to rooms", y=0), node("TextView", desc=ROOM, y=100), node("EditText", y=200)]
        elif s == "list":
            ns = [node("TextView", desc="Chats (3)", y=0),
                  node("Button", desc="More", rid=rid("chatlist.popup-room-options"), y=100)]
            # the app's shape: the id is on a View around the field, the EditText has no resource-id
            ns.append(node("View", desc="Search chats", rid=rid("chatlist.search-field"), y=50))
            ns.append(node("EditText", text=self.query, desc="" if self.query else "Search rooms…", y=50))
            if self.query and "search_ignored" not in self.defect:
                ns.append(node("TextView", text="1 room matches “%s”" % self.query,
                               rid=rid("chatlist.search-summary"), y=150))
            if not self.query or "agent_row_stays" in self.defect:
                ns.append(node("Button", desc=self.entry_label.replace("{n}", "agent-two-" + self.run_stamp) + ("" if p["key"] else "\nAdd an API key to chat with the agent"),
                               rid=rid("agent-list-entry." + ("agent-list-entry" if p["key"] else "agent-list-entry-setup")),
                               y=200))
        elif s == "menu":
            ns = [node("Button", desc="Join room", y=0), node("Button", desc="Settings", y=100)]
        elif s == "settings":
            # a phone-sized screen: the profile block fills it, App Settings is reached only by scrolling
            if "app_settings_below_fold" in self.defect and not self.settings_scrolled:
                ns = [node("TextView", desc="Your public profile", y=100), node("Button", desc="Other settings", y=800)]
            else:
                ns = [node("Button", desc="App Settings", rid=rid("user-settings.app-settings"), y=100)]
        elif s == "appset":
            ns = [node("Button", desc="AI agents / API key", rid=rid("app-settings.agent-settings-tile"), y=100)]
        elif s == "agentset":
            masked = ("stu••••••" + p["key"][-4:]) if p["key"] else "No key saved"
            # once a key is saved Custom is the selected provider: the default-provider dropdown shows the same
            # title as the row and is listed FIRST here (the worst order for a lookup by title alone)
            ns = [node("Button", text=CUSTOM, rid=rid("agent-settings.agent-provider-select"), y=50)] if p["key"] else []
            ns += [node("Button", text="Anthropic", rid=rid("agent-settings.agent-provider-row"), y=0),
                   node("Button", text=CUSTOM, rid=rid("agent-settings.agent-provider-row"), y=100),
                  node("TextView", text=masked, rid=rid("agent-settings.agent-key-masked"), y=200)]
            if self.row_open:
                ns += [node("EditText", text=p["base"], rid=rid("agent-settings.agent-custom-base"), y=300),
                       node("EditText", text=self.field_text.get("key", ""), rid=rid("agent-settings.agent-key-input"), y=400),
                       node("Button", desc="Replace key" if p["key"] else "Save key",
                            rid=rid("agent-settings.agent-key-save"), y=500)]
        elif s == "chat":
            ns = [node("TextView", text=self.chip(), rid=rid("agent-chat.agent-model-chip"), y=0),
                  node("EditText", text=self.field_text.get("msg", ""), rid=rid("agent-chat.agent-input"), y=700),
                  node("Button", desc="Send", rid=rid("agent-chat.agent-send"), y=800)]
            ns += [node("TextView", text=h, rid=rid("agent-chat.agent-reply"), y=100 + 60 * i)
                   for i, h in enumerate(p["history"])]
            ns.append(node("Button", desc="Clear conversation", rid=rid("agent-chat.agent-clear"), y=900))
            if not p["history"]:
                ns.append(node("TextView", text="Say hello to your agent.", rid=rid("agent-chat.agent-empty-chat"), y=100))
            if self.error:
                ns.append(node("TextView", text=self.error, rid=rid("agent-chat.agent-error"), y=600))
                if self.spinner:
                    ns.append(node("TextView", text="The agent is working…", rid=rid("agent-chat.agent-typing"), y=650))
        elif s == "picker":
            ns = [node("TextView", text="Choose model", rid=rid("agent-chat.agent-model-picker"), y=0)]
            ns += [node("Button", text=m, rid=rid("agent-chat.agent-model-option"), y=100 + 60 * i)
                   for i, m in enumerate(self.models)]
            ns.append(node("Button", text=self.persist["effort"] or "Default", rid=rid("agent-chat.agent-effort-select"), y=500))
            if self.effort_menu:
                ns += [node("Button", text=e, rid=rid("agent-chat.agent-effort-option-" + e.lower()), y=550 + 40 * i)
                       for i, e in enumerate(["Low", "Medium", "High"])]
        return ns

    def tap(self, n):
        s, label = self.screen, n["desc"] + n["text"]
        if s == "list":
            if n["cls"] == "EditText":
                pass
            elif n["rid"].endswith("popup-room-options"):
                self.screen = "menu"
            elif n["rid"].rsplit("/", 1)[-1].startswith("agent-list-entry."):
                self.screen = "chat" if self.persist["key"] else "agentset"
                if self.screen == "chat" and not self.persist["model"]:
                    pass
        elif s == "menu" and n["desc"] == "Settings":
            self.screen = "settings"
        elif s == "settings" and n["desc"] == "App Settings":
            self.screen = "appset"
        elif s == "appset":
            self.screen = "agentset"
        elif s == "agentset":
            if n["rid"].endswith("agent-provider-row") and n["text"] == CUSTOM:
                self.row_open = True
            elif n["rid"].endswith("agent-provider-select"):
                pass        # opens the dropdown's menu: the Custom row stays closed
            elif n["rid"].endswith("agent-key-save"):
                self.persist["key"] = self.field_text.pop("key")
                self.field_text.pop("focus", None)
        elif s == "chat":
            if n["rid"].endswith("agent-model-chip"):
                self.models = [m["id"] for m in self.http("GET", "/models")["data"]]
                self.screen = "picker"
            elif n["rid"].endswith("agent-send"):
                self.send()
            elif n["rid"].endswith("agent-clear") and "clear_nothing" not in self.defect:
                self.persist["history"], self.error = [], None
                self.persist["cleared"] += 1
        elif s == "picker" and n["rid"].endswith("agent-model-option"):
            self.persist["model"] = n["text"]
            if "drop_history_on_pick" in self.defect:
                self.persist["history"] = []
            self.screen, self.effort_menu = "chat", False
        elif s == "picker" and n["rid"].endswith("agent-effort-select"):
            self.effort_menu = True
        elif s == "picker" and self.effort_menu and "agent-effort-option-" in n["rid"]:
            self.persist["effort"], self.effort_menu = n["text"], False
        self.field_text["focus"] = "search" if (s == "list" and n["cls"] == "EditText") else n["rid"].rsplit("/", 1)[-1]

    def send(self):
        p, msg = self.persist, self.field_text.pop("msg", "")
        if self.locked:
            return
        self.error = None
        if "wrong_hash" in self.defect:
            msg += "x"
        model = p["model"] if "wrong_model" not in self.defect else "stub-free-a"
        if "sticky_model" in self.defect:
            model = self.sent_first = self.sent_first or model
        body = {"model": model, "messages": [{"role": "user", "content": msg}]}
        if p["effort"] == "High" and "effort_not_sent" not in self.defect:
            body["reasoning_effort"] = "high"
        try:
            r = self.http("POST", "/chat/completions", body)
            p["history"].append(r["choices"][0]["message"]["content"])
        except urllib.error.HTTPError as e:
            self.fail_with(str(e.code), "The API key was rejected. Check or replace it in settings." if e.code == 401 else
                           "The service returned an error (HTTP %d). Try again later." % e.code)
        except OSError:
            self.fail_with("net", "Network error. Check your connection and try again.")
        except Exception as e:
            self.http_errors.append(repr(e))

    def fail_with(self, kind, text):
        """kind: the HTTP status or 'net'; the defects are named per kind so one step is broken at a time."""
        if "no_error_shown:" + kind not in self.defect:
            self.error = text
        self.spinner = "spinner_stuck:" + kind in self.defect
        self.locked = "stuck_after_error:" + kind in self.defect

    def type_into_focus(self, text):
        f = self.field_text.get("focus", "")
        if "typing_lost:" + ("search" if f == "search" else f.rsplit(".", 1)[-1]) in self.defect:
            return  # the keystrokes reach no field (focus lost, keyboard closed)
        if f == "search":
            self.query = text
        elif f.endswith("agent-custom-base"):
            self.persist["base"] = text
        elif f.endswith("agent-key-input"):
            self.field_text["key"] = text
        elif f.endswith("agent-input"):
            self.field_text["msg"] = text


class FakeDev:
    """adb and uiautomator, faked. Every adb argv and every stdin script is recorded."""

    def __init__(self, outdir):
        self.outdir, self.serial = outdir, "emulator-5554"
        self.argv, self.stdin, self.reverse, self.reverse_ops = [], [], set(), []
        self.reverse_remove_rc, self.dump_failures, self.made, self.flat, self.seq = 0, [], [], [], 0
        self.app = FakeApp(self)

    def adb(self, *a, binary=False):
        self.argv.append(a)
        if a[:2] == ("shell", "date"):
            return "12-08 10:00:00.000"
        if a[:3] == ("shell", "input", "swipe") and self.app.screen == "settings":
            self.app.settings_scrolled = True
        if a[:2] == ("shell", "input") and a[2] == "text":
            # what a real device does: a character outside the virtual keyboard's map (non-ASCII) is dropped
            self.app.type_into_focus(a[3].replace("%s", " ").encode("ascii", "ignore").decode())
        return ""

    def adb_full(self, *a):
        self.argv.append(a)
        if a[0] == "reverse" and a[1] != "--remove":
            self.reverse.add(int(a[1].split(":")[1]))
            self.reverse_ops.append(("add", a[1]))
            return 0, "", ""
        if a[0] == "reverse":
            self.reverse_ops.append(("remove", a[2]))
            if self.reverse_remove_rc == 0:
                self.reverse.discard(int(a[2].split(":")[1]))
            return self.reverse_remove_rc, "", "error: not removed" if self.reverse_remove_rc else ""
        return 0, "", ""

    def adb_stdin(self, script):
        self.stdin.append(script)
        m = re.fullmatch(r"input text (\S+)\n", script)
        self.app.type_into_focus(m.group(1))
        return 0

    def keyboard_shown(self):
        return False

    def nodes(self):
        return self.app.nodes()

    def wait_for(self, pred, secs=15, step=0.5):
        ns = []
        for _ in range(2):
            ns = self.nodes()
            if pred(ns):
                return ns
        return ns

    def tap_node(self, n):
        self.app.tap(n)

    def clear_field(self, n):
        self.app.tap(n)
        if self.app.field_text.get("focus") == "search" and "clear_lost:search" not in self.app.defect:
            self.app.query = ""

    def type_text(self, text):
        self.adb("shell", "input", "text", text.replace(" ", "%s"))

    def evidence(self, label):
        self.seq += 1
        name = "%02d-%s.xml" % (self.seq, label)
        body = "<hierarchy>" + "".join(
            "<node class=%s text=%s content-desc=%s resource-id=%s/>" % tuple(quoteattr(n[k]) for k in ("cls", "text", "desc", "rid"))
            for n in self.nodes()) + "</hierarchy>"
        with open(os.path.join(self.outdir, name), "w", encoding="utf-8") as f:
            f.write(body)
        self.made.append(name)
        return name, self.nodes()


class Base(unittest.TestCase):
    env = {}

    def setUp(self):
        self.out = tempfile.mkdtemp(prefix="agent-test-")
        self.addCleanup(shutil.rmtree, self.out, True)
        self.dev = FakeDev(self.out)
        patch = unittest.mock.patch.object(ag.time, "sleep", lambda s: None)
        patch.start()
        self.addCleanup(patch.stop)
        self.r = scenario.Runner(self.dev, dict(self.env, SCENARIO_MEDIA="0"))
        self.dev.app.run_stamp = self.r.stamp
        self.r.rooms = {"names": {"enc": ROOM}}
        app = self.dev.app

        def relaunch():
            app.restart()
            return True, "x", ""

        def open_enc(key="enc"):
            app.screen = "room"
            return True, "x", ""
        self.r.s_relaunch, self.r.s_open_enc = relaunch, open_enc
        self.r.s_home = lambda failed=None: relaunch()

    def agent_plan(self):
        names = [e["name"] for e in self.r.plan()]
        plan = [dict(name="login", fn=lambda: (True, "-", ""), needs=[])]
        plan += [e for e in self.r.plan() if e["name"].startswith("agent_")]
        return names, plan

    def run_agent(self):
        names, plan = self.agent_plan()
        self.r.execute(plan)
        return names

    def table(self):
        return lib.steps_table(self.r.rows, "release", "sha", self.r.row_ms)

    def results(self):
        return [(n, ok) for n, ok, _f, _r in self.r.rows if n.startswith("agent_")]

    def reason(self, step):
        return [r for n, _ok, _f, r in self.r.rows if n == step][0]

    def all_text(self):
        """Everything the run left: argv, stdin scripts, notes, table, every file in the run dir, the stub log."""
        parts = [repr(self.dev.argv), self.table(), repr(self.r.notes)]
        for f in os.listdir(self.out):
            parts.append(open(os.path.join(self.out, f), encoding="utf-8", errors="replace").read())
        return "\n".join(parts)


class HappyPath(Base):
    def test_thirteen_rows_in_order_between_restart_block_and_net_block(self):
        names = self.run_agent()
        self.assertEqual(self.results(), [(n, True) for n in ag.NAMES],
                         [(n, self.reason(n)) for n in ag.NAMES if n in dict(self.results())])
        self.assertLess(names.index("preview_after_restart"), names.index("agent_setup"))
        self.assertEqual(names[names.index("agent_setup"):names.index("agent_setup") + len(ag.NAMES)], ag.NAMES)
        self.assertEqual(names[names.index("agent_return") + 1], "net_cut")

    def test_app_really_talked_to_the_stub_and_the_reply_is_in_the_history(self):
        self.run_agent()
        log = open(os.path.join(self.out, "agent-stub.log")).read()
        self.assertIn("GET /v1/models model=- status=200", log)
        self.assertIn("POST /v1/chat/completions model=stub-free-b status=200", log)
        self.assertEqual(self.dev.app.http_errors, [])

    def test_reverse_added_then_removed_and_stub_stopped(self):
        self.run_agent()
        port = self.r.agent.port
        self.assertEqual(self.dev.reverse_ops, [("add", "tcp:%d" % port), ("remove", "tcp:%d" % port)])
        self.assertEqual(self.dev.reverse, set())
        self.assertIsNone(self.r.agent.tmp)
        self.assertIsNone(self.r.agent.proc)

    def test_key_is_in_no_argv_log_evidence_or_table_and_goes_through_stdin(self):
        names, plan = self.agent_plan()
        keys = []
        real = ag.Agent.start_stub

        def spy(a):
            real(a)
            keys.append(a.key)
            self.mode = os.stat(a.keyfile).st_mode & 0o777
        with unittest.mock.patch.object(ag.Agent, "start_stub", spy):
            self.r.execute(plan)
        key = keys[0]
        self.assertTrue(key.startswith("stub-") and len(key) > 20)
        self.assertEqual(self.mode, 0o600)
        self.assertEqual([s for s in self.dev.stdin if key in s], ["input text %s\n" % key])
        self.assertNotIn(key, self.all_text())
        self.assertTrue(all(r[1] for r in self.r.rows if r[0].startswith("agent_")))


class PhoneLayout(Base):
    def test_app_settings_below_the_fold_is_reached_by_scrolling(self):
        # Android 08.12: the Settings page shows the profile block first; App Settings sits below the fold
        self.dev.app.defect.add("app_settings_below_fold")
        self.run_agent()
        self.assertEqual(self.results(), [(n, True) for n in ag.NAMES],
                         [(n, self.reason(n)) for n in ag.NAMES if n in dict(self.results())])
        self.assertTrue(self.dev.app.settings_scrolled)


class _ScrollDev:
    """A device whose screen is a list of frames; each swipe advances `mode` frames or resets."""

    def __init__(self, frames, mode):
        self.frames, self.i, self.mode, self.swipes = frames, 0, mode, 0
        self.dump_failures = []

    def nodes(self):
        return self.frames[self.i]

    def wait_for(self, pred, secs=15, step=0.5):
        return self.nodes()

    def adb(self, *a):
        self.swipes += 1
        if self.mode == "still":
            return
        if self.mode == "reset" and self.swipes >= 3:
            self.i = 0
        else:
            self.i = min(self.i + 1, len(self.frames) - 1)


def _frame(label, y0=97):
    return [node("TextView", desc=label, y=y0), node("TextView", desc="row two", y=y0 + 100),
            node("TextView", desc="row three", y=y0 + 200)]


class ScrollDiagnosis(unittest.TestCase):
    def find(self, dev, scroll=6):
        a = ag.Agent.__new__(ag.Agent)
        a.r = type("R", (), {"dev": dev})()
        patch = unittest.mock.patch.object(ag.time, "sleep", lambda s: None)
        patch.start()
        self.addCleanup(patch.stop)
        return a.find("App Settings button", lambda n: ag.by_label(n, "^target$"), scroll=scroll)

    def fail_reason(self, dev):
        with self.assertRaises(ag.Fail) as e:
            self.find(dev)
        return str(e.exception)

    def test_content_did_not_move(self):
        dev = _ScrollDev([_frame("Top")], "still")
        msg = self.fail_reason(dev)
        self.assertIn("not shown after 6 swipes; content did not move", msg)

    def test_moving_content_finds_the_target(self):
        frames = [_frame("Top"), _frame("Mid", 0), [node("Button", desc="target", y=300)]]
        dev = _ScrollDev(frames, "advance")
        self.assertEqual(self.find(dev)["desc"], "target")

    def test_moved_but_target_never_came(self):
        dev = _ScrollDev([_frame("Top"), _frame("Mid", 0), _frame("Low", -50)], "advance")
        msg = self.fail_reason(dev)
        self.assertIn("content moved 2 of 6 swipes", msg)
        self.assertNotIn("returned to the start", msg)

    def test_moved_then_returned_to_the_top(self):
        dev = _ScrollDev([_frame("Top"), _frame("Mid", 0), _frame("Low", -50)], "reset")
        msg = self.fail_reason(dev)
        self.assertIn("returned to the start", msg)


class SevenSteps(Base):
    """agent_switch_mid_chat .. agent_search: each check fails on the defect it exists for."""

    def fails(self, defect, step, text):
        self.dev.app.defect.add(defect)
        self.run_agent()
        res = dict(self.results())
        for n in ag.NAMES[:ag.NAMES.index(step)]:
            self.assertTrue(res[n], (n, self.reason(n)))
        self.assertFalse(res[step], "defect %s must fail %s" % (defect, step))
        self.assertIn(text, self.reason(step))
        self.assertEqual(self.dev.reverse, set())

    def test_all_seven_pass_and_leave_their_traces_in_the_stub_logs(self):
        ports = []
        real = ag.Agent.spawn_stub

        def spy(a, port):
            real(a, port)
            ports.append((port, a.port))
        with unittest.mock.patch.object(ag.Agent, "spawn_stub", spy):
            self.run_agent()
        res = dict(self.results())
        self.assertEqual([n for n in ag.NAMES if not res[n]], [], [(n, self.reason(n)) for n in ag.NAMES])
        log = open(os.path.join(self.out, "agent-stub.log")).read()
        for line in ("model=stub-free-a status=200", "model=stub-gone status=404", "model=stub-free-a status=401"):
            self.assertIn("POST /v1/chat/completions " + line, log)
        self.assertEqual(log.count("model=stub-gone status=404"), 2)
        self.assertIn("model=stub-free-b effort=high status=200", open(os.path.join(self.out, "agent-stub.detail")).read())
        # the stub was started once on a free port and once more on exactly that port (agent_no_network)
        self.assertEqual(len(ports), 2)
        self.assertEqual(ports[0][0], 0)
        self.assertEqual(ports[1], (ports[0][1], ports[0][1]))
        self.assertEqual(self.dev.reverse_ops, [("add", "tcp:%d" % ports[0][1]), ("remove", "tcp:%d" % ports[0][1])])

    def test_no_network_step_touches_only_the_stub_process_not_the_device_network(self):
        self.run_agent()
        flat = " ".join(" ".join(a) for a in self.dev.argv)
        for word in ("svc", "nft", "iptables", "airplane", "ifconfig", "settings put"):
            self.assertNotIn(word, flat)

    def test_switch_old_model_still_used(self):
        self.fails("sticky_model", "agent_switch_mid_chat", "no reply 'STUB-REPLY stub-free-a ")

    def test_switch_loses_the_earlier_reply(self):
        self.fails("drop_history_on_pick", "agent_switch_mid_chat", "the earlier stub-free-b reply is gone")

    def test_model_missing_without_visible_error(self):
        self.fails("no_error_shown:404", "agent_model_missing", "no visible error about a model the provider answers 404 for")

    def test_model_missing_with_endless_spinner(self):
        self.fails("spinner_stuck:404", "agent_model_missing", "spinner is still there")

    def test_model_missing_composer_stuck(self):
        self.fails("stuck_after_error:404", "agent_model_missing", "the composer did not take a second message")

    def test_bad_key_without_visible_error(self):
        self.fails("no_error_shown:401", "agent_bad_key", "no visible error about the API key")

    def test_bad_key_chat_stuck_after_error(self):
        self.fails("stuck_after_error:401", "agent_bad_key", "no reply 'STUB-REPLY stub-free-a ")

    def test_bad_key_deny_file_is_gone_after_the_step(self):
        self.run_agent()
        self.assertFalse(os.path.exists(os.path.join(self.out, "agent-deny")))
        self.assertIsNone(self.r.agent.tmp)

    def test_no_network_without_visible_error(self):
        self.fails("no_error_shown:net", "agent_no_network", "no visible error about the network")

    def test_no_network_requires_the_stub_to_really_stop(self):
        # falsifies the step: with the stub still running no network error can appear
        with unittest.mock.patch.object(ag.Agent, "stop_stub", lambda a: None):
            self.run_agent()
        res = dict(self.results())
        self.assertTrue(res["agent_bad_key"])
        self.assertFalse(res["agent_no_network"])
        self.assertIn("no visible error about the network", self.reason("agent_no_network"))

    def test_no_network_restart_failure_is_named(self):
        real = ag.Agent.spawn_stub

        def spawn(a, port):
            if port:
                raise ag.Fail("the agent stub did not restart on port %d" % port)
            real(a, port)
        with unittest.mock.patch.object(ag.Agent, "spawn_stub", spawn):
            self.run_agent()
        self.assertIn("did not restart on port", self.reason("agent_no_network"))

    def test_two_chats_not_emptied(self):
        self.fails("clear_nothing", "agent_two_chats", "the new conversation is not empty after Clear conversation")

    def test_two_chats_new_conversation_not_kept_after_reopening(self):
        self.fails("reopen_blank", "agent_two_chats", "the new conversation's own model/history was not kept")

    def test_effort_not_kept_over_restart(self):
        self.fails("effort_lost", "agent_effort_restart", "the effort was not kept")

    def test_effort_not_sent_in_the_request(self):
        self.fails("effort_not_sent", "agent_effort_restart", "did not carry reasoning_effort=high")

    def test_search_that_does_not_filter(self):
        self.fails("search_ignored", "agent_search", "the search was not applied")

    def searched(self):
        """The characters the run typed into the search field, from the adb argv."""
        return [a[3] for a in self.dev.argv if a[:3] == ("shell", "input", "text")]

    def run_search_only(self):
        self.run_agent()
        return dict(self.results())["agent_search"]

    def assert_search_types_own_name(self, label):
        self.dev.app.entry_label = label
        self.assertTrue(self.run_search_only(), (label, self.reason("agent_search")))
        own = "agent-two-" + self.r.stamp
        self.assertEqual(self.searched()[-1], own, label)   # the search is the last thing typed
        self.assertFalse([t for t in self.searched() if any(ord(c) > 127 for c in t)], label)

    def test_search_types_the_agents_own_name_ru(self):
        self.assert_search_types_own_name("ИИ-агент: {n}")

    def test_search_types_the_agents_own_name_en(self):
        self.assert_search_types_own_name("AI agent: {n}")

    def test_search_types_the_agents_own_name_with_the_reply_preview_line(self):
        self.assert_search_types_own_name("ИИ-агент: {n}\nSTUB-REPLY stub-free-b 1a2b3c4d")

    def test_search_types_the_agents_own_name_from_a_one_line_entry_name(self):
        # the Windows UIA shape on any platform: label, name, preview, model and id on ONE line
        self.assert_search_types_own_name("ИИ-агент: {n} stub-reply stub-free-b f6351b0f")

    def test_search_in_ru_does_not_pass_when_the_query_never_reaches_the_field(self):
        self.dev.app.entry_label = "ИИ-агент: {n}"
        self.dev.app.defect.add("typing_lost:search")
        self.assertFalse(self.run_search_only())
        self.assertIn("the text 'agent-two-%s' is not in the room search field" % self.r.stamp, self.reason("agent_search"))

    def test_search_clear_that_leaves_the_text_fails_naming_the_field(self):
        self.dev.app.defect.add("clear_lost:search")
        self.assertFalse(self.run_search_only())
        self.assertIn("still holds", self.reason("agent_search"))
        self.assertIn("after the clear", self.reason("agent_search"))

    def test_agent_search_goes_through_agent_query_and_the_shared_clear(self):
        import search_clear
        import typing_core
        seen = []
        rq, rc = typing_core.agent_query, search_clear.clear_search
        with unittest.mock.patch.object(typing_core, "agent_query", lambda *a, **k: seen.append("query") or rq(*a, **k)), \
                unittest.mock.patch.object(search_clear, "clear_search", lambda *a, **k: seen.append("clear") or rc(*a, **k)):
            self.assertTrue(self.run_search_only(), self.reason("agent_search"))
        self.assertEqual(seen, ["query", "clear"])

    def test_search_of_a_row_with_no_ascii_name_fails_loudly_naming_the_text(self):
        self.dev.app.entry_label = "ИИ-агент"
        self.assertFalse(self.run_search_only())
        self.assertIn("the text 'ИИ-агент' cannot be typed into the room search field", self.reason("agent_search"))
        self.assertFalse([t for t in self.searched() if any(ord(c) > 127 for c in t)], "the untypeable text is not sent to adb")

    def test_typed_text_that_never_lands_in_the_agent_input_fails_the_send(self):
        self.fails("typing_lost:agent-input", "agent_reply", "is not in the agent input")

    def test_device_type_text_refuses_what_adb_input_text_cannot_type(self):
        dev = scenario.Device("emulator-5554", self.out)
        with unittest.mock.patch.object(scenario.Device, "adb") as adb:
            for bad in ("ИИ-агент", "a;b", "it's", "50%"):
                with self.assertRaises(RuntimeError) as cm:
                    dev.type_text(bad)
                self.assertIn("'%s'" % bad, str(cm.exception))
            adb.assert_not_called()
            dev.type_text("agent two")
            adb.assert_called_once_with("shell", "input", "text", "agent%stwo")

    def test_search_agent_row_still_listed(self):
        self.fails("agent_row_stays", "agent_search", "the agent row is still listed while searching")

    def test_search_field_is_found_by_its_id_never_by_its_hint(self):
        hint = "Поиск чатов\nПоиск комнат…"
        host = node("View", desc="Поиск чатов", rid=rid("chatlist.search-field"), y=50)
        field = node("EditText", desc=hint, y=50)
        # a field with the hint but no id around it is not the search field
        self.assertIs(ag.search_field([field, node("TextView", desc="Chats")]), None)
        self.assertIs(ag.search_field([host, field]), field)
        typed = node("EditText", text="scen", y=50)
        self.assertIs(ag.search_field([host, typed], "scen"), typed)
        self.assertIs(ag.search_field([host, typed], "other"), None)
        # the id on the EditText itself (merged node) also works
        merged = node("EditText", desc=hint, rid=rid("chatlist.search-field"), y=50)
        self.assertIs(ag.search_field([merged]), merged)
        # an EditText with the typed text outside the id node (the composer) is not the search field
        self.assertIs(ag.search_field([host, node("EditText", text="scen", y=500)], "scen"), None)

    def test_search_field_in_a_recorded_shape_dump_is_tapped_through_its_edittext(self):
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "testdata",
                               "chatlist-search-field-id-parent.xml"), encoding="utf-8") as f:
            ns = lib.parse_dump(f.read())
        field = ag.search_field(ns)
        self.assertIsNotNone(field)
        self.assertEqual(field["cls"], "EditText")
        self.assertEqual(field["rid"], "")
        taps = []
        dev = unittest.mock.Mock()
        dev.clear_field.side_effect = lambda n: taps.append(("clear_field", lib.center(n)))
        dev.type_text.side_effect = lambda t: taps.append(("type", t))
        dev.nodes.return_value = ns
        dev.wait_for.side_effect = lambda pred, secs=15, step=0.5: ns
        a = ag.Agent.__new__(ag.Agent)
        a.r = unittest.mock.Mock(dev=dev)
        node_ = ag.Agent.find(a, "room search field", ag.search_field)
        dev.clear_field(node_)
        dev.type_text("AI agent")
        self.assertEqual(taps, [("clear_field", (200, 112)), ("type", "AI agent")])

    def test_search_input_text_alone_is_not_an_agent_row(self):
        # the search field holds the agent's name while searching: it must not count as the row
        self.run_agent()
        self.assertTrue(dict(self.results())["agent_search"], self.reason("agent_search"))

    def test_reverse_and_stub_end_after_the_last_new_step_not_before(self):
        seen = []
        real = ag.Agent.s_search

        def spy(a):
            seen.append((set(self.dev.reverse), a.proc is not None))
            return real(a)
        with unittest.mock.patch.object(ag.Agent, "s_search", spy):
            self.run_agent()
        self.assertTrue(seen[0][1])
        self.assertEqual(len(seen[0][0]), 1)
        self.assertEqual(self.dev.reverse, set())


class Off(Base):
    env = {"STAND_AGENT": "0"}

    def test_no_rows_no_stub_no_reverse(self):
        names = self.run_agent()
        self.assertEqual(self.results(), [])
        self.assertFalse([n for n in names if n.startswith("agent_")])
        self.assertIsNone(self.r.agent)
        self.assertEqual(self.dev.reverse_ops, [])
        self.assertFalse(os.path.exists(os.path.join(self.out, "agent-stub.log")))

    def test_bad_value_is_refused(self):
        self.r.peer_env["STAND_AGENT"] = "maybe"
        with self.assertRaises(SystemExit):
            self.r.plan()


class Failures(Base):
    def test_reverse_removed_when_a_step_fails(self):
        self.dev.app.defect.add("wrong_model")
        seen = []
        real_open = self.r.s_open_enc  # only agent_return calls it: what is still set up by then?
        self.r.s_open_enc = lambda key="enc": (seen.append((set(self.dev.reverse), self.r.agent.proc)), real_open(key))[1]
        self.run_agent()
        port = self.r.agent.port
        self.assertEqual(seen, [(set(), None)], "the reverse and the stub must be gone right after the failed step")
        self.assertEqual(dict(self.results())["agent_reply"], False)
        self.assertEqual(self.dev.reverse_ops, [("add", "tcp:%d" % port), ("remove", "tcp:%d" % port)])
        self.assertEqual(self.dev.reverse, set())
        self.assertIsNone(self.r.agent.proc)
        # the later agent step is skipped, agent_return still brings the room chat back
        res = dict(self.results())
        self.assertEqual(self.reason("agent_chat_restart"), "skipped: needs agent_reply failed")
        self.assertTrue(res["agent_return"])

    def test_reverse_removed_when_the_run_is_killed(self):
        def killed():
            raise scenario.ScenarioKilled()
        self.dev.app.http = lambda *a, **k: killed()
        with self.assertRaises(scenario.ScenarioKilled):
            self.run_agent()
        self.assertEqual(self.dev.reverse, set())
        self.assertIsNone(self.r.agent.proc)

    def test_reverse_removed_when_the_kill_lands_between_two_steps(self):
        # SIGTERM outside any agent step body: only Runner.execute's final cleanup can still remove it
        real_step = self.r.step

        def step(name, fn):
            if name == "agent_restart":
                raise scenario.ScenarioKilled()
            return real_step(name, fn)
        self.r.step = step
        with self.assertRaises(scenario.ScenarioKilled):
            self.run_agent()
        self.assertEqual(self.dev.reverse_ops, [("add", "tcp:%d" % self.r.agent.port), ("remove", "tcp:%d" % self.r.agent.port)])
        self.assertEqual(self.dev.reverse, set())
        self.assertIsNone(self.r.agent.proc)

    def test_reverse_remove_failure_is_a_failed_step_not_silent(self):
        self.dev.reverse_remove_rc = 1
        self.run_agent()
        self.assertFalse(dict(self.results())["agent_search"])
        self.assertIn("adb reverse --remove", self.reason("agent_search"))

    def test_masked_key_missing_after_restart_names_the_reason(self):
        self.dev.app.defect.add("drop_key_on_restart")
        self.run_agent()
        res = dict(self.results())
        self.assertTrue(res["agent_setup"])
        self.assertFalse(res["agent_restart"])
        self.assertIn("the chat list asks for an API key again after restart", self.reason("agent_restart"))
        self.assertEqual(self.dev.reverse, set())

    def test_masked_key_missing_when_only_the_settings_lose_it(self):
        # the chat list does not ask for a key, but the settings page shows no masked key: the reason says so
        self.dev.app.defect.add("drop_key_on_restart")
        a = ag.Agent(self.r)
        a.port = 1
        self.dev.app.persist.update(base="http://127.0.0.1:1/v1", key=None)
        orig = ag.by_label

        def no_prompt(ns, rx):
            return None if re.escape("Add an API key") in rx else orig(ns, rx)
        with unittest.mock.patch.object(ag, "by_label", no_prompt):
            with self.assertRaises(ag.Fail) as c:
                a.s_restart()
        self.assertIn("masked key not shown after restart", str(c.exception))

    def test_reply_with_wrong_model_fails(self):
        self.dev.app.defect.add("wrong_model")
        self.run_agent()
        self.assertFalse(dict(self.results())["agent_reply"])
        self.assertIn("wrong model or wrong message hash", self.reason("agent_reply"))
        self.assertIn("STUB-REPLY stub-free-a", self.reason("agent_reply"))

    def test_reply_with_wrong_hash_fails(self):
        self.dev.app.defect.add("wrong_hash")
        self.run_agent()
        self.assertFalse(dict(self.results())["agent_reply"])
        self.assertIn("wrong model or wrong message hash", self.reason("agent_reply"))

    def test_no_reply_at_all_fails(self):
        self.dev.app.send = lambda: None
        self.run_agent()
        self.assertIn("no reply", self.reason("agent_reply"))

    def test_without_adb_reverse_the_app_cannot_reach_the_stub(self):
        # falsifies the fake network: the reverse is what makes the stub reachable
        with unittest.mock.patch.object(FakeDev, "adb_full", lambda s, *a: (0, "", "")):
            self.run_agent()
        self.assertFalse(dict(self.results())["agent_pick_model"])
        self.assertIn("no adb reverse", self.reason("agent_pick_model"))


if __name__ == "__main__":
    unittest.main()
