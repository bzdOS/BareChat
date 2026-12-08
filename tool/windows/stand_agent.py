# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_STAND_AGENT_MODULE
# MODULE: stand_agent.py
# purpose: The live agent-chat steps of the Windows stand scenario, the mirror of the Linux steps of
#   tool/linux/wl_scenario.sh (7b): agent_setup, agent_restart, agent_pick_model, agent_reply,
#   agent_chat_restart, agent_return. The app in the guest talks to the Custom (OpenAI-compatible)
#   provider whose base is a stub on 127.0.0.1 INSIDE the guest (the app accepts plain http only on a
#   loopback host). No Python is known to exist in the guest, so the stub is tool/windows/agent_stub.ps1
#   (HttpListener, the contract of tool/scenario/agent_stub.py), started detached through WMI by the
#   guest's PowerShell path (Scenario.ps) and stopped by pid.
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
import os
import re
import secrets
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

STEP_NAMES = ("agent_setup", "agent_restart", "agent_pick_model", "agent_reply",
              "agent_chat_restart", "agent_return")
STUB_PS1 = os.path.join(HERE, "agent_stub.ps1")
MODELS = ("stub-free-a", "stub-free-b")
PICKED = "stub-free-b"
WAIT = 45        # seconds a screen may take to show what a step waits for
POLL = 2         # seconds between frames while it does
REPLY_WAIT = 60

# Needles: regexes over the lower-case accessible name (the l10n labels, en and ru;
# lib/barechat/agent/ui/*.dart). The same strings as tool/linux/wl_scenario.sh.
AGENT_ENTRY = r"^(ai agent|ии-агент)\b"                       # agentName
APP_SETTINGS = r"^(app settings|настройки приложения)"        # appSettingsTitle
AGENT_TILE = r"^(ai agents / api key|ии-агенты / api-ключ)"    # agentSettingsTitle
CUSTOM_ROW = r"^custom \(openai-compatible\)"                  # AgentProvider.custom title
BASE_FIELD = r"^(base url|базовый url)"                        # agentCustomBaseLabel
KEY_FIELD = r"^(api key|api-ключ)\b"                           # agentKeyLabel
KEY_SAVE = r"^(save key|сохранить ключ)"                       # agentKeySave
MASKED = "stu" + "•" * 6        # AgentStore.mask: first 3 + 6 bullets + last 4; the key starts "stub-"
CHIP_ANY = r"^.+ · .+"                                    # agent-model-chip "<provider> · <model>"
CHIP_CUSTOM = r"^custom \(openai-compatible\) · "
MODEL_DIALOG = r"(choose model|выбор модели)"                  # agentModelPickTitle
AGENT_INPUT = r"^(message the agent|сообщение агенту)"         # agentMessageHint
AGENT_SEND = r"^(send|отправить)$"                             # send
KEY_PROMPT = r"add an api key to chat|добавьте api-ключ"       # agentListEntryPrompt
NO_KEY = r"( \((no key|нет ключа)\))?"


def enabled(environ):
    return environ.get("STAND_AGENT", "1").strip() != "0"


def agent_step_names(environ):
    """The agent steps this run has, in order (STAND_AGENT=0: none)."""
    return STEP_NAMES if enabled(environ) else ()


def sha8(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:8]


def _fail(text):
    from stand_scenario import StepFail
    return StepFail(text)


