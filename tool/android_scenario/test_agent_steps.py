# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_AGENT_STEPS
# purpose: Offline tests of the Android agent steps (agent_steps.py) with a fake adb/uiautomator device and a fake app
#   that makes REAL HTTP calls to the REAL tool/scenario/agent_stub.py started by the steps: the six rows in order,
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
import urllib.request
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import agent_steps as ag  # noqa: E402
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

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
        self.persist = {"key": None, "base": "", "model": None, "history": [], "provider_active": False}
        self.defect = set()
        self.http_errors = []
        self.field_text = {}
        self.row_open = False
        self.settings_scrolled = False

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
        with urllib.request.urlopen(req, timeout=10) as r:
            return json.loads(r.read())

    def restart(self):
        self.screen, self.row_open = "list", False
        if "drop_key_on_restart" in self.defect:
            self.persist["key"] = None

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
            ns.append(node("Button", desc="AI agent" + ("" if p["key"] else "\nAdd an API key to chat with the agent"), y=200))
        elif s == "menu":
            ns = [node("Button", desc="Join room", y=0), node("Button", desc="Settings", y=100)]
        elif s == "settings":
            # a phone-sized screen: the profile block fills it, App Settings is reached only by scrolling
            if "app_settings_below_fold" in self.defect and not self.settings_scrolled:
                ns = [node("TextView", desc="Your public profile", y=100), node("Button", desc="Other settings", y=800)]
            else:
                ns = [node("Button", desc="App Settings", y=100)]
        elif s == "appset":
            ns = [node("Button", desc="AI agents / API key", rid=rid("app-settings.agent-settings-tile"), y=100)]
        elif s == "agentset":
            masked = ("stu••••••" + p["key"][-4:]) if p["key"] else "No key saved"
            ns = [node("Button", text="Anthropic", y=0), node("Button", text=CUSTOM, y=100),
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
            ns += [node("TextView", text=h, y=100 + 60 * i) for i, h in enumerate(p["history"])]
        elif s == "picker":
            ns = [node("TextView", text="Choose model", y=0)]
            ns += [node("Button", text=m, rid=rid("agent-chat.agent-model-option"), y=100 + 60 * i)
                   for i, m in enumerate(self.models)]
        return ns

    def tap(self, n):
        s, label = self.screen, n["desc"] + n["text"]
        if s == "list":
            if n["rid"].endswith("popup-room-options"):
                self.screen = "menu"
            elif label.startswith("AI agent"):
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
            if n["text"] == CUSTOM:
                self.row_open = True
            elif n["rid"].endswith("agent-key-save"):
                self.persist["key"] = self.field_text.pop("key")
                self.field_text.pop("focus", None)
        elif s == "chat":
            if n["rid"].endswith("agent-model-chip"):
                self.models = [m["id"] for m in self.http("GET", "/models")["data"]]
                self.screen = "picker"
            elif n["rid"].endswith("agent-send"):
                self.send()
        elif s == "picker" and n["rid"].endswith("agent-model-option"):
            self.persist["model"] = n["text"]
            self.screen = "chat"
        self.field_text["focus"] = n["rid"].rsplit("/", 1)[-1]

    def send(self):
        p, msg = self.persist, self.field_text.pop("msg", "")
        if "wrong_hash" in self.defect:
            msg += "x"
        model = p["model"] if "wrong_model" not in self.defect else "stub-free-a"
        try:
            r = self.http("POST", "/chat/completions",
                          {"model": model, "messages": [{"role": "user", "content": msg}]})
            p["history"].append(r["choices"][0]["message"]["content"])
        except Exception as e:
            self.http_errors.append(repr(e))

    def type_into_focus(self, text):
        f = self.field_text.get("focus", "")
        if f.endswith("agent-custom-base"):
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
            self.app.type_into_focus(a[3].replace("%s", " "))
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
    def test_six_rows_in_order_between_restart_block_and_net_block(self):
        names = self.run_agent()
        self.assertEqual(self.results(), [(n, True) for n in ag.NAMES],
                         [(n, self.reason(n)) for n in ag.NAMES if n in dict(self.results())])
        self.assertLess(names.index("preview_after_restart"), names.index("agent_setup"))
        self.assertEqual(names[names.index("agent_setup"):names.index("agent_setup") + 6], ag.NAMES)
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
        self.assertFalse(dict(self.results())["agent_chat_restart"])
        self.assertIn("adb reverse --remove", self.reason("agent_chat_restart"))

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
