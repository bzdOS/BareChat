# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_AGENT_CORE
# purpose: Proves the shared agent core (agent_core.py): its step logic over a fake driver (order, notes, failure
#   texts), and that the Android, Windows and Linux harnesses read the same expectations from it (constants, and the
#   needles/log lines/prefixes/waits the Linux agent block really passes to its helpers).
# input: agent_core.py, agent_steps.py (Android), stand_agent.py (Windows), wl_scenario.sh (Linux).
# output: pytest result.
# sideEffects: runs bash on the wl_scenario.sh agent block with every UI helper stubbed.
# END_TEST_AGENT_CORE

import os
import re
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(TOOL, "android_scenario"))
sys.path.insert(0, os.path.join(TOOL, "windows"))

import agent_core as ac  # noqa: E402
from agent_core import DATA, Fail  # noqa: E402

CORE_PY = os.path.join(HERE, "agent_core.py")
WL = os.path.join(TOOL, "linux", "wl_scenario.sh")


# ---- the step logic over a fake driver -----------------------------------------------------------------------
class Fake(ac.Driver):
    """Records every call; `broken` names the calls that raise Fail; `logs` is what the stub log holds."""

    def __init__(self, broken=(), log_has=True):
        self.calls, self.broken, self.has = [], set(broken), log_has
        self.counts = {}

    def _c(self, name, *a):
        self.calls.append((name,) + a)
        if name in self.broken:
            raise Fail("fake " + name)

    def run_id(self): return "R1"
    def fresh(self, tag): self._c("fresh", tag)
    def open_chat(self, frame): self._c("open_chat", frame)
    def send(self, msg): self._c("send", msg)
    def choose_model(self, tag, model): self._c("choose_model", tag, model)
    def wait_chip(self, frame, model, why, secs): self._c("wait_chip", model, secs)
    def wait_reply(self, frame, model, msg, why, secs, mismatch=False): self._c("wait_reply", model, msg, secs)
    def reply_visible(self, model, msg):
        self.calls.append(("reply_visible", model, msg))
        return "reply_visible" not in self.broken
    def expect_error(self, frame, kind, what): self._c("expect_error", kind)
    def clear_chat(self): self._c("clear_chat")
    def wait_empty(self, why, secs): self._c("wait_empty")
    def wait_chip_and_reply(self, frame, model, msg, why, secs): self._c("wait_chip_and_reply", model, msg)
    def log_count(self, rx):
        self.calls.append(("log_count", rx))
        grows = DATA["picked"] in rx and "no_new_request" not in self.broken
        self.counts[rx] = self.counts.get(rx, 3) + (1 if grows else 0)
        return self.counts[rx]
    def wait_log(self, rx, n, secs):
        self.calls.append(("wait_log", rx, n, secs))
        return "wait_log" not in self.broken
    def detail_count(self, rx):
        self.calls.append(("detail_count", rx))
        return 1 + (1 if len([c for c in self.calls if c[0] == "detail_count"]) > 1 and "no_effort" not in self.broken else 0)
    def log_has(self, line):
        self.calls.append(("log_has", line))
        return self.has
    def deny(self, on): self._c("deny", on)
    def halt_stub(self): self._c("halt_stub")
    def restart_stub(self): self._c("restart_stub")
    def port(self): return 4711
    def tap_chip(self, what): self._c("tap_chip", what)
    def wait_picker_effort(self, frame, value, why, secs): self._c("wait_picker_effort", value)
    def tap_effort_menu(self): self._c("tap_effort_menu")
    def wait_effort_high(self, frame, why, secs): self._c("wait_effort_high")
    def tap_effort_high(self): self._c("tap_effort_high")
    def close_picker(self, model, what): self._c("close_picker", model)


def names(d):
    return [c[0] for c in d.calls]


def test_reply_sends_the_ping_waits_for_the_reply_of_the_picked_model_and_checks_the_log():
    d = Fake()
    core = ac.Core(d)
    note = core.reply()
    msg = "%s-R1" % DATA["pfx_ping"]
    assert d.calls[0] == ("send", msg)
    assert d.calls[1] == ("wait_reply", DATA["picked"], msg, DATA["reply_wait"])
    assert d.calls[2] == ("log_has", "POST /v1/chat/completions model=%s status=200" % DATA["picked"])
    assert ac.reply_text(DATA["picked"], msg) in note


