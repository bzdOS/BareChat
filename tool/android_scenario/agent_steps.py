# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_ANDROID_AGENT_STEPS
# purpose: The live agent-chat steps of the Android stand scenario (emulator), the same names and the same checks
#   as the Linux steps (tool/linux/wl_scenario.sh): agent_setup, agent_restart, agent_pick_model, agent_reply,
#   agent_chat_restart, agent_switch_mid_chat, agent_model_missing, agent_bad_key, agent_no_network, agent_two_chats,
#   agent_effort_restart, agent_search, agent_return. The stub runs with --gone-model stub-gone, a deny file and a
#   detail log (as on Linux); agent_no_network stops the stub PROCESS and starts it again on the same port (the device
#   network, nft and adb global state are not touched). The reverse and the stub end after agent_search. The app's own "Custom (OpenAI-compatible)" provider is pointed at a local stub
#   (tool/scenario/agent_stub.py) on the host. The app accepts plain http only on a loopback host, so the base is
#   http://127.0.0.1:<port>/v1 and `adb reverse tcp:<port> tcp:<port>` makes the emulator's 127.0.0.1:<port> reach
#   the host stub (10.0.2.2 is not loopback and is rejected by the app). The reverse is removed again after the
#   steps, on failure and when the run is killed.
#   Elements are found ONLY through what the app exposes to uiautomator: resource-id (the semantics ids of
#   schema/barechat.xml) or the l10n label (lib/l10n/intl_*.arb) where the app has no id. No OCR, no coordinates.
#   Key safety: the key is random per run, lives in a mode 600 file in a private temp dir OUTSIDE the run dir (the run
#   dir is archived), and is typed through `adb shell` STDIN (Device.adb_stdin): it is in no host argv, no log, no
#   table row. It is, like any typed text, in the device's own process list for the instant `input text` runs.
#   (The app's masked display, first 3 and last 4 characters, can be in a dump; for the stub key that is no secret.)
#   STAND_AGENT=0 turns the steps off: no rows, no stub, no adb reverse.
# input: a Runner (dev, peer_env, stamp, s_relaunch, s_open_enc).
# output: (ok, evidence_name, note) per step, plan entries for Runner.plan().
# sideEffects: starts a host process, adb reverse on the device, files in a private temp dir.
# END_ANDROID_AGENT_STEPS

import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time

import scenario_lib as lib

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario"))
import agent_core  # noqa: E402
import search_clear  # noqa: E402
import typing_core  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
STUB = os.path.join(HERE, "..", "scenario", "agent_stub.py")
ENV = "STAND_AGENT"
# every expectation (models, message prefixes, waits, stub log lines, chip title, masked key) and the step logic of
# the steps shared with Windows and Linux are in tool/scenario/agent_core.py; this module is the Android driver
D = agent_core.DATA
MODEL = D["picked"]
CUSTOM_RE = re.escape(D["custom_title"])
MASKED_RE = re.compile(re.escape(D["masked"]))
NAMES = agent_core.step_names()
GONE = D["gone"]

I = lib.SEMANTICS_IDS
ID_POPUP = I["chatlist"]["popup-room-options"]
ID_AGENT_TILE = I["app-settings"]["agent-settings-tile"]
ID_APP_SETTINGS_BTN = I["user-settings"]["app-settings"]
ID_PROVIDER_ROW = I["agent-settings"]["agent-provider-row"]
ID_BASE = I["agent-settings"]["agent-custom-base"]
ID_KEY_INPUT = I["agent-settings"]["agent-key-input"]
ID_KEY_SAVE = I["agent-settings"]["agent-key-save"]
ID_MASKED = I["agent-settings"]["agent-key-masked"]
ID_CHIP = I["agent-chat"]["agent-model-chip"]
ID_PROVIDER_SELECT = I["agent-chat"]["agent-provider-select"]
ID_OPTION = I["agent-chat"]["agent-model-option"]
ID_INPUT = I["agent-chat"]["agent-input"]
ID_SEND = I["agent-chat"]["agent-send"]
ID_CLEAR = I["agent-chat"]["agent-clear"]
ID_EFFORT = I["agent-chat"]["agent-effort-select"]
ID_PICKER = I["agent-chat"]["agent-model-picker"]
ID_EFFORT_HIGH = I["agent-chat"]["agent-effort-option-high"]
ID_EMPTY = I["agent-chat"]["agent-empty-chat"]
ID_REPLY = I["agent-chat"]["agent-reply"]
ID_ERROR = I["agent-chat"]["agent-error"]
ID_TYPING = I["agent-chat"]["agent-typing"]
# the agent row's ids come from the one file the three harnesses share (tool/scenario/agent_entry_steps.json)
with open(os.path.join(HERE, "..", "scenario", "agent_entry_steps.json"), encoding="utf-8") as _ef:
    _ENTRY = json.load(_ef)
