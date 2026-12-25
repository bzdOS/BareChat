# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_AGENT_CORE
# purpose: The agent-chat steps of the Android, Windows and Linux stand harnesses, written once. DATA holds every
#   expectation (stub models, message prefixes, waits, stub log lines, chip title, masked key); Core holds the step
#   logic of the steps that are the same on every platform (agent_reply, agent_chat_restart, agent_switch_mid_chat,
#   agent_model_missing, agent_bad_key, agent_no_network, agent_two_chats, agent_effort_restart), written against a
#   small driver. The step list and order stay in agent_steps.json, the agent row ids in agent_entry_steps.json.
# input: a Driver (below): the platform's find/tap/type/read primitives; the run id.
# output: Core.<step>() returns the note of the step, raises Fail with the reason.
# sideEffects: none of its own; the driver acts on the app and the stub.
# CLI: `python3 agent_core.py dump <key>` prints DATA[key] (a string as it is, anything else as JSON; the key
#   `shell` prints every scalar of DATA as NAME='value' lines for `eval` in bash). Linux wl_scenario.sh reads its
#   expectations this way; it keeps its own find/tap primitives.
# This module contains no UI selector (no find, tap or text needle).
# END_AGENT_CORE

import hashlib
import json
import os
import re
import shlex
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

with open(os.path.join(HERE, "agent_steps.json"), encoding="utf-8") as _f:
    STEPS = json.load(_f)
with open(os.path.join(HERE, "agent_entry_steps.json"), encoding="utf-8") as _f:
    ENTRY = json.load(_f)

DATA = {
    "picked": "stub-free-b",     # the model the chat is set to in agent_pick_model
    "switched": "stub-free-a",   # agent_switch_mid_chat: the model the chat is switched to
    "gone": "stub-gone",         # listed by the stub, chat answers 404
    "custom_title": "Custom (OpenAI-compatible)",
    "masked": "stu" + "•" * 6,   # AgentStore.mask: first 3 + 6 bullets + last 4; the stub key starts "stub-"
    "pfx_ping": "agent-ping", "pfx_switch": "agent-switch", "pfx_gone": "agent-gone", "pfx_gone2": "agent-gone2",
    "pfx_badkey": "agent-badkey", "pfx_key_ok": "agent-key-ok", "pfx_net": "agent-net", "pfx_net_ok": "agent-net-ok",
    "pfx_two": "agent-two", "pfx_effort": "agent-effort", "pfx_kill": "agent-kill",
    "reply_wait": 60,            # seconds a reply may take
    "error_wait": 30,            # seconds a failed request may take to show its error text
    "chip_wait": 20,             # seconds a chip / picker / list may take
    "log_wait_short": 5, "log_wait_long": 20,
    "log_models_ok": "GET /v1/models model=- status=200",
    "log_chat": "POST /v1/chat/completions model={model} status={status}",
    "log_detail_high": "model={model} effort=high status=200",
}


class Fail(Exception):
    """A step failed with a stated reason (the reason goes to the table: never put the key in it)."""


def agent_name_rx(run_id):
    """The regex of the names this scenario gives its agents, '<DATA pfx_*>-<run id>' (Core._msg): the one rule
    typing_core.agent_query takes an entry's name by, whatever shape the platform's entry name has."""
    pfx = sorted((v for k, v in DATA.items() if k.startswith("pfx_")), key=len, reverse=True)
    return r"(?:%s)-%s" % ("|".join(re.escape(p) for p in pfx), re.escape(str(run_id)))


def sha8(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:8]


def reply_text(model, msg):
    """The reply the stub gives to `msg` on `model` (tool/scenario/agent_stub.py)."""
    return "STUB-REPLY %s %s" % (model, sha8(msg))


def chat_log(model, status):
    """The stub log line (regex, from the line start) of a chat request."""
    return "^" + DATA["log_chat"].format(model=model, status=status)


def chat_log_line(model, status):
    return DATA["log_chat"].format(model=model, status=status)


def detail_high(model):
    return "^" + DATA["log_detail_high"].format(model=model)