def test_reply_fails_when_the_log_has_no_accepted_request():
    with pytest.raises(Fail, match="no accepted request for model stub-free-b"):
        ac.Core(Fake(log_has=False)).reply()


def test_chat_restart_failure_texts_name_the_lost_state():
    core = ac.Core(Fake())
    core.reply()
    core.d.calls.clear()
    assert "still shows" in core.chat_restart()
    assert names(core.d)[:2] == ["fresh", "open_chat"]
    c2 = ac.Core(Fake())
    c2.reply()
    c2.d.broken.add("wait_chip")
    with pytest.raises(Fail, match="per-chat model was not kept"):
        c2.chat_restart()
    c3 = ac.Core(Fake())
    c3.reply()
    c3.d.broken.add("wait_reply")
    with pytest.raises(Fail, match="previous reply is not shown after restart"):
        c3.chat_restart()


def test_switch_mid_chat_order_and_history_check():
    d = Fake()
    core = ac.Core(d)
    core.reply()
    d.calls.clear()
    note = core.switch_mid_chat()
    assert names(d) == ["choose_model", "wait_chip", "send", "wait_reply", "reply_visible", "wait_log"]
    assert d.calls[0] == ("choose_model", "switch", DATA["switched"])
    assert "-> %s" % DATA["switched"] in note
    d.broken.add("reply_visible")
    with pytest.raises(Fail, match="earlier stub-free-b reply is gone"):
        core.switch_mid_chat()


def test_model_missing_sends_twice_and_goes_back():
    d = Fake()
    ac.Core(d).model_missing()
    assert names(d) == ["choose_model", "wait_chip", "send", "expect_error", "wait_log", "send", "wait_log",
                        "choose_model", "wait_chip"]
    assert ("expect_error", "http404") in d.calls
    assert d.calls[4][1:] == ("^POST /v1/chat/completions model=stub-gone status=404", 1, DATA["log_wait_short"])
    assert d.calls[6][1:] == ("^POST /v1/chat/completions model=stub-gone status=404", 2, DATA["log_wait_long"])
    assert d.calls[7] == ("choose_model", "back", DATA["switched"])


def test_bad_key_restores_the_key_before_the_next_message():
    d = Fake()
    ac.Core(d).bad_key()
    assert names(d) == ["deny", "send", "expect_error", "wait_log", "deny", "send", "wait_reply"]
    assert d.calls[0] == ("deny", True) and d.calls[4] == ("deny", False)
    assert ("expect_error", "key") in d.calls


def test_no_network_halts_then_restarts_on_the_same_port():
    d = Fake()
    note = ac.Core(d).no_network()
    assert names(d) == ["halt_stub", "send", "expect_error", "restart_stub", "send", "wait_reply"]
    assert ("expect_error", "net") in d.calls
    assert "<same>" in note


def test_two_chats_checks_that_only_the_new_model_got_requests():
    d = Fake(broken=["no_new_request"])
    with pytest.raises(Fail, match="saw no new request for stub-free-b"):
        ac.Core(d).two_chats()
    d = Fake()
    core = ac.Core(d)
    core.reply()
    d.calls.clear()
    core.two_chats()
    assert "clear_chat" in names(d) and "wait_chip_and_reply" in names(d)
    d2 = Fake(broken=["wait_empty"])
    with pytest.raises(Fail, match="not empty after Clear conversation"):
        ac.Core(d2).two_chats()


def test_effort_restart_needs_a_request_carrying_effort_high():
    d = Fake()
    note = ac.Core(d).effort_restart()
    assert "reasoning_effort=high" in note
    assert ("wait_picker_effort", "auto") in d.calls and ("wait_picker_effort", "high") in d.calls
    d2 = Fake(broken=["no_effort"])
    with pytest.raises(Fail, match="did not carry reasoning_effort=high"):
        ac.Core(d2).effort_restart()


def test_messages_come_from_the_prefix_table_with_the_run_id():
    d = Fake()
    core = ac.Core(d)
    for key in ("ping", "switch", "gone", "gone2", "badkey", "key_ok", "net", "net_ok", "two", "effort"):
        assert core._msg(key) == DATA["pfx_" + key] + "-R1"