ID_ENTRY = _ENTRY["new_chat"]
ID_ENTRY_CHAT = _ENTRY["conversation"]
# the search field's id and the search flows come from the one file the three harnesses share
with open(os.path.join(HERE, "..", "scenario", "search_steps.json"), encoding="utf-8") as _sf:
    _SEARCH = json.load(_sf)
ID_SEARCH_FIELD = _SEARCH["field_id"]


def search_flows():
    """The shared search flows this harness runs: [{name, needle_source, expected, step}], in the file's order."""
    return [{"name": f["name"], "needle_source": f["needle_source"], "expected": f["expected"],
             "step": f["platform_names"]["android"]} for f in _SEARCH["flows"] if "android" in f["platform_names"]]


ID_SEARCH_SUMMARY = I["chatlist"]["search-summary"]


Fail = agent_core.Fail  # a step failed with a stated reason (the reason goes to the table: never put the key in it)


def enabled(env):
    v = env.get(ENV, "")
    if v not in ("", "0", "1"):
        raise SystemExit("scenario: %s must be unset, 0 (off) or 1 (on), got %r" % (ENV, v))
    return v != "0"


sha8 = agent_core.sha8


def _alt(keys):
    return "|".join(re.escape(s) for s in lib.arb_strings(keys))   # = l10n_core.alt_regex(keys)


def _lines(n):
    return [x.strip() for x in (n["text"] + "\n" + n["desc"]).split("\n") if x.strip()]


def _first_sentence(s):
    return re.split(r"(?<=[.!?])\s", s.strip())[0]


def err_http_re(status):
    """agentErrorHttp (every locale) up to and including 'HTTP <status>)'."""
    return "|".join(re.escape(s.split("{status}")[0]) + "%s" % status + r"\)" for s in lib.arb_strings(["agentErrorHttp"]))


def err_key_re():
    return "|".join(re.escape(_first_sentence(s)) for s in lib.arb_strings(["agentErrorBadKey"]))


def err_net_re():
    return "|".join(re.escape(_first_sentence(s)) for s in lib.arb_strings(["agentErrorNetwork"]))


def chip_re(model):
    return r"^%s · %s$" % (CUSTOM_RE, re.escape(model))


def by_id(ns, ident, line_re=None):
    """First visible node whose resource-id is `ident`; with line_re one of its text lines must match."""
    for n in ns:
        if lib.visible(n) and n["rid"].split("/")[-1] == ident and (
                line_re is None or any(re.search(line_re, ln, re.I) for ln in _lines(n))):
            return n
    return None


def by_label(ns, rx):
    """First visible node with a text/description line matching the regex (case-insensitive)."""
    for n in ns:
        if lib.visible(n) and any(re.search(rx, ln, re.I) for ln in _lines(n)):
            return n
    return None


def agent_entry(ns):
    """The agent row of the chat list, by its semantics id: the single entry row (no conversation yet) or the
    first conversation row; the search field (an input) never carries these ids."""
    return by_id(ns, ID_ENTRY) or by_id(ns, ID_ENTRY_CHAT)