def step_names():
    """The agent steps every platform without a free-model leg runs, in the shared order."""
    return [s["name"] for s in STEPS["steps"] if not s.get("template")]


class Driver:
    """What a platform gives the core. Every method raises Fail (or any exception) when its wait ends unmet.
    `frame` is the evidence name of the wait (Windows keeps one frame per wait; others ignore it)."""

    def run_id(self): raise NotImplementedError
    def fresh(self, tag): raise NotImplementedError                      # relaunch, chat list shown
    def open_chat(self, frame): raise NotImplementedError                # tap the agent row, chip shown
    def send(self, msg): raise NotImplementedError                       # type msg into the agent input, press send
    def choose_model(self, tag, model): raise NotImplementedError        # chip -> picker listing model -> its option
    def wait_chip(self, frame, model, why, secs): raise NotImplementedError   # the chip shows the Custom provider and model
    def wait_reply(self, frame, model, msg, why, secs, mismatch=False): raise NotImplementedError   # STUB-REPLY <model> <sha8 msg> shown; mismatch: name a reply of another model/message
    def reply_visible(self, model, msg): raise NotImplementedError       # bool, current screen
    def expect_error(self, frame, kind, what): raise NotImplementedError   # kind: http404 | key | net; error text, no spinner
    def clear_chat(self): raise NotImplementedError
    def wait_empty(self, why, secs): raise NotImplementedError
    def wait_chip_and_reply(self, frame, model, msg, why, secs): raise NotImplementedError
    def log_count(self, rx): raise NotImplementedError
    def log_counts(self, rxs): return [self.log_count(rx) for rx in rxs]   # a platform that reads its log once overrides it
    def wait_log(self, rx, n, secs): raise NotImplementedError
    def detail_count(self, rx): raise NotImplementedError
    def log_has(self, line): raise NotImplementedError
    def deny(self, on): raise NotImplementedError
    def halt_stub(self): raise NotImplementedError
    def restart_stub(self): raise NotImplementedError
    def port(self): raise NotImplementedError
    # the picker's effort control
    def tap_chip(self, what): raise NotImplementedError
    def wait_picker_effort(self, frame, value, why, secs): raise NotImplementedError   # value: auto | high
    def tap_effort_menu(self): raise NotImplementedError
    def wait_effort_high(self, frame, why, secs): raise NotImplementedError
    def tap_effort_high(self): raise NotImplementedError
    def close_picker(self, model, what): raise NotImplementedError