# ---- the three platforms read the same data -----------------------------------------------------------------
def dump(key):
    r = subprocess.run([sys.executable, CORE_PY, "dump", key], capture_output=True, text=True)
    return r


def test_cli_dumps_strings_plain_numbers_as_json_and_rejects_unknown_keys():
    assert dump("picked").stdout.strip() == DATA["picked"]
    assert dump("reply_wait").stdout.strip() == "60"
    r = dump("no_such_key")
    assert r.returncode == 2 and "no key" in r.stderr


def test_cli_shell_dump_evals_to_the_same_values():
    r = dump("shell")
    out = subprocess.run(["bash", "-c", 'eval "$1"; for k in PICKED GONE MASKED REPLY_WAIT LOG_CHAT; do eval "printf \'%s\\n\' \\"\\$AG_$k\\""; done',
                          "x", r.stdout], capture_output=True, text=True).stdout.split("\n")
    assert out[:5] == [DATA["picked"], DATA["gone"], DATA["masked"], "60", DATA["log_chat"]]


def test_android_constants_are_the_core_data():
    import agent_steps as a
    assert (a.MODEL, a.GONE, a.NAMES) == (DATA["picked"], DATA["gone"], ac.step_names())
    assert re.search(a.CUSTOM_RE, DATA["custom_title"]) and re.search(a.MASKED_RE, DATA["masked"])
    assert a.Fail is ac.Fail and a.sha8 is ac.sha8


def test_windows_constants_are_the_core_data():
    import stand_agent as w
    assert (w.PICKED, w.SWITCHED, w.GONE, w.MASKED) == (DATA["picked"], DATA["switched"], DATA["gone"], DATA["masked"])
    assert (w.ERROR_WAIT, w.REPLY_WAIT) == (DATA["error_wait"], DATA["reply_wait"])
    assert w.STEP_NAMES == ac.step_names() or list(w.STEP_NAMES) == ac.step_names()


LINUX_RECORD = r'''
SCN="$1"; SRC="${2:-$1}"
blk="$(mktemp)"
grep -m1 '^agent_on=1;' "$SRC" >"$blk"
sed -n '/^if \[ "\$agent_on" = 1 \]; then$/,/^# ---- 8 server/p' "$SRC" >>"$blk"
rec="$(mktemp)"; out="$(mktemp -d)"; run=R1; here="$(dirname "$SCN")"
eval "$(grep -E '^ag_(chat_log|detail_high)\(\)' "$SCN")"
agent_wait_log() { printf 'LOG [%s] [%s] [%s]\n' "$1" "$2" "$3" >>"$rec"; return 0; }
agent_log_count() { printf 'LOG [%s]\n' "$1" >>"$rec"; echo 0; }
command_not_found_handle() { printf 'CMD' >>"$rec"; printf ' [%s]' "$@" >>"$rec"; echo >>"$rec"; return 0; }
say() { :; }
sleep() { :; }
fail() { :; }
step() { :; }
shot() { :; }
. "$blk"
cat "$rec"
rm -rf "$blk" "$rec" "$out"
'''