def search_field(ns, typed=None):
    """The chat list's search field, reached through its semantics id chatlist.search-field (never by its
    visible hint). The id sits on its own Semantics node (Flutter gives an identifier a node of its own, never
    merged into the TextField's), so on Android it is the resource-id of a View AROUND the field and the
    android.widget.EditText inside it has an empty resource-id: the field is the EditText within the id node's
    bounds (the id node itself when it is the EditText). With `typed` the field's own text must equal it."""
    for host in ns:
        if not (lib.visible(host) and host["rid"].split("/")[-1] == ID_SEARCH_FIELD):
            continue
        x1, y1, x2, y2 = host["bounds"]
        for n in ns:
            bx1, by1, bx2, by2 = n["bounds"]
            if (n is host or (bx1 >= x1 and by1 >= y1 and bx2 <= x2 and by2 <= y2)) and lib.visible(n) \
                    and n["cls"].endswith("EditText") and (typed is None or typed in _lines(n)):
                return n
    return None


def type_secret(dev, secret):
    """Type `secret` into the focused field through adb's shell stdin: never an argv word on the host."""
    if not re.fullmatch(r"[A-Za-z0-9_-]+", secret):
        raise Fail("the secret has characters the stdin shell path does not carry")
    rc = dev.adb_stdin("input text %s\n" % secret)
    if rc != 0:
        raise Fail("typing the key through adb shell stdin failed (rc=%s)" % rc)


