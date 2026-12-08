# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_ANDROID_AGENT_STEPS
# purpose: The live agent-chat steps of the Android stand scenario (emulator), the same names and the same checks
#   as the Linux steps (tool/linux/wl_scenario.sh): agent_setup, agent_restart, agent_pick_model, agent_reply,
#   agent_chat_restart, agent_return. The app's own "Custom (OpenAI-compatible)" provider is pointed at a local stub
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
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time

import scenario_lib as lib

HERE = os.path.dirname(os.path.abspath(__file__))
STUB = os.path.join(HERE, "..", "scenario", "agent_stub.py")
ENV = "STAND_AGENT"
MODEL = "stub-free-b"
CUSTOM_RE = r"Custom \(OpenAI-compatible\)"
MASKED_RE = re.compile("stu•{6}")  # AgentStore.mask: first 3 + 6 bullets + last 4; the stub key starts "stub-"
NAMES = ["agent_setup", "agent_restart", "agent_pick_model", "agent_reply", "agent_chat_restart", "agent_return"]

I = lib.SEMANTICS_IDS
ID_POPUP = I["chatlist"]["popup-room-options"]
ID_AGENT_TILE = I["app-settings"]["agent-settings-tile"]
ID_BASE = I["agent-settings"]["agent-custom-base"]
ID_KEY_INPUT = I["agent-settings"]["agent-key-input"]
ID_KEY_SAVE = I["agent-settings"]["agent-key-save"]
ID_MASKED = I["agent-settings"]["agent-key-masked"]
ID_CHIP = I["agent-chat"]["agent-model-chip"]
ID_PROVIDER_SELECT = I["agent-chat"]["agent-provider-select"]
ID_OPTION = I["agent-chat"]["agent-model-option"]
ID_INPUT = I["agent-chat"]["agent-input"]
ID_SEND = I["agent-chat"]["agent-send"]


class Fail(Exception):
    """A step failed with a stated reason (the reason goes to the table: never put the key in it)."""


def enabled(env):
    v = env.get(ENV, "")
    if v not in ("", "0", "1"):
        raise SystemExit("scenario: %s must be unset, 0 (off) or 1 (on), got %r" % (ENV, v))
    return v != "0"


def sha8(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:8]


def _alt(keys):
    return "|".join(re.escape(s) for s in lib.arb_strings(keys))


def _lines(n):
    return [x.strip() for x in (n["text"] + "\n" + n["desc"]).split("\n") if x.strip()]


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
        self.reply = ""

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
        out_path = os.path.join(self.tmp, "stub.out")
        with open(out_path, "w") as out:
            self.proc = subprocess.Popen(
                [sys.executable, STUB, "--port", "0", "--key-file", self.keyfile, "--log", self.log],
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
            raise Fail("the agent stub did not start")
        rc, _o, err = self.d.adb_full("reverse", "tcp:%d" % self.port, "tcp:%d" % self.port)
        if rc != 0:
            raise Fail("adb reverse tcp:%d failed: %s" % (self.port, err.strip()[:80]))
        self.reversed = True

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

    def log_has(self, line):
        try:
            return line in open(self.log, encoding="utf-8").read().splitlines()
        except OSError:
            return False

    # --- screen helpers ------------------------------------------------------------------------
    def find(self, what, finder, secs=15, scroll=0):
        d = self.d
        for i in range(scroll + 1):
            ns = d.wait_for(lambda n: finder(n) is not None, secs if i == 0 else 3)
            node = finder(ns)
            if node is not None:
                return node
            if i < scroll:
                d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
                time.sleep(0.8)
        blind = " (no readable screen: uiautomator dump failed)" if getattr(d, "dump_failures", None) else ""
        raise Fail("%s not shown%s" % (what, blind))

    def tap(self, what, finder, secs=15, scroll=0):
        node = self.find(what, finder, secs, scroll)
        self.d.tap_node(node)
        time.sleep(0.7)
        return node

    def hide_keyboard(self):
        if self.d.keyboard_shown():
            self.d.adb("shell", "input", "keyevent", "111")
            time.sleep(1)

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
        self.tap("App Settings button", lambda n: by_label(n, r"^(?:%s)" % _alt(["appSettingsTitle"])), scroll=6)
        self.tap("AI agents tile (agent-settings-tile)", lambda n: by_id(n, ID_AGENT_TILE), scroll=4)
        self.find("agent settings page (provider rows)", lambda n: by_label(n, CUSTOM_RE), scroll=4)

    def open_custom_row(self):
        self.tap("Custom provider row", lambda n: by_label(n, CUSTOM_RE), scroll=4)
        self.find("Custom row base and key fields",
                  lambda n: by_id(n, ID_BASE) if by_id(n, ID_KEY_INPUT) else None)

    def open_chat(self):
        entry = r"^(?:%s)\b" % _alt(["agentName"])
        self.tap("agent entry in the chat list", lambda n: by_label(n, entry), scroll=4)
        self.find("agent chat (model chip)", lambda n: by_id(n, ID_CHIP), 20)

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
        d.clear_field(self.find("custom base field", lambda n: by_id(n, ID_BASE)))
        d.type_text(base)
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

    def s_reply(self):
        d = self.d
        msg = "agent-ping-%s" % self.run_id
        self.reply = "STUB-REPLY %s %s" % (MODEL, sha8(msg))
        d.clear_field(self.find("agent input", lambda n: by_id(n, ID_INPUT)))
        d.type_text(msg)
        self.tap("agent send button", lambda n: by_id(n, ID_SEND))
        ns = d.wait_for(lambda n: by_label(n, re.escape(self.reply)) is not None, 60)
        if by_label(ns, re.escape(self.reply)) is None:
            got = [m.group(0) for n in ns for ln in _lines(n)
                   for m in [re.search(r"STUB-REPLY \S+ \S+", ln)] if m]
            if got:
                raise Fail("reply %r does not match %r: wrong model or wrong message hash" % (got[0], self.reply))
            raise Fail("no reply %r in the chat (no reply at all)" % self.reply)
        if not self.log_has("POST /v1/chat/completions model=%s status=200" % MODEL):
            raise Fail("the stub log has no accepted request for model %s" % MODEL)
        return "reply %s shown; the stub log has the request for %s with status 200" % (self.reply, MODEL)

    def s_chat_restart(self):
        self.fresh("agent_chat_restart")
        self.open_chat()
        try:
            self.find("chip showing %s after restart" % MODEL,
                      lambda n: by_id(n, ID_CHIP, r"^%s · %s$" % (CUSTOM_RE, re.escape(MODEL))), 20)
        except Fail:
            raise Fail("chip does not show %s after restart: the per-chat model was not kept" % MODEL)
        try:
            self.find("previous reply after restart", lambda n: by_label(n, re.escape(self.reply)), 20)
        except Fail:
            raise Fail("the previous reply is not shown after restart (the agent history is persisted by the app)")
        problems = self.cleanup()
        if problems:
            raise Fail("; ".join(problems))
        return "after restart the chat chip still shows %s and the previous reply is shown; adb reverse removed" % MODEL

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


def plan_entries(runner):
    """Plan entries (name, fn, needs, dirty) for Runner.plan(); [] when STAND_AGENT=0."""
    if not enabled(runner.peer_env):
        runner.agent = None
        return []
    a = runner.agent = Agent(runner)
    bodies = [("agent_setup", a.s_setup), ("agent_restart", a.s_restart), ("agent_pick_model", a.s_pick_model),
              ("agent_reply", a.s_reply), ("agent_chat_restart", a.s_chat_restart)]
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
