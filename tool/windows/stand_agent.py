# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_STAND_AGENT_MODULE
# MODULE: stand_agent.py
# purpose: The live agent-chat steps of the Windows stand scenario, the mirror of the Linux steps of
#   tool/linux/wl_scenario.sh (7b): agent_setup, agent_restart, agent_pick_model, agent_reply,
#   agent_chat_restart, agent_switch_mid_chat, agent_model_missing, agent_bad_key, agent_no_network,
#   agent_two_chats, agent_effort_restart, agent_search, agent_return. The app in the guest talks to the Custom (OpenAI-compatible)
#   provider whose base is a stub on 127.0.0.1 INSIDE the guest (the app accepts plain http only on a
#   loopback host). No Python is known to exist in the guest, so the stub is tool/windows/agent_stub.ps1
#   (HttpListener, the contract of tool/scenario/agent_stub.py), started detached through WMI by the
#   guest's PowerShell path (Scenario.ps) and stopped by pid. Like the Linux run the stub always has its optional
#   behaviours on: the model stub-gone (listed, chat is 404), a deny file (while it exists every request is
#   401), a detail log (model, reasoning_effort, status of each chat request); agent_no_network stops the
#   stub process and starts it again on the SAME port (key and logs kept), no guest firewall or network change.
# intent: Elements are found ONLY through UIA names (the l10n labels, EN and RU, the same needles as
#   Linux); a frame is evidence only; no coordinates, no OCR, no retry that hides an app defect. The
#   key is random per run, kept owner-only on the host (out/agent-key.txt, mode 600) and in the guest
#   (icacls: SYSTEM only), typed into the app through `guest_input.py type --stdin` (the path that
#   carries passwords); it is in no argv of ours, no log, no row of steps.tsv, no frame name, no
#   failure text (every StepFail text is scrubbed of it). The app's masked display (first 3 and last 4
#   characters) is in the UIA tree, so the failure texts never list node names.
# input: STAND_AGENT=0 turns the steps off (no rows, no stub); on by default
# output: StepFail on a miss, nothing otherwise
# sideEffects: starts and stops a stub process in the guest; writes agent-key.txt and agent-stub.log
#   under the run directory; drives the app
# usedBy: [stand_scenario.py]
# END_STAND_AGENT_MODULE
"""Agent-chat steps of the Windows scenario; see the module header."""
import hashlib
import json
import os
import re
import secrets
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

sys.path.insert(0, os.path.join(HERE, "..", "scenario"))
import agent_core  # noqa: E402
import search_clear  # noqa: E402
import typing_core  # noqa: E402

# every expectation (models, message prefixes, waits, stub log lines, masked key) and the step logic of the steps
# shared with Android and Linux are in tool/scenario/agent_core.py; this module is the Windows driver
D = agent_core.DATA
STEP_NAMES = tuple(agent_core.step_names())
STUB_PS1 = os.path.join(HERE, "agent_stub.ps1")
PICKED = D["picked"]
SWITCHED = D["switched"]      # agent_switch_mid_chat: the model the chat is switched to
GONE = D["gone"]              # listed by the stub, chat answers 404
MODELS = (SWITCHED, PICKED)
ERROR_WAIT = D["error_wait"]  # seconds a failed request may take to show its error text
WAIT = 45        # seconds a screen may take to show what a step waits for
POLL = 2         # seconds between frames while it does
REVEAL_SCROLLS = 6   # wheel scrolls down a step makes to bring an element below the fold into the tree
REVEAL_NOTCHES = 5   # wheel notches per scroll (the "scroll" verb of the input tool; positive = down)
REPLY_WAIT = D["reply_wait"]

# Needles: regexes over the lower-case accessible name (the l10n labels, en and ru;
# lib/barechat/agent/ui/*.dart). The same strings as tool/linux/wl_scenario.sh.
AGENT_ENTRY = r"^(ai agent|ии-агент)\b"                       # agentName
APP_SETTINGS_ID = "user-settings.app-settings"                # semantics id (schema/barechat.xml)
# semantics ids of the agent UI (schema/barechat.xml, tool/scenario/generated/ids_g.py): the elements below are
# found by id, never by their visible text; a regex next to an id only compares the found node's own text
ID_CHIP = "agent-chat.agent-model-chip"
ID_PICKER = "agent-chat.agent-model-picker"
ID_EFFORT_SELECT = "agent-chat.agent-effort-select"
ID_EFFORT_HIGH = "agent-chat.agent-effort-option-high"
ID_EMPTY = "agent-chat.agent-empty-chat"
ID_REPLY = "agent-chat.agent-reply"
ID_ERROR = "agent-chat.agent-error"
ID_TYPING = "agent-chat.agent-typing"
# the agent row's ids come from the one file the three harnesses share (never the row's title: the add-a-key row has it too)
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
             "step": f["platform_names"]["windows"]} for f in _SEARCH["flows"] if "windows" in f["platform_names"]]


ID_SEARCH_SUMMARY = "chatlist.search-summary"
AGENT_TILE = r"^(ai agents / api key|ии-агенты / api-ключ)"    # agentSettingsTitle
CUSTOM_ROW = r"^custom \(openai-compatible\)"                  # AgentProvider.custom title
BASE_FIELD = r"^(base url|базовый url)"                        # agentCustomBaseLabel
KEY_FIELD = r"^(api key|api-ключ)\b"                           # agentKeyLabel
KEY_SAVE = r"^(save key|сохранить ключ)"                       # agentKeySave
MASKED = D["masked"]
CHIP_ANY = r"^.+ · .+"                                    # agent-model-chip "<provider> · <model>"
CHIP_CUSTOM = r"^custom \(openai-compatible\) · "
MODEL_DIALOG = r"(choose model|выбор модели)"                  # agentModelPickTitle
AGENT_INPUT = r"^(message the agent|сообщение агенту)"         # agentMessageHint
AGENT_SEND = r"^(send|отправить)$"                             # send
KEY_PROMPT = r"add an api key to chat|добавьте api-ключ"       # agentListEntryPrompt
NO_KEY = r"( \((no key|нет ключа)\))?"