class Core:
    def __init__(self, drv):
        self.d = drv
        self.msg = None          # the agent_reply message, kept for the later steps

    def _msg(self, key):
        return "%s-%s" % (DATA["pfx_" + key], self.d.run_id())

    def reply(self):
        d, m = self.d, DATA["picked"]
        self.msg = self._msg("ping")
        d.send(self.msg)
        d.wait_reply("agent-reply", m, self.msg, "in the chat (wrong model, wrong message or no reply)", DATA["reply_wait"],
                     mismatch=True)
        if not d.log_has(chat_log_line(m, 200)):
            raise Fail("the stub log has no accepted request for model %s" % m)
        return "reply %s shown; the stub log has the request for %s with status 200" % (reply_text(m, self.msg), m)

    def chat_restart(self):
        d, m, w = self.d, DATA["picked"], DATA["chip_wait"]
        d.fresh("3")
        d.open_chat("agent-chat-restart-open")
        try:
            d.wait_chip("agent-chat-restart-chip", m, "chip does not show %s after restart" % m, w)
        except Fail:
            raise Fail("chip does not show %s after restart: the per-chat model was not kept" % m)
        self._history(m, w)
        # The process ends the moment the answer is on the screen: what was
        # shown was on disk before it was shown.
        msg = self._msg("kill")
        d.send(msg)
        d.wait_reply("agent-chat-restart-killed-reply", m, msg, "", DATA["reply_wait"])
        d.fresh("4")
        d.open_chat("agent-chat-restart-after-kill")
        try:
            d.wait_reply("agent-chat-restart-after-kill-history", m, msg, "", w)
        except Fail:
            raise Fail("the answer shown right before the app was killed is gone")
        return ("after restart the chat chip still shows %s and the previous reply is shown; a reply shown just before "
                "the app was killed is there too" % m)

    def _history(self, m, w):
        try:
            self.d.wait_reply("agent-chat-restart-history", m, self.msg, "", w)
        except Fail:
            raise Fail("the previous reply is not shown after restart (the agent history is persisted by the app)")

    def switch_mid_chat(self):
        d, a, b, w = self.d, DATA["switched"], DATA["picked"], DATA["chip_wait"]
        d.choose_model("switch", a)
        d.wait_chip("agent-switch-chip", a, "chip does not show %s after the switch in the model menu" % a, w)
        msg = self._msg("switch")
        d.send(msg)
        d.wait_reply("agent-switch-reply", a, msg, "after the switch (the old model was still used, or no reply)",
                     DATA["reply_wait"])
        if not d.reply_visible(b, self.msg):
            raise Fail("the earlier %s reply is gone from the chat after the switch" % b)
        if not d.wait_log(chat_log(a, 200), 1, DATA["log_wait_short"]):
            raise Fail("the stub log has no accepted request for model %s" % a)
        return ("model switched %s -> %s in the chat's menu: the next reply is %s, the earlier %s reply is still in the "
                "history" % (b, a, reply_text(a, msg), b))

    def model_missing(self):
        d, a, g, w = self.d, DATA["switched"], DATA["gone"], DATA["chip_wait"]
        d.choose_model("gone", g)
        d.wait_chip("agent-gone-chip", g, "chip does not show %s after the pick" % g, w)
        d.send(self._msg("gone"))
        d.expect_error("agent-gone-error", "http404", "a model the provider answers 404 for (HTTP 404)")
        if not d.wait_log(chat_log(g, 404), 1, DATA["log_wait_short"]):
            raise Fail("the stub log has no 404 for model %s: the app did not send the picked model" % g)
        d.send(self._msg("gone2"))
        if not d.wait_log(chat_log(g, 404), 2, DATA["log_wait_long"]):
            raise Fail("the composer did not take a second message after the error (the stub saw only one request)")
        d.choose_model("back", a)
        d.wait_chip("agent-gone-back", a, "chip does not show %s after going back from %s" % (a, g), w)
        return ("model %s (listed, chat 404): a visible HTTP 404 error text within 30 s, no spinner, a second message "
                "was sent; back on %s" % (g, a))

    def bad_key(self):
        d, a = self.d, DATA["switched"]
        d.deny(True)
        d.send(self._msg("badkey"))
        d.expect_error("agent-badkey-error", "key", "the API key (the stub answers 401)")
        if not d.wait_log(chat_log(a, 401), 1, DATA["log_wait_short"]):
            raise Fail("the stub log has no 401 for the message: the app did not send it")
        d.deny(False)
        msg = self._msg("key_ok")
        d.send(msg)
        d.wait_reply("agent-badkey-ok", a, msg, "after the stub accepts the key again (the chat is stuck after the error)",
                     DATA["reply_wait"])
        return ("stub rejecting the key (401): a visible 'API key was rejected' text, no spinner; "
                "after the stub is restored the next reply %s arrived" % reply_text(a, msg))

    def no_network(self):
        d, a = self.d, DATA["switched"]
        port = d.port()
        d.halt_stub()
        d.send(self._msg("net"))
        d.expect_error("agent-net-error", "net", "the network (nothing listens on port %d)" % port)
        d.restart_stub()
        msg = self._msg("net_ok")
        d.send(msg)
        d.wait_reply("agent-net-ok", a, msg, "after the stub is back on the same port (the chat is stuck after the "
                     "network error)", DATA["reply_wait"])
        return ("stub stopped: a visible network error text, no spinner; stub restarted on port <same>, "
                "the next reply %s arrived" % reply_text(a, msg))

    def two_chats(self):
        d, a, b, w = self.d, DATA["switched"], DATA["picked"], DATA["chip_wait"]
        na, nb = d.log_counts([chat_log(a, 200), chat_log(b, 200)])
        d.clear_chat()
        try:
            d.wait_empty("empty new conversation", w)
        except Fail:
            raise Fail("the new conversation is not empty after Clear conversation")
        try:
            d.wait_chip("agent-two-chip", a, "chip showing %s" % a, w)
        except Fail:
            raise Fail("the new conversation lost the provider/model chip (%s expected until changed)" % a)
        d.choose_model("two", b)
        try:
            d.wait_chip("agent-two-pick", b, "chip showing %s" % b, w)
        except Fail:
            raise Fail("chip does not show %s in the new conversation" % b)
        msg = self._msg("two")
        d.send(msg)
        d.wait_reply("agent-two-reply", b, msg, "in the new conversation", DATA["reply_wait"])
        now_b, now_a = d.log_counts([chat_log(b, 200), chat_log(a, 200)])   # one log read, both judged on it
        if now_b <= nb:
            raise Fail("the stub saw no new request for %s from the new conversation" % b)
        if now_a != na:
            raise Fail("the new conversation still sent %s requests after its model was set to %s" % (a, b))
        d.fresh("two")
        d.open_chat("agent-two-reopen")
        try:
            d.wait_chip_and_reply("agent-two-kept", b, msg, "", w)
        except Fail:
            raise Fail("after reopening the chat the chip is not %s with its reply: "
                       "the new conversation's own model/history was not kept" % b)
        return ("Clear conversation started a new agent conversation (emptied, new session id, no blank row left behind): "
                "it got %s, the stub log has the earlier conversation's requests on %s (unchanged, %d) "
                "and the new one's on %s; kept after reopening" % (b, a, na, b))

    def effort_restart(self):
        d, b, w = self.d, DATA["picked"], DATA["chip_wait"]
        d.tap_chip("model chip")
        try:
            d.wait_picker_effort("agent-effort-picker", "auto", "model picker with the effort control", w)
        except Fail:
            raise Fail("the model picker offers no Reasoning effort control showing Default")
        d.tap_effort_menu()
        try:
            d.wait_effort_high("agent-effort-menu", "High effort entry", 10)
        except Fail:
            raise Fail("effort menu has no High entry")
        d.tap_effort_high()
        d.close_picker(b, "closing the picker (model option %s)" % b)
        d.fresh("effort")
        d.open_chat("agent-effort-reopen")
        d.tap_chip("model chip after restart")
        try:
            d.wait_picker_effort("agent-effort-kept", "high", "picker showing effort High", w)
        except Fail:
            raise Fail("after restart the picker does not show effort High: the effort was not kept")
        d.close_picker(b, "closing the picker after restart (model option %s)" % b)
        nh = d.detail_count(detail_high(b))
        msg = self._msg("effort")
        d.send(msg)
        d.wait_reply("agent-effort-reply", b, msg, "after the restart", DATA["reply_wait"])
        if d.detail_count(detail_high(b)) <= nh:
            raise Fail("the request after restart did not carry reasoning_effort=high (stub detail log)")
        return ("Reasoning effort High set in the Custom provider's picker is kept over an app restart, and the next "
                "request carries reasoning_effort=high")


def shell_vars():
    """NAME='value' lines of every scalar of DATA (name upper-cased, prefix AG_), for `eval` in bash."""
    out = []
    for k, v in DATA.items():
        out.append("AG_%s=%s" % (k.upper(), shlex.quote(str(v))))
    return "\n".join(out)


def main(argv):
    if len(argv) == 3 and argv[1] == "dump":
        key = argv[2]
        if key == "shell":
            print(shell_vars())
            return 0
        if key not in DATA:
            sys.stderr.write("agent_core: no key %r (have: shell, %s)\n" % (key, ", ".join(DATA)))
            return 2
        v = DATA[key]
        print(v if isinstance(v, str) else json.dumps(v))
        return 0
    sys.stderr.write("usage: agent_core.py dump <key|shell>\n")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