class Run:
    """The stub of one scenario run (state of the guest side and the key)."""

    def __init__(self, sc):
        import guest_agent
        self.sc = sc
        self.key = "stub-" + secrets.token_hex(24)
        self.host_key = os.path.join(sc.out, "agent-key.txt")
        self.host_log = os.path.join(sc.out, "agent-stub.log")
        tmp = guest_agent.guest_tmp().rstrip("\\")
        stem = f"{tmp}\\agent-{sc.run}"
        self.g = {"stub": stem + "-stub.ps1", "key": stem + "-key.txt",
                  "log": stem + "-stub.log", "port": stem + ".port",
                  "pid": stem + ".pid"}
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
        sc = self.sc
        self.write_host_key()
        with open(STUB_PS1, "rb") as fh:
            guest_agent.guest_write(self.g["stub"], b"\xef\xbb\xbf" + fh.read())
        guest_agent.guest_write(self.g["key"], self.key.encode("utf-8"))
        q = guest_agent.ps_quote
        script = (
            "$ErrorActionPreference='Stop'\n"
            f"$stub={q(self.g['stub'])}; $key={q(self.g['key'])}; $log={q(self.g['log'])}\n"
            f"$portf={q(self.g['port'])}; $pidf={q(self.g['pid'])}\n"
            # owner only: SYSTEM (the agent's account); no inheritance, nobody else
            "$null = icacls $key /inheritance:r /grant:r '*S-1-5-18:F'\n"
            "Remove-Item -LiteralPath $portf,$pidf,$log -Force -ErrorAction SilentlyContinue\n"
            "$l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)\n"
            "$l.Start(); $port = $l.LocalEndpoint.Port; $l.Stop()\n"
            "$cmd = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"' + $stub + "
            "'\" -Port ' + $port + ' -KeyFile \"' + $key + '\" -Log \"' + $log + '\" -PortFile \"' + $portf + '\"'\n"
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
        self.port = int(m.group(1))
        self.up = True
        self.base = f"http://127.0.0.1:{self.port}/v1"
        sc.say(f"agent stub on 127.0.0.1:{self.port} in the guest, key in {self.host_key} "
               "and the guest scratch (owner only, not logged)")

    def fetch_log(self):
        """The stub's log from the guest -> out/agent-stub.log; the text. A log that cannot
        be read is an empty text and a line in the scenario log."""
        try:
            raw = self.sc.read_shared_copy(self.g["log"])
        except Exception as exc:
            self.sc.say("agent stub log not readable: " + self.scrub(" ".join(str(exc).split())[:160]))
            return ""
        text = raw.decode("utf-8-sig", "replace")
        with open(self.host_log, "w", encoding="utf-8") as fh:
            fh.write(text)
        return text

    def stop(self):
        """Stop the stub by pid, take its log, delete the guest files; idempotent. A stub that
        is still alive afterwards raises."""
        if not self.up:
            return
        import guest_agent
        q = guest_agent.ps_quote
        self.fetch_log()
        script = (
            f"$stub={q(self.g['stub'])}; $key={q(self.g['key'])}; $log={q(self.g['log'])}\n"
            f"$portf={q(self.g['port'])}; $pidf={q(self.g['pid'])}\n"
            "$res = 'NONE'\n"
            "if (Test-Path -LiteralPath $pidf) {\n"
            "  $p = [int](Get-Content -LiteralPath $pidf -Raw)\n"
            "  $pr = Get-CimInstance Win32_Process -Filter \"ProcessId=$p\" -ErrorAction SilentlyContinue\n"
            "  if ($pr -and $pr.CommandLine -like ('*' + $stub + '*')) {\n"
            "    Stop-Process -Id $p -Force -ErrorAction SilentlyContinue\n"
            "    Wait-Process -Id $p -Timeout 10 -ErrorAction SilentlyContinue\n"
            "  }\n"
            "  if (Get-Process -Id $p -ErrorAction SilentlyContinue) { $res = 'LEFT' } else { $res = 'STOPPED' }\n"
            "}\n"
            "Remove-Item -LiteralPath $stub,$key,$log,$portf,$pidf -Force -ErrorAction SilentlyContinue\n"
            "$res\n")
        rc, out = self.sc.ps(script)
        words = (out or "").split()
        if rc != 0 or "LEFT" in words or not ({"STOPPED", "NONE"} & set(words)):
            raise _fail("the agent stub could not be stopped in the guest: "
                        + " ".join((out or "").split())[-120:])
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


def has_text(nodes, needle):
    """A visible node whose name or readable value holds needle (lower case)."""
    import uia_reader
    return needle in uia_reader.text_of(nodes)


# -- the app --------------------------------------------------------------
def wait(sc, frame, step, ok, why, timeout=WAIT):
    """Bounded poll: ok(nodes) over a fresh UIA read; the frame per poll is evidence only."""
    sc.await_frame(lambda: sc.frame_a(frame), lambda p: ok(sc.uia_nodes(step)), why,
                   why, timeout=timeout, poll=POLL)


def click(sc, step, rx, what):
    try:
        sc.click_uia(step, pick(rx))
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
    wait(sc, f"{tag}-user-settings", step, lambda n: has(n, APP_SETTINGS),
         "the App Settings button is not shown after Settings")
    click(sc, step, APP_SETTINGS, "App Settings button")
    wait(sc, f"{tag}-app-settings", step, lambda n: has(n, AGENT_TILE), "the AI agents tile is not shown")
    click(sc, step, AGENT_TILE, "AI agents tile")
    wait(sc, f"{tag}-agent-page", step, lambda n: has(n, CUSTOM_ROW),
         "the agent settings page (provider rows) is not shown")


def type_secret(sc, step, label, rx, text):
    """Focus the field through UIA, replace its content with text typed on stdin."""
    try:
        sc.verify_focus(label, pick(rx, edit=True))
    except Exception as exc:
        raise _fail(f"{label}: {exc}") from None
    time.sleep(0.5)
    sc.gi("key", "Ctrl+A")
    sc.gi("type", "--stdin", stdin=text)
    time.sleep(0.5)


def open_chat(sc, step, frame):
    click(sc, step, AGENT_ENTRY, "agent entry in the chat list")
    wait(sc, frame, step, lambda n: has(n, CHIP_ANY),
         "the agent chat is not open: no provider/model chip in the tree", 20)


def choose_model(sc, step, tag, model):
    click(sc, step, CHIP_ANY, "model chip")
    m = "^" + re.escape(model) + "$"
    wait(sc, f"agent-{tag}-dialog", step, lambda n: has(n, MODEL_DIALOG) and has(n, m),
         f"the model picker did not list {model}", 20)
    click(sc, step, m, f"model option {model}")


# -- the steps ----------------------------------------------------------------
def agent_setup(sc, run):
    step = "agent_setup"
    run.start()
    fresh(sc, "0", step)
    open_settings(sc, step, "agent-setup")
    click(sc, step, CUSTOM_ROW, "Custom provider row")
    wait(sc, "agent-setup-row", step, lambda n: has(n, BASE_FIELD) and has(n, KEY_FIELD),
         "the Custom row did not open its base and key fields", 10)
    try:
        sc.verify_focus("custom base field", pick(BASE_FIELD, edit=True))
    except Exception as exc:
        raise _fail(f"custom base field: {exc}") from None
    sc.gi("key", "Ctrl+A")
    sc.type_and_verify("custom base field", pick(BASE_FIELD, edit=True), run.base,
                       "the base URL typed into the Custom row is not in the field",
                       click=False, expect=run.base)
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
    wait(sc, "agent-restart-entry", step, lambda n: has(n, AGENT_ENTRY),
         "the agent entry is not in the chat list after the restart", 20)
    import uia_reader
    if re.search(KEY_PROMPT, uia_reader.text_of(sc.uia_nodes(step))):
        raise _fail("the chat list asks for an API key again after the restart: the saved key "
                    "or the Custom choice was lost")
    open_settings(sc, step, "agent-restart")
    wait(sc, "agent-restart-masked", step, lambda n: has_text(n, MASKED),
         "masked key not shown after the restart: the key was not saved", 15)
    click(sc, step, CUSTOM_ROW, "Custom provider row")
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
    open_chat(sc, step, "agent-pick-chat")
    nodes = sc.uia_nodes(step)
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


def agent_reply(sc, run):
    step = "agent_reply"
    run.msg = f"agent-ping-{sc.run}"
    run.sha = sha8(run.msg)
    want = f"stub-reply {PICKED} {run.sha}"
    sc.type_and_verify("agent input", pick(AGENT_INPUT, edit=True), run.msg,
                       "the typed text is not in the agent input; nothing was sent")
    click(sc, step, AGENT_SEND, "agent send button")
    import uia_reader
    wait(sc, "agent-reply", step, lambda n: want in uia_reader.text_of(n),
         f"no reply 'STUB-REPLY {PICKED} {run.sha}' in the chat (wrong model, wrong message or "
         "no reply)", REPLY_WAIT)
    if not run.log_has(f"POST /v1/chat/completions model={PICKED} status=200"):
        raise _fail(f"the stub log has no accepted request for model {PICKED}")
    sc.say(f"agent_reply: reply STUB-REPLY {PICKED} {run.sha} shown, stub log has the request")


def agent_chat_restart(sc, run):
    import uia_reader
    step = "agent_chat_restart"
    fresh(sc, "3", step)
    open_chat(sc, step, "agent-chat-restart-open")
    chip_rx = r"^custom \(openai-compatible\) · " + re.escape(PICKED) + "$"
    wait(sc, "agent-chat-restart-chip", step, lambda n: has(n, chip_rx),
         f"the chip does not show {PICKED} after the restart: the per-chat model was not kept", 20)
    want = f"stub-reply {PICKED} {run.sha}"
    wait(sc, "agent-chat-restart-history", step, lambda n: want in uia_reader.text_of(n),
         "the previous reply is not shown after the restart (the agent history is persisted "
         "by the app)", 20)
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
         "agent_chat_restart": agent_chat_restart, "agent_return": agent_return}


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