def _arb(*keys, **kw):
    """The needle of arb keys, en and ru, from lib/l10n/intl_{en,ru}.arb through the one helper
    the Linux scenario uses (tool/linux/l10n_needle.py): never a typed label; a key the arb files
    lack stops the import with its name."""
    sys.path.insert(0, os.path.join(HERE, "..", "linux"))
    try:
        import l10n_needle
    finally:
        sys.path.pop(0)
    return l10n_needle.needle(list(keys), **kw)


ERR_HTTP_404 = _arb("agentErrorHttp", suffix=r"404\)")             # "...error (HTTP 404)..."
ERR_KEY = _arb("agentErrorBadKey", first_sentence=True)             # 401 from the stub
ERR_NET = _arb("agentErrorNetwork", first_sentence=True)            # nothing listens
WORKING = _arb("agentWorking")                                      # the spinner's text
CLEAR_CHAT = _arb("agentClearChat", start=True)
EMPTY_CHAT = _arb("agentEmptyChat")
EFFORT_SELECT = _arb("agentEffortAuto", start=True, end="eol")      # shows its value, Default
EFFORT_HIGH = _arb("agentEffortHigh", start=True, end="eol")


def enabled(environ):
    return environ.get("STAND_AGENT", "1").strip() != "0"


def agent_step_names(environ):
    """The agent steps this run has, in order (STAND_AGENT=0: none)."""
    return STEP_NAMES if enabled(environ) else ()


sha8 = agent_core.sha8


def _fail(text):
    from stand_scenario import StepFail
    return StepFail(text)


# purpose: PowerShell that stops the stub process named in $pidf and prints ONE result line:
#   <STATE> stop_err=[text] taskkill_rc=<n or -> taskkill_out=[text] exe=[text]
#   STATE: NONE (no pid file), STOPPED (Stop-Process ended it), STOPPED_AFTER_TASKKILL (it survived
#   Stop-Process and the 10 s poll, `taskkill /PID p /T /F` ended it), LEFT (still alive after both),
#   REUSED (the pid belongs to a process whose command line does not name $stub: not killed).
#   Stop-Process runs with -ErrorAction Stop, its error text goes into stop_err. The kill is
#   asynchronous, so the pid is polled for 10 s; after taskkill for 2 s more.
STOP_STUB_PS = (
    "$res = 'NONE'; $err = ''; $tkrc = '-'; $tkout = ''; $exe = ''\n"
    "function Clean($t) { (([string]$t) -replace '\\s+', ' ').Trim() }\n"
    "function Gone($n) {\n"
    "  foreach ($i in 1..$n) {\n"
    "    if (-not (Get-Process -Id $p -ErrorAction SilentlyContinue)) { return $true }\n"
    "    Start-Sleep -Milliseconds 500\n"
    "  }\n"
    "  return $false\n"
    "}\n"
    "if (Test-Path -LiteralPath $pidf) {\n"
    "  $p = [int](Get-Content -LiteralPath $pidf -Raw)\n"
    "  $pr = Get-CimInstance Win32_Process -Filter \"ProcessId=$p\" -ErrorAction SilentlyContinue\n"
    "  if ($pr -and -not ($pr.CommandLine -like ('*' + $stub + '*'))) {\n"
    "    $res = 'REUSED'; $exe = Clean ($pr.ExecutablePath + ' | ' + $pr.CommandLine)\n"
    "  } else {\n"
    "    if ($pr) {\n"
    "      try { Stop-Process -Id $p -Force -ErrorAction Stop } catch { $err = Clean $_.Exception.Message }\n"
    "    }\n"
    "    if (Gone 20) { $res = 'STOPPED' }\n"
    "    else {\n"
    "      $res = 'LEFT'\n"
    "      $ErrorActionPreference = 'Continue'\n"
    "      $tkout = Clean (& taskkill.exe /PID $p /T /F 2>&1 | Out-String); $tkrc = $LASTEXITCODE\n"
    "      if (Gone 4) { $res = 'STOPPED_AFTER_TASKKILL' }\n"
    "    }\n"
    "  }\n"
    "}\n"
    "$line = $res + ' stop_err=[' + $err + '] taskkill_rc=' + $tkrc + ' taskkill_out=[' + $tkout + '] exe=[' + $exe + ']'\n")


STOP_STATES = ("STOPPED_AFTER_TASKKILL", "STOPPED", "NONE", "LEFT", "REUSED")


def parse_stop_result(out):
    """(state, whole result line) from the output of a stop script; (None, text) if no line."""
    for ln in (out or "").splitlines():
        words = ln.split()
        if words and words[0] in STOP_STATES:
            return words[0], " ".join(words)
    return None, " ".join((out or "").split())[-300:]


def stop_stub(sc, g, what, cleanup=False):
    """THE one place that stops the stub process (Run.halt and Run.stop both go here): builds the
    script from STOP_STUB_PS, runs it in the guest, returns the result line. Raises StepFail
    unless the stub is stopped (STOPPED, STOPPED_AFTER_TASKKILL; also NONE when cleanup)."""
    import guest_agent
    q = guest_agent.ps_quote
    script = (f"# {what} the stub process\n"
              f"$stub={q(g['stub'])}; $pidf={q(g['pid'])}\n"
              + (f"$key={q(g['key'])}; $log={q(g['log'])}; $portf={q(g['port'])}\n"
                 f"$deny={q(g['deny'])}; $detail={q(g['detail'])}\n" if cleanup else "")
              + STOP_STUB_PS
              + ("Remove-Item -LiteralPath $stub,$key,$log,$portf,$pidf,$deny,$detail -Force "
                 "-ErrorAction SilentlyContinue\n" if cleanup else "")
              + "$line\n")
    rc, out = sc.ps(script)
    state, line = parse_stop_result(out)
    ok = ("STOPPED", "STOPPED_AFTER_TASKKILL") + (("NONE",) if cleanup else ())
    if rc != 0 or state not in ok:
        raise _fail(f"the agent stub process could not be stopped in the guest: {line}"
                    + (f" (guest rc {rc})" if rc != 0 else ""))
    return line