class Agent:
    def __init__(self, runner):
        self.r = runner  # the device is read lazily: the plan is built before any device is used
        self.tmp, self.keyfile, self.key = None, None, None
        self.proc, self.port, self.reversed = None, None, False
        self.deny = None
        self.core = agent_core.Core(AndroidDriver(self))

    @property
    def d(self):
        return self.r.dev

    @property
    def log(self):
        return os.path.join(self.d.outdir, "agent-stub.log")

    @property
    def run_id(self):
        return self.r.stamp

    # --- host side: stub, key, adb reverse -----------------------------------------------------
    def start_stub(self):
        self.tmp = tempfile.mkdtemp(prefix="agent-stand-")  # mode 700, outside the archived run dir
        self.key = "stub-" + secrets.token_hex(12)
        self.keyfile = os.path.join(self.tmp, "agent-key.txt")
        fd = os.open(self.keyfile, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(self.key)
        open(self.log, "w").close()
        open(self.detail, "w").close()
        self.deny = os.path.join(self.tmp, "agent-deny")
        self.spawn_stub(0)
        rc, _o, err = self.d.adb_full("reverse", "tcp:%d" % self.port, "tcp:%d" % self.port)
        if rc != 0:
            raise Fail("adb reverse tcp:%d failed: %s" % (self.port, err.strip()[:80]))
        self.reversed = True

    def spawn_stub(self, port):
        """Start the stub process (the key file and the logs are kept); sets self.port from its PORT line."""
        out_path = os.path.join(self.tmp, "stub.out")
        open(out_path, "w").close()
        if os.path.exists(self.deny):
            os.remove(self.deny)
        self.port = None
        with open(out_path, "w") as out:
            self.proc = subprocess.Popen(
                [sys.executable, STUB, "--port", str(port), "--key-file", self.keyfile, "--log", self.log,
                 "--gone-model", GONE, "--deny-file", self.deny, "--detail-log", self.detail],
                stdout=out, stderr=subprocess.DEVNULL)
        for _ in range(100):
            m = re.search(r"^PORT (\d+)", open(out_path).read(), re.M)
            if m:
                self.port = int(m.group(1))
                break
            try:
                self.proc.wait(0.1)  # the stub exited: it will never print its port
                break
            except subprocess.TimeoutExpired:
                pass  # still running: look at its output again
        if not self.port:
            raise Fail("the agent stub did not start" if not port else "the agent stub did not restart on port %d" % port)

    def stop_stub(self):
        """Stop only the stub process; the adb reverse stays (the device then meets a closed port on the host)."""
        p, self.proc = self.proc, None
        if p is not None:
            p.terminate()
            try:
                p.wait(5)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()

    def cleanup(self):
        """Remove the reverse, stop the stub, delete the key file. Idempotent. Returns the problems found."""
        problems = []
        if self.reversed:
            self.reversed = False
            try:
                rc, _o, err = self.d.adb_full("reverse", "--remove", "tcp:%d" % self.port)
                if rc != 0:
                    problems.append("adb reverse --remove tcp:%d failed: %s" % (self.port, err.strip()[:80]))
            except Exception as e:
                problems.append("adb reverse --remove raised %s" % type(e).__name__)
        if self.proc is not None:
            p, self.proc = self.proc, None
            p.terminate()
            try:
                p.wait(5)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
        if self.tmp:
            shutil.rmtree(self.tmp, ignore_errors=True)
            self.tmp = None
        return problems

    @property
    def detail(self):
        return os.path.join(self.d.outdir, "agent-stub.detail")

    def log_count(self, rx, path=None):
        try:
            lines = open(path or self.log, encoding="utf-8").read().splitlines()
        except OSError:
            return 0
        return sum(1 for ln in lines if re.search(rx, ln))

    def wait_log(self, rx, n, secs=20):
        for _ in range(secs):
            if self.log_count(rx) >= n:
                return True
            time.sleep(1)
        return False

    def log_has(self, line):
        try:
            return line in open(self.log, encoding="utf-8").read().splitlines()
        except OSError:
            return False

    # --- screen helpers ------------------------------------------------------------------------
    @staticmethod
    def _top_print(ns):
        """Cheap position fingerprint: label and top y of the first 3 labelled visible nodes."""
        out = []
        for n in ns or []:
            if not lib.visible(n):
                continue
            ls = _lines(n)
            if ls:
                out.append((ls[0], n["bounds"][1]))
                if len(out) == 3:
                    break
        return tuple(out)

    def find(self, what, finder, secs=15, scroll=0):
        d = self.d
        prints, moved = [], 0
        for i in range(scroll + 1):
            ns = d.wait_for(lambda n: finder(n) is not None, secs if i == 0 else 3)
            node = finder(ns)
            if node is not None:
                return node
            cur = self._top_print(ns)
            if i > 0 and prints and cur != prints[-1]:
                moved += 1
            prints.append(cur)
            if i < scroll:
                d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
                time.sleep(0.8)
        blind = " (no readable screen: uiautomator dump failed)" if getattr(d, "dump_failures", None) else ""
        note = ""
        if scroll:
            if moved == 0:
                note = " after %d swipes; content did not move" % scroll
            elif prints[-1] == prints[0]:
                note = " after %d swipes; content moved %d of %d swipes, returned to the start" % (scroll, moved, scroll)
            else:
                note = " after %d swipes; content moved %d of %d swipes" % (scroll, moved, scroll)
        raise Fail("%s not shown%s%s" % (what, note, blind))

    def tap(self, what, finder, secs=15, scroll=0):
        node = self.find(what, finder, secs, scroll)
        self.d.tap_node(node)
        time.sleep(0.7)
        return node

    def hide_keyboard(self):
        return lib.hide_keyboard(self.d)

    def fresh(self, step):
        ok, _n, note = self.r.s_relaunch()
        if not ok:
            raise Fail("the app did not come back to the chat list after the restart%s" % (": " + note if note else ""))

    def open_settings(self):
        """Chat list -> More menu -> Settings -> App Settings -> AI agents / API key page (provider rows shown)."""
        settings = r"^(?:%s)$" % _alt(["settings"])
        self.tap("chat list menu (popup-room-options)", lambda n: by_id(n, ID_POPUP))
        self.tap("Settings menu item", lambda n: by_label(n, settings))
        # below the profile block on a phone-sized screen: scroll to it like a user would
        self.tap("App Settings button (user-settings.app-settings)", lambda n: by_id(n, ID_APP_SETTINGS_BTN), scroll=6)
        self.tap("AI agents tile (agent-settings-tile)", lambda n: by_id(n, ID_AGENT_TILE), scroll=4)
        self.find("agent settings page (provider rows)", lambda n: by_id(n, ID_PROVIDER_ROW, CUSTOM_RE), scroll=4)

    def open_custom_row(self):
        # by the row's id: after a saved key the default-provider dropdown shows the same title
        self.tap("Custom provider row", lambda n: by_id(n, ID_PROVIDER_ROW, CUSTOM_RE), scroll=4)
        self.find("Custom row base and key fields",
                  lambda n: by_id(n, ID_BASE) if by_id(n, ID_KEY_INPUT) else None)

    def open_chat(self):
        # by the row's id, never by its title: the "add an API key" row has the same title and opens the key page
        self.tap("agent entry in the chat list", agent_entry, scroll=4)
        self.find("agent chat (model chip)", lambda n: by_id(n, ID_CHIP), 20)

    def type_in(self, what, locate, text):
        """Clear the field, type `text` and read the field back (tool/scenario/typing_core.py): text `adb input text`
        cannot type, or typed text that is not in the field afterwards, is a Fail naming it, never a silent no-op."""
        try:
            typing_core.type_and_verify(self.d, locate, text, "the " + what)
        except typing_core.TypingFail as e:
            raise Fail(str(e)) from None

    def send(self, msg):
        self.type_in("agent input", lambda n: by_id(n, ID_INPUT), msg)
        self.tap("agent send button", lambda n: by_id(n, ID_SEND))

    def choose_model(self, model):
        """Chip -> picker (listing `model`, as the provider returned it) -> the model's option."""
        self.tap("model chip", lambda n: by_id(n, ID_CHIP))
        opt = lambda n: by_id(n, ID_OPTION, r"^%s$" % re.escape(model))  # noqa: E731
        try:
            self.find("model picker", lambda n: by_id(n, ID_PICKER) and opt(n), 20)
        except Fail:
            raise Fail("model picker did not list %s" % model)
        self.tap("model option %s" % model, opt)

    def expect_error(self, rx, what):
        """After a send that must end in a visible error: the error text within 30 s, and the spinner gone."""
        ns = self.d.wait_for(lambda n: by_id(n, ID_ERROR, rx) is not None, 30)
        if by_id(ns, ID_ERROR, rx) is None:
            spin = " (the 'agent is working' spinner is still shown: endless wait)" if by_id(ns, ID_TYPING) else ""
            raise Fail("no visible error about %s within 30 s%s" % (what, spin))
        if by_id(ns, ID_TYPING):
            raise Fail("the error about %s is shown but the 'agent is working' spinner is still there: the composer stays busy" % what)

    def chip_text(self, ns=None):
        n = by_id(ns if ns is not None else self.d.nodes(), ID_CHIP)
        return "" if n is None else " ".join(_lines(n))

    # --- the steps -----------------------------------------------------------------------------
    def s_setup(self):
        self.start_stub()
        base = "http://127.0.0.1:%d/v1" % self.port
        self.fresh("agent_setup")
        self.open_settings()
        self.open_custom_row()
        d = self.d
        self.type_in("custom base field", lambda n: by_id(n, ID_BASE), base)
        d.adb("shell", "input", "keyevent", "KEYCODE_ENTER")  # the field persists on submit
        time.sleep(1)
        d.clear_field(self.find("key field", lambda n: by_id(n, ID_KEY_INPUT)))
        type_secret(d, self.key)
        self.hide_keyboard()
        self.tap("Save key button", lambda n: by_id(n, ID_KEY_SAVE, r"^(?:%s)$" % _alt(["agentKeySave"])))
        self.find("masked key after Save key", lambda n: by_id(n, ID_MASKED, MASKED_RE.pattern), 15)
        return "Custom provider, base http://127.0.0.1:<port>/v1 (adb reverse), key saved (value not logged); masked key shown"

    def s_restart(self):
        self.fresh("agent_restart")
        self.find("agent entry in the chat list after restart",
                  lambda n: by_label(n, r"^(?:%s)\b" % _alt(["agentName"])), 20)
        if by_label(self.d.nodes(), _alt(["agentListEntryPrompt"])):
            raise Fail("the chat list asks for an API key again after restart: the saved key or the Custom choice was lost")
        self.open_settings()
        try:
            self.find("masked key after restart", lambda n: by_id(n, ID_MASKED, MASKED_RE.pattern), 15)
        except Fail:
            raise Fail("masked key not shown after restart: the key was not saved")
        self.open_custom_row()
        base = self.find("custom base field after restart", lambda n: by_id(n, ID_BASE))
        want = "http://127.0.0.1:%d/v1" % self.port
        if want not in base["text"] + base["desc"]:
            raise Fail("custom base not kept after restart (field shows: %s)" % (base["text"][:60] or "nothing"))
        return "after an app restart the masked key and the base http://127.0.0.1:<port>/v1 are still in the settings, and the chat list does not ask for a key"

    def s_pick_model(self):
        self.fresh("agent_pick_model")
        self.open_chat()
        custom_chip = r"^%s · " % CUSTOM_RE
        if not re.search(custom_chip, self.chip_text()):
            self.tap("model chip", lambda n: by_id(n, ID_CHIP))
            self.find("model picker", lambda n: by_label(n, _alt(["agentModelPickTitle"])), 20)
            self.tap("provider menu", lambda n: by_id(n, ID_PROVIDER_SELECT))
            self.tap("Custom provider option",
                     lambda n: by_label(n, r"^%s( \((?:%s)\))?$" % (CUSTOM_RE, _alt(["agentProviderNoKey"]))))
            self.find("chip on Custom", lambda n: by_id(n, ID_CHIP, custom_chip), 15)
        self.tap("model chip", lambda n: by_id(n, ID_CHIP))
        self.find("model picker listing %s" % MODEL, lambda n: by_id(n, ID_OPTION, r"^%s$" % re.escape(MODEL)), 20)
        self.tap("model option %s" % MODEL, lambda n: by_id(n, ID_OPTION, r"^%s$" % re.escape(MODEL)))
        self.find("chip showing %s after the pick" % MODEL,
                  lambda n: by_id(n, ID_CHIP, r"^%s · %s$" % (CUSTOM_RE, re.escape(MODEL))), 20)
        if not self.log_has("GET /v1/models model=- status=200"):
            raise Fail("the stub never answered a model list request with 200 (the app did not load the list through the key)")
        return "model list loaded from the stub (GET /v1/models 200), %s picked, chip shows Custom (OpenAI-compatible) · %s" % (MODEL, MODEL)

    # the steps every platform runs the same way live in agent_core.Core (driven by AndroidDriver below)
    def s_reply(self): return self.core.reply()
    def s_chat_restart(self): return self.core.chat_restart()
    def s_switch_mid_chat(self): return self.core.switch_mid_chat()
    def s_model_missing(self): return self.core.model_missing()
    def s_bad_key(self): return self.core.bad_key()
    def s_no_network(self): return self.core.no_network()
    def s_two_chats(self): return self.core.two_chats()
    def s_effort_restart(self): return self.core.effort_restart()

    def s_search(self):
        # DESIGNED BEHAVIOUR (chat_list.dart _chatListItems): the agent row is a plain-list row, any search text hides it.
        # Typing the agent's visible name leaves no agent row (the search summary names the query: the filter is applied);
        # with the search cleared the row is back and opens.
        self.fresh("agent_search")
        entry = self.find("the agent entry in the chat list", agent_entry, 20)
        # the query is the agent's own name ("agent-two-<id>"), shared with Windows (typing_core.agent_query), never
        # the localized label: `adb input text` types ASCII only (a Cyrillic "ИИ-агент: ..." typed nothing, 09.12)
        aname = typing_core.agent_query(_lines(entry), r"^(?:%s)\b" % _alt(["agentName"]),
                                    agent_core.agent_name_rx(self.run_id))
        if aname is None:
            raise Fail("the agent entry has no visible agent name line: %s" % " | ".join(_lines(entry))[:80])
        d = self.d
        self.type_in("room search field", search_field, aname)
        self.hide_keyboard()
        try:
            self.find("search summary for '%s'" % aname,
                      lambda n: by_id(n, ID_SEARCH_SUMMARY, r"(match|соответству).*%s" % re.escape(aname)), 20)
        except Fail:
            raise Fail("the search summary for '%s' is not shown: the search was not applied" % aname)
        if agent_entry(d.nodes()) is not None:
            raise Fail("the agent row is still listed while searching for '%s' (the app hides it by design)" % aname)

        def clear_keys():                  # the platform's primitive: tap the field, delete its text by keyevent
            d.clear_field(self.find("room search field holding the query", lambda n: search_field(n, aname)))
            self.hide_keyboard()

        def field_text():                  # semantics read: the query if the search field still holds it
            return aname if search_field(d.nodes(), aname) is not None else ""
        try:
            search_clear.clear_search("the room search field", clear_keys, field_text)
        except typing_core.TypingFail as exc:
            raise Fail(str(exc))
        try:
            self.find("agent row after the search is cleared", agent_entry, 20)
        except Fail:
            raise Fail("the agent row is not back in the chat list after the search is cleared")
        self.open_chat()
        problems = self.cleanup()
        if problems:
            raise Fail("; ".join(problems))
        return ("search for '%s' hides the agent row by design (summary shows the query); with the search cleared "
                "the row is back and opens the agent chat; adb reverse removed" % aname)

    def s_return(self):
        ok, _n, note = self.r.s_relaunch()
        if ok:
            ok, _n, note = self.r.s_open_enc("enc")
        if not ok:
            raise Fail("the room chat is not open again after the agent steps%s" % (": " + note if note else ""))
        return "room chat open again after the agent steps (the outage steps start from it)"

    # --- one step as the Runner runs it ---------------------------------------------------------
    def run(self, name, body):
        try:
            note, ok = body(), True
        except Fail as e:
            note, ok = str(e), False
        except Exception as e:
            note, ok = "exception: %s" % str(e)[:80], False
        except BaseException:
            self.cleanup()  # SIGTERM/kill: the reverse and the stub must not stay
            raise
        if not ok:
            problems = self.cleanup()
            if problems:
                note += "; " + "; ".join(problems)
        ev, _ns = self.d.evidence(name)
        return ok, ev, note


class AndroidDriver(agent_core.Driver):
    """The Android primitives of agent_core.Core: find/tap by resource-id on the uiautomator dump, the stub on the host."""

    def __init__(self, a):
        self.a = a

    def run_id(self): return self.a.run_id
    def fresh(self, tag): self.a.fresh(tag)
    def open_chat(self, frame): self.a.open_chat()
    def send(self, msg): self.a.send(msg)
    def choose_model(self, tag, model): self.a.choose_model(model)

    def wait_chip(self, frame, model, why, secs):
        self.a.find(why, lambda n: by_id(n, ID_CHIP, chip_re(model)), secs)

    @staticmethod
    def _reply(model, msg):
        want = agent_core.reply_text(model, msg)
        return lambda n: by_id(n, ID_REPLY, re.escape(want)) is not None

    def wait_reply(self, frame, model, msg, why, secs, mismatch=False):
        """The reply 'STUB-REPLY <model> <sha8 of msg>' within secs; a reply of another model or message is named."""
        want = agent_core.reply_text(model, msg)
        ns = self.a.d.wait_for(self._reply(model, msg), secs)
        if self._reply(model, msg)(ns):
            return
        got = [m.group(0) for n in ns for ln in _lines(n) for m in [re.search(r"STUB-REPLY \S+ \S+", ln)] if m]
        if got and mismatch:
            raise Fail("reply %r does not match %r: wrong model or wrong message hash" % (got[0], want))
        raise Fail("no reply %r %s" % (want, why))

    def reply_visible(self, model, msg):
        return self._reply(model, msg)(self.a.d.nodes())

    def expect_error(self, frame, kind, what):
        rx = {"http404": lambda: err_http_re(404), "key": err_key_re, "net": err_net_re}[kind]()
        self.a.expect_error(rx, what)

    def clear_chat(self): self.a.tap("Clear conversation button", lambda n: by_id(n, ID_CLEAR))
    def wait_empty(self, why, secs): self.a.find(why, lambda n: by_id(n, ID_EMPTY), secs)

    def wait_chip_and_reply(self, frame, model, msg, why, secs):
        rep = self._reply(model, msg)
        self.a.find("chip showing %s and its reply after reopening" % model,
                    lambda n: (by_id(n, ID_CHIP, chip_re(model)) and rep(n)) or None, secs)

    def log_count(self, rx): return self.a.log_count(rx)
    def wait_log(self, rx, n, secs): return self.a.wait_log(rx, n, secs)
    def detail_count(self, rx): return self.a.log_count(rx, self.a.detail)
    def log_has(self, line): return self.a.log_has(line)

    def deny(self, on):
        if on:
            open(self.a.deny, "w").close()
        else:
            os.remove(self.a.deny)

    def halt_stub(self): self.a.stop_stub()
    def restart_stub(self): self.a.spawn_stub(self.a.port)
    def port(self): return self.a.port

    def tap_chip(self, what): self.a.tap(what, lambda n: by_id(n, ID_CHIP))

    @staticmethod
    def _effort(value):
        key = {"auto": "agentEffortAuto", "high": "agentEffortHigh"}[value]
        return lambda n: by_id(n, ID_EFFORT, r"^(?:%s)$" % _alt([key]))

    def wait_picker_effort(self, frame, value, why, secs):
        sel = self._effort(value)
        self.a.find(why, lambda n: (by_id(n, ID_PICKER) and sel(n)) or None, secs)

    def tap_effort_menu(self): self.a.tap("effort menu", self._effort("auto"))
    def wait_effort_high(self, frame, why, secs): self.a.find(why, lambda n: by_id(n, ID_EFFORT_HIGH), secs)
    def tap_effort_high(self): self.a.tap("High effort entry", lambda n: by_id(n, ID_EFFORT_HIGH))

    def close_picker(self, model, what):
        self.a.tap(what, lambda n: by_id(n, ID_OPTION, r"^%s$" % re.escape(model)))


def plan_entries(runner):
    """Plan entries (name, fn, needs, dirty) for Runner.plan(); [] when STAND_AGENT=0."""
    if not enabled(runner.peer_env):
        runner.agent = None
        return []
    a = runner.agent = Agent(runner)
    bodies = [("agent_setup", a.s_setup), ("agent_restart", a.s_restart), ("agent_pick_model", a.s_pick_model),
              ("agent_reply", a.s_reply), ("agent_chat_restart", a.s_chat_restart),
              ("agent_switch_mid_chat", a.s_switch_mid_chat), ("agent_model_missing", a.s_model_missing),
              ("agent_bad_key", a.s_bad_key), ("agent_no_network", a.s_no_network), ("agent_two_chats", a.s_two_chats),
              ("agent_effort_restart", a.s_effort_restart), ("agent_search", a.s_search)]
    out, prev = [], "login"
    for name, body in bodies:
        out.append(dict(name=name, fn=lambda n=name, b=body: a.run(n, b), needs=[prev], dirty=True))
        prev = name
    out.append(dict(name="agent_return", fn=lambda: a.run("agent_return", a.s_return), needs=["login"]))
    return out


def cleanup(runner):
    """Final safety net (Runner.execute's finally): reverse removed, stub stopped, key file gone."""
    a = getattr(runner, "agent", None)
    return a.cleanup() if a is not None else []