def linux_record(src=None):
    """The Linux agent block's helper calls; `src` is another copy of wl_scenario.sh to take the block from."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("WL_")}
    r = subprocess.run(["bash", "-c", LINUX_RECORD, "x", WL] + ([src] if src else []), capture_output=True, text=True, env=env, timeout=120)
    assert r.returncode == 0, r.stderr
    return r.stdout


def check_linux_out(out):
    for model in (DATA["picked"], DATA["switched"]):
        assert "STUB-REPLY %s " % model in out
    for pfx in ("ping", "switch", "gone", "gone2", "badkey", "key_ok", "net", "net_ok", "two", "effort"):
        assert "[%s-R1]" % DATA["pfx_" + pfx] in out, pfx
    for model, status in ((DATA["gone"], 404), (DATA["switched"], 401), (DATA["switched"], 200)):
        assert "LOG [%s]" % ac.chat_log(model, status) in out, (model, status)
    assert "[%s] [1] [%s]" % (ac.chat_log(DATA["gone"], 404), DATA["log_wait_short"]) in out
    assert "[%s] [2] [%s]" % (ac.chat_log(DATA["gone"], 404), DATA["log_wait_long"]) in out
    assert "CMD [wait_text] [agent-reply] [agent_reply] [STUB-REPLY %s %s] [%s]" % (
        DATA["picked"], ac.sha8("%s-R1" % DATA["pfx_ping"]), DATA["reply_wait"]) in out
    assert "[pick] [%s]" % DATA["picked"] in out and "[%s] [%s]" % (DATA["chip_wait"], "") not in out


def test_linux_agent_block_has_no_hardcoded_expectation_left():
    src = open(WL, encoding="utf-8").read()
    start = src.index('if [ "$agent_on" = 1 ]; then')
    block = src[start:src.index("# ---- 8 server")]
    code = "\n".join(l for l in block.splitlines() if not l.lstrip().startswith("#"))
    for lit in (DATA["picked"], DATA["switched"], DATA["gone"], "POST /v1/chat/completions"):
        assert lit not in code, lit
    # message texts: no literal "agent-<word>-$run" (frame names like agent-badkey-error are not messages)
    assert not re.search(r'agent-[a-z0-9-]*-\$run', code)


def test_linux_agent_block_passes_the_core_expectations_to_its_helpers():
    check_linux_out(linux_record())


# ---- falsification: each detector must go red on the defect it is for -------------------------------------------
def mutated_wl(tmp_path, old, new, count=1):
    src = open(WL, encoding="utf-8").read()
    assert src.count(old) >= 1, old
    p = tmp_path / "wl_mutated.sh"
    p.write_text(src.replace(old, new, count), encoding="utf-8")
    return str(p)


def test_falsify_linux_reply_needle_with_a_hardcoded_model_is_detected(tmp_path):
    m = mutated_wl(tmp_path, '"STUB-REPLY ${AG_PICKED} $asha" "$AG_REPLY_WAIT"', '"STUB-REPLY stub-free-c $asha" "$AG_REPLY_WAIT"')
    with pytest.raises(AssertionError):
        check_linux_out(linux_record(m))


def test_falsify_linux_message_prefix_drift_is_detected(tmp_path):
    m = mutated_wl(tmp_path, 'amsg3="${AG_PFX_KEY_OK}-$run"', 'amsg3="agent-key-ok2-$run"')
    with pytest.raises(AssertionError):
        check_linux_out(linux_record(m))


def test_falsify_linux_wait_drift_is_detected(tmp_path):
    m = mutated_wl(tmp_path, '"$AG_LOG_WAIT_LONG"', '25')
    with pytest.raises(AssertionError):
        check_linux_out(linux_record(m))


def test_falsify_linux_log_line_status_drift_is_detected(tmp_path):
    m = mutated_wl(tmp_path, 'ag_chat_log "$AG_GONE" 404)" 1', 'ag_chat_log "$AG_GONE" 500)" 1')
    with pytest.raises(AssertionError):
        check_linux_out(linux_record(m))


def test_falsify_a_literal_in_the_linux_block_is_detected_by_the_no_hardcode_check(tmp_path, monkeypatch):
    m = mutated_wl(tmp_path, '"${AG_PFX_PING}-$run"', '"agent-ping-$run"')
    monkeypatch.setattr(sys.modules[__name__], "WL", m)
    with pytest.raises(AssertionError):
        test_linux_agent_block_has_no_hardcoded_expectation_left()


def test_falsify_core_step_order_is_detected_by_the_fake_driver(monkeypatch):
    class Swapped(ac.Core):
        def bad_key(self):          # the key restored before the failing message: the step must not look like bad_key
            self.d.deny(False)
            return ac.Core.bad_key(self)
    d = Fake()
    Swapped(d).bad_key()
    with pytest.raises(AssertionError):
        assert names(d) == ["deny", "send", "expect_error", "wait_log", "deny", "send", "wait_reply"]


def test_falsify_core_constant_drift_is_seen_by_the_android_and_windows_equality(monkeypatch):
    monkeypatch.setitem(DATA, "picked", "stub-free-z")
    with pytest.raises(AssertionError):
        test_android_constants_are_the_core_data()
    with pytest.raises(AssertionError):
        test_windows_constants_are_the_core_data()