class Run:
    """The stub of one scenario run (state of the guest side and the key)."""

    def __init__(self, sc):
        import guest_agent
        self.sc = sc
        self.key = "stub-" + secrets.token_hex(24)
        self.host_key = os.path.join(sc.out, "agent-key.txt")
        self.host_log = os.path.join(sc.out, "agent-stub.log")
        self.host_detail = os.path.join(sc.out, "agent-stub.detail")
        tmp = guest_agent.guest_tmp().rstrip("\\")
        stem = f"{tmp}\\agent-{sc.run}"
        self.g = {"stub": stem + "-stub.ps1", "key": stem + "-key.txt",
                  "log": stem + "-stub.log", "port": stem + ".port",
                  "pid": stem + ".pid", "deny": stem + ".deny", "detail": stem + "-stub.detail"}
        self.port = None
        self.up = False
        self.base = None
        self.msg = None
        self.sha = None

    # -- secrets ---------------------------------------------------------
    def scrub(self, text):
        """The text with the key (and its masked tail) removed."""
        text = str(text).replace(self.key, "<key>")
        return text.replace(MASKED + self.key[-4:], MASKED + "<tail>")

    def write_host_key(self):
        fd = os.open(self.host_key, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(self.key)
        os.chmod(self.host_key, 0o600)

    # -- the stub in the guest -------------------------------------------
    def start(self):
        import guest_agent
        self.write_host_key()
        with open(STUB_PS1, "rb") as fh:
            guest_agent.guest_write(self.g["stub"], b"\xef\xbb\xbf" + fh.read())
        guest_agent.guest_write(self.g["key"], self.key.encode("utf-8"))
        self._launch(None)

    def _launch(self, port):
        """Start the stub process in the guest and take its PORT line. port None: a free port and
        fresh logs (the first start); a number: the SAME port again with key and logs kept
        (agent_no_network), only the PORT/pid files are renewed."""
        import guest_agent
        sc = self.sc
        q = guest_agent.ps_quote
        first = port is None
        script = (
            "$ErrorActionPreference='Stop'\n"
            f"$stub={q(self.g['stub'])}; $key={q(self.g['key'])}; $log={q(self.g['log'])}\n"
            f"$portf={q(self.g['port'])}; $pidf={q(self.g['pid'])}\n"
            f"$deny={q(self.g['deny'])}; $detail={q(self.g['detail'])}\n"
            + (
            # owner only: SYSTEM (the agent's account); no inheritance, nobody else
            "$null = icacls $key /inheritance:r /grant:r '*S-1-5-18:F'\n"
            "Remove-Item -LiteralPath $portf,$pidf,$log,$deny,$detail -Force -ErrorAction SilentlyContinue\n"
            "New-Item -ItemType File -Path $log,$detail -Force | Out-Null\n"
            "$l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)\n"
            "$l.Start(); $port = $l.LocalEndpoint.Port; $l.Stop()\n"
            if first else
            "Remove-Item -LiteralPath $portf,$pidf,$deny -Force -ErrorAction SilentlyContinue\n"
            f"$port = {int(port)}\n")
            + "$cmd = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"' + $stub + "
            "'\" -Port ' + $port + ' -KeyFile \"' + $key + '\" -Log \"' + $log + '\" -PortFile \"' + $portf + '\"' + "
            f"' -GoneModel {GONE} -DenyFile \"' + $deny + '\" -DetailLog \"' + $detail + '\"'\n"
            # WMI creates the process outside this script's process tree: guest_ps waits for the tree
            "$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd }\n"
            "if ($r.ReturnValue -ne 0) { 'FAILED create rc=' + $r.ReturnValue; exit 1 }\n"
            "[IO.File]::WriteAllText($pidf, [string]$r.ProcessId)\n"
            "foreach ($i in 1..40) {\n"
            "  if (Test-Path -LiteralPath $portf) { (Get-Content -LiteralPath $portf -Raw).Trim(); exit 0 }\n"
            "  Start-Sleep -Milliseconds 500\n"
            "}\n"
            "'NOPORT'; exit 1\n")
        rc, out = sc.ps(script)
        m = re.search(r"^PORT (\d+)\s*$", out or "", re.M)
        if rc != 0 or not m:
            raise _fail("the agent stub did not start in the guest: "
                        + " ".join((out or "").split())[-160:])
        if not first and int(m.group(1)) != port:
            raise _fail(f"the agent stub came back on port {m.group(1)}, not on the same port {port}")
        self.port = int(m.group(1))
        self.up = True
        self.base = f"http://127.0.0.1:{self.port}/v1"
        if first:
            sc.say(f"agent stub on 127.0.0.1:{self.port} in the guest, key in {self.host_key} "
                   "and the guest scratch (owner only, not logged)")
        else:
            sc.say(f"agent stub started again on the same port {self.port}")

    def halt(self):
        """Stop the stub PROCESS by pid, keep its key, logs and files (the network is not touched):
        nothing listens on its port afterwards. A process still alive raises."""
        stop_stub(self.sc, self.g, "halt")
        self.sc.say(f"agent stub process stopped, nothing listens on port {self.port}")

    def restart_same_port(self):
        """Start the stub again on the port it had (after halt)."""
        self._launch(self.port)

    def deny(self, on):
        """Create (on) or delete the guest deny file: while it exists the stub answers every
        request 401. The file is empty, no key is ever put in it."""
        import guest_agent
        d = guest_agent.ps_quote(self.g["deny"])
        script = ("# deny file " + ("on" if on else "off") + "\n"
                  + (f"New-Item -ItemType File -Path {d} -Force | Out-Null\n" if on else
                     f"Remove-Item -LiteralPath {d} -Force -ErrorAction SilentlyContinue\n")
                  + f"if (Test-Path -LiteralPath {d}) {{ 'PRESENT' }} else {{ 'ABSENT' }}\n")
        rc, out = self.sc.ps(script)
        want = "PRESENT" if on else "ABSENT"
        if rc != 0 or want not in (out or "").split():
            raise _fail("the stub's deny file could not be " + ("created" if on else "removed")
                        + " in the guest")

    def _fetch(self, which, host):
        """A guest file the stub holds open for writing -> host file and text, in ONE guest call
        (a share-tolerant read whose text comes back as the script output; the generic
        read_shared_copy needs a copy, a read and a delete: three calls)."""
        q = lambda v: "'" + v.replace("'", "''") + "'"
        try:
            rc, out = self.sc.ps(
                "# read shared file\n"
                "$ErrorActionPreference='Stop'\n"
                f"$s=[System.IO.File]::Open({q(self.g[which])},'Open','Read','ReadWrite')\n"
                "$r=New-Object System.IO.StreamReader($s,[System.Text.Encoding]::UTF8)\n"
                "try { $r.ReadToEnd() } finally { $r.Dispose() }\n")
            if rc != 0:
                raise RuntimeError(f"read rc={rc}: {(out or '').strip()[-160:]}")
            raw = (out or "").encode("utf-8")
        except Exception as exc:
            self.sc.say(f"agent stub {which} not readable: "
                        + self.scrub(" ".join(str(exc).split())[:160]))
            return ""
        text = raw.decode("utf-8-sig", "replace")
        with open(host, "w", encoding="utf-8") as fh:
            fh.write(text)
        return text

    def fetch_log(self):
        """The stub's log from the guest -> out/agent-stub.log; the text. A log that cannot
        be read is an empty text and a line in the scenario log."""
        return self._fetch("log", self.host_log)

    def log_count(self, rx):
        """How many lines of the stub log match the regex rx (from the line start)."""
        return sum(1 for ln in self.fetch_log().splitlines() if re.match(rx, ln))

    def log_counts(self, rxs):
        """The counts of several regexes over ONE read of the stub log (one guest call, not one per regex)."""
        lines = self.fetch_log().splitlines()
        return [sum(1 for ln in lines if re.match(rx, ln)) for rx in rxs]

    def wait_log(self, rx, n, seconds):
        """Wait up to `seconds` s (a read per second) until the stub log has at least n lines
        matching rx; True when it has."""
        for i in range(seconds + 1):
            if self.log_count(rx) >= n:
                return True
            if i < seconds:
                time.sleep(1)
        return False

    def detail_count(self, rx):
        """Lines of the stub's detail log (model, effort, status of each chat request) matching rx."""
        return sum(1 for ln in self._fetch("detail", self.host_detail).splitlines() if re.match(rx, ln))

    def stop(self):
        """Stop the stub by pid, take its log, delete the guest files; idempotent. A stub that
        is still alive afterwards raises."""
        if not self.up:
            return
        self.fetch_log()
        self._fetch("detail", self.host_detail)
        stop_stub(self.sc, self.g, "stop and clean up", cleanup=True)
        self.up = False
        self.sc.say("agent stub stopped, guest key file deleted")

    def log_has(self, line_start):
        return any(ln.startswith(line_start) for ln in self.fetch_log().splitlines())


# -- UIA lookups: names only --------------------------------------------------
def _hits(nodes, rx, edit=False):
    import uia_reader
    out = []
    for n in nodes:
        if not uia_reader.visible(n):
            continue
        if edit and "Edit" not in n["type"]:
            continue
        if any(re.search(rx, f) for f in uia_reader.name_forms(n["name"])):
            out.append(n)
    return out


def _pick_by_id(automation_id):
    """pick_id() -> func: find the ONE node of a widget by its AutomationId, else (MSAA carries no
    AutomationId) by its l10n accessible name (uia_reader.unique_node_by_id, NAME_SPECS). The why
    names the id, needles and counts only, never node names."""
    import uia_reader

    def f(nodes):
        return uia_reader.unique_node_by_id(nodes, automation_id)
    return f


def pick_provider_row(rx):
    """pick(nodes) -> (node, why): the provider ROW titled rx, never the default-provider dropdown
    that shows the same title once that provider is selected (uia_reader.provider_row)."""
    import uia_reader

    def f(nodes):
        return uia_reader.provider_row(nodes, rx)
    return f


def click_provider_row(sc, step, rx, what):
    try:
        sc.click_uia(step, pick_provider_row(rx))
    except Exception as exc:
        raise _fail(f"{what}: {exc}") from None


def pick(rx, edit=False):
    """pick(nodes) -> (node, why): the smallest visible node whose accessible name matches rx.
    The why names the needle and the counts only, never node names (a masked key is one)."""
    import uia_reader

    def f(nodes):
        hit = _hits(nodes, rx, edit)
        if not hit:
            return None, f"no node named /{rx}/ ({len(nodes)} nodes read)"
        return min(hit, key=uia_reader.area), None
    return f


def has(nodes, rx):
    return bool(_hits(nodes, rx))


def has_id(nodes, automation_id):
    """Whether the widget with this AutomationId is found: by id, else by its l10n name (MSAA)."""
    return _pick_by_id(automation_id)(nodes)[0] is not None


def id_node(nodes, automation_id, rx=None):
    """The first visible node of the widget with this id (uia_reader.nodes_with_id: by AutomationId, else
    by its l10n name where the widget has one); with rx its own text (name or value, lower case) must match."""
    import uia_reader
    for n in uia_reader.nodes_with_id(nodes, automation_id):
        if rx is None or re.search(rx, uia_reader.text_of([n]), re.M):
            return n
    return None


def has_id_text(nodes, automation_id, rx=None):
    return id_node(nodes, automation_id, rx) is not None


def agent_row(nodes):
    """The agent row of the chat list, by id: the entry row or the first conversation row."""
    # the conversation row first; a node whose text is the add-a-key prompt is the setup row, never this one
    # (under MSAA the id is found by name and the setup row shares the title)
    import uia_reader
    for ident in (ID_ENTRY_CHAT, ID_ENTRY):
        for n in uia_reader.nodes_with_id(nodes, ident):
            if not re.search(KEY_PROMPT, uia_reader.text_of([n])):
                return n
    return None


def has_text(nodes, needle):
    """A visible node whose name or readable value holds needle (lower case)."""
    import uia_reader
    return needle in uia_reader.text_of(nodes)


# -- the app --------------------------------------------------------------
def wait(sc, frame, step, ok, why, timeout=WAIT):
    """Bounded poll: ok(nodes) over a UIA read every POLL s (the first may be the held read of a moment ago, the
    rest are fresh), at most timeout/POLL + 1 reads. The frame is evidence only and is taken ONCE, when the wait ends (the state shown, the
    miss, or a raise of ok), under the wait's own name: a frame per poll overwrote the one file, and every
    one of them was a guest screenshot. -> the nodes of the read that held ok (callers read the same screen
    from them instead of reading it again)."""
    waited = 0
    first = True
    while True:
        # the first look may take the read made a moment ago when nothing was sent to the app since (the same
        # rule as await_frame's first look); every look after a pause is a fresh read
        nodes = sc.first_look(lambda: sc.uia_nodes(step)) if first else sc.uia_nodes(step)
        first = False
        try:
            held = ok(nodes)
        except BaseException:
            _evidence(sc, frame)
            raise
        if held:
            sc.frame_a(frame)
            sc.say(f"{why} shown after {waited}s")
            return nodes
        if waited >= timeout:
            _evidence(sc, frame)
            raise _fail(f"{why} after {waited}s")
        time.sleep(POLL)
        waited += POLL


def _evidence(sc, frame):
    """The frame of a wait that ends in a failure: a frame that cannot be taken never hides the failure."""
    try:
        sc.frame_a(frame)
    except Exception as exc:   # noqa: BLE001 - evidence only
        sc.say(f"{frame}: no frame at the failure: {type(exc).__name__}")


def column_point(nodes):
    """(x, y) for the wheel of a page: the centre column of the largest visible node that is not
    the app window itself, at the window's mid height. The wheel acts on the pane under it, so a
    fixed x (640) can land on the empty right pane of a wide window while the page is a left
    column (failure screenshot of d068b7ed: list x 72-415, wheel at 640). No node -> (640, 400)."""
    import uia_reader
    vis = [n for n in nodes if uia_reader.visible(n)]
    if not vis:
        return 640, 400
    top = max(vis, key=uia_reader.area)
    if top["type"] in uia_reader.WINDOW_TYPES and len(vis) > 1:
        vis = [n for n in vis if n is not top]
    col = max(vis, key=uia_reader.area)
    box = uia_reader.window_bounds(nodes)[0][1]
    return uia_reader.centre(col["box"])[0], (box[1] + box[3]) // 2


def reveal(sc, frame, step, ok, why, scrolls=REVEAL_SCROLLS):
    """Wait for an element that may sit below the fold: Flutter keeps cache-extent nodes below the
    fold in the tree (MSAA does not flag them offscreen), so a node below the app window does not
    count as present; scroll the wheel down until ok(nodes) holds (at most scrolls times, none
    when it holds at once), then fall back to the bounded wait. Logs node counts only, never names."""
    if sc.wheel_reveal(step, ok, scrolls, REVEAL_NOTCHES, at=column_point):
        return
    wait(sc, frame, step, ok, why)


def click(sc, step, rx, what):
    try:
        sc.click_uia(step, pick(rx))
    except Exception as exc:
        raise _fail(f"{what}: {exc}") from None


def click_by_id(sc, step, automation_id, what):
    """Click a node by its AutomationId."""
    try:
        sc.click_uia(step, _pick_by_id(automation_id))
    except Exception as exc:
        raise _fail(f"{what}: {exc}") from None


def click_id_text(sc, step, automation_id, rx, what):
    """Click the node of a dynamic-text widget: by its id, then by the text rx its own name matches."""
    def pick(nodes):
        n = id_node(nodes, automation_id, rx)
        return (n, None) if n else (None, f"id {automation_id}: no node whose text matches /{rx}/")
    try:
        sc.click_uia(step, pick)
    except Exception as exc:
        raise _fail(f"{what}: {exc}") from None


def fresh(sc, tag, step):
    """Relaunch the app on the saved session and wait for the chat list."""
    import uia_reader
    sc.start_app()

    def listed(nodes):
        if uia_reader.login_form_open(nodes):
            raise _fail(f"{step}: the sign-in form after the relaunch: the saved session was lost")
        return uia_reader.menu_button(nodes, "list")[0] is not None
    wait(sc, f"agent-{tag}-list", step, listed, "the chat list is not shown after the relaunch", 60)


def open_settings(sc, step, tag):
    """Chat list -> menu Settings -> App Settings -> the AI agents tile -> the provider rows."""
    sc.click_menu_item("settings")
    # App Settings by its semantics id, else (Windows MSAA carries no AutomationId) by its l10n name
    # (uia_reader.NAME_SPECS user-settings.app-settings)
    reveal(sc, f"{tag}-user-settings", step, lambda n: has_id(n, APP_SETTINGS_ID),
         "the App Settings button is not shown after Settings")
    click_by_id(sc, step, APP_SETTINGS_ID, "App Settings button")
    reveal(sc, f"{tag}-app-settings", step, lambda n: has(n, AGENT_TILE), "the AI agents tile is not shown")
    click(sc, step, AGENT_TILE, "AI agents tile")
    wait(sc, f"{tag}-agent-page", step, lambda n: pick_provider_row(CUSTOM_ROW)(n)[0] is not None,
         "the agent settings page (provider rows) is not shown")


def type_secret(sc, step, label, rx, text):
    """Focus the field through UIA, replace its content with text typed on stdin."""
    try:
        sc.replace_field_text(label, pick(rx, edit=True), text, secret=True)
    except Exception as exc:
        raise _fail(f"{label}: {exc}") from None


def open_chat(sc, step, frame):
    try:
        sc.click_uia(step, lambda nodes: (agent_row(nodes), None) if agent_row(nodes) else (None, "no agent row by id"))
    except Exception as exc:
        raise _fail(f"agent entry in the chat list: {exc}") from None
    return wait(sc, frame, step, lambda n: has(n, CHIP_ANY),
                "the agent chat is not open: no provider/model chip in the tree", 20)


def choose_model(sc, step, tag, model):
    click(sc, step, CHIP_ANY, "model chip")
    m = "^" + re.escape(model) + "$"
    wait(sc, f"agent-{tag}-dialog", step, lambda n: has(n, MODEL_DIALOG) and has(n, m),
         f"the model picker did not list {model}", 20)
    click(sc, step, m, f"model option {model}")


def chip_shows(nodes, model):
    """The header chip (agent-model-chip) of the Custom provider shows this model."""
    return has_id_text(nodes, ID_CHIP, chip_rx(model))


def chip_rx(model):
    """The header chip of the Custom provider with this model (agent-model-chip)."""
    return r"^custom \(openai-compatible\) · " + re.escape(model) + "$"


def model_rx(model):
    return "^" + re.escape(model) + "$"


def send(sc, step, text):
    """Type text into the open agent chat's input (read back through UIA) and press Send."""
    sc.type_and_verify("agent input", pick(AGENT_INPUT, edit=True), text,
                       "the typed text is not in the agent input; nothing was sent")
    click(sc, step, AGENT_SEND, "agent send button")


def text_has(nodes, rx):
    import uia_reader
    return re.search(rx, uia_reader.text_of(nodes)) is not None


def expect_error(sc, step, frame, rx, what):
    """After a send that must end in a visible error: wait up to ERROR_WAIT s for the error text,
    then insist the 'agent is working' spinner is gone (the error and the end of the busy state are
    one state change in the app, so both are in the same tree read)."""
    seen = {}

    def ok(nodes):
        seen["spinner"] = has_id_text(nodes, ID_TYPING)
        return has_id_text(nodes, ID_ERROR, rx)
    try:
        wait(sc, frame, step, ok, f"no visible error about {what} within {ERROR_WAIT} s",
             timeout=ERROR_WAIT)
    except Exception as exc:
        if seen.get("spinner"):
            raise _fail(f"{exc} (the 'agent is working' spinner is still shown: endless wait)") from None
        raise
    if seen["spinner"]:
        raise _fail(f"the error about {what} is shown but the 'agent is working' spinner is still "
                    "there: the composer stays busy")


# -- the steps ----------------------------------------------------------------
def agent_setup(sc, run):
    step = "agent_setup"
    run.start()
    fresh(sc, "0", step)
    open_settings(sc, step, "agent-setup")
    click_provider_row(sc, step, CUSTOM_ROW, "Custom provider row")
    wait(sc, "agent-setup-row", step, lambda n: has(n, BASE_FIELD) and has(n, KEY_FIELD),
         "the Custom row did not open its base and key fields", 10)
    try:
        sc.replace_field_text("custom base field", pick(BASE_FIELD, edit=True), run.base,
                              "the base URL typed into the Custom row is not in the field")
    except Exception as exc:
        raise _fail(f"custom base field: {exc}") from None
    sc.gi("key", "Enter")
    time.sleep(1)
    type_secret(sc, step, "API key field", KEY_FIELD, run.key)
    click(sc, step, KEY_SAVE, "Save key button")
    wait(sc, "agent-setup-saved", step, lambda n: has_text(n, MASKED),
         "no masked key shown after Save key", 15)
    sc.say("agent_setup: Custom provider, base http://127.0.0.1:<port>/v1, key saved (value not logged)")


def agent_restart(sc, run):
    step = "agent_restart"
    fresh(sc, "1", step)
    # a wait, not a tap: the add-a-key row is checked for next, in the very read that showed the entry
    nodes = wait(sc, "agent-restart-entry", step, lambda n: has(n, AGENT_ENTRY),
                 "the agent entry is not in the chat list after the restart", 20)
    import uia_reader
    if re.search(KEY_PROMPT, uia_reader.text_of(nodes)):
        raise _fail("the chat list asks for an API key again after the restart: the saved key "
                    "or the Custom choice was lost")
    open_settings(sc, step, "agent-restart")
    wait(sc, "agent-restart-masked", step, lambda n: has_text(n, MASKED),
         "masked key not shown after the restart: the key was not saved", 15)
    click_provider_row(sc, step, CUSTOM_ROW, "Custom provider row")
    wait(sc, "agent-restart-base", step, lambda n: has(n, BASE_FIELD),
         "the custom base field is not shown after the restart", 10)
    shown = sc.uia_pick("custom base field", lambda nodes: _value(nodes))
    if run.base not in shown:
        raise _fail("the custom base is not kept after the restart (the field shows another value)")


def _value(nodes):
    node, why = pick(BASE_FIELD, edit=True)(nodes)
    if node is None:
        return None, why
    if node["value"] is None:
        return None, "the base field has no readable value"
    return node["value"], None


def agent_pick_model(sc, run):
    import uia_reader
    step = "agent_pick_model"
    fresh(sc, "2", step)
    nodes = open_chat(sc, step, "agent-pick-chat")   # the read that showed the chip: the chip's own title is in it
    if not has(nodes, CHIP_CUSTOM):
        # the chat did not start on Custom: choose it in the picker's own provider menu
        chip = pick(CHIP_ANY)(nodes)[0]
        ctitle = chip["name"].strip().lower().split(" · ")[0]
        click(sc, step, CHIP_ANY, "model chip")
        wait(sc, "agent-pick-provider-dialog", step, lambda n: has(n, MODEL_DIALOG),
             "the model picker is not shown", 20)
        click(sc, step, "^" + re.escape(ctitle) + NO_KEY + "$", "provider menu")
        click(sc, step, CUSTOM_ROW + NO_KEY + "$", "Custom provider option")
    choose_model(sc, step, "pick", PICKED)
    chip_rx = r"^custom \(openai-compatible\) · " + re.escape(PICKED) + "$"
    wait(sc, "agent-pick-done", step, lambda n: has(n, chip_rx),
         f"the chip does not show {PICKED} after the pick", 20)
    if not run.log_has("GET /v1/models model=- status=200"):
        raise _fail("the stub never answered a model list request with 200 (the app did not "
                    "load the list through the key)")
    sc.say(f"agent_pick_model: model list from the stub (GET /v1/models 200), {PICKED} picked")


class WindowsDriver(agent_core.Driver):
    """The Windows primitives of agent_core.Core: UIA reads and clicks through the guest, the stub in the guest.
    Every failure of a wait or a click reaches the core as agent_core.Fail (the core re-words some of them)."""

    def __init__(self, sc, run, step):
        self.sc, self.run, self.step = sc, run, step

    def _do(self, fn, *a, **kw):
        try:
            return fn(*a, **kw)
        except agent_core.Fail:
            raise
        except Exception as exc:
            raise agent_core.Fail(str(exc)) from None

    def run_id(self): return self.sc.run
    def fresh(self, tag): fresh(self.sc, tag, self.step)
    def open_chat(self, frame): open_chat(self.sc, self.step, frame)
    def send(self, msg): send(self.sc, self.step, msg)
    def choose_model(self, tag, model): choose_model(self.sc, self.step, tag, model)

    def wait_chip(self, frame, model, why, secs):
        self._do(wait, self.sc, frame, self.step, lambda n: chip_shows(n, model), why, secs)

    def wait_reply(self, frame, model, msg, why, secs, mismatch=False):
        want = agent_core.reply_text(model, msg).lower()
        self._do(wait, self.sc, frame, self.step, lambda n: has_id_text(n, ID_REPLY, re.escape(want)),
                 f"no reply '{agent_core.reply_text(model, msg)}' {why}".rstrip(), secs)

    def reply_visible(self, model, msg):
        return has_id_text(self.sc.uia_nodes(self.step), ID_REPLY,
                           re.escape(agent_core.reply_text(model, msg).lower()))

    def expect_error(self, frame, kind, what):
        rx = {"http404": ERR_HTTP_404, "key": ERR_KEY, "net": ERR_NET}[kind]
        self._do(expect_error, self.sc, self.step, frame, rx, what)

    def clear_chat(self): click(self.sc, self.step, CLEAR_CHAT, "Clear conversation button")

    def wait_empty(self, why, secs):
        self._do(wait, self.sc, "agent-two-empty", self.step, lambda n: has_id_text(n, ID_EMPTY), why, secs)

    def wait_chip_and_reply(self, frame, model, msg, why, secs):
        want = agent_core.reply_text(model, msg).lower()
        self._do(wait, self.sc, frame, self.step,
                 lambda n: chip_shows(n, model) and has_id_text(n, ID_REPLY, re.escape(want)),
                 f"the chip is not {model} with its reply", secs)

    def log_count(self, rx): return self.run.log_count(rx)
    def log_counts(self, rxs): return self.run.log_counts(rxs)
    def wait_log(self, rx, n, secs): return self.run.wait_log(rx, n, secs)
    def detail_count(self, rx): return self.run.detail_count(rx)
    def log_has(self, line): return self.run.log_has(line)
    def deny(self, on): self.run.deny(on)
    def halt_stub(self): self.run.halt()
    def restart_stub(self): self.run.restart_same_port()
    def port(self): return self.run.port

    def tap_chip(self, what): click(self.sc, self.step, CHIP_ANY, what)

    def wait_picker_effort(self, frame, value, why, secs):
        rx = {"auto": EFFORT_SELECT, "high": EFFORT_HIGH}[value]
        self._do(wait, self.sc, frame, self.step,
                 lambda n: has_id_text(n, ID_PICKER) and has_id_text(n, ID_EFFORT_SELECT, rx), why, secs)

    def tap_effort_menu(self): click_id_text(self.sc, self.step, ID_EFFORT_SELECT, EFFORT_SELECT, "effort menu")

    def wait_effort_high(self, frame, why, secs):
        self._do(wait, self.sc, frame, self.step, lambda n: has_id_text(n, ID_EFFORT_HIGH), why, secs)

    def tap_effort_high(self): click_by_id(self.sc, self.step, ID_EFFORT_HIGH, "High effort entry")
    def close_picker(self, model, what): click(self.sc, self.step, model_rx(model), what)


def _core_step(name, method):
    """A step function (sc, run) running agent_core.Core.<method> over the Windows driver; the core's Fail is the step's
    failure text, its note goes to the scenario log."""
    def body(sc, run):
        core = getattr(run, "core", None)
        if core is None:
            core = run.core = agent_core.Core(WindowsDriver(sc, run, name))
        core.d.step = name
        try:
            note = getattr(core, method)()
        except agent_core.Fail as exc:
            raise _fail(str(exc)) from None
        sc.say(f"{name}: {note}")
    body.__name__ = name
    return body


agent_reply = _core_step("agent_reply", "reply")
agent_chat_restart = _core_step("agent_chat_restart", "chat_restart")
agent_switch_mid_chat = _core_step("agent_switch_mid_chat", "switch_mid_chat")
agent_model_missing = _core_step("agent_model_missing", "model_missing")
agent_bad_key = _core_step("agent_bad_key", "bad_key")
agent_no_network = _core_step("agent_no_network", "no_network")
agent_two_chats = _core_step("agent_two_chats", "two_chats")
agent_effort_restart = _core_step("agent_effort_restart", "effort_restart")


def agent_search(sc, run):
    """The chat list's search. DESIGNED BEHAVIOUR (chat_list.dart _chatListItems): the agent row is a
    plain-list row, any search text hides it. Typing the agent's visible name leaves no agent row
    (the search summary names the query: the filter is applied); with the search cleared the row is
    back and opens. Last step that needs the stub: it is stopped here."""
    import uia_reader
    step = "agent_search"
    fresh(sc, "search", step)
    entry = agent_row(wait(sc, "agent-search-entry", step, lambda n: agent_row(n) is not None,
                           "the agent entry's visible name is not in the chat list", 20))
    # the query is the agent's own name from the entry's visible name (typing_core.agent_query, one derivation
    # shared with Android), not the localized label
    aname = typing_core.agent_query(uia_reader.name_forms(entry["name"]), AGENT_ENTRY,
                                    agent_core.agent_name_rx(sc.run))
    if aname is None:
        raise _fail("the agent entry has no visible agent name")
    sc.type_and_verify("room search field", _pick_by_id(ID_SEARCH_FIELD), aname,
                       f"the search text '{aname}' is not in the room search field")
    summary = r"(match|соответству).*" + re.escape(aname)
    typed = wait(sc, "agent-search-typed", step, lambda n: has_id_text(n, ID_SEARCH_SUMMARY, summary),
                 f"the search summary for '{aname}' is not shown: the search was not applied", 20)
    if agent_row(typed) is not None:    # the same read that shows the summary: filter applied and row still there
        raise _fail(f"the agent row is still listed while searching for '{aname}' "
                    "(the app hides it by design)")
    pick = _pick_by_id(ID_SEARCH_FIELD)

    def clear_keys():                      # the platform's primitive: focus the field, select all, delete
        sc.replace_field_text("room search field", pick, "")

    def field_text():                      # semantics read: the field's value from a fresh UIA read
        return sc.uia_pick("room search field", pick)["value"] or ""
    try:
        search_clear.clear_search("the room search field", clear_keys, field_text)
    except typing_core.TypingFail as exc:
        raise _fail(str(exc)) from None
    wait(sc, "agent-search-cleared", step, lambda n: agent_row(n) is not None,
         "the agent row is not back in the chat list after the search is cleared", 20)
    open_chat(sc, step, "agent-search-open")
    sc.say(f"agent_search: search for '{aname}' hides the agent row by design (summary shows the "
           "query); with the search cleared the row is back and opens the agent chat")
    run.stop()


def agent_return(sc, run):
    """Back in the room chat, as the outage steps expect."""
    import uia_reader
    step = "agent_return"
    fresh(sc, "return", step)
    sc.chat_open()
    nodes = sc.uia_nodes(step)
    if not uia_reader.chat_open(nodes) or "hello from b" not in uia_reader.text_of(nodes):
        raise _fail("the room chat is not open again after the agent steps")


STEPS = {"agent_setup": agent_setup, "agent_restart": agent_restart,
         "agent_pick_model": agent_pick_model, "agent_reply": agent_reply,
         "agent_chat_restart": agent_chat_restart,
         "agent_switch_mid_chat": agent_switch_mid_chat, "agent_model_missing": agent_model_missing,
         "agent_bad_key": agent_bad_key, "agent_no_network": agent_no_network,
         "agent_two_chats": agent_two_chats, "agent_effort_restart": agent_effort_restart,
         "agent_search": agent_search, "agent_return": agent_return}


def _run_of(sc):
    run = getattr(sc, "agent_run", None)
    if run is None:
        run = sc.agent_run = Run(sc)
    return run


def stop(sc):
    """Stop this run's stub whatever happened (Scenario.cleanup); never raises, a stub that is
    still alive sets sc.cleanup_left."""
    run = getattr(sc, "agent_run", None)
    if run is None or not run.up:
        return
    try:
        run.stop()
    except Exception as exc:
        sc.say("agent stub cleanup: " + run.scrub(" ".join(str(exc).split())[:160]))
        sc.cleanup_left = sc.cleanup_left or "guest agent stub"


def step_runner(name):
    """fn(sc) running agent step `name`; a failure stops the stub (the later steps need it
    and are skipped) and carries a text scrubbed of the key."""
    body = STEPS[name]

    def run_step(sc):
        from stand_scenario import StepFail
        run = _run_of(sc)
        try:
            body(sc, run)
        except Exception as exc:
            text = run.scrub(" ".join(str(exc).split()))
            stop(sc)
            if isinstance(exc, StepFail):
                raise StepFail(text) from None
            raise StepFail(f"{type(exc).__name__}: {text}") from None
    return run_step
