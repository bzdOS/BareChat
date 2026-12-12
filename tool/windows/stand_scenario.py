#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_STAND_SCENARIO_MODULE
# MODULE: stand_scenario.py
# purpose: One-command scenario of the Windows release against the Matrix
#   test stand in four blocks: sign-in; messages both ways with a second party
#   (end-to-end encrypted, read by both); restart of the app with the saved
#   session; reconnect after a network cut. Side A is the app in the Windows
#   guest, side B is the Linux release bundle as a separate process on the
#   host, so encryption is exercised between two devices.
# intent: All input into the guest is real mouse and keyboard input through
#   guest_input.py; nothing is pasted programmatically and no API call acts
#   for a client. A step counts only when its frame was taken AND its
#   automatic check (the app's accessibility tree: UIA for A, AT-SPI for B) passed; the frames still
#   have to be looked at by a person. Passwords go from the accounts file to
#   the input command on stdin and are never printed or logged.
# input:
#   environment, all required, none defaulted:
#     STAND_HOMESERVER      stand base URL
#     STAND_ACCOUNTS_FILE   credentials file (written by stand_accounts.sh)
#     STAND_WIN_EXE_DIR     guest directory holding the release barechat.exe
#     STAND_LINUX_BUNDLE    host directory of the Linux release bundle (side B)
#     STAND_OUT             host directory; each run gets its own subdirectory
#                           (UTC time and pid) for frames, log and steps.tsv
#     BC_GUEST_DOMAIN, BC_GUEST_RUN_AS   as for the guest_* commands
#   optional: STAND_SYNC_WAIT seconds for the peer's sync (default 25)
#     STAND_PAIR_SUFFIX     name suffix of the already registered pair of
#                           accounts; REQUIRED, the run fails at the start
#                           without it (the scenario never registers accounts)
# output:
#   one line per step, `OK <step>`, `SKIP <step> <reason>` or `FAIL <step>
#   <reason>`, then the one summary line `SCENARIO: OK steps=N [skipped=K]` or
#   `SCENARIO: FAIL step=<name> <reason> [skipped=K] [other_failed=M]`;
#   step=<name> is always the FIRST failed step; M counts the failed steps
#   after it. A failure no longer stops the run: PLAN (next to BLOCKS) gives
#   every step the steps it needs, and a step whose needs did not pass is not
#   run but a `SKIP <step> needs <first failed step>` row; independent steps
#   still run. After a failed step that can leave the app in an unknown state
#   the app is reset (relaunched, signed in by its saved session, the room
#   open again); the reset is no row, and a reset that fails skips the rest
#   (`reset failed after <step>: <reason>`). net_restore always runs once
#   net_cut ran;
#   exit 0/1; steps.tsv in the run directory (the line ends `table=<path>`): step, result, frame path (a frame is
#   taken for every step, a step without its own gets one of side A), ms (the
#   milliseconds a step measured, empty for the others: restart = relaunch ->
#   room listed, restart_history = relaunch -> both texts of the history seen)
# sideEffects:
#   - registers no accounts: the fixed existing pair is signed in
#   - drives the app in the guest (closes it first; if a session is found it
#     is signed out through the menu, the way a user would)
#   - starts and stops a Linux client on a free private display it picks
#     itself; only its own Xvfb (by pid) is ever stopped
#   - the network cut is only inside the guest and reversible: one outbound
#     Windows Firewall block rule for the stand address, removed in a finally
#     whatever happens and checked to be gone; if it is not gone the line is
#     `SCENARIO: FAIL cleanup firewall`
#   - writes frames, steps.tsv and a log under STAND_OUT (mode 700)
# usedBy: [operators, build runners]
# END_STAND_SCENARIO_MODULE
"""Windows sign-in scenario; see the module header."""
import os
import ipaddress
import json
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from urllib.parse import quote, urlparse

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "scenario"))
import run_core  # noqa: E402   the run machinery the three harnesses share
import peer_core  # noqa: E402   the one set of peer (second client) Matrix HTTP verbs
import room_details_core  # noqa: E402   the one path that opens the room details (room_details.json)
import expect_core  # noqa: E402   texts, waits, verdicts of the net/edit/preview steps (message_texts.json)
import stand_agent  # noqa: E402
import stand_media  # noqa: E402
import guest_agent as _guest_agent  # noqa: E402   its counters of this process's guest calls


def guest_agent_snapshot():
    return _guest_agent.exec_snapshot()


# CONTRACT: snapshot -> ({kind: guest-exec calls}, agent calls) this process made since
def guest_agent_since(snap):
    return _guest_agent.exec_since(snap)

REQUIRED_ENV = ("STAND_HOMESERVER", "STAND_ACCOUNTS_FILE", "STAND_WIN_EXE_DIR",
                "STAND_LINUX_BUNDLE", "STAND_OUT", "BC_GUEST_DOMAIN",
                "BC_GUEST_RUN_AS")

# The message-operation steps (edit, reply, reactions) come from the one list the three stand harnesses share:
# tool/scenario/message_steps.json; windows_blocks says which of them sit in which block.
with open(os.path.join(HERE, "..", "scenario", "message_steps.json"), encoding="utf-8") as _mf:
    _MSG = json.load(_mf)
_MSG_NAME = {s["name"]: s["platform_names"]["windows"] for s in _MSG["steps"] if "windows" in s["platform_names"]}


def _msg_block(block):
    return tuple(_MSG_NAME[n] for n in _MSG["platform_order"]["windows"] if n in _MSG["windows_blocks"][block])


# Order of the scenario; the runner and the tests share this one list.
BLOCKS = (
    ("signin", ("keep_awake", "reset_app", "stand_reach", "login")),
    ("messages", ("chat_list", "chat_open", "encrypt", "b_join", "recv_ba",
                  "send_ab") + _msg_block("messages") + ("settings",)),
    ("restart", ("unread_before_restart", "restart",
                 "e2ee_preview_after_restart", "restart_history")),
    ("reconnect", ("net_cut", "b_send_offline", "net_restore",
                   "recv_after_restore", "send_after_restore")),
    ("reaction", _msg_block("reaction")),
)
STEPS = tuple(s for _, names in BLOCKS for s in names)
# What each step needs, the runner (run_steps) reads only this table.
#   needs         steps that must have PASSED, else the step is a SKIP row
#                 "needs <root>" (the root is the first failed step of the
#                 chain) and is not called;
#   after_attempt steps that must have been RUN (passed or failed, not
#                 skipped); the step does not need them to pass;
#   always        runs whatever else failed or was skipped, also after a
#                 failed reset (it is a cleanup), but only after_attempt;
#   dirty         a failure of the step leaves the app in a state nobody
#                 knows (open dialog, menu, half typed text, wrong screen), so
#                 the runner resets the app before the next step;
#   room          the step expects the scenario room open on screen: if any
#                 step since the last reset failed without a reset or was
#                 skipped, the screen is not known and a reset comes first.
# Reset policy (Scenario.reset_to_known): every step that drives the app UI
# is dirty, because a failure there can leave anything on screen and a later
# independent step would then fail on that, not on its own defect. Not dirty
# are the steps that do not touch the app's screen (keep_awake, stand_reach,
# reset_app, b_join: side B only, net_cut, b_send_offline: B sends, A is only
# photographed, net_restore) and e2ee_reaction, whose screen the withdraw
# step is meant to see as the failure left it.
_e = run_core.entry   # the entry format of the step table is the shared one (tool/scenario/run_core.py)


PLAN = {
    "keep_awake": _e(dirty=False),
    # the guest tools need an unlocked session 1
    "reset_app": _e(("keep_awake",), dirty=False),
    "stand_reach": _e(dirty=False),
    # a stale firewall rule (reset_app) or an unreachable stand fails sign-in
    "login": _e(("reset_app", "stand_reach")),
    "chat_list": _e(("login",)),
    "chat_open": _e(("chat_list",)),     # the room row made by chat_list
    "encrypt": _e(("chat_open",)),
    # side B joins the room chat_list made; B's UI only, A's screen untouched
    "b_join": _e(("chat_list",), dirty=False),
    # b_join: B's API view of the room is the evidence of every send/receive
    # step; encrypt: the room is encrypted from here on
    "recv_ba": _e(("chat_open", "encrypt", "b_join")),
    # A learns that B joined only from B's first message, and only then
    # shares its Megolm session with B: send_ab reads after recv_ba
    "send_ab": _e(("chat_open", "encrypt", "b_join", "recv_ba")),
    "edit": _e(("chat_open", "b_join")),
    # replies to the bubble "hello from B" of recv_ba
    "reply": _e(("chat_open", "encrypt", "b_join", "recv_ba")),
    "settings": _e(("chat_open",)),      # clicks back out of the open room
    "unread_before_restart": _e(("chat_open", "b_join")),
    # relaunch, then the room row must be in the list (made by chat_list);
    # independent of every message step
    "restart": _e(("chat_list",)),
    # the preview reads B's unread probe, the last message before the restart
    "e2ee_preview_after_restart": _e(("restart", "unread_before_restart")),
    # both texts of the history come from recv_ba and send_ab
    "restart_history": _e(("restart", "recv_ba", "send_ab")),
    # the reconnect block does not depend on the restart block: a failure
    # there is reset to the open room, and room=True resets before the cut if
    # a skipped step left the screen unknown
    "net_cut": _e(("chat_open",), dirty=False, room=True),
    "b_send_offline": _e(("net_cut", "chat_open", "b_join"), dirty=False),
    # the cleanup of net_cut: removes the firewall rule, whatever happened
    # (net_cut itself failing may have left a rule), also after a failed reset
    "net_restore": _e(dirty=False, always=True, after_attempt=("net_cut",)),
    "recv_after_restore": _e(("net_restore", "b_send_offline", "chat_open")),
    "send_after_restore": _e(("net_restore", "chat_open", "encrypt",
                              "b_join")),
    # the peer bubble it right-clicks is "offline from B", shown by
    # recv_after_restore; the reaction goes through the encrypted room
    "e2ee_reaction": _e(("chat_open", "encrypt", "b_join",
                         "recv_after_restore"), dirty=False, room=True),
    # runs after a FAILED reaction step (its known defect; what the withdraw
    # does to the app is a fact of its own) but not when it was skipped
    "e2ee_reaction_withdraw": _e(("chat_open",),
                                 after_attempt=("e2ee_reaction",)),
}
# The media steps (stand_media) in the order Scenario.steps appends them. They
# work in the open room against B's API view; the offline pair cuts and
# restores the network itself, so net_restore must have passed.
MEDIA_STEPS = (stand_media.STEP_NAMES + stand_media.SEND_STEP_NAMES
               + stand_media.OFFLINE_STEP_NAMES + stand_media.LARGE_STEP_NAMES)
for _n in MEDIA_STEPS:
    PLAN[_n] = _e(("chat_open", "b_join", "net_restore"), room=True)
# The agent-chat steps (stand_agent, STAND_AGENT=0 turns them off) sit after the restart block and
# before the network cut, like the Linux steps; each needs the one before it (the stub dies with
# the first failure); agent_return runs after any attempt and brings the app back to the room chat.
_prev = "chat_list"
for _n in stand_agent.STEP_NAMES:
    PLAN[_n] = _e((_prev,) if _n != "agent_return" else ("chat_open",))
    if _n != "agent_return":
        _prev = _n
PLAN["agent_return"]["after_attempt"] = ("agent_setup",)
ROOM_CLEANUP_STEP = "room_cleanup"   # extra row, never part of the verdict
# The guest must reach the stand before the app is launched; a slower first
# connect than this is an environment fault, not a sign-in defect.
REACH_CONNECT_MAX = 5.0
REACH_FILE = "preflight.txt"


# CONTRACT: -> PowerShell text of Get-UserSessionId (the explorer.exe rule)
def _guest_user_session_fn():
    import guest_agent
    return guest_agent.USER_SESSION_FN


# The console binding probe of stand_reach. The user session is the one the
# explorer rule finds (lowest SessionId > 0 with an explorer.exe); its qwinsta
# row is matched by that id. Prints S1=? when there is no user session,
# S1=console when attached, S1=Disc tscon=ok|fail (+ sess=<id> on fail).
def reach_console_ps():
    return (
        _guest_user_session_fn() +
        "$us = Get-UserSessionId\n"
        "if ($null -eq $us) { 'S1=?'; return }\n"
        '$q = (qwinsta) -join "`n"\n'
        "$row = '(?m)\\s' + $us + '\\s+(Диск|Disc)\\s*$'\n"
        "if ($q -match $row) {\n"
        "  tscon $us /dest:console 2>&1 | Out-Null\n"
        "  Start-Sleep -Seconds 2\n"
        '  $r = (qwinsta) -join "`n"\n'
        "  if ($r -match $row)"
        " { 'S1=Disc tscon=fail sess=' + $us } else { 'S1=Disc tscon=ok' }\n"
        "} else { 'S1=console' }\n")
FW_PREFIX = "bc-scn-"   # prefix of the one guest firewall rule of a run

# No screen point of an app control is fixed: every control is found by UI
# Automation (A) or AT-SPI (B), by AutomationId or by its l10n name.
# overflow-menu items are found by UI Automation (uia_reader.MENU_ITEMS kinds:
# AutomationId, or the l10n name in both locales)
MENU_NEW_GROUP_LABEL = "new_group"
MENU_SETTINGS_LABEL = "settings"
MENU_LOGOUT_LABEL = "logout"
MENU_CLOSE_WAIT = 1.5         # grace after an item click before the closed-check
MENU_SAME_SPOT = 40           # px: item still at its menu spot means the menu is open
# The sign-in fields are never fixed points: find_login_fields locates each on
# the frame by its label (the form moves with the layout and with the plain-HTTP
# warning line). LOGIN_FIELD_INSET is how far the text area of a field lies
# inside its box (left, top, right, bottom), measured on frame 01c of a real
# run: the server field has an icon on the left, the password field an eye on
# the right, a floating label sits on the top border.
# Flutter needs a moment after a click to focus a text field; keys sent at once
# are lost (real run 20261122T173250Z: 15 chars sent, username field empty).
FIELD_FOCUS_SETTLE = 1.0
LOGIN_FIELD_INSET = {"server": (44, 9, -5, -5), "user": (4, 8, -5, -4),
                     "password": (4, 8, -55, -7)}
LOGIN_FIELD_NAMES = {"server": "homeserver", "user": "username",
                     "password": "password"}
PARK_POINT = (200, 400)   # empty page area: the pointer leaves the form
FOCUS_TRIES = 3
TYPE_TRIES = 2   # typing + read-back rounds of type_and_verify
GROUP_NOT_CREATED = "; the group was not created"
PROBE_REFUSED = "password field not focused; password not typed"
ENCRYPT_ENABLE_TRIES = 3   # enable presses, each judged by the frame read
ENCRYPT_SETTLE_CAP = 45    # s to wait for the enable request to answer
ENCRYPT_SETTLE_POLL = 3    # s between frame reads while it is in flight
# A right click on a peer bubble opens NO PopupMenu: it opens a white pill
# toolbar above the bubble's top-left, with 5 coloured emoji and then dark
# grey icons: the reply arrow FIRST, after it a forum icon (reply privately,
# opens a DM) and a copy icon. MEASURED on frame 10b-toolbar-a of run
# 20261122T203933Z (1280x720): bubble about x 306..411 y 310..400, pill about
# x 241..417 y 288..318, emoji centres x ~259,290,321,352,382 at y 303, arrow
# centre about (411, 303); since master 000c2e48 the pill is unclipped and the
# forum icon (~435) and copy icon (~459) follow the arrow. There is no "Ответить" text; find_reply_arrow
# locates the arrow by pixels, there is no fixed offset.
HEADER_BOX = (60, 20, 700, 100)      # A: room name in the chat header
# Side B (Linux client) is read and driven through AT-SPI only, by the needles
# tool/linux/wl_scenario.sh proves (search_needle, composer_needle,
# accept_needle, the room row = the room's name). Every call goes through
# Scenario.b_sem: `wl_semantics.py <verb> --pid <B's app pid>` with B's DISPLAY.
# --pid takes the session bus from /proc/<pid>/environ: the app's own
# dbus-run-session bus that stand_session.sh made, with the AT-SPI bridge on
# (b_start_env: GTK_MODULES=gail:atk-bridge, NO_AT_BRIDGE unset).
# the chat list's search field is found by its accessible id, from the file the three harnesses share
with open(os.path.join(HERE, "..", "scenario", "search_steps.json"), encoding="utf-8") as _sf:
    _SEARCH = json.load(_sf)
B_SEARCH_ID = _SEARCH["field_id"]
# Side B is the LINUX app: its search field is found the way field_locator.linux says (by accessible name, ATK carries
# no Semantics id), through the one reader the harnesses share, never by B_SEARCH_ID unless the file says "id".
import search_locator  # noqa: E402


def search_flows():
    """The shared search flows this harness runs: [{name, needle_source, expected, step}], in the file's order."""
    return [{"name": f["name"], "needle_source": f["needle_source"], "expected": f["expected"],
             "step": f["platform_names"]["windows"]} for f in _SEARCH["flows"] if "windows" in f["platform_names"]]


B_COMPOSER_NEEDLE = r"^(сообщение|message|добавьте подпись|add a caption)"
B_ACCEPT_NEEDLE = r"^(принять|accept)\b"
B_GTK_MODULES = "gail:atk-bridge"
B_SEM_TIMEOUT = 30           # seconds one wl_semantics.py call may take
# B's send button has no fixed point: it is found by its accessible name
# (lib/barechat/ui/widgets/chat_input.dart BCInputBar Semantics label =
# l10n.send: lib/l10n/intl_en.arb "send" = Send, intl_ru.arb "send" =
# Отправить) over AT-SPI (tool/linux/wl_semantics.py find --rects)
B_SEND_NAME = r"(?m)^(Отправить|Send)$"
WL_SEMANTICS = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            "..", "linux", "wl_semantics.py")
B_START_WAIT = 30            # seconds side B's window may take to appear
LOGIN_WAIT = 60              # seconds a sign-in may take after the password
LOGIN_POLL = 3               # seconds between frames while it does
STEP_WAIT = 45               # seconds a screen may take to show a step's result
HELD_READ_MAX = 3.0          # s a UIA read stays the click's tree when no input went to the app since (see held_nodes)
STEP_POLL = 3                # seconds between frames while it does
B_SYNC_WAIT = 120            # bound on side B's first list sync: measured
                             # ~60 s with 60 rooms and 17 invites (run
                             # 20261128T153525Z), so twice that as headroom
# Words of an error under the form (heuristic, rus/eng); the message is the
# tree text around the first of them, login masked.
LOGIN_ERROR_WORDS = ("неверн", "ошибк", "не удалось", "отклонен", "invalid",
                     "incorrect", "error", "forbidden", "failed",
                     "что-то пошло не так", "проверьте адрес",
                     "не ответил вовремя")
# The withdrawn message must not turn into a redaction bubble: its text is
# chatViewMessageRemovedLabel (en "Message removed", ru "Сообщение удалено"),
# read from the accessible names (deleted_words), plus the older wording.
DELETED_WORDS_OLD = ("сообщение удалено", "message deleted")
REACT_PEER_TEXT = expect_core.text("net_peer_text", "windows")   # B's last message before e2ee_reaction
UNREAD_PROBE = "unread probe"        # text side B sends; + the run id
RESTART_POLL = 0.5                   # seconds between frames, restart block only
STALE_PREVIEWS = tuple(expect_core.texts_list("stale_previews", "windows"))
PASSWORD_STEP = "guest_password_absent"   # last row of the table, after cleanup


# CONTRACT: raised by a step -> run_steps -> FAIL line naming the step
USER_PREFIX = "bc_win_"   # accounts of this scenario, through stand_accounts.sh


class StepFail(Exception):
    """A step's check failed; the message is the reason."""


class StepSkip(Exception):
    """A step has nothing to do in this setup; the message is the reason."""


# CONTRACT: environ -> dict of required settings, or StepFail naming the gaps
def load_config(environ):
    """Required settings from the environment; nothing is defaulted."""
    missing = [k for k in REQUIRED_ENV if not environ.get(k, "").strip()]
    if missing:
        raise StepFail("not set: " + ", ".join(missing))
    cfg = {k: environ[k].strip() for k in REQUIRED_ENV}
    cfg["sync_wait"] = int(environ.get("STAND_SYNC_WAIT", "25"))
    cfg["pair"] = environ.get("STAND_PAIR_SUFFIX", "").strip()
    if not cfg["pair"]:
        raise StepFail("STAND_PAIR_SUFFIX is not set: the scenario needs "
                       "the fixed existing pair of accounts and never "
                       "registers new ones")
    return cfg


# Xvfb always writes its lock and socket under /tmp, whatever TMPDIR says
X_DIR = "/tmp"


# CONTRACT: display number -> the X lock file / socket path of that display
def x_lock(n):
    return os.path.join(X_DIR, f".X{n}-lock")


def x_socket(n):
    return os.path.join(X_DIR, ".X11-unix", f"X{n}")


# CONTRACT: (taken-check, first, last) -> ":N" for the first display number
#   with no lock file and no socket, or StepFail when none is free
def free_display(taken, first=200, last=299):
    for n in range(first, last + 1):
        if not taken(x_lock(n)) and not taken(x_socket(n)):
            return f":{n}"
    raise StepFail("no free display number")


# CONTRACT: (display, lock text, cmdline bytes) -> pid of OUR Xvfb, else None
def own_xvfb_pid(display, lock_text, cmdline):
    """The lock file names the pid; trust it only when that pid is Xvfb on
    this very display, so a foreign server is never matched."""
    pid = lock_text.strip()
    if not pid.isdigit():
        return None
    words = cmdline.replace(b"\0", b" ").decode("utf-8", "replace").split()
    if len(words) >= 2 and os.path.basename(words[0]) == "Xvfb" \
            and words[1] == display:
        return int(pid)
    return None


# CONTRACT: pid -> start time ticks from /proc, or None when there is no such process
def proc_start(pid):
    try:
        with open(f"/proc/{pid}/stat", "rb") as fh:
            f = fh.read().rsplit(b") ", 1)[1].split()
        return None if f[0] == b"Z" else f[19]   # a zombie is already gone
    except (OSError, IndexError):
        return None


# CONTRACT: {pid: start ticks}, grace seconds -> pids still alive; only a pid
# whose start time is still the recorded one is signalled (TERM, then KILL)
def stop_recorded(owned, grace=3.0, sleep=time.sleep):
    def ours():
        return [p for p, t in owned.items() if t and proc_start(p) == t]
    for sig in (signal.SIGTERM, signal.SIGKILL):
        for pid in ours():
            try:
                os.kill(pid, sig)
            except OSError:
                pass
        end = time.time() + (grace if sig == signal.SIGTERM else 1.0)
        while ours() and time.time() < end:
            sleep(0.1)
    return ours()


# CONTRACT: stand base URL -> the IP literal of its host, or StepFail
def stand_address(url):
    """The rule blocks an address; the guest has no name service to rely on."""
    host = urlparse(url).hostname or ""
    try:
        return str(ipaddress.ip_address(host))
    except ValueError:
        raise StepFail("the stand address is not an IP literal")


# CONTRACT: (rule name, address|None) -> PowerShell that blocks (address) or
#   removes (None) the rule and prints rules=<how many exist by that name>
def fw_script(name, address=None):
    n = "'" + name.replace("'", "''") + "'"
    count = ("Write-Output ('rules=' + @(Get-NetFirewallRule -DisplayName "
             + n + " -ErrorAction SilentlyContinue).Count)")
    if address is None:
        return ("Remove-NetFirewallRule -DisplayName " + n
                + " -ErrorAction SilentlyContinue\n" + count + "\n")
    return ("$ErrorActionPreference = 'Stop'\n"
            "New-NetFirewallRule -DisplayName " + n + " -Direction Outbound "
            "-Action Block -RemoteAddress '" + address + "' -Profile Any "
            "-Enabled True | Out-Null\n" + count + "\n")


from guest_tcp_cut import tcp_close_script, tcp_close_result  # noqa: E402


# CONTRACT: rule-name prefix -> PowerShell that removes every rule whose
#   DisplayName starts with it and prints rules=<how many are left by it>
def fw_sweep_script(prefix):
    n = "'" + (prefix + "*").replace("'", "''") + "'"
    return ("Get-NetFirewallRule -DisplayName " + n
            + " -ErrorAction SilentlyContinue | Remove-NetFirewallRule"
            + " -ErrorAction SilentlyContinue\n"
            "Write-Output ('rules=' + @(Get-NetFirewallRule -DisplayName "
            + n + " -ErrorAction SilentlyContinue).Count)\n")


# CONTRACT: PowerShell output -> number after the last rules=, or None
def fw_count(text):
    found = re.findall(r"rules=(\d+)", text or "")
    return int(found[-1]) if found else None


# purpose: The one-line guest command for the warm-up request sent right
# before the sign-in Enter: curl to the homeserver versions URL, printing
# "<http_code> <time_connect> <time_total>". Holds no account data.
# intent: The guest's first request over a cold path (ARP entry absent) has
# stalled for tens of seconds; warming it just before Enter keeps that stall
# out of the sign-in wait. The short --max-time keeps a dead path cheap.
WARMUP_MAX_TIME = 10


def warmup_command(homeserver):
    url = homeserver.rstrip("/") + "/_matrix/client/versions"
    return ('curl.exe -s -o NUL -w "%{http_code} %{time_connect} '
            f'%{{time_total}}" --max-time {WARMUP_MAX_TIME} {url}')


# CONTRACT: "LOCKED=<n>" line (LogonUI processes in session 1), "LOCKAPP=<n>"
# line (LockApp processes in session 1: the clock lock screen runs no LogonUI)
# plus curl -w output "<http_code> <time_connect> <time_total>" -> the env:
# failure reason, or "" when the session is open and the stand answered 200
# with a quick connect
def reach_verdict(text):
    locked = re.search(r"^LOCKED=(\d+)\s*$", text or "", re.M)
    if locked and int(locked.group(1)) > 0:
        return "env: guest session locked (LogonUI running)"
    lockapp = re.search(r"^LOCKAPP=(\d+)\s*$", text or "", re.M)
    if lockapp and int(lockapp.group(1)) > 0:
        return "env: guest session locked (LockApp running)"
    lines = [ln.strip() for ln in (text or "").splitlines() if ln.strip()]
    m = re.fullmatch(r"(\d{3}) ([\d.,]+) ([\d.,]+)", lines[-1]) if lines else None
    if not m:
        shown = " ".join((text or "").split())[:80] or "no output"
        return f"env: stand unreachable from guest (curl: {shown})"
    code, connect = m.group(1), float(m.group(2).replace(",", "."))
    if code != "200":
        return f"env: stand unreachable from guest (http {code})"
    if connect > REACH_CONNECT_MAX:
        return f"env: stand unreachable from guest (connect {connect:.1f}s)"
    return ""


# CONTRACT: (name -> callable) in order -> (ok, steps done, failed name, reason)
class RunResult(tuple):
    """(ok, done, first failed step, its reason); other_failed counts the
    failed steps after the first one."""
    other_failed = 0


def run_steps(steps, plan=None, reset=None, on_skip=None):
    """Run the steps in order under the PLAN table (default PLAN): a step
    whose needs did not pass is not called, on_skip(name, "needs <root>")
    records it; after a failed dirty step reset(passed names) brings the app
    back to the known state (the reset is no step row); when the reset fails
    every later step, except the "always" ones, is skipped with "reset failed
    after <step>: <reason>". The result names the FIRST failed step."""
    # The rules (skip on a failed need, reset between independent steps, the dead-reset rule) are
    # tool/scenario/run_core.py's; this only says how a Windows step is called.
    def call(name, fn):
        try:
            fn()
            return True, ""
        except StepFail as exc:
            return False, str(exc)
        except Exception as exc:   # any other error is a failed step, not a crash
            return False, f"{type(exc).__name__}: {exc}"

    out = run_core.run_steps(
        steps, PLAN if plan is None else plan, call, on_skip or (lambda name, reason: None),
        reset=(lambda after, passed: reset(passed)) if reset else None, reset_needs=("login",))
    if out.fails:
        res = RunResult((False, out.done, out.fails[0][0], out.fails[0][1]))
        res.other_failed = len(out.fails) - 1
        return res
    return RunResult((True, out.done, "", ""))


# CONTRACT: run_steps result, number of skipped steps, number of further failed
# steps -> the one summary line
def summary_line(ok, done, failed, reason, skipped=0, other_failed=0):
    return run_core.summary_line(ok, done, failed, reason, skipped, other_failed)


def b_start_env(env):
    """Environment of B's start: the AT-SPI bridge on (GTK_MODULES carries
    atk-bridge, NO_AT_BRIDGE is gone), the way tool/linux/wl_scenario.sh
    app_start starts the app."""
    out = {k: v for k, v in env.items() if k != "NO_AT_BRIDGE"}
    out["GTK_MODULES"] = B_GTK_MODULES
    return out


def arb_regex(*keys, anchor=True):
    """Regex over the l10n texts of the keys in every stand locale (a
    placeholder string cut at its first "{"): the accessible name the app
    builds, matched case-insensitively by wl_semantics.py --regex."""
    import uia_reader
    names = []
    for key in keys:
        names += [n for n in uia_reader.arb_names(key) if n not in names]
    return ("^" if anchor else "") + "(" + "|".join(
        re.escape(n) for n in names) + ")"


def b_room_needle(room):
    """The room's row on B: its accessible name is the room's name (plus
    ", <disambiguator>" when two rooms share it)."""
    return "^" + re.escape(room) + r"(,|\n|$)"


def _arb_names(key):
    import uia_reader
    return tuple(uia_reader.arb_names(key))


def deleted_words():
    """Lower-case words of a removed-message bubble, en and ru."""
    import uia_reader
    return DELETED_WORDS_OLD + tuple(
        uia_reader.arb_names("chatViewMessageRemovedLabel"))


class _LoginNeedles(dict):
    """B's sign-in field needles, built from the l10n labels on first use:
    server loginHomeserverFieldLabel (login.dart:1776), user
    loginUsernameFieldLabel (:1893), password `password` (:1930)."""
    KEYS = {"server": "loginHomeserverFieldLabel",
            "user": "loginUsernameFieldLabel", "password": "password"}

    def __missing__(self, name):
        self[name] = arb_regex(self.KEYS[name])
        return self[name]


B_LOGIN_NEEDLES = _LoginNeedles()


# CONTRACT: (check, timeout, interval, clock, sleep) -> True once check() holds
def poll(check, timeout, interval=5, clock=time.time, sleep=time.sleep):
    """Call check() until it is true or the time is up (always tries once)."""
    end = clock() + timeout
    while True:
        if check():
            return True
        if clock() >= end:
            return False
        sleep(interval)


# CONTRACT: (tree text, needle) -> needle is in the text, case and spacing folded
def contains(text, needle):
    fold = lambda s: re.sub(r"\s+", " ", s.lower()).strip()
    return fold(needle) in fold(text)


# the empty B composer may report the placeholder «Сообщение» as its text
COMPOSER_HINT = "сообщение"


def composer_empty(seen):
    """Composer text (AT-SPI) -> True when the field provably holds nothing:
    the read is empty or is only the placeholder (a partial read of typed
    text is never "empty", so a retype never overwrites real content)."""
    text = seen.strip().lower()
    return not text or contains(text, COMPOSER_HINT)


# CONTRACT: (/messages chunk, ids known before) -> the events that are new
def new_events(chunk, known):
    """Events of the chunk whose id was not seen before the reaction."""
    return [e for e in chunk if e.get("event_id") not in known]


# CONTRACT: A's new events of the room -> True when one is the reply: an
#   encrypted event (the content is not readable by the server API), or a
#   readable one whose body holds "reply from A"
def reply_event_arrived(events):
    for e in events:
        if e.get("type") == "m.room.encrypted":
            return True
        if "reply from a" in str(e.get("content", {}).get("body", "")).lower():
            return True
    return False


# CONTRACT: (new events, sender id of A) -> reasons the reaction was not sent
#   encrypted, empty when it was; point 1 of the reaction gate
def reaction_wire_problems(events, sender):
    """A's new events on the wire: no open m.reaction, some m.room.encrypted."""
    mine = [e for e in events if e.get("sender") == sender]
    out = []
    if any(e.get("type") == "m.reaction" for e in mine):
        out.append("point 1: A sent an open m.reaction into the encrypted room")
    if not any(e.get("type") == "m.room.encrypted" for e in mine):
        out.append("point 1: no m.room.encrypted from A among the new events")
    return out


# CONTRACT: set of (x, y) cells -> list of 4-connected components, each as
#   (min x, min y, max x, max y, cell count)
def components(cells, step=1):
    seen, out = set(), []
    for start in cells:
        if start in seen:
            continue
        seen.add(start)
        stack, x0, y0, x1, y1, n = [start], start[0], start[1], start[0], start[1], 0
        while stack:
            x, y = stack.pop()
            n += 1
            x0, x1, y0, y1 = min(x0, x), max(x1, x), min(y0, y), max(y1, y)
            for nb in ((x + step, y), (x - step, y), (x, y + step),
                       (x, y - step)):
                if nb in cells and nb not in seen:
                    seen.add(nb)
                    stack.append(nb)
        out.append((x0, y0, x1, y1, n))
    return out


def _node_box(res):
    """(node, why) of a uia_reader lookup -> (box, why)."""
    node, why = res
    return (node["box"] if node is not None else None), why


def _centre(box):
    import uia_reader
    return uia_reader.node_point({"box": box})


GROUP_FIELD_LABELS = {"name": "Room name", "invite": "Invite users"}


# CONTRACT: guest output of APP_STATE_PS -> (alive, responding)
def parse_app_state(text):
    m = re.search(r"BCPROC (\d+) ?(.*)", text)
    if not m or int(m.group(1)) == 0:
        return False, False
    return True, "False" not in m.group(2)


APP_STATE_PS = (
    "$p = @(Get-Process -Name barechat -ErrorAction SilentlyContinue)\n"
    "'BCPROC ' + $p.Count + ' ' + (($p | ForEach-Object "
    "{ [string]$_.Id + ':' + [string]$_.Responding }) -join ',')\n")

CRASH_PS = """\
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$since = [datetime]::ParseExact(@SINCE@, 'yyyy-MM-dd HH:mm:ss', $null)
'GUEST LOCAL ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
Get-WinEvent -FilterHashtable @{LogName='Application'; Id=1000,1001; StartTime=$since} -ErrorAction SilentlyContinue |
  Where-Object { $_.Message -match 'barechat' } | Sort-Object TimeCreated | ForEach-Object {
  'EVENT ' + $_.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss') + ' Id ' + $_.Id
  $_.Message }
foreach ($d in 'C:\\ProgramData\\Microsoft\\Windows\\WER\\ReportArchive', 'C:\\ProgramData\\Microsoft\\Windows\\WER\\ReportQueue') {
  Get-ChildItem -LiteralPath $d -Directory -Filter '*barechat*' -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -ge $since } | ForEach-Object {
    'WER ' + $_.FullName + ' ' + $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
    Get-Content -LiteralPath (Join-Path $_.FullName 'Report.wer') -ErrorAction SilentlyContinue } }
'DONE'
"""


# CONTRACT: ([name, ticks] of left-over files, run start ticks|None) ->
#   ("", "") when nothing is left; else (fail_reason, warning). Files of this
#   run fail the gate (the run's typed password must not linger); files older
#   than the run start are reported as a warning only, so one file a dead
#   guest process keeps locked (sharing violation, retention exit 2) cannot
#   redden every later tick forever.
def password_files_status(left, start):
    if not left:
        return "", ""
    old = [n for n, t in left if start is not None and int(t) < start]
    now = [n for n, t in left if n not in old]
    fail = ("input files of this run: " + ", ".join(now)) if now else ""
    warn = ("earlier input files, from before this run: " + ", ".join(old)) if old else ""
    return fail, warn


def password_files_reason(left, start):
    fail, warn = password_files_status(left, start)
    return "; ".join(p for p in (fail, warn) if p)


# CONTRACT: preview text of a room row (UIA) -> the preview shows no last message
def preview_is_empty(text):
    return any(contains(text, s) for s in STALE_PREVIEWS)


def homeserver_host(url):
    """Host part of a homeserver address: no scheme, port or path."""
    rest = url.strip().split("://", 1)[-1]
    return rest.split("/", 1)[0].rsplit(":", 1)[0].lower()


def host_in_text(host, text):
    """The host (ip digits and dots, or a name) is in the text of the
    homeserver field."""
    return bool(host) and host in text.lower().replace(" ", "")


def app_log_files(run, launches):
    """Output files of this cycle's launches, in launch order: every launch
    (the first and each restart) has its own pair, named by the run id and
    the launch index, so a file of an earlier cycle is never in the list."""
    return [f"barechat-app-{run}_{n}-{kind}.txt"
            for n in range(1, launches + 1) for kind in ("stdout", "stderr")]


def semtrace_guest_files(run, launches):
    """[(guest file name, host file name)] of each launch's semantics trace."""
    return [(f"barechat-app-{run}_{n}-semtrace.txt", f"semtrace-{run}_{n}.txt")
            for n in range(1, launches + 1)]


def semtrace_summary(text, host_name):
    """(summary line, up to 5 violation lines) of a semantics trace text.
    U lines are updates, V lines the app's verdicts (violations)."""
    updates = 0
    viol = []
    for line in text.splitlines():
        if line.startswith("U "):
            updates += 1
        elif line.startswith("V "):
            viol.append(line)
    first = viol[0][:300] if viol else "-"
    summary = (f"semantics trace: {host_name} updates={updates} "
               f"violations={len(viol)} first={first}")
    return summary, ["semantics violation: " + v[:300] for v in viol[:5]]


def mask_app_log(text):
    """The app's own output with every login masked: the scenario's
    mask_logins, then any other test-account shape as <L>."""
    return re.sub(r"b[ce]_[a-z]+_[a-z0-9]+", "<L>", mask_logins(text))


_ANSI = re.compile(r"\x1b\[[0-9;]*m")
DECRYPT_MARKERS = ("failed to decrypt", "can't find the room key", "withheld")
_LOG_TS = re.compile(
    r"^\W{0,2}(\d{4})-(\d\d)-(\d\d)[T ](\d\d):(\d\d):(\d\d)(\.\d+)?")


def recv_diagnosis(log_text, since, event_id, sender):
    """A's app output after `since` (epoch seconds) -> the FAIL-note fields
    (decrypt_errors_after_send, a_log_mentions_event, cause). A line counts
    as after the send when it, or the last timestamped line above it (ISO
    prefix, read as UTC), is not before `since`; a line with no timestamp
    above it counts as before."""
    import calendar
    errors, mention, cur = 0, False, None
    for line in log_text.splitlines():
        # the app's tracing output colours its fields: ESC[2m before the timestamp
        line = _ANSI.sub("", line)
        m = _LOG_TS.match(line)
        if m:
            y, mo, d, h, mi, sec = (int(x) for x in m.groups()[:6])
            cur = calendar.timegm((y, mo, d, h, mi, sec, 0, 0, 0)) + (
                float(m.group(7)) if m.group(7) else 0.0)
        if cur is None or cur < since:
            continue
        low = line.lower()
        if any(k in low for k in DECRYPT_MARKERS):
            errors += 1
        if (event_id and event_id in line) or (sender and sender in line):
            mention = True
    return (f"decrypt_errors_after_send={errors} "
            f"a_log_mentions_event={'yes' if mention else 'no'} "
            f"cause={'decrypt' if errors else 'not_shown'}")


B_SHARE_MARKERS = ("room_key_share:", "recipient_refresh:",
                   "members_without_devices:", "zero_recipient_devices:",
                   "otk-refill:")


def b_share_lines(log_text, since, limit=4):
    """B's core log (stand.log) -> the last `limit` room-key-share lines at
    or after `since` (same timestamp rule as recv_diagnosis: a line with no
    timestamp above it counts as before), each cut from its marker to the
    line end, 160 chars, masked; joined with " | ", or "none"."""
    import calendar
    found, cur = [], None
    for line in log_text.splitlines():
        line = _ANSI.sub("", line)
        m = _LOG_TS.match(line)
        if m:
            y, mo, d, h, mi, sec = (int(x) for x in m.groups()[:6])
            cur = calendar.timegm((y, mo, d, h, mi, sec, 0, 0, 0)) + (
                float(m.group(7)) if m.group(7) else 0.0)
        if cur is None or cur < since:
            continue
        at = [i for i in (line.find(k) for k in B_SHARE_MARKERS) if i >= 0]
        if at:
            found.append(mask_app_log(line[min(at):][:160]))
    return " | ".join(found[-limit:]) if found else "none"


def mask_logins(text):
    """Every login-shaped word of the text becomes <login>."""
    return re.sub(r"\b\w{2}_win_\w+", "<login>", text)


def signin_state(form_open, text):
    """(form is open, text of the screen) after the password was sent ->
    (state, detail): "gone" (no form), "error" (an error text on the form;
    detail is its masked snippet), "progress" (the server-confirmed line
    shows, the button spins) or "form". The text is the names of the app's
    accessibility tree (UIA for A, AT-SPI for B)."""
    if not form_open:
        return "gone", ""
    low = text.lower()
    for word in LOGIN_ERROR_WORDS:
        at = low.find(word)
        if at >= 0:
            snippet = " ".join(text[max(0, at - 20):at + 80].split())
            return "error", mask_logins(snippet)
    if contains(text, "подтверждено"):
        return "progress", ""
    return "form", ""


# START_SCENARIO_ROOM_NAME
# purpose: Room name of one scenario run, unique across days.
# CONTRACT: time.struct_time -> "scen-<DDHHMMSS>", one word of digits and
#   one hyphen. The day of the month is in it because the fixed account pair
#   keeps every earlier run's room on the server: HHMMSS alone met an older
#   room started at the same second of another day. Local time, like run.
def scenario_room_name(now):
    return time.strftime("scen-%d%H%M%S", now)
# END_SCENARIO_ROOM_NAME


# Session-0 script: this run's own exe only (full path, case-insensitive).
STOP_APP_PS = r"""
$exe = @EXE@
$mine = @(Get-CimInstance Win32_Process | Where-Object {
    $_.ExecutablePath -and
    ($_.ExecutablePath.Replace('/', '\').ToLower() -eq $exe) })
foreach ($p in $mine) {
    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
$end = (Get-Date).AddSeconds(10)
do {
    $alive = @($mine | Where-Object {
        Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue })
    if ($alive.Count -eq 0) { break }
    Start-Sleep -Milliseconds 300
} while ((Get-Date) -lt $end)
foreach ($p in $mine) {
    if (Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue) {
        Write-Output "LEFT $($p.ProcessId)" }
    else { Write-Output "STOPPED $($p.ProcessId)" } }
"""


# The startup error screen (lib/barechat/startup_error_app.dart), seen by
# semantics only. Names are the l10n strings: startupResetButton
# (intl_ru.arb:3176 / intl_en.arb:4746), retry (intl_ru.arb:2185 /
# intl_en.arb:3240), startupErrorTitle (intl_ru.arb:3174 / intl_en.arb:4743),
# startupStoreKeyUnavailable (intl_ru.arb:2852 / intl_en.arb:4405, matched by
# its opening words); ids are StartupErrorIds (keys.g.dart:259).
STARTUP_ERROR_IDS = ("startup-error.title", "startup-error.details",
                     "startup-error.retry", "startup-error.reset")
STARTUP_ERROR_NAMES = (
    "Выйти и сбросить локальные данные", "Sign out and reset local data",
    "BareChat не удалось запустить", "BareChat could not start",
    "BareChat не смог получить ключ шифрования",
    "BareChat could not get its encryption key",
)
STARTUP_ERROR_RETRY = ("Повторить", "Retry")


# CONTRACT: UIA nodes -> names/ids of the startup error screen found, [] none
def startup_error_names(nodes):
    """Retry alone is not proof (any screen may have one); the reset button,
    the title, the key message or a startup-error id is."""
    hits, retry = [], []
    for n in nodes:
        nid, name = n.get("id") or "", (n.get("name") or "").strip()
        if nid in STARTUP_ERROR_IDS:
            hits.append(nid)
        elif any(name.startswith(x) for x in STARTUP_ERROR_NAMES):
            hits.append(name[:40])
        elif name in STARTUP_ERROR_RETRY:
            retry.append(name)
    return hits + retry if hits else []


# CONTRACT: UIA nodes -> names of the startup error screen's nodes that are
# not its known title/message/button names (the cause/detail line), each
# stripped and cut to 200 chars, at most 3, [] none. A named node with id
# startup-error.details wins alone; window/class names (the title
# "BareChat", an all-caps token of 6+ chars with no space such as
# "FLUTTERVIEW") are never a cause.
def startup_error_cause(nodes):
    """The StartupErrorApp cause line (lib/barechat/startup_error_app.dart)
    has an arbitrary text: the details node when it is named, else whatever
    named node is left over."""
    for n in nodes:
        if n.get("id") == "startup-error.details" \
                and (n.get("name") or "").strip():
            return [n["name"].strip()[:200]]
    out = []
    for n in nodes:
        nid, name = n.get("id") or "", (n.get("name") or "").strip()
        if not name or name == "BareChat" or name in STARTUP_ERROR_RETRY:
            continue
        if len(name) >= 6 and " " not in name \
                and re.fullmatch(r"[A-Z0-9_]+", name):
            continue
        if nid in STARTUP_ERROR_IDS and nid != "startup-error.details":
            continue
        if any(name.startswith(x) for x in STARTUP_ERROR_NAMES):
            continue
        name = name[:200]
        if name not in out:
            out.append(name)
    return out[:3]


class Scenario:
    """The impure side: the guest, the Linux client, the frames."""
    worker_run = ""   # the run's guest worker name (set in __init__); "" leaves the worker off

    def __init__(self, cfg):
        self.cfg = cfg
        self.run = time.strftime("%H%M%S")
        root = cfg["STAND_OUT"]
        os.makedirs(root, mode=0o700, exist_ok=True)
        os.chmod(root, 0o700)
        # one directory per run, never an existing one
        label = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()) \
            + f"-{os.getpid()}"
        self.out, n = os.path.join(root, label), 1
        while True:
            try:
                os.mkdir(self.out, 0o700)
                break
            except FileExistsError:
                n += 1
                self.out = os.path.join(root, f"{label}-{n}")
        self.log = os.path.join(self.out, f"scenario-{self.run}.log")
        self.room = scenario_room_name(time.localtime())
        self.pair = cfg.get("pair", "")   # the fixed existing accounts
        tag = self.pair or self.run
        self.ua, self.ub = f"wa{tag}", f"wb{tag}"
        self.domain = None   # of the user ids, learned from a login answer
        self.skipped = []    # steps that had nothing to do
        self.resets = 0      # resets to the known state between steps
        self.disp = None   # picked in b_join
        self.pid_x = None
        self.cleanup_left = ""
        self.room_attempted = False   # the Create button was pressed: a room may exist
        self.b_tok = None             # B's API session, logged in once, lazily
        self.b_uid = ""               # B's user id from that login answer
        self.b_rid = None             # the scenario room's id for B, cached
        self.b_rid_name = None        # the room name b_rid was resolved for
        self.room_id = None           # id of this run's own room, once the server named it
        self.pid_b = None
        self.t0 = time.time()
        self.snap = os.path.join(self.out, "leftover.snap")
        self.launches = 0        # app launches of this cycle (log file index)
        self.guest_t0 = None   # guest clock at the start, ticks
        self.owned = {}   # pid -> start ticks of each host process we started
        self.fw_name = None      # set before the rule is made, cleared when gone
        self.last_frame = None
        self.rows = []           # (step, result, frame path)
        self.ms = {}             # step -> milliseconds it measured, not yet recorded
        self.row_ms = {}         # step -> its ms column of steps.tsv
        self.inputs = 0          # guest tool calls that can change the app (everything but a screenshot)
        self.last_read = None    # (nodes, monotonic time, self.inputs) of the latest UIA read
        self.reuse_read = False  # True only while a poll makes its FIRST look: it may take the held read (see uia_nodes)
        self.app_down = False    # a close or a reset proved no barechat process is left, and no launch since
        self.meter = run_core.StepMeter()   # wall ms and guest calls of the running step (shared run machinery)
        self.exec_t0 = guest_agent_snapshot()   # this process's own guest calls at the start of the step
        self.worker_run = f"{self.run}-{os.getpid()}"   # names the run's guest worker (guest_worker.py)
        self.row_reason = {}     # step -> its reason column of steps.tsv
        self.t_relaunch = None   # time.monotonic() right after start_app()
        self.listed_ms = None    # relaunch -> room listed, restart's own
        self.env = dict(os.environ)
        self.env["STAND_USER_PREFIX"] = USER_PREFIX
        # one tag per run: every process we spawn and the leftover checker carry it
        self.env["LEFTOVER_RUN_TAG"] = f"stand-{self.run}-{os.getpid()}-{int(self.t0)}"
        self.env["BC_GUEST_WORKER_RUN"] = self.worker_run   # the input tool's calls use the run's guest worker
        for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY",
                  "ALL_PROXY"):
            self.env.pop(k, None)

    # -- plumbing ---------------------------------------------------------
    def say(self, text):
        with open(self.log, "a", encoding="utf-8") as fh:
            fh.write(text + "\n")

    def read_guest(self, path):
        import guest_agent
        return guest_agent.guest_read(path)

    def read_shared_copy(self, path):
        """Bytes of a guest file another process holds open for writing: copy
        it in the guest with a share-tolerant open (FileShare.ReadWrite), read
        the copy, delete the copy. Raises on any failure."""
        snap = path + ".snap.txt"
        q = lambda v: "'" + v.replace("'", "''") + "'"
        rc, out = self.ps(
            "$ErrorActionPreference='Stop'\n"
            f"$s=[System.IO.File]::Open({q(path)},'Open','Read','ReadWrite')\n"
            "try {\n"
            f"  $d=[System.IO.File]::Create({q(snap)})\n"
            "  try { $s.CopyTo($d) } finally { $d.Dispose() }\n"
            "} finally { $s.Dispose() }\n")
        if rc != 0:
            raise RuntimeError(f"snapshot copy rc={rc}: {out.strip()[-160:]}")
        try:
            return self.read_guest(snap)
        finally:
            try:
                self.ps(f"Remove-Item -LiteralPath {q(snap)} -Force "
                        "-ErrorAction SilentlyContinue\n")
            except Exception:
                pass

    def read_app_files(self):
        """This cycle's app output files: [(name, path, raw bytes or None,
        error text or None)]. read_guest first; the running app still holds the
        file open, so on failure a share-tolerant copy is read. Never reads
        past one file's failure."""
        import guest_agent
        tmp = guest_agent.guest_tmp().rstrip("\\")
        out = []
        for name in app_log_files(self.run, self.launches):
            path = tmp + "\\" + name
            try:
                try:
                    raw = self.read_guest(path)
                except Exception as first:
                    # sharing violation: read a share-tolerant copy instead
                    try:
                        raw = self.read_shared_copy(path)
                    except Exception as second:
                        raise type(first)(f"{first}; shared copy: {second}")
                out.append((name, path, raw, None))
            except Exception as exc:
                out.append((name, path, None, str(exc)))
        return out

    def fetch_app_log(self):
        """The app's stdout and stderr (redirected by guest_launch into the
        guest scratch) -> app.log in the run directory, logins masked. Never
        raises: a file that cannot be read is named in scenario.log."""
        try:
            parts = []
            for name, path, raw, err in self.read_app_files():
                if raw is None:
                    self.say(f"app.log: guest file {path} could not be "
                             f"read: {mask_app_log(' '.join(err.split()))[:200]}")
                    parts.append(f"--- {name}: not available ---\n")
                    continue
                text = raw.decode("utf-8-sig", "replace")
                parts.append(f"--- {name} ---\n" + mask_app_log(text)
                             + ("" if text.endswith("\n") else "\n"))
            if not parts:
                parts.append("--- no app launch in this cycle ---\n")
            with open(os.path.join(self.out, "app.log"), "w",
                      encoding="utf-8") as fh:
                fh.write("".join(parts))
        except Exception as exc:
            try:
                self.say(f"app.log: not written: {exc}")
            except Exception:
                pass
        self.fetch_semtrace()

    def fetch_semtrace(self):
        """Each launch's semantics trace (written by the app into the guest
        scratch) -> semtrace-<run>_<launch>.txt in the run directory, with a
        one-line summary per launch in scenario.log. Never raises."""
        try:
            import guest_agent
            tmp = guest_agent.guest_tmp().rstrip("\\")
            pairs = semtrace_guest_files(self.run, self.launches)
        except Exception:
            return
        for gname, hname in pairs:
            try:
                path = tmp + "\\" + gname
                try:
                    raw = self.read_guest(path)
                except Exception as first:
                    try:
                        raw = self.read_shared_copy(path)
                    except Exception as second:
                        raise type(first)(f"{first}; shared copy: {second}")
                text = mask_app_log(raw.decode("utf-8-sig", "replace"))
                with open(os.path.join(self.out, hname), "w",
                          encoding="utf-8") as fh:
                    fh.write(text)
                summary, viols = semtrace_summary(text, hname)
                self.say(summary)
                for v in viols:
                    self.say(v)
            except Exception as exc:
                try:
                    why = mask_app_log(" ".join(str(exc).split()))[:120]
                    self.say(f"semantics trace: {hname} not available: {why}")
                except Exception:
                    pass

    def tool(self, script, *args, stdin=None):
        if not (script == "guest_input.py" and args[:1] == ("screenshot",)):
            self.inputs = getattr(self, "inputs", 0) + 1   # a screenshot leaves the app as it was
        cmd = [sys.executable, os.path.join(HERE, script), *map(str, args)]
        t0 = time.monotonic()
        res = subprocess.run(cmd, capture_output=True, text=True, env=self.env,
                             input=stdin, timeout=300, errors="replace")
        lines = res.stdout.strip().splitlines()
        line = (lines or [""])[-1]
        ms = int((time.monotonic() - t0) * 1000)   # the call's round trip to the guest
        self.say(f"{script} {args[0] if args else ''} -> {line} ms={ms}")
        for ln in res.stderr.splitlines()[::-1]:   # the tool's own guest-call counters (guest_agent.exec_line)
            if ln.startswith("execs: "):
                kv = dict(p.split("=", 1) for p in ln[7:].split() if "=" in p)
                calls = int(kv.pop("calls", 0) or 0)
                self.meter.add({k: int(v) for k, v in kv.items() if v.isdigit()}, calls)
                break
        phases = [ln for ln in res.stderr.splitlines() if ln.startswith("phases: ")]
        if phases:   # where the call's time went on the guest side
            self.say(f"  {script}: {phases[-1]}")
        if res.returncode != 0 or not line.startswith("OK"):
            for extra in lines[:-1]:   # the whole diagnosis stays in the log
                self.say(f"  {script}: {extra}")
        if res.returncode != 0 or not line.startswith("OK"):
            env = re.search(r"\bENVIRONMENT: (.*)$", line)
            if env:   # a tool's environment verdict is the step's "env:" reason
                raise StepFail(f"env: {env.group(1)}")
            raise StepFail(f"{script}: {line or res.stderr.strip()[-120:]}")
        return line

    def gi(self, *args, stdin=None):
        try:
            return self.tool("guest_input.py", *args, stdin=stdin)
        except StepFail as exc:
            m = re.search(r"cleanup (\S.*)$", str(exc))
            if m:
                self.cleanup_left = m.group(1).strip()
            raise

    def user(self, suffix):
        return USER_PREFIX + suffix

    def click(self, pt, right=False):
        self.gi("click", *(["--right"] if right else []), *pt)

    def type_a(self, text):
        self.gi("type", text)

    def secret(self, suffix):
        res = subprocess.run(
            [os.path.join(REPO, "scripts", "stand_accounts.sh"), "get", suffix,
             "--password"], capture_output=True, text=True, env=self.env)
        if res.returncode != 0 or not res.stdout.strip():
            raise StepFail("no password for the account in the accounts file")
        return res.stdout.strip()

    def frame_a(self, name):
        path = os.path.join(self.out, f"{name}-{self.run}.png")
        self.gi("screenshot", path)
        self.say(f"frame {os.path.basename(path)}")
        self.last_frame = path
        return path

    def frame_b(self, name):
        path = os.path.join(self.out, f"{name}-{self.run}.png")
        res = subprocess.run(["import", "-window", "root", path],
                             env={**self.env, "DISPLAY": self.disp})
        if res.returncode != 0:
            raise StepFail("no frame of side B")
        self.say(f"frame {os.path.basename(path)}")
        self.last_frame = path
        return path

    def ps(self, script):
        """One PowerShell script in the guest through the agent -> (rc, text)."""
        import guest_agent
        return guest_agent.guest_ps(script, timeout=120)

    def ps1(self, script):
        """One read-only PowerShell script run in the guest's interactive
        session 1 -> (rc, text). The agent's own session 0 (ps) sees an empty
        desktop; the app and its UI Automation tree are in session 1."""
        import guest_input
        return guest_input.run_session1_text(script)

    def xdo(self, *args, stdin=None):
        subprocess.run(["xdotool", *args], env={**self.env,
                       "DISPLAY": self.disp}, input=stdin, text=True,
                       check=True, timeout=60)

    def b_sem(self, verb, needle=None, role=None, rects=False, regex=True, ident=None):
        """One wl_semantics.py call on side B -> (rc, stdout, stderr).
        B's tree is reached over B's own session bus: `--pid` takes
        DBUS_SESSION_BUS_ADDRESS from /proc/<B's app pid>/environ (the
        dbus-run-session stand_session.sh made, AT-SPI bridge on, see
        b_start_env), and DISPLAY is B's display. rc 124: no answer in time."""
        return self.b_run(self.b_cmd(verb, needle, role, rects, regex, ident))

    def b_search_sem(self, verb):
        """One wl_semantics.py call on side B for the chat list's search field, located by field_locator.linux
        (b_search_locator: by name with the shared l10n needle, by id only when the file says so) -> (rc, out, err)."""
        by, val = self.b_search_locator()
        ident, needle = (val, None) if by == "id" else (None, val)
        return self.b_run(self.b_cmd(verb, needle, None, False, True, ident))

    def b_cmd(self, verb, needle, role, rects, regex, ident):
        """The wl_semantics.py command line of one side-B lookup."""
        cmd = [sys.executable, WL_SEMANTICS, verb]
        if ident is not None:
            cmd += ["--id", ident]
        elif regex and needle is not None:
            cmd.append("--regex")
        cmd += ["--pid", str(self.pid_b)]
        if rects:
            cmd.append("--rects")
        if role:
            cmd += ["--role", role]
        if needle is not None:
            cmd.append(needle)
        return cmd

    def b_run(self, cmd):
        """Run a wl_semantics.py command line on B's display -> (rc, stdout, stderr); rc 124: no answer in time."""
        try:
            r = subprocess.run(cmd, env={**self.env, "DISPLAY": self.disp},
                               capture_output=True, text=True,
                               timeout=B_SEM_TIMEOUT)
        except subprocess.TimeoutExpired:
            return 124, "", f"no answer in {B_SEM_TIMEOUT}s"
        return r.returncode, (r.stdout or "").strip(), r.stderr or ""

    @staticmethod
    def b_miss(what, needle, rc, out, err):
        """The StepFail text of a wl_semantics.py miss: the reason and rc."""
        why = {1: "no such node in B's tree", 2: out or "no accessibility "
               "bus or app", 3: "the node has no screen rectangle",
               4: "no such node in B's tree",
               124: err.strip() or "the tree read did not answer"}.get(
                   rc, f"rc {rc}")
        shown = "" if needle is None else f" {needle!r}"
        return (f"{what}: AT-SPI missed{shown}: {why} (rc {rc}, output "
                f"{out[:200]!r}, stderr {err.strip()[:200]!r})")

    def b_sem_must(self, what, verb, needle=None, role=None, rects=False, ident=None):
        """b_sem that must answer rc 0 -> stdout, else a StepFail with the
        wl_semantics reason and rc."""
        rc, out, err = self.b_sem(verb, needle, role=role, rects=rects, ident=ident)
        if rc != 0:
            raise StepFail(self.b_miss(what, needle if ident is None else "id " + ident, rc, out, err))
        return out

    def b_search_locator(self):
        """(by, value) of side B's search field from field_locator.linux of search_steps.json."""
        return search_locator.locate("linux", _SEARCH)

    def b_has_search(self, what):
        """Is the chat list's search field in B's tree, found by the Linux locator."""
        rc, out, err = self.b_search_sem("has")
        if rc in (0, 1):
            return rc == 0
        raise StepFail(self.b_miss(what, "the search field", rc, out, err))

    def b_act_search(self, what):
        """Act on B's search field, found by the Linux locator (a name needle: no role, as wl_gates.sh)."""
        rc, out, err = self.b_search_sem("act")
        if rc != 0:
            raise StepFail(self.b_miss(what, "the search field", rc, out, err))
        self.say(f"{what}: {out or 'acted'} (AT-SPI)")

    def b_has_id(self, what, ident):
        """Is a node with this accessible id in B's tree (wl_semantics `field --id`: rc 0 found, 1 none): True / False;
        a tree that cannot be read fails the step."""
        rc, out, err = self.b_sem(verb="field", ident=ident)
        if rc in (0, 1):
            return rc == 0
        raise StepFail(self.b_miss(what, "id " + ident, rc, out, err))

    def b_act_id(self, what, ident, role=None):
        """Run the action of the node with this accessible id (Tap, else Focus); a miss fails the step."""
        out = self.b_sem_must(what=what, verb="act", role=role, ident=ident)
        self.say(f"{what}: {out or 'acted'} (AT-SPI)")

    def b_has(self, what, needle):
        """Is a node matching needle in B's tree: True / False (the tree was
        read and has none); a tree that cannot be read fails the step."""
        rc, out, err = self.b_sem("has", needle)
        if rc in (0, 1):
            return rc == 0
        raise StepFail(self.b_miss(what, needle, rc, out, err))

    def b_act(self, what, needle, role=None):
        """Run the action of the first node matching needle (Tap, else Focus)
        instead of clicking a rectangle; a miss fails the step."""
        out = self.b_sem_must(what, "act", needle, role=role)
        self.say(f"{what}: {out or 'acted'} (AT-SPI)")

    def b_field(self, what, needle, role=None):
        """The text content of the field matching needle in B's tree."""
        return self.b_sem_must(what, "field", needle, role=role)

    def b_text(self):
        """Names and descriptions of B's whole tree, one per line, lower."""
        return self.b_sem_must("B tree text", "text").lower()

    def b_send(self):
        """Press B's send button through its AT-SPI Tap action, found by
        name in B's tree; a miss fails the step with the reason. No screen
        rectangle is asked for: get_extents on a Flutter Linux semantics
        node goes unanswered and the subtree under it stops answering too
        (wl_semantics._walk), so the 06.12 run's `find --rects` saw no send
        button although B showed it."""
        self.b_act("B send button", B_SEND_NAME, role="push button")

    def type_b(self, text, delay=25):
        self.xdo("type", "--delay", str(delay), "--file", "-", stdin=text)

    def send_b(self, text, prefix="07"):
        """Type into B's composer, read the field back and send with the
        send button.

        Keystrokes into the composer under Xvfb are swallowed whole while
        xdotool still exits 0 (run 20261202T000224Z: only the caret blinked
        between the before/after frames and the field read just the
        «Сообщение» hint), so every attempt is verified, and when the field
        provably holds NOTHING the text is retyped with a slower delay
        (25 -> 90 -> 150 ms per key). A read that is neither the text nor
        provably empty — a partial delivery — is never retyped: the step
        fails as before, so a retry cannot mask a partial send. Every
        attempt is logged via say().

        The Return key is not used: under Xvfb the Linux client swallowed
        it three runs in a row (IME-composing guard or key loss before the
        field — indistinguishable from frames; the text sat in the composer
        while the timeline was still loading). The click is also not proof
        of a send: recv_ba judges B's outgoing event in the room data."""
        self.wait_b_room_ready(prefix)
        seen = ""
        for attempt, delay in enumerate((25, 90, 150), start=1):
            self.b_act("B composer", B_COMPOSER_NEEDLE, role="text")
            time.sleep(FIELD_FOCUS_SETTLE)
            self.type_b(text, delay=delay)
            time.sleep(FIELD_FOCUS_SETTLE)
            self.frame_b(f"{prefix}-b-typed")   # evidence only
            seen = self.b_field("B composer", B_COMPOSER_NEEDLE, role="text")
            if contains(seen, text):
                break
            if not composer_empty(seen):
                raise StepFail(f"B composer holds {seen.strip()!r}, expected "
                               f"{text!r} before send")
            self.say(f"B composer empty after attempt {attempt} "
                     f"(delay {delay} ms): keystrokes not delivered, "
                     "retyping slower")
        else:
            raise StepFail(f"B composer holds {seen.strip()!r}, expected "
                           f"{text!r} before send")
        self.b_send()

    def wait_b_room_ready(self, prefix):
        """Wait until B's timeline has loaded before typing: the spinner
        «Загрузка сообщений» (l10n loadingMessages) stood in B's tree from
        the moment the room opened to the end of run 20261127T193809Z (>= 80
        s) and the send was lost while the view was still loading. Ready =
        the composer is in B's tree and the loading text is not."""
        def ready():
            self.frame_b(f"{prefix}-b-ready")   # evidence only
            return (self.b_has("B composer", B_COMPOSER_NEEDLE)
                    and not self.b_has("B loading text", arb_regex(
                        "loadingMessages", anchor=False)))
        if not poll(ready, self.cfg["sync_wait"] * 8, STEP_POLL):
            raise StepFail("side B timeline still loading: «Загрузка "
                           "сообщений» never left B's tree (or no composer)")

    def await_b_event(self, before_ids, what):
        """Bounded poll for a NEW event of B's sender in the scenario room,
        judged by the room data (/messages as side B reads it): a click on
        the send button proves nothing about what the client did with it."""
        sender = f"@{self.user(self.ub)}:{self.server_domain()}"
        for _ in range(3):
            mine = [e for e in new_events(self.b_messages(), before_ids)
                    if e.get("sender") == sender]
            if mine:
                self.b_event = mine[0]
                return
            time.sleep(self.cfg["sync_wait"] / 5)
        raise StepFail(f"{what} did not leave side B: no new event of B "
                       "in the scenario room")

    def a_text(self, step, need_tree=False):
        """Lower-case text of A's UIA tree (names and readable values). With
        need_tree an EMPTY tree fails the step: a negative check over an
        unreadable tree proves nothing."""
        import uia_reader
        nodes = self.uia_nodes(step)
        if need_tree and not nodes:
            raise StepFail(f"{step}: UIA missed: the tree is empty "
                           f"[{uia_reader.LAST_STATS}]")
        return uia_reader.text_of(nodes)

    def wait_text(self, name, needle, timeout=None):
        """Poll A's UIA text until it holds needle (a str, or a tuple of
        alternatives); True/False. A frame is taken per poll as evidence
        only, it decides nothing."""
        t = self.cfg["sync_wait"] * 2 if timeout is None else timeout
        needles = (needle,) if isinstance(needle, str) else needle

        def seen():
            self.frame_a(name)
            text = self.a_text(name)
            return any(contains(text, n) for n in needles)
        return poll(seen, t, STEP_POLL)

    def start_app(self):
        exe = self.cfg["STAND_WIN_EXE_DIR"].rstrip("\\/") + "\\barechat.exe"
        if not getattr(self, "app_down", False):
            try:
                # the close verb reports success only when no barechat process is left (guest_input.py: left=0),
                # so the launch follows at once: a fixed pause after a proven exit only cost time
                self.gi("close", "barechat")
            except StepFail:
                pass   # nothing was running
        # else: a close or a reset already proved no process is left and nothing was launched since: a second
        # close of nothing is a guest round trip (a failing one measured 31 s) that proves nothing more
        self.app_down = False
        self.launches += 1   # counted before the call: a failed launch is pulled
        self.tool("guest_launch.py", "--exe", exe, "--frame",
                  os.path.join(self.out, f"launch-{self.run}.png"),
                  "--wait", 15, "--log-tag", f"{self.run}_{self.launches}")

    def keep_awake(self):
        """First step: set the guest so the user session does not lock by itself and
        read every setting back; a session that is locked already is an
        environment fault (the settings cannot unlock it), found before any
        launch time is spent."""
        self.tool("guest_keep_awake.py")

    def stand_reach(self):
        """Before the app is launched: the guest's user session (the
        explorer.exe session) must not be locked (LogonUI or LockApp running there), and one request from inside the guest to
        the homeserver the app will be given. The result line goes to the
        run's preflight.txt. An unanswered or slow first connection fails the
        run as an environment fault ("env: ..."); it is never retried."""
        url = self.cfg["STAND_HOMESERVER"].rstrip("/") + "/_matrix/client/versions"
        # The user session must sit on the console: a detached session (qwinsta
        # state "Disc"/«Диск» — the column follows the guest locale, both
        # spellings are matched) launches the app without a desktop and
        # every frame comes back black. tscon from the guest agent (SYSTEM)
        # rebinds it; the preflight line records what was seen.
        try:
            rc, s1_out = self.ps(reach_console_ps())
        except Exception as exc:
            rc, s1_out = -1, f"{type(exc).__name__}: {exc}"
        s1 = " ".join((s1_out or "").split())
        if "tscon=fail" in s1:
            m = re.search(r"sess=(\d+)", s1)
            sid = m.group(1) if m else "?"
            raise StepFail(f"env: guest user session {sid} detached from "
                           f"console (qwinsta Disc) and tscon {sid} "
                           "/dest:console did not rebind it")
        if "S1=?" in s1:
            raise StepFail("env: no interactive user session in the guest "
                           "(no explorer.exe); console binding unknown")
        try:
            rc, out = self.ps(
                _guest_user_session_fn() +
                "$us = Get-UserSessionId\n"
                "'LOCKED=' + @(Get-Process LogonUI -ErrorAction "
                "SilentlyContinue | Where-Object { $_.SessionId -eq $us })"
                ".Count\n"
                "'LOCKAPP=' + @(Get-Process LockApp -ErrorAction "
                "SilentlyContinue | Where-Object { $_.SessionId -eq $us })"
                ".Count\n"
                'curl.exe -s -o NUL -w "%{http_code} %{time_connect} '
                f'%{{time_total}}" --max-time 40 {url}')
        except Exception as exc:
            rc, out = -1, f"{type(exc).__name__}: {exc}"
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        reason = reach_verdict(out)
        line = " ".join(s1.split() + (out or "").split()) or "no output"
        with open(os.path.join(self.out, REACH_FILE), "w",
                  encoding="utf-8") as fh:
            fh.write(f"{stamp} {line}\n")
        if reason:
            raise StepFail(reason)

    # purpose: One warm-up request from the guest to the homeserver, right
    # before sign-in Enter; the outcome is logged and appended to preflight.
    # intent: Never fails the step and never retries; any exception or bad
    # answer is only recorded, the sign-in wait stays as it is.
    def warm_up_path(self):
        try:
            rc, out = self.ps(warmup_command(self.cfg["STAND_HOMESERVER"]))
            result = " ".join((out or "").split()) or f"no output rc={rc}"
        except Exception as exc:
            result = type(exc).__name__
        line = f"warm-up before sign-in: {result}"
        self.say(line)
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        try:
            with open(os.path.join(self.out, REACH_FILE), "a",
                      encoding="utf-8") as fh:
                fh.write(f"{stamp} {line}\n")
        except OSError:
            pass

    def reset_app(self):
        """Close the app, then delete its persisted state in the session-1
        user's profile, so the login step starts from the sign-in form.
        First it sweeps block rules an earlier killed run left in the guest."""
        rc, text = self.ps(fw_sweep_script(FW_PREFIX))
        self.say(f"firewall sweep rules={fw_count(text)}")
        if fw_count(text) != 0:
            raise StepFail("a stale block rule of an earlier run is still "
                           "in the guest")
        try:
            self.gi("close", "barechat")   # success means no process is left (left=0): no pause after it
        except StepFail:
            pass   # nothing was running; guest_reset_app refuses if it still is
        self.tool("guest_reset_app.py")   # refuses while a barechat process is still running
        self.app_down = True
        try:
            out = self.gi("close-foreign")
        except StepFail as exc:
            raise StepFail(f"env: foreign window still open: {exc}")
        line = "env: " + re.sub(r"^OK guest_input: ", "", out or "").strip()
        self.say(line)
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        try:
            with open(os.path.join(self.out, REACH_FILE), "a",
                      encoding="utf-8") as fh:
                fh.write(f"{stamp} {line}\n")
        except OSError:
            pass

    def uia_nodes(self, step):
        """A fresh UIA read of A's window; a read that raises fails the step
        with `<step>: UIA missed: read failed: ...`."""
        import uia_reader
        if getattr(self, "reuse_read", False):
            kept = self.held_nodes(keep=True)
            if kept is not None:
                self.say(f"{step}: UIA read reused (nothing sent to the app, read at most {HELD_READ_MAX:g} s ago)")
                return kept
        try:
            nodes = uia_reader.read_tree(self.ps1, self.say)
        except Exception as e:  # noqa: BLE001 - reported as the miss
            raise StepFail(f"{step}: UIA missed: read failed: "
                           f"{type(e).__name__}: {e}")
        self.last_read = (nodes, time.monotonic(), getattr(self, "inputs", 0))
        return nodes

    def first_look(self, look):
        """-> look() with the held read allowed: the FIRST look of a poll (a bounded wait whose condition may
        already hold) may take the tree of the read made a moment ago when nothing was sent to the app since
        (held_nodes). Every later look of the poll, and every look outside a poll, reads afresh: a "wait until"
        is proven by a read made after the wait began, not by an old one."""
        self.reuse_read = True
        try:
            return look()
        finally:
            self.reuse_read = False

    def held_nodes(self, keep=False):
        """-> the tree of the latest UIA read, once, when no input went to the app since it and it is at most
        HELD_READ_MAX s old; else None. For a caller that only needs coordinates (a click, a scroll point)
        out of a tree that was just read, not for a check: a poll or a verification always reads afresh."""
        held = getattr(self, "last_read", None)
        if not keep:
            self.last_read = None
        if held is None:
            return None
        nodes, t, inputs = held
        if inputs != getattr(self, "inputs", 0) or time.monotonic() - t > HELD_READ_MAX:
            return None
        return nodes

    def uia_pick(self, step, pick):
        """-> value from pick(nodes) -> (value, why) over a fresh UIA read;
        a `why` fails the step with `<step>: UIA missed: <why>` and the read's
        counts. App state is asked from the app through UI Automation only;
        no frame search follows a miss."""
        import uia_reader
        value, why = pick(self.uia_nodes(step))
        if why is not None:
            raise StepFail(f"{step}: UIA missed: {why} "
                           f"[{uia_reader.LAST_STATS}]")
        return value

    def uia_locate(self, step, pick):
        """-> box from pick(nodes) -> (box, why) over a fresh UIA read (see
        uia_pick); a box of None is a miss too."""
        import uia_reader
        nodes = self.uia_nodes(step)
        box, why = pick(nodes)
        if box is None:
            miss = f"{step}: UIA missed: {why} [{uia_reader.LAST_STATS}]"
            self.say("UIA miss in full: " + " ".join(miss.split()))
            detail = getattr(uia_reader, "LAST_MISS_DETAIL", "")
            if detail:
                self.say(f"UIA miss hits: {detail}")
                uia_reader.LAST_MISS_DETAIL = ""
            raise StepFail(miss)
        return box

    def uia_point_in_window(self, step, locate):
        """-> (x, y) centre of the box locate(nodes) -> (box, why) names, from
        a fresh UIA read, guaranteed inside the app window. Flutter keeps
        cache-extent nodes below the fold in the tree and MSAA does not flag
        them offscreen, so a centre below the window (the taskbar) is
        scrolled into view through wheel_reveal (at most
        stand_agent.REVEAL_SCROLLS wheel scrolls, each followed by a read),
        then re-read and re-picked. A point still outside fails the step
        (counts and coordinates only); a point outside is never returned."""
        import uia_reader

        def pick(nodes):
            box, why = locate(nodes)
            if box is None:
                miss = f"{step}: UIA missed: {why} [{uia_reader.LAST_STATS}]"
                self.say("UIA miss in full: " + " ".join(miss.split()))
                detail = getattr(uia_reader, "LAST_MISS_DETAIL", "")
                if detail:
                    self.say(f"UIA miss hits: {detail}")
                    uia_reader.LAST_MISS_DETAIL = ""
                raise StepFail(miss)
            pt = _centre(box)
            return pt, uia_reader.outside_bounds(
                pt, uia_reader.window_bounds(nodes)), len(nodes)

        def in_window(ns):
            # the ONE predicate of the scroll loop and of the final pick: the
            # node locate() names over the FULL read has its centre inside
            # the window (invisible or other matching nodes do not count)
            box = locate(ns)[0]
            return box is not None and uia_reader.outside_bounds(
                _centre(box), uia_reader.window_bounds(ns)) is None

        tree = self.held_nodes()
        pt = None
        if tree is not None:
            try:
                pt, out, count = pick(tree)
            except StepFail:
                pt = None    # the tree just read lacks it: ask the app again before giving up
        if pt is None:
            tree = self.uia_nodes(step)
            pt, out, count = pick(tree)
        if out is not None:
            self.say(f"{step}: node centre {pt} is outside the {out[0]} "
                     f"{tuple(out[1])}, scrolling it into view")
            # wheel over the column of the node (a list pane is not under a
            # fixed centre point), at the window's mid height
            wb = out[1]
            at = (pt[0], (wb[1] + wb[3]) // 2)
            self.wheel_reveal(step, in_window, stand_agent.REVEAL_SCROLLS,
                              stand_agent.REVEAL_NOTCHES, at=at, raw=True, first=tree)
            done = self.reveal_scrolls_done
            pt, out, count = pick(self.held_nodes() or self.uia_nodes(step))   # the read wheel_reveal ended on
        if out is not None:
            raise StepFail(
                f"{step}: the node centre {pt} stays outside the {out[0]} "
                f"{tuple(out[1])} after {done} scrolls "
                f"[{count} nodes]")
        return pt

    def click_in_window(self, step, locate, right=False):
        """The one click of a point taken from a UIA node box: the point is
        inside the app window (see uia_point_in_window) or nothing is
        clicked. -> the point."""
        pt = self.uia_point_in_window(step, locate)
        self.say(f"{step}: click at {pt} (UIA)")
        if right:
            self.click(pt, right=True)
        else:
            self.click(pt)
        return pt

    def click_uia(self, step, pick):
        """Click the centre of the node pick(nodes) -> (node, why) names, from
        a fresh UIA read and inside the app window; a miss fails the step
        with the reason and counts."""
        self.click_in_window(step, lambda nodes: _node_box(pick(nodes)))

    def click_back(self, step="back", must=True):
        """Click the visible Back control (settings pages by id, the chat view
        by its 'Back to rooms' label) -> True; with must=False no control in
        the tree is False, else a miss fails the step."""
        import uia_reader
        # the control is only located here (its point is taken from the read), so the tree held from the read just
        # made serves; the click below takes its point from the same held tree
        held = self.held_nodes(keep=True)
        node, why = uia_reader.back_button(held) if held else (None, None)
        if node is None:   # no held read, or it lacks the control: ask the app
            node, why = uia_reader.back_button(self.uia_nodes(step))
        if node is None:
            if must:
                raise StepFail(f"{step}: UIA missed: {why} "
                               f"[{uia_reader.LAST_STATS}]")
            self.say(f"{step}: no back control in the tree")
            return False
        self.click_in_window(
            step, lambda nodes: _node_box(uia_reader.back_button(nodes)))
        return True

    def a_start_state(self, limit):
        """Wait up to limit s until A's tree shows the sign-in form ("form")
        or the signed-in app (the chat list's menu button, an open chat or a
        back control: "app"); a splash or an empty tree is neither."""
        import uia_reader
        waited = 0
        while True:
            nodes = self.uia_nodes("start state")
            if uia_reader.login_form_open(nodes):
                return "form"
            if (uia_reader.menu_button(nodes, "list")[0] is not None
                    or uia_reader.chat_open(nodes)
                    or uia_reader.back_button(nodes)[0] is not None):
                return "app"
            if waited >= limit:
                seen = startup_error_names(nodes)
                if seen:
                    cause = startup_error_cause(nodes)
                    cause = (" cause: " + " | ".join(cause)) if cause else ""
                    raise StepFail(
                        "login start state: the app shows its startup error "
                        f"screen{cause} (secure store key unavailable: the key could "
                        "not be written or read in the secure store; guest "
                        "profile/DPAPI, not the sign-in flow) "
                        f"[{', '.join(seen)}]")
                raise StepFail("start state: UIA missed: neither the sign-in "
                               "form nor the app is in the tree after "
                               f"{waited}s [{uia_reader.LAST_STATS}]")
            time.sleep(2)
            waited += 2

    def login_node(self, name):
        """locate(nodes) -> (node, why) of a sign-in field by AutomationId."""
        import uia_reader
        return lambda nodes: uia_reader.node_by_id(
            nodes, uia_reader.login_ids()[name])

    def focus_field(self, name):
        """Click the sign-in field and confirm through UIA HasKeyboardFocus
        that it took focus; click again up to FOCUS_TRIES times, then fail."""
        self.verify_focus(f"{LOGIN_FIELD_NAMES[name]} field",
                          self.login_node(name))

    def settled(self, read, holds, settle=None):
        """-> read() once holds(value) is true: read at once, and only while it does not hold pause `settle`
        (FIELD_FOCUS_SETTLE) and read once more; the value of that second read is returned whatever it is, and
        its verdict is the caller's. The ceiling is the pause the code made before every read, now made only
        when the first read does not already show the state. A read that raises StepFail (a node absent
        for the moment) counts as not holding; the second read raises it again if it is still absent."""
        try:
            value = read()
            if holds(value):
                return value
        except StepFail:
            pass
        time.sleep(FIELD_FOCUS_SETTLE if settle is None else settle)
        return read()

    def verify_focus(self, label, locate, tail=""):
        """The one focus step of every input: locate(nodes) -> (node, why)
        gives the field of a fresh UIA read, click its centre, then confirm on
        another fresh read that the node HasKeyboardFocus; click again up to
        FOCUS_TRIES times, then fail naming the field."""
        import uia_reader
        for attempt in range(FOCUS_TRIES):
            self.click_in_window(label, lambda nodes: _node_box(locate(nodes)))
            if self.settled(lambda: self.uia_pick(label, locate), lambda node: node["focus"])["focus"]:
                return
        raise StepFail(f"{label} did not take focus after {FOCUS_TRIES} "
                       f"clicks{tail}")

    LAYOUT_PS = (
        'Add-Type -Namespace Bc -Name Kb -MemberDefinition \''
        '[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();'
        '[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);'
        '[DllImport("user32.dll")] public static extern IntPtr GetKeyboardLayout(uint t);\'; '
        '$p = [uint32]0; $t = [Bc.Kb]::GetWindowThreadProcessId([Bc.Kb]::GetForegroundWindow(), [ref]$p); '
        '$l = [int]([Bc.Kb]::GetKeyboardLayout($t).ToInt64() -band 0xFFFF); '
        '"{0:X4} ({1})" -f $l, [System.Globalization.CultureInfo]::GetCultureInfo($l).Name')

    LAYOUT_LINE = re.compile(r"^[0-9A-F]{4} \(.+\)$")

    def foreground_layout(self):
        """The keyboard layout of the guest's foreground window, '0419 (ru-RU)'
        (user32 GetKeyboardLayout of the foreground window's thread), read in
        the interactive session; a failed read is reported as such."""
        try:
            rc, out = self.ps1(self.LAYOUT_PS)
        except Exception as exc:  # noqa: BLE001 - evidence only
            return f"unknown ({type(exc).__name__}: {exc})"
        if rc != 0:
            return f"unknown (rc={rc})"
        # ps1 returns the script's output followed by the report's own framing lines (session=..., END):
        # the layout is the line in the '0419 (ru-RU)' format, never simply the last line
        found = [ln.strip() for ln in (out or "").splitlines() if self.LAYOUT_LINE.match(ln.strip())]
        return found[-1] if found else "unknown (no layout line in the read)"

    def clear_field(self, label, locate, read=True):
        """The ONLY place the harness sends Ctrl+A: select all and delete in
        the focused field, once. Where the field's value is readable
        (read=True) it must be empty after: otherwise StepFail naming what
        the field holds and the foreground window's keyboard layout. No other
        key sequence is tried, no retry (a wrong layout is a product defect to
        report, not to work around)."""
        self.gi("key", "Ctrl+A")
        self.gi("key", "Backspace")
        if not read:
            time.sleep(FIELD_FOCUS_SETTLE)    # nothing to read back (a password): the pause stays
            return
        left = self.settled(lambda: self.uia_pick(label, locate),
                            lambda node: not (node["value"] or "").strip())["value"] or ""
        if left.strip():
            raise StepFail(f"{label}: select-all had no effect: field holds "
                           f"'{left.strip()}', foreground layout "
                           f"{self.foreground_layout()}")

    def replace_field_text(self, label, locate, text, mismatch=None,
                           click=True, secret=False):
        """The one replace-the-content step of an input ("" = clear): focus
        the field (verify_focus; click=False keeps the focus the caller
        has), select all and delete (clear_field), type text if any, then
        read the value back over UIA and compare. secret=True: the value is
        not readable (a password), nothing is read back."""
        if click:
            self.verify_focus(label, locate)
        self.clear_field(label, locate, read=not secret)
        if not text:
            return
        if secret:
            self.gi("type", "--stdin", stdin=text)
        else:
            self.type_a(text)
        if secret:
            time.sleep(FIELD_FOCUS_SETTLE)    # nothing to read back: the pause stays
            return
        node = self.settled(lambda: self.uia_pick(label, locate),
                            lambda n: (n["value"] or "").strip() == text.strip())
        if node["value"] is None:
            raise StepFail(f"{label}: UIA missed: no UIA contract: the "
                           "field has no readable value")
        if node["value"].strip() != text.strip():
            raise StepFail(mismatch or f"{label} holds '{node['value'].strip()}', "
                           f"not the typed text")

    def type_and_verify(self, label, locate, text, mismatch, tail="",
                        tries=TYPE_TRIES, click=True, expect=None):
        """The one typing step of an input: focus the field (verify_focus),
        type, read the field's ValuePattern value back through UIA and compare
        it with text. A mismatch selects all and types again, up to `tries`
        times, then StepFail with `mismatch`. A field with no readable value
        fails as `no UIA contract`. Nothing is typed unless the focus is
        confirmed. click=False keeps the focus the caller has (an edit box
        opened by a key): no click, and the text read back is `expect` (the
        whole field after the typing), which is also what a retry types after
        Ctrl+A."""
        for attempt in range(tries):
            if click:
                self.verify_focus(label, locate, tail)
            if attempt:
                self.clear_field(label, locate)   # replace what the lost typing left
            self.type_a(expect if attempt and expect is not None else text)
            want = text if expect is None else expect
            node = self.settled(lambda: self.uia_pick(label, locate),
                                lambda n: (n["value"] or "").strip() == want.strip())
            if node["value"] is None:
                raise StepFail(f"{label}: UIA missed: no UIA contract: the "
                               "field has no readable value")
            if node["value"].strip() == want.strip():
                return
        raise StepFail(mismatch)

    def composer_node(self):
        """locate(nodes) -> (node, why) of the message composer by
        AutomationId (chat.chat-composer-field, chat_input.dart:936)."""
        import uia_reader
        return lambda nodes: uia_reader.node_by_id(nodes,
                                                   uia_reader.composer_id())

    def type_composer(self, text, click=True, expect=None):
        """Type into the message composer and prove it before Enter: its
        focus and the typed text come from UIA (HasKeyboardFocus, the
        ValuePattern value), a mismatch is retyped."""
        self.type_and_verify(
            "composer", self.composer_node(), text,
            "the typed text is not in the message composer; nothing was sent",
            click=click, expect=expect)

    def login(self):
        self.start_app()
        self.frame_a("01-start")   # evidence only
        if self.a_start_state(B_START_WAIT) != "form":
            # an old session: sign out like a user
            self.click_back("back before logout", must=False)   # a left-over
            time.sleep(2)                    # run may sit inside a room
            self.click_menu_item(MENU_LOGOUT_LABEL)
            time.sleep(1.5)
            import uia_reader
            self.click_uia("logout confirm", uia_reader.confirm_button)
            time.sleep(5)
            self.frame_a("01b-out")
            if self.a_start_state(STEP_WAIT) != "form":
                raise StepFail("could not reach the sign-in form")
        self.replace_field_text(f"{LOGIN_FIELD_NAMES['server']} field",
                                self.login_node("server"),
                                self.cfg["STAND_HOMESERVER"].rstrip("/"),
                                mismatch="homeserver not in field")
        time.sleep(FIELD_FOCUS_SETTLE)
        # a tooltip of the server field stays while the pointer is over it
        self.click(PARK_POINT)
        time.sleep(FIELD_FOCUS_SETTLE)
        # the plain-HTTP warning line appears now and moves the form: the
        # fields are looked up again by their ids below
        self.frame_a("01a-server-typed")   # evidence only
        self.focus_field("user")
        self.type_a(self.user(self.ua))
        time.sleep(1)
        # what the fields hold is asked from the app: the ValuePattern value
        # of each Edit node (the password's text is never read)
        import uia_reader
        ids = uia_reader.login_ids()
        nodes = self.uia_nodes("login form")
        server, why = uia_reader.value_of(nodes, ids["server"])
        if why is not None:
            raise StepFail(f"homeserver field: UIA missed: {why} "
                           f"[{uia_reader.LAST_STATS}]")
        if not host_in_text(homeserver_host(self.cfg["STAND_HOMESERVER"]),
                            server):
            raise StepFail("homeserver not in field")
        typed, why = uia_reader.value_of(nodes, ids["user"])
        if why is not None:
            raise StepFail(f"username field: UIA missed: {why} "
                           f"[{uia_reader.LAST_STATS}]")
        if self.user(self.ua) not in typed:
            raise StepFail("username not in field")
        self.focus_field("password")
        secret = self.secret(self.ua)
        self.gi("type", "--stdin", stdin=secret)
        time.sleep(1)
        # the app hides the password value from semantics (utils.dart
        # hideValueFromSemantics, login.dart): its length is logged when UIA
        # gives one, and the sign-in result below is the verdict
        count = self.password_length_or_none()
        self.say(f"password length in field: "
                 f"{'unknown' if count is None else count}, "
                 f"expected {len(secret)}")
        if count is not None and count != len(secret):
            raise StepFail(f"password not in field: {count} characters, "
                           f"expected {len(secret)}")
        self.warm_up_path()
        self.gi("key", "Enter")
        self.await_signin(self.a_signin_view,
                          masks=self.password_length_or_none)

    def password_length_or_none(self):
        """Characters in A's password field by UIA, None when it cannot be
        read (reported as unknown, never guessed)."""
        import uia_reader
        try:
            return uia_reader.password_length(
                uia_reader.read_tree(self.ps1, self.say))[0]
        except Exception:  # noqa: BLE001
            return None

    def a_signin_view(self):
        """(form is open, tree text, chat list shown) of A after the password
        was sent. An empty tree reads as "form still open": nothing proves it
        gone. The chat list counts as shown when its overflow menu button
        (chatlist.popup-room-options) is in the tree."""
        import uia_reader
        self.frame_a("02-after-login")   # evidence only
        nodes = self.uia_nodes("sign-in result")
        if not nodes:
            return True, "", False
        listed = uia_reader.menu_button(nodes, "list")[0] is not None
        return (uia_reader.login_form_open(nodes), uia_reader.text_of(nodes),
                listed)

    def await_signin(self, grab, masks=None):
        """Poll until the sign-in form is gone, an error shows under it, or
        LOGIN_WAIT runs out. grab() -> (form open, tree text) or (form open,
        tree text, chat list shown); with the third item the form's absence
        alone is not a sign-in: the chat list must show too (a tree read that
        misses the form while the app is still on it is not an OK). The
        elapsed time is counted from the waits."""
        waited = 0
        while True:
            time.sleep(LOGIN_POLL)
            waited += LOGIN_POLL
            view = grab()
            listed = view[2] if len(view) > 2 else True
            state, detail = signin_state(view[0], view[1])
            if state == "gone" and not listed:
                # no form and no list: the post-login "your recovery key" dialog
                # may cover the chat list (sync succeeded, the screen shows
                # neither). Dismiss that overlay of this class and re-poll;
                # any other dialog still fails at once.
                try:
                    import uia_reader
                    nodes = self.uia_nodes("recovery dialog")
                    btn, _ = uia_reader.node_by_id(nodes, uia_reader.semantics_id("dialog", "recovery-close"))
                    if btn is None:
                        btn, _ = uia_reader.node_by_id(nodes, uia_reader.semantics_id("dialog", "close"))
                    if btn is not None:
                        self.say("login: recovery-key dialog shown, dismissing with Close")
                        self.click_uia("recovery dialog close",
                                       lambda ns: (uia_reader.node_by_id(ns, uia_reader.semantics_id("dialog", "recovery-close")) if uia_reader.node_by_id(ns, uia_reader.semantics_id("dialog", "recovery-close"))[0] is not None else uia_reader.node_by_id(ns, uia_reader.semantics_id("dialog", "close"))))
                        continue
                except Exception:
                    pass
                shown, said = signin_state(True, view[1])
                if shown == "error":
                    state, detail = shown, said
            if state == "gone" and listed:
                self.say(f"sign-in took about {waited}s")
                return
            if state == "error":
                raise StepFail(f"sign-in refused: {detail}")
            if waited >= LOGIN_WAIT:
                if state == "gone":
                    raise StepFail(
                        f"sign-in not confirmed after {waited}s: the chat "
                        "list never showed (no chatlist.popup-room-options "
                        "in the tree) and the login form was not found "
                        "either; the app did not reach the room list")
                what = ("sign-in still in progress" if state == "progress"
                        else "sign-in form still on screen")
                extra = ""
                if masks is not None and state != "progress":
                    n = masks()
                    extra = (", password length unknown" if n is None
                             else ", password field emptied after Enter"
                             if n == 0 else
                             f", password still filled ({n} characters)")
                raise StepFail(f"{what} after {waited}s{extra}")

    def await_frame(self, shoot, ok, fail, noun, timeout=None,
                    poll=STEP_POLL):
        """Bounded poll for a step that a single frame cannot decide: shoot()
        a frame every STEP_POLL seconds until ok(frame path) is true, for up
        to timeout seconds (STEP_WAIT when not given). ok may raise StepFail
        itself to fail at once. The elapsed time is the sum of the waits
        (a slow tree read only lengthens it). poll is the wait between frames."""
        limit = STEP_WAIT if timeout is None else timeout
        waited = 0
        first = True
        while True:
            frame = shoot()
            done = self.first_look(lambda: ok(frame)) if first else ok(frame)
            first = False
            if done:
                self.say(f"{noun} shown after {waited}s")
                return
            if waited >= limit:
                raise StepFail(f"{fail} after {waited}s")
            time.sleep(poll)
            waited += poll

    def await_text_a(self, name, needle, fail, noun=None):
        """await_frame on side A: its UIA text holds needle (the frame is
        evidence only)."""
        self.await_frame(lambda: self.frame_a(name),
                         lambda path: contains(self.a_text(name), needle),
                         fail, noun or needle)

    def group_field_node(self, which):
        """locate(nodes) -> (node, why) of a New Group dialog field by the
        label the app builds (dialogs.dart:208 / :218, en and ru)."""
        import uia_reader
        return lambda nodes: uia_reader.group_field(nodes, which)

    def fill_group_dialog(self):
        """Fill room name and invite with type_and_verify: each is read back
        from its field's UIA value before Create is pressed."""
        self.type_and_verify(
            f"{GROUP_FIELD_LABELS['name']} field of the New Group dialog",
            self.group_field_node("name"), self.room,
            "the room name is not in the Room name field after typing"
            + GROUP_NOT_CREATED, GROUP_NOT_CREATED)
        self.type_and_verify(
            f"{GROUP_FIELD_LABELS['invite']} field of the New Group dialog",
            self.group_field_node("invite"),
            f"@{self.user(self.ub)}:{self.server_domain()}",
            "the invitee is not in the Invite users field after typing"
            + GROUP_NOT_CREATED, GROUP_NOT_CREATED)

    def group_dialog_open(self):
        """Is the New Group dialog (its name field) in A's UIA tree. An empty
        tree proves nothing and fails instead of reading as "closed"."""
        import uia_reader
        nodes = self.uia_nodes("New Group dialog")
        if not nodes:
            raise StepFail("New Group dialog: UIA missed: the tree is empty, "
                           f"open or closed cannot be told [{uia_reader.LAST_STATS}]")
        return uia_reader.group_dialog_open(nodes)

    def chat_list(self):
        self.click_menu_item(MENU_NEW_GROUP_LABEL)
        time.sleep(2)
        try:
            self.fill_group_dialog()
        except StepFail as exc:
            note = getattr(self, "menu_click_note", "")
            if note:
                raise StepFail(f"{exc} ({note})") from exc
            raise
        self.frame_a("03a-group-dialog")
        self.room_attempted = True
        import uia_reader
        self.click_in_window("group create", uia_reader.group_create)
        time.sleep(2)
        self.frame_a("03b-after-create")
        if self.group_dialog_open():   # no retry: it would hide the defect
            raise StepFail("Create press not registered: New Group dialog "
                           "still open after click" + GROUP_NOT_CREATED)
        try:
            self.await_frame(lambda: self.frame_a("03-chat-list"),
                             lambda path: self.room_listed(),
                             "the new room is not in the chat list", "room")
        except StepFail as exc:
            try:
                found = self.a_has_room()
            except Exception as err:
                raise StepFail(f"{exc} (server check failed: "
                               f"{type(err).__name__})") from exc
            raise StepFail(f"{exc}: " + (
                "the new room exists on the server but is not in the chat list"
                if found else "the new room was not created on the server "
                "(the create dialog did not create it)")
                + self.chat_list_evidence()) from exc

    def chat_list_evidence(self):
        """After a chat_list miss: write chat_list-uia.txt (one line per
        visible node of a fresh UIA read) and -> " (<summary line>)" for the
        FAIL text; a read that fails gives the reason instead, never raises."""
        import uia_reader
        try:
            nodes = self.uia_nodes("chat_list evidence")
            with open(os.path.join(self.out, "chat_list-uia.txt"), "w",
                      encoding="utf-8") as fh:
                fh.write(uia_reader.list_evidence(nodes))
            return " (" + uia_reader.list_summary(nodes, self.room) + ")"
        except Exception as err:  # noqa: BLE001 - evidence must not hide the FAIL
            return f" (no UIA evidence: {type(err).__name__}: {err})"

    def a_has_room(self):
        """Does a room named like the scenario room exist among A's joined."""
        tok = peer_core.mx_login(self.api, self.user(self.ua),
                                 self.secret(self.ua))["access_token"]
        try:
            for rid in peer_core.mx_joined_rooms(self.api, tok):
                if peer_core.state_has_name(
                        peer_core.mx_room_state(self.api, tok, rid), self.room):
                    return True
            return False
        finally:
            try:
                peer_core.mx_logout(self.api, tok)
            except Exception as exc:
                self.say(f"A api logout: {exc}")

    def own_room_id(self, tok):
        """The id of THIS run's room among the joined rooms of the token's
        account -> id|None. Exact name and a creation time after the start of
        this run: a room of an earlier run that has the same name is never
        taken."""
        since = int((self.t0 - 60) * 1000)
        for rid in peer_core.mx_joined_rooms(self.api, tok):
            st = peer_core.mx_room_state(self.api, tok, rid)
            named = peer_core.state_has_name(st, self.room)
            fresh = peer_core.state_created_since(st, since)
            if named and fresh:
                return rid
        return None

    def leave_own_room(self):
        """Both accounts of the pair leave and forget this run's own room ->
        one honest line. Never raises: the verdict does not depend on it."""
        if not self.room_attempted:
            return "no room was requested, nothing to leave"
        done, failed = [], []
        for label, suffix in (("A", self.ua), ("B", self.ub)):
            tok = None
            try:
                tok = peer_core.mx_login(self.api, self.user(suffix),
                                         self.secret(suffix))["access_token"]
                if self.room_id is None:
                    self.room_id = self.own_room_id(tok)
                if self.room_id is None:
                    failed.append(f"{label}: this run's room id is unknown")
                    continue
                peer_core.mx_leave(self.api, tok, self.room_id)
                peer_core.mx_forget(self.api, tok, self.room_id)
                done.append(label)
            except Exception as exc:
                failed.append(f"{label}: {type(exc).__name__} "
                              + mask_app_log(" ".join(str(exc).split()))[:80])
            finally:
                if tok:
                    try:
                        peer_core.mx_logout(self.api, tok)
                    except Exception:
                        pass
        if failed:
            return "room not fully left: " + "; ".join(failed) \
                + (f" (left and forgot: {','.join(done)})" if done else "")
        return "left and forgot the run's own room on A and B"

    def room_cleanup(self):
        """The leave step as a table row; its result never changes the verdict."""
        if not self.room_attempted:
            return   # no Create press, no room, no row
        try:
            text = self.leave_own_room()
        except BaseException as exc:   # even a signal here must not skip the rest
            text = f"room cleanup error {type(exc).__name__}"
        ok = text.startswith(("left and forgot", "no room was"))
        self.record(ROOM_CLEANUP_STEP, "OK" if ok else "FAIL", "-",
                    f"{'OK' if ok else 'FAIL'} {ROOM_CLEANUP_STEP} {text}")

    def server_domain(self):
        """The domain of the user ids: B's id from the login answer of B's
        kept API session (no extra login, no logout here)."""
        if self.domain is None:
            uid = self.b_uid
            if not uid:
                try:
                    self._b_login()
                except (TimeoutError, urllib.error.URLError) as exc:
                    reason = exc.reason if isinstance(
                        exc, urllib.error.URLError) else exc
                    if not isinstance(reason, TimeoutError):
                        raise
                    self.say("B api POST /login: timed out, retrying once")
                    self._b_login()
                uid = self.b_uid
            if ":" not in uid:
                raise StepFail("the login answer has no user id")
            self.domain = uid.split(":", 1)[1]
        return self.domain

    def menu_item_box(self, kind):
        """Box of an overflow-menu item from a fresh UIA read (ids
        chatlist.menu-new-group / menu-logout, chat_list.dart:2652 / :2725;
        Settings by its l10n name, :2709, en and ru)."""
        import uia_reader
        return self.uia_locate(f"menu item {kind}",
                               lambda nodes: uia_reader.menu_item(nodes, kind))

    def menu_item_near(self, kind, centre):
        """Is the menu item still where it was clicked (its box centre within
        MENU_SAME_SPOT of centre). The same word elsewhere (a page title) is
        not the menu still open."""
        import uia_reader
        nodes = self.uia_nodes(f"menu item {kind}")
        if not nodes:
            raise StepFail(f"menu item {kind}: UIA missed: the tree is empty "
                           f"[{uia_reader.LAST_STATS}]")
        box = uia_reader.menu_item(nodes, kind)[0]
        if box is None:
            return False
        now = uia_reader.centre(box)
        return max(abs(now[0] - centre[0]),
                   abs(now[1] - centre[1])) <= MENU_SAME_SPOT

    def click_menu_item(self, kind):
        """Open the overflow menu, find the item through UIA (by id or its
        accessible name), click its centre and wait for the item to be gone
        from where it was."""
        import uia_reader
        self.click_uia(
            "menu button", lambda nodes: uia_reader.menu_button(
                nodes, "room" if kind == "room_settings" else "list"))
        time.sleep(1)
        self.menu_click_note = ""
        centre = self.click_in_window(
            f"menu item {kind}",
            lambda nodes: uia_reader.menu_item(nodes, kind))
        for attempt in range(2):
            time.sleep(MENU_CLOSE_WAIT)
            if not self.menu_item_near(kind, centre):
                return
            self.say(f"menu item {kind}: click {attempt + 1} left the menu "
                     "open")
            if attempt == 0:
                self.click(centre)
        raise StepFail(f"menu item click not delivered: click at {centre}; "
                       "the menu stayed open, so the click did not reach the "
                       "item (click tool or position layer)")

    def open_room(self):
        """Click the row of the scenario room: the chat-list row node
        (chatlist.room-row, named like the room) from a fresh UIA read, at the
        centre of its rectangle; a row that is not in the tree fails the step."""
        import uia_reader
        self.frame_a("04a-list")
        self.click_in_window("room row", lambda nodes: _node_box(
            uia_reader.room_row(nodes, self.room)))

    def room_listed(self):
        """Is the scenario room's row in A's chat list (UIA)."""
        import uia_reader
        return uia_reader.room_row(self.uia_nodes("room row"),
                                   self.room)[0] is not None

    def chat_open(self):
        self.open_room()
        self.await_text_a("04-chat", "scen", "the room did not open", "chat")

    def encrypt_app_log(self):
        """The app log as text (fetch_app_log's own file); "" when none."""
        self.fetch_app_log()
        try:
            with open(os.path.join(self.out, "app.log"), encoding="utf-8",
                      errors="replace") as fh:
                return fh.read()
        except OSError:
            return ""

    def encrypt_settle(self):
        """After the confirm click: read A's tree until it proves ON or the
        confirm dialog is gone (the app answered), at most ENCRYPT_SETTLE_CAP
        s -> (uia_reader.encryption_state, tree text). The enable request is
        a blocking call that freezes the UI while a slow server holds it, so
        a dialog in the tree means "in flight", and no press may be repeated
        meanwhile."""
        import uia_reader
        waited = 0
        while True:
            time.sleep(ENCRYPT_SETTLE_POLL)
            waited += ENCRYPT_SETTLE_POLL
            self.frame_a("05-encrypted")   # evidence only
            nodes = self.uia_nodes("encryption state")
            st = uia_reader.encryption_state(nodes)
            if st["on"] or not st["dialog"] or waited >= ENCRYPT_SETTLE_CAP:
                return st, uia_reader.text_of(nodes)

    def encrypt(self):
        """Enable the room's end-to-end encryption, proven by UIA.

        The clicks are not proof: run 20261202T021748Z judged this step OK
        on a frame that still read «Эта комната не зашифрована» with the
        enable button untouched. So the room settings are read back from
        A's tree (uia_reader.encryption_state): the step passes only when
        it proves the ON state (the enabled line, neither the disabled line
        nor the Enable button). When it provably still shows the OFF state,
        the Enable button is pressed again (bounded, every attempt in the
        log). A tree that shows neither state fails at once: a re-click
        there could hit an unknown screen."""
        import uia_reader
        # The chat header opens the room settings (as on Android); the popup
        # menu item has no name under MSAA.
        why = self.open_room_details()
        if why:
            raise StepFail("encrypt: " + why)
        self.room_settings_reveal_enable()
        seen = ""
        for attempt in range(1, ENCRYPT_ENABLE_TRIES + 1):
            self.click_uia("enable encryption button",
                           uia_reader.enable_encryption_button)
            time.sleep(1.5)
            self.click_uia("enable confirm button", uia_reader.confirm_button)
            st, seen = self.encrypt_settle()
            if st["on"]:
                break
            log = self.encrypt_app_log()
            if "enable_encryption" in log and "TimedOut" in log:
                raise StepFail("env: stand did not answer PUT "
                               "m.room.encryption (app.log: enable_encryption "
                               "TimedOut)")
            if st["dialog"]:
                raise StepFail(f"the enable request did not finish in "
                               f"{ENCRYPT_SETTLE_CAP} s: the dialog is still "
                               f"in the tree {seen.strip()[:160]!r}")
            if not st["off_button"]:
                raise StepFail(f"the tree after enabling reads "
                               f"{seen.strip()[:160]!r}: neither the enabled "
                               "line nor the «Включить шифрование» button is "
                               "in it")
            if attempt < ENCRYPT_ENABLE_TRIES:
                self.say(f"encryption not enabled after attempt {attempt}: "
                         f"the tree still reads {seen.strip()[:160]!r}; "
                         "pressing «Включить шифрование» again")
        else:
            raise StepFail(f"encryption still not enabled after "
                           f"{ENCRYPT_ENABLE_TRIES} attempts: the tree "
                           f"reads {seen.strip()[:160]!r}")
        self.click_back("back from room settings")
        time.sleep(2)

    def b_join(self):
        self.disp = free_display(os.path.exists)
        script = os.path.join(REPO, "tool", "linux", "stand_session.sh")
        home = os.path.join(self.out, f"homeB-{self.run}")
        self.home_b = home
        # B starts under stand_session.sh's dbus-run-session with the AT-SPI
        # bridge on; its tree is read with wl_semantics.py --pid <app pid>
        # (that bus) and DISPLAY (b_sem)
        res = subprocess.run([script, self.cfg["STAND_LINUX_BUNDLE"], home,
                              self.disp], capture_output=True, text=True,
                             env=b_start_env(self.env), timeout=120)
        m = re.search(r"pid=(\d+)", res.stdout)
        if res.returncode != 0 or not m:
            raise StepFail("side B did not start: " + res.stderr.strip()[-100:])
        self.pid_b = int(m.group(1))
        self.say("side B session: " + res.stdout.strip())
        self.owned[self.pid_b] = proc_start(self.pid_b)
        self.find_xvfb()
        self.b_sign_in()
        # The first sync of side B's list is not instant (run 20261128T153525Z:
        # ~60 s at 60 rooms / 17 invites): wait until the list's search field
        # is in B's tree, bounded, before searching for the room.
        self.await_b("06-b-sync", lambda: self.b_has_search("B chat list"),
            "side B list did not finish its first sync", "B list synced",
            timeout=B_SYNC_WAIT)
        self.b_act_search("B room search")
        time.sleep(FIELD_FOCUS_SETTLE)
        self.type_b(self.room)
        time.sleep(2.5)
        self.b_accept_and_open()

    def await_b(self, name, check, fail, noun, timeout=None):
        """Bounded poll of B's tree: check() every STEP_POLL seconds for up to
        timeout (STEP_WAIT when not given). A frame is taken per poll as
        evidence only. check may raise StepFail (an unreadable tree) at once."""
        limit = STEP_WAIT if timeout is None else timeout
        waited = 0
        while True:
            self.frame_b(name)   # evidence only
            if check():
                self.say(f"{noun} shown after {waited}s")
                return
            if waited >= limit:
                raise StepFail(f"{fail} after {waited}s")
            time.sleep(STEP_POLL)
            waited += STEP_POLL

    def b_accept_and_open(self):
        """Accept the invite, wait until it is gone, open the room: the chat
        view shows the composer and no invite button, all from B's tree."""
        # The invite must be SEEN before the accept counts: while the list is
        # still first-syncing the tree holds no «Принять», and the gone check
        # below would pass vacuously (run 20261128T153525Z).
        self.await_b("06-b-invite", lambda: self.b_has(
            "B invite button", B_ACCEPT_NEEDLE),
            "side B invite button never showed", "invite button")
        self.b_act("B invite Accept", B_ACCEPT_NEEDLE)
        room = b_room_needle(self.room)
        # gone AND still the chat list with the room in it: another page has
        # no «Принять» either, which proves nothing
        self.await_b("06a-b-accepted", lambda: (
            not self.b_has("B invite button", B_ACCEPT_NEEDLE)
            and self.b_has("B room row", room)),
            "side B invite was not accepted", "invite gone")
        self.b_act("B room row", room)

        def in_chat():
            return (self.b_has("B composer", B_COMPOSER_NEEDLE)
                    and not self.b_has("B invite button", B_ACCEPT_NEEDLE))
        self.await_b("06b-b-chat", in_chat, "side B did not open the room",
                     "B chat")

    def b_window(self):
        """Id of side B's window on its display, or None while there is none."""
        res = subprocess.run(["xdotool", "search", "--onlyvisible", "--name",
                              "."], env={**self.env, "DISPLAY": self.disp},
                             capture_output=True, text=True, timeout=30)
        ids = res.stdout.split()
        return ids[0] if res.returncode == 0 and ids else None

    def b_focus(self):
        """Wait for side B's window, then give it the keyboard focus."""
        end = time.time() + B_START_WAIT
        wid = self.b_window()
        while wid is None and time.time() < end:
            time.sleep(1)
            wid = self.b_window()
        if wid is None:
            raise StepFail("side B has no window on its display")
        self.xdo("windowfocus", "--sync", wid)

    def b_form(self):
        """Wait for the sign-in form itself, not just a window: its homeserver
        and username fields are in B's tree (l10n loginHomeserverFieldLabel,
        loginUsernameFieldLabel; login.dart:1776 / :1893), then focus it."""
        end = time.time() + B_START_WAIT
        while True:
            self.b_focus()
            self.frame_b("06a-b-login")   # evidence only
            if (self.b_has("B homeserver field", B_LOGIN_NEEDLES["server"])
                    and self.b_has("B username field",
                                   B_LOGIN_NEEDLES["user"])):
                return
            if time.time() >= end:
                raise StepFail("side B did not show its sign-in form")
            time.sleep(1)

    def b_type_user(self, user):
        """Type the login into B's field; retype when it did not land. What
        the field holds is read from its AT-SPI text."""
        needle = B_LOGIN_NEEDLES["user"]
        for attempt in range(3):
            self.b_focus()
            self.b_act("B username field", needle, role="text")
            time.sleep(FIELD_FOCUS_SETTLE)
            if attempt:
                self.xdo("key", "ctrl+a")
            self.type_b(user)
            time.sleep(1)
            if user in self.b_field("B username field", needle, role="text"):
                return
        raise StepFail("the login is not in the field after 3 tries")

    def b_sign_in(self):
        """Fill B's sign-in form; the form leaving B's tree proves it landed."""
        self.b_form()
        self.b_act("B homeserver field", B_LOGIN_NEEDLES["server"], role="text")
        time.sleep(FIELD_FOCUS_SETTLE)
        self.xdo("key", "ctrl+a")
        self.type_b(self.cfg["STAND_HOMESERVER"].rstrip("/"))
        time.sleep(1)
        host = homeserver_host(self.cfg["STAND_HOMESERVER"])
        if not host_in_text(host, self.b_field(
                "B homeserver field", B_LOGIN_NEEDLES["server"], role="text")):
            raise StepFail("homeserver not in B's field")
        self.b_type_user(self.user(self.ub))
        self.b_focus()
        # the password field takes the keyboard focus (AT-SPI state FOCUSED)
        # before the secret is typed; its text is hidden and never read
        pw = B_LOGIN_NEEDLES["password"]
        self.b_act("B password field", pw)
        time.sleep(FIELD_FOCUS_SETTLE)
        rc, out, err = self.b_sem("focused", pw)
        if rc == 1:
            raise StepFail(PROBE_REFUSED)
        if rc != 0:
            raise StepFail(self.b_miss("B password field focus", pw, rc, out,
                                       err))
        secret = self.secret(self.ub)
        self.xdo("type", "--delay", "25", "--file", "-", stdin=secret)
        time.sleep(1)
        self.frame_b("06d-b-pass-typed")   # evidence only: no secret shown
        self.xdo("key", "Return")

        def view():
            self.frame_b("06-login-gone")   # evidence only
            return (self.b_has("B homeserver field",
                               B_LOGIN_NEEDLES["server"]), self.b_text())
        self.await_signin(view)

    def recv_ba(self):
        # A's client learns that B joined only from B's first message, so B
        # writes first (a Megolm session A makes earlier is not shared with B)
        time.sleep(self.cfg["sync_wait"])
        before = self.room_event_ids()
        self.b_event = None
        self.send_b("hello from B")
        self.frame_b("07-b-sent")
        self.await_b_event(before, "B's message")
        if not self.wait_text("07-a-received", "hello from b"):
            self.require_room_a("07-a-room", when="recv_ba")
            raise StepFail("A did not show B's message; "
                           + self.recv_note())

    def recv_note(self):
        """FAIL note of recv_ba: b_event=<id> plus A's app.log judged from
        B's event origin_server_ts (host time of the failure minus the wait
        when the event carries none). Never raises."""
        try:
            ev = self.b_event or {}
            eid = ev.get("event_id", "")
            ts = ev.get("origin_server_ts")
            since = ts / 1000.0 if isinstance(ts, (int, float)) else 0.0
            text = ""
            unread = []
            for name, path, raw, err in self.read_app_files():
                if raw is None:
                    # the shared-copy error is the informative one
                    why = " ".join(err.split()).split("shared copy: ")[-1]
                    unread.append(f"{name}: " + mask_app_log(why)[:80])
                else:
                    text += raw.decode("utf-8-sig", "replace") + "\n"
            b_share = self.b_share_note(since)
            if not text.strip():
                why = "; ".join(unread) or "no app launch in this cycle"
                return (f"b_event={eid or 'unknown'} a_log=unread ({why})"
                        + b_share)
            sender = f"@{self.user(self.ub)}:{self.server_domain()}"
            return (f"b_event={eid or 'unknown'} "
                    + recv_diagnosis(text, since, eid, sender)
                    + (" (since=origin_server_ts)" if since
                       else " (since=start: event has no origin_server_ts)")
                    + b_share)
        except Exception as exc:
            return f"diagnosis unavailable: {' '.join(str(exc).split())[:80]}"

    def b_share_note(self, since):
        """" b_share=<lines>" from B's stand.log, " b_share=unread" when it
        cannot be read. Never raises."""
        try:
            home = getattr(self, "home_b", "") or ""
            if not home:
                return " b_share=unread"
            path = os.path.join(home, "stand.log")
            with open(path, encoding="utf-8", errors="replace") as fh:
                return " b_share=" + b_share_lines(fh.read(), since)
        except Exception:
            return " b_share=unread"

    def send_ab(self):
        before = self.room_event_ids()
        self.type_composer("hello from A")
        self.gi("key", "Enter")
        self.await_new_a_event(before, "A's message")
        self.frame_b("08-b-received")   # evidence only

    def edit(self):
        before = self.room_event_ids()
        self.type_composer("to edit", click=False)
        self.gi("key", "Enter")
        # Up edits A's newest SENT message: wait until "to edit" is on the
        # server, not a fixed pause (it raced the send). Not arrived is no
        # verdict here: Up then finds nothing to edit and the expect below
        # fails with what the box holds
        if not self.await_new_a_event(before, "A's message to edit",
                                      fail=False):
            self.say("edit: 'to edit' not on the server yet, Up anyway")
        self.gi("key", "Up")
        time.sleep(1)
        # the edit box opens holding the old text: the whole box is proven
        sfx = expect_core.text("edit_suffix", "windows")
        self.type_composer(sfx, click=False, expect="to edit" + sfx)
        self.gi("key", "Enter")
        self.await_text_a("09-edit-a", "to edit" + sfx,
                          "the edited text is not shown", "edit")
        self.await_new_a_event(before, "A's edit")
        self.frame_b("09b-edit-b")   # evidence only

    def require_room_a(self, frame, when="reply"):
        """StepFail unless A's header still shows the scenario room."""
        import uia_reader
        self.frame_a(frame)
        names, hit = uia_reader.room_header(self.uia_nodes("room header"),
                                            self.room, HEADER_BOX)
        if not hit:
            raise StepFail(f"A left the scenario room during {when}: "
                           f"header shows {' | '.join(names)[:80]!r}")

    # CONTRACT: finder(nodes) -> (box, why) over a fresh UIA read after a right
    # click; returns the box centre. A miss when the full message menu is open
    # (the click beat the hover bar: its Permalink item is in the tree) presses
    # Escape once and reads again; self.hover_menu_seen tells if the menu was
    # seen. A second miss fails with `fail` + the UIA reason and counts.
    def hover_toolbar_item(self, finder, fail):
        import uia_reader
        nodes = self.uia_nodes(fail)
        found, why = finder(nodes)
        self.hover_menu_seen = False
        if found is None and uia_reader.message_menu_open(nodes):
            # the click beat the hover bar: the full menu is open. Escape is
            # safe here (it pops the chat route only on a closed menu); the
            # cursor stays over the bubble, so the hover bar shows next.
            self.hover_menu_seen = True
            self.say("right-click opened the message menu before the hover "
                     "bar: Escape, use the hover bar")
            self.gi("key", "Escape")
            time.sleep(1)
            found, why = finder(self.uia_nodes(fail))
        if found is None:
            raise StepFail(
                f"{fail}: UIA missed: {why} [{uia_reader.LAST_STATS}]"
                + ("; the message menu opened instead and Escape did not "
                   "bring the hover bar" if self.hover_menu_seen else ""))
        return uia_reader.centre(found)

    def hover_emoji_open(self, step, y=None):
        """Is the hover bar's emoji row in A's UIA tree (above y when given)."""
        import uia_reader
        return bool(uia_reader.hover_emojis(self.uia_nodes(step), y))

    def reaction_chip_count(self, step):
        """Reaction chips of A's open chat from UIA; a tree without the
        chat's composer proves nothing about them and fails the step."""
        import uia_reader
        nodes = self.uia_nodes(step)
        if not uia_reader.chat_open(nodes):
            raise StepFail(f"{step}: UIA missed: the chat composer is not in "
                           "the tree, the chip cannot be judged "
                           f"[{uia_reader.LAST_STATS}]")
        return len(uia_reader.reaction_chips(nodes))

    def bubble_point_uia(self, text, step="peer bubble"):
        """-> (x, y) centre of the message bubble holding text, looked up in
        the message timeline only (uia_reader.bubble_by_text, the one bubble
        lookup); a miss fails the step (`<step>: UIA missed: ...`), no frame
        search, and a chat-list preview with the same text is never a hit."""
        import uia_reader
        return self.uia_point_in_window(
            step, lambda nodes: uia_reader.bubble_by_text(nodes, text))

    def reply(self):
        known = self.room_event_ids()
        self.frame_a("10-before-reply-a")
        peer = self.bubble_point_uia("hello from B", "reply")
        self.click(peer, right=True)   # opens the message toolbar
        time.sleep(1.5)
        import uia_reader
        arrow = self.hover_toolbar_item(
            lambda nodes: uia_reader.hover_reply(nodes, peer[1]),
            "no reply arrow in the toolbar after the right click")
        self.click(arrow)
        time.sleep(1.5)
        self.require_room_a("10c-room-a")
        self.type_composer("reply from A")
        self.gi("key", "Enter")
        time.sleep(3)
        self.frame_a("10a-reply-a")
        # Judged by the room data, not by B's screen: a desktop
        # notification of another room carries the same words. The room is
        # encrypted, so the proof is a new event of A in THIS room (a body
        # is checked too when the event is readable).
        mine = self.await_new_a_event(known, "the reply", fail=False)
        if not reply_event_arrived(mine):
            raise StepFail("the reply did not arrive in the scenario room")

    def room_details_ids(self, step="room details"):
        """The semantics ids on A's screen now: the AutomationIds of the tree, and (under MSAA, which
        carries none) the ids of room_details.json that uia_reader finds by their accessible name."""
        import uia_reader
        nodes = self.uia_nodes(step)
        spec = room_details_core.SPEC
        ids = {n["id"] for n in nodes if n["id"]}
        for i in spec["opener_ids"] + spec["details_ids"] + spec["chat_ids"]:
            if uia_reader.node_by_id(nodes, i)[0] is not None:
                ids.add(i)
        return sorted(ids)

    def open_room_details(self):
        """Open the room details from the chat header through tool/scenario/room_details_core (the one path
        of every harness): one tap, then the page must be on screen by its ids; '' or the reason."""
        import uia_reader

        def tap(_opener_id):
            self.click_uia("room settings header", uia_reader.room_settings_header)

        def settle(pred):    # was a fixed 2.5 s: the page is up once its id is listed; same bound
            waited, ids = 0.0, self.room_details_ids()
            while not pred(ids) and waited < 2.5:
                time.sleep(0.5)
                waited += 0.5
                ids = self.room_details_ids()
            return ids
        return room_details_core.open_details(tap, self.room_details_ids, settle)

    def room_settings_reveal_enable(self):
        """Scroll the room settings only when the Enable button is not in the
        tree yet, and log the tree size before and after: in the 06.12 run
        the tree went from 86 nodes to 5 (MSAA route node with no children)
        right after the 25-step wheel scroll while the page showed the
        button, and the framework tree of the same page is complete in the
        semantics spy test, so the read before the scroll tells whether the
        wheel scroll is what empties the bridge."""
        import uia_reader
        self.wheel_reveal("room settings",
                          lambda n: uia_reader.enable_encryption_button(n)[0] is not None, 1, 25,
                          at=stand_agent.column_point)

    def wheel_reveal(self, step, present, scrolls, notches, at=(640, 400),
                     raw=False, first=None):
        """The one wheel scroll of the Windows tool: read the UIA tree and
        return True at once, with no scroll, when present(nodes) holds (a
        semantics test, by AutomationId or a uia_reader helper); else wheel
        down notches, wait 1 s and re-read, up to scrolls times. Logs node
        counts only (never names). first: the tree of a read the caller made a moment ago with nothing sent to
        the app since, taken as the first read. Returns whether the element is present; a
        node whose box lies outside the app window (Flutter keeps cache-extent
        nodes below the fold in the tree) does not count."""
        import uia_reader

        def inside(ns):
            if raw:    # present() judges the window itself, over the full read
                return ns
            # a node below the window is in the tree but not on screen
            bounds = uia_reader.window_bounds(ns)
            return [n for n in ns if not (
                uia_reader.visible(n)
                and uia_reader.outside_bounds(uia_reader.centre(n["box"]),
                                              bounds))]

        point = at   # a point, or a function of the read -> the point (the page's column)
        self.reveal_scrolls_done = 0   # the scrolls really made (read by callers)
        # first: the read the caller just made, nothing sent since; else the latest read while it is still held
        # (held_nodes: no input since, at most HELD_READ_MAX s old; kept, so a click on the node reuses it too)
        nodes = first or self.held_nodes(keep=True) or self.uia_nodes(step)
        if present(inside(nodes)):
            self.say(f"{step}: element in the tree ({len(nodes)} nodes), no scroll")
            return True
        self.say(f"{step}: element not in {len(nodes)} nodes, scrolling")
        for i in range(1, scrolls + 1):
            x, y = point(nodes) if callable(point) else point
            self.gi("scroll", x, y, notches)
            self.reveal_scrolls_done = i
            time.sleep(1)
            before = len(nodes)
            nodes = self.uia_nodes(f"{step} after scroll")
            self.say(f"{step} after scroll {i}/{scrolls}: {before} -> {len(nodes)} nodes")
            if present(inside(nodes)):
                return True
        return False

    def settings(self):
        self.click_back("back to the list")
        time.sleep(2)
        self.click_menu_item(MENU_SETTINGS_LABEL)
        self.await_text_a("11-settings", self.ua,
                          "the settings page does not show the account",
                          "settings")
        self.click_back("back from app settings")
        time.sleep(2)

    def unread_before_restart(self):
        """A is on the chat list, B sends one text into the room, and the
        room's row on A's list must carry an unread badge."""
        import uia_reader
        self.frame_a("11t-list")
        # NO chat may be open when B sends: a listed row does not mean a
        # closed chat (two panes), so the ids of tool/scenario/unread_steps.json
        # decide, and the chat is closed while one of them is in the tree
        with open(os.path.join(HERE, "..", "scenario", "unread_steps.json"),
                  encoding="utf-8") as fh:
            shared = json.load(fh)

        def chat_open(nodes):
            return any(uia_reader.nodes_with_id(nodes, i)
                       for i in shared["chat_open_ids"])
        for _ in range(shared["max_back"]):
            nodes = self.uia_nodes("room row")
            if (not chat_open(nodes)
                    and uia_reader.room_row(nodes, self.room)[0] is not None):
                break
            self.click_back("close the open chat")
            time.sleep(2)
        # the loop left on a read that showed the list and no chat: that read is the answer unless a back click
        # went after it (then the input counter makes this a fresh read)
        if self.first_look(lambda: chat_open(self.uia_nodes("room row"))):
            raise StepFail("unread_before_restart: the chat is still open "
                           f"after {shared['max_back']} back clicks")
        before = self.room_event_ids()
        self.b_event = None
        self.send_b(f"{UNREAD_PROBE} {self.run}", prefix="11")
        self.frame_b("11b-b-sent")
        self.await_b_event(before, "B's unread probe")

        def badge(_path):
            nodes, row = self.room_row_in_view("unread badge", must=False)
            if row is None:
                return False
            return uia_reader.row_unread(nodes, row["box"])[0] is not None
        self.await_frame(lambda: self.frame_a("11u-unread-list"), badge,
                         "no unread badge on the room row of the list",
                         "unread badge")

    def restart(self):
        self.gi("close", "barechat")   # a failure (no process) fails the step; success means no process is left
        self.app_down = True
        self.start_app()
        self.t_relaunch = time.monotonic()
        self.listed_ms = None
        def room_listed(path):
            import uia_reader
            nodes = self.uia_nodes("room row after the restart")
            if uia_reader.login_form_open(nodes):
                raise StepFail("the sign-in form after the restart")
            return uia_reader.room_row(nodes, self.room)[0] is not None
        self.await_frame(lambda: self.frame_a("12-restart"), room_listed,
                         "the room is not in the list after the restart",
                         "room after restart", poll=RESTART_POLL)
        self.listed_ms = round((time.monotonic() - self.t_relaunch) * 1000)
        self.ms["restart"] = self.listed_ms
        self.say(f"relaunch -> room listed: {self.listed_ms} ms")

    def reset_to_known(self, passed):
        """Back to the known state between independent steps (run_steps calls
        it after a dirty failure; no step row): relaunch the app, the saved
        session must bring it to the chat list (a sign-in form fails the
        reset), the room listed when chat_list had made it, and the room
        opened again when chat_open had passed. `passed` is the set of
        names of the steps that passed."""
        self.resets += 1
        self.say(f"reset {self.resets}: relaunch, back to the known state")
        self.start_app()

        def listed(path):
            import uia_reader
            nodes = self.uia_nodes("list after the reset")
            if uia_reader.login_form_open(nodes):
                raise StepFail("the sign-in form after the relaunch")
            if "chat_list" not in passed:
                return True
            return uia_reader.room_row(nodes, self.room)[0] is not None
        self.await_frame(lambda: self.frame_a(f"reset{self.resets:02d}"),
                         listed, "the room is not in the list after the "
                         "relaunch", "list after the reset",
                         poll=RESTART_POLL)
        if "chat_open" in passed:
            self.chat_open()

    def skip_row(self, name, reason):
        """The row of a step the runner did not call."""
        self.skipped.append(name)
        reason = " ".join(reason.split())[:160]
        self.record(name, "SKIP", None, f"SKIP {name} {reason}")

    def restart_history(self):
        self.open_room()
        needles = ("hello from b", "hello from a")
        seen = []

        def both(path):
            # the message text is in the accessible names of the chat's nodes
            import uia_reader
            text = " ".join(n["name"] for n in self.uia_nodes(
                "history after the restart") if uia_reader.visible(n))
            seen[:] = [n for n in needles if not contains(text, n)]
            return not seen
        try:
            self.await_frame(lambda: self.frame_a("12b-history"), both,
                             "history", "history", poll=RESTART_POLL)
        except StepFail:
            raise StepFail(f"history after the restart lacks: {seen[0]}")
        if self.t_relaunch is not None:
            ms = round((time.monotonic() - self.t_relaunch) * 1000)
            self.ms["restart_history"] = ms
            self.say(f"relaunch -> history visible: {ms} ms "
                     f"(room listed: {self.listed_ms} ms)")

    def api(self, method, path, token=None, body=None):
        """One call of the client API as a plain HTTP request -> parsed JSON."""
        return peer_core.client_json(self.cfg["STAND_HOMESERVER"], method, path, token, body,
                                     self.api_timeout)

    def room_event_ids(self):
        """Ids of the scenario room's events now, taken before A acts."""
        return {e.get("event_id") for e in self.b_messages()}

    def await_new_a_event(self, before_ids, what, tries=3, fail=True):
        """A's events in the scenario room that are not in before_ids.

        Judged by the room data, not by B's screen: a desktop
        notification of another room carries the same words. The room is
        encrypted, so the proof is a NEW event of A's sender in THIS room;
        what it says is not proven. fail=False returns the (maybe empty)
        list instead of raising."""
        sender = f"@{self.user(self.ua)}:{self.server_domain()}"
        mine = []
        for _ in range(tries):
            mine = [e for e in new_events(self.b_messages(), before_ids)
                    if e.get("sender") == sender]
            if mine:
                break
            time.sleep(self.cfg["sync_wait"] / 5)
        if fail and not mine:
            raise StepFail(f"{what} did not arrive in the scenario room: no "
                           "new event of A in it")
        return mine

    api_timeout = 30   # seconds per request; a test may shorten it

    def _b_login(self):
        """Side B's API session: one password login per run, token kept."""
        ans = peer_core.mx_login(self.api, self.user(self.ub), self.secret(self.ub))
        self.b_tok = ans["access_token"]
        self.b_uid = ans.get("user_id", "")
        return self.b_tok

    def _b_call(self, method, path):
        """One call as B on the kept session. A request that timed out is
        repeated once; a dead token (401 M_UNKNOWN_TOKEN) means one new login
        and the same call again."""
        relogged = retried = False
        while True:
            try:
                tok = self.b_tok or self._b_login()
                return self.api(method, path, tok)
            except urllib.error.HTTPError as exc:
                if exc.code == 401 and not relogged \
                        and b"M_UNKNOWN_TOKEN" in (exc.read() or b""):
                    relogged = True
                    self.say("B api: token rejected, logging in again")
                    self.b_tok = None
                    continue
                raise
            except (TimeoutError, urllib.error.URLError) as exc:
                reason = exc.reason if isinstance(exc, urllib.error.URLError) \
                    else exc
                if retried or not isinstance(reason, TimeoutError):
                    raise
                retried = True
                self.say(f"B api {method} {path.split('?')[0]}: timed out, "
                         "retrying once")

    def _b_room_named(self, rid):
        """Is the room's name event the scenario room's name (one event)."""
        try:
            ev = self._b_call("GET", peer_core.path("name_event", rid))
        except urllib.error.HTTPError as exc:
            if exc.code == 404:   # a room without a name
                return False
            raise
        if "name" in ev:
            return ev["name"] == self.room
        # an answer without a name (an older server, an emptied name): the
        # full state of this one room decides
        st = self._b_call("GET", peer_core.path("state", rid))
        return peer_core.state_has_name(st, self.room)

    def _b_room_id(self):
        """The scenario room's id as B sees it, looked up once and kept while
        it is still among B's joined rooms and the room name is unchanged."""
        joined = self._b_call("GET", peer_core.path("joined_rooms"))["joined_rooms"]
        if self.b_rid and self.b_rid_name == self.room and self.b_rid in joined:
            return self.b_rid
        self.b_rid = None
        for rid in joined:
            if self._b_room_named(rid):
                self.b_rid, self.b_rid_name = rid, self.room
                return rid
        raise StepFail("B does not see the scenario room through the API")

    def b_messages(self):
        """The raw /messages of the scenario room as side B reads it."""
        return self._b_call(
            "GET", peer_core.path("messages", self._b_room_id(), 30))["chunk"]

    def b_api_logout(self):
        """End of the run: the one logout of B's kept session, best effort."""
        tok, self.b_tok, self.b_rid = self.b_tok, None, None
        if tok:
            try:
                peer_core.mx_logout(self.api, tok)
            except Exception as exc:
                self.say(f"B api logout: {exc}")

    def room_row_in_view(self, step, must=True):
        """-> (nodes, row) of ONE read in which the scenario room's row lies
        fully inside the app window. EVERY read of something inside a row (its
        preview, unread badge, ...) goes through here: a row half clipped at
        the bottom of a long list is found by room_row, but its inner nodes
        are cut off (autobuild red 5481e014: preview 0 hits). A row that is
        only partly inside is wheeled up over the list column (the same
        predicate in the loop and in the final check) up to
        stand_agent.REVEAL_SCROLLS times; one still not inside fails the step
        with the true scroll count. must=False: a row not in the tree is
        (nodes, None)."""
        import uia_reader

        def find(ns):      # the one room-name pick of this helper
            return uia_reader.room_row(ns, self.room)

        def row_inside(ns):
            row = find(ns)[0]
            if row is None:
                return False
            win = uia_reader.window_bounds(ns)[0][1]
            b = row["box"]
            return win[0] <= b[0] and win[1] <= b[1] and b[2] <= win[2] and b[3] <= win[3]

        nodes = self.uia_nodes(step)
        row, why = find(nodes)
        if row is None:
            if must:
                raise StepFail(f"{step}: UIA missed: {why} "
                               f"[{uia_reader.LAST_STATS}]")
            return nodes, None
        done = 0
        if not row_inside(nodes):
            self.say(f"{step}: room row box {tuple(row['box'])} is not fully inside "
                     f"the window, scrolling it into view")
            self.wheel_reveal(step, row_inside, stand_agent.REVEAL_SCROLLS,
                              stand_agent.REVEAL_NOTCHES,
                              at=stand_agent.column_point, raw=True)
            done = self.reveal_scrolls_done
            nodes = self.uia_nodes(step)
            row = find(nodes)[0]
            if row is None or not row_inside(nodes):
                raise StepFail(f"{step}: the room row stays partly outside the "
                               f"window after {done} scrolls [{len(nodes)} nodes]")
        return nodes, row

    def e2ee_preview_after_restart(self):
        import uia_reader
        self.frame_a("12a-preview")
        nodes, row = self.room_row_in_view("room row after the restart")
        # Russian stale previews ("Пока нет сообщений") are matched in both
        # locales; the preview line is the row's own UIA node
        text, why = uia_reader.row_preview(nodes, row["box"])
        if text is None:
            raise StepFail(f"room preview after the restart: UIA missed: {why} "
                           f"[{uia_reader.LAST_STATS}]")
        self.say(f"preview: {text[:120]}")
        if preview_is_empty(text):
            raise StepFail("the encrypted room preview says there are no "
                           "messages after the restart")
        if not any(contains(text, w) for w in
                   ("reply from a", "after", UNREAD_PROBE)):
            raise StepFail("the room preview does not show the last message")

    def _react_probe(self, y):
        """Evidence only, never raises and never changes the flow: what lies
        over the emoji button of the open hover bar (a snackbar?) just before
        the click."""
        try:
            self.frame_a("16b-row-open")
            import uia_reader
            nodes = self.uia_nodes("react probe")
            row = uia_reader.hover_emojis(nodes, y)
            if not row:
                self.say("react probe: no emoji button in a fresh read")
                return
            node = row[1] if len(row) > 1 else row[-1]
            over = uia_reader.overlapping(nodes, node["box"])
            self.say(f"react probe: emoji box={node['box']} "
                     f"name={node['name']}; over it: "
                     + "; ".join(f"{n}|{t}|{b}" for n, t, b in over))
        except Exception as exc:  # noqa: BLE001 - measurement only
            try:
                self.say(f"react probe: failed: {exc!r}")
            except Exception:  # noqa: BLE001
                pass

    def e2ee_reaction(self):
        # the room is open since the reconnect block; B's bubble is the first
        before = self.b_messages()
        known = {e.get("event_id") for e in before}
        self.frame_a("16a-before-react")   # evidence only
        empty_before = self.empty_own_bubbles("own bubbles before the reaction")
        # B's last message in A's open chat is "offline from B" (b_send_offline,
        # shown by recv_after_restore); only A's "after restore from A" is
        # newer, so it is on screen, unlike "hello from B" and the unread probe
        # that may have scrolled out
        peer = self.bubble_point_uia(REACT_PEER_TEXT, "react")
        self.click(peer, right=True)
        time.sleep(1.5)
        import uia_reader
        emoji = self.hover_toolbar_item(
            lambda nodes: uia_reader.hover_emoji(nodes, peer[1]),
            "no row of emoji after the right click")
        self._react_probe(peer[1])
        self.click(emoji)
        time.sleep(3)
        sender = f"@{self.user(self.ua)}:{self.server_domain()}"
        # A swallowed click leaves the row open and sends nothing (run
        # 20261204T122942Z: three identical frames after the click, app
        # rendering, no event from A). A tap that took effect closes the row at
        # once, so an open row AND no event from A on the wire means the click
        # never landed: click once more on a fresh read. The wire is read
        # first so a merely slow tap is never toggled off by the second click.
        still_open = self.hover_emoji_open("emoji row after the click", peer[1])
        if still_open and not any(
                e.get("sender") == sender
                for e in new_events(self.b_messages(), known)):
            again, _why = uia_reader.hover_emoji(
                self.uia_nodes("emoji row retry"), peer[1])
            if again is not None:
                self.say("emoji click not taken (row open, no event from A "
                         "on the wire): click once more")
                self.click(uia_reader.centre(again))
                time.sleep(3)
                still_open = self.hover_emoji_open(
                    "emoji row after the retry", peer[1])
        # The click normally closes the toolbar itself, and Escape on a closed
        # toolbar pops the chat route; so press it only while the emoji row is
        # still open (an open row would intercept the withdraw click).
        if still_open:
            self.say("emoji row still open after the click: Escape")
            self.gi("key", "Escape")
            time.sleep(1)
        else:
            self.say("emoji row closed by the click: no Escape")
        problems = []
        wire = None
        for _ in range(3):   # the event may take a moment to reach the server
            wire = new_events(self.b_messages(), known)
            if any(e.get("sender") == sender for e in wire):
                break
            time.sleep(self.cfg["sync_wait"] / 5)
        problems += reaction_wire_problems(wire, sender)
        self.frame_a("16c-after-react")   # evidence only
        empty_after = self.empty_own_bubbles("own bubbles after the reaction")
        if empty_after > empty_before:
            problems.append(f"point 2: A shows {empty_after} empty own "
                            f"bubble(s) after the reaction, {empty_before} "
                            "before")
        if self.reaction_chip_count("reaction chip on A") < 1:
            problems.append("point 3: A shows no reaction on B's message")
        if not poll(lambda: self.b_shows_reaction("16d-b-reaction"),
                    self.cfg["sync_wait"] * 2):
            problems.append("point 3: B shows no reaction on B's message")
        if problems:
            raise StepFail("; ".join(problems))

    def app_state(self):
        """(alive, responding) of A's app process in the guest, read-only."""
        rc, text = self.ps(APP_STATE_PS)
        self.say(f"app state: {' '.join(text.split())[:100]}")
        return parse_app_state(text)

    def guest_clock(self):
        """The guest's local time "yyyy-MM-dd HH:mm:ss", or None."""
        try:
            rc, text = self.ps("'GCLOCK ' + (Get-Date).ToString("
                               "'yyyy-MM-dd HH:mm:ss')\n")
        except Exception:
            return None
        m = re.search(r"GCLOCK (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)", text)
        return m.group(1) if m else None

    def save_crash_evidence(self, since):
        """Event-log text and WER entries about the app since the guest time
        `since` into the run directory (read-only on the guest) -> file name."""
        import guest_agent
        name = f"crash-evidence-{self.run}.txt"
        since = since or "2000-01-01 00:00:00"
        try:
            rc, text = self.ps(CRASH_PS.replace(
                "@SINCE@", guest_agent.ps_quote(since)))
        except Exception as exc:
            text = f"could not read the guest: {exc}"
        with open(os.path.join(self.out, name), "w", encoding="utf-8") as fh:
            fh.write(text)
        return name

    def empty_own_bubbles(self, step):
        """Own message bubbles of A's open chat that hold no message text,
        from UIA (uia_reader.empty_own_bubbles); a tree without the chat's
        composer proves nothing and fails the step."""
        import uia_reader
        nodes = self.uia_nodes(step)
        if not uia_reader.chat_open(nodes):
            raise StepFail(f"{step}: UIA missed: the chat composer is not in "
                           f"the tree [{uia_reader.LAST_STATS}]")
        if uia_reader.own_bubbles_seen(nodes) == 0:
            # 0 empty bubbles is only a verdict when bubbles were seen: the
            # bubble is a label-less container (message_bubble.dart:2936), so
            # without AutomationIds (MSAA) none is ever in the tree
            raise StepFail(f"{step}: own bubbles not visible over UIA (MSAA "
                           "exposes no bubble id): the count of empty ones "
                           f"cannot be judged [{uia_reader.LAST_STATS}]")
        return uia_reader.empty_own_bubbles(nodes)

    def b_shows_reaction(self, frame_name):
        """B shows the reaction: a reaction chip is in B's AT-SPI tree. The
        chip's label is '<emoji> — N reaction(s) — Tap a reaction to toggle
        · long-press to copy' (message_bubble.dart:4028-4032), matched by
        its l10n hint chatViewTapReactionToToggleHint, en and ru. A frame is
        taken as evidence only."""
        self.frame_b(frame_name)
        return self.b_has("B reaction chip", arb_regex(
            "chatViewTapReactionToToggleHint", anchor=False))

    def b_chip_gone(self, frame_name="17d-b-chip"):
        """Withdrawn on B: no reaction chip in B's tree (see
        b_shows_reaction; an unreadable tree fails, it never reads 'gone')."""
        return not self.b_shows_reaction(frame_name)

    # START_WITHDRAW_VIEW
    def withdraw_view_problems(self, tag, chips=True):
        """No removed-message bubble in A's UIA tree and B's AT-SPI tree, and
        (when `chips`) no reaction; `tag` names the moment. The bubble count
        is NOT judged: a removed chip shrinks B's bubble and scrolls one more
        bubble of A into view without any new message. Both trees must be
        readable: an empty tree is a failure, never "nothing found"."""
        out = []
        if chips:
            try:
                if self.reaction_chip_count(f"reaction chip on A {tag}"):
                    out.append(f"(c) reaction chip on A {tag}")
            except StepFail as exc:
                out.append(f"(c) {exc}")
        try:
            a_text = self.a_text(f"removed bubble on A {tag}", need_tree=True)
            if any(contains(a_text, w) for w in deleted_words()):
                out.append(f"deleted-message bubble on A {tag}")
        except StepFail as exc:
            out.append(f"(c) A {tag} could not be judged: {exc}")
        try:
            if chips and not self.b_chip_gone(f"17g-b-chip-{tag[:5]}"):
                out.append(f"(c) reaction chip on B {tag}")
            b_text = self.b_text()
            if any(contains(b_text, w) for w in deleted_words()):
                out.append(f"deleted-message bubble on B {tag}")
        except StepFail as exc:
            out.append(f"(c) B {tag} could not be judged: {exc}")
        return out
    # END_WITHDRAW_VIEW

    def e2ee_reaction_withdraw(self):
        # A takes back its own reaction; the app has to stay alive and the
        # chip has to go from both sides
        since = self.guest_clock()
        import uia_reader
        self.frame_a("17a-before-withdraw")
        self.click_in_window("reaction chip to take back",
                             uia_reader.reaction_chip)
        time.sleep(3)
        alive, responding = self.app_state()
        if not alive:
            name = self.save_crash_evidence(since)
            raise StepFail("(a) A's app process is gone after the withdrawal; "
                           f"guest crash evidence in {name}")
        problems = []
        try:
            self.frame_a("17b-after-withdraw")   # evidence only
        except StepFail as exc:
            raise StepFail(f"(b) no screenshot of A's window: {exc}")
        # The toolbar may stay open after the withdraw (17b of run
        # 20261122T214737Z). Escape only while the emoji row is still found:
        # on a closed toolbar it would pop the chat route.
        if self.hover_emoji_open("emoji row after the withdraw"):
            self.say("emoji row still open after the withdraw: Escape")
            self.gi("key", "Escape")
            time.sleep(1)
        if not responding:
            problems.append("(b) A's window does not respond")
        # CONTRACT: a tree without the chat's composer proves nothing about
        #   the chip, so "gone" needs a tree that has the open chat; a last
        #   read without it fails the step
        seen = {}

        def chip_gone_on_a():
            nodes = self.uia_nodes("reaction chip gone on A")
            seen["chat"] = uia_reader.chat_open(nodes)
            if not seen["chat"]:
                return False
            return not uia_reader.reaction_chips(nodes)
        if not poll(chip_gone_on_a, self.cfg["sync_wait"]):
            if not seen.get("chat"):
                problems.append(
                    "(c) the chip on A could not be judged: the chat "
                    "composer is not in the UIA tree")
            else:
                problems.append("(c) the chip is still shown on A")
        if not poll(lambda: self.b_chip_gone("17d-b-chip"),
                    self.cfg["sync_wait"] * 2):
            problems.append("(c) the chip is still shown on B")
        self.frame_b("17g-b-after")   # evidence only
        problems += self.withdraw_view_problems("after withdraw", chips=False)
        if not self.app_state()[0]:
            name = self.save_crash_evidence(since)
            problems.append(f"(a) app process gone later; evidence {name}")
        else:
            try:   # the same three facts after a restart of A
                self.restart()
                self.open_room()
                time.sleep(4)
                self.frame_a("17h-a-restart")   # evidence only
                self.frame_b("17i-b-restart")   # evidence only
                problems += self.withdraw_view_problems("after restart")
            except StepFail as exc:
                problems.append(f"restart of A for the re-check: {exc}")
        if problems:
            raise StepFail("; ".join(problems))

    def guest_now(self):
        """UTC ticks on the guest's own clock, or None when it cannot be read."""
        try:
            rc, text = self.ps("'TICKS ' + [DateTime]::UtcNow.Ticks\n")
        except Exception:
            return None
        m = re.search(r"TICKS (\d+)", text)
        return int(m.group(1)) if m else None

    def guest_password_absent(self):
        """The files that carried a typed password into the guest are gone."""
        import guest_agent
        tmp = guest_agent.guest_tmp()
        rc, text = self.ps(
            f"Get-ChildItem -LiteralPath '{tmp}' -Filter 'input*' "
            "-ErrorAction SilentlyContinue | ForEach-Object "
            "{ 'LEFT ' + $_.Name + ' ' + $_.LastWriteTimeUtc.Ticks }\n"
            "'CHECKED'\n")
        if "CHECKED" not in text:
            raise StepFail("could not look at the guest input scratch")
        left = [ln[5:].split() for ln in text.splitlines()
                if ln.startswith("LEFT ")]
        reason = password_files_reason(left, self.guest_t0)
        if reason:
            raise StepFail(reason)

    def fw_block(self):
        address = stand_address(self.cfg["STAND_HOMESERVER"])
        self.fw_name = f"{FW_PREFIX}{self.run}-{os.getpid()}"
        rc, text = self.ps(fw_script(self.fw_name, address))
        self.say(f"firewall block rc={rc} rules={fw_count(text)}")
        if fw_count(text) != 1:
            raise StepFail("the block rule was not created in the guest")
        # The rule does not drop a connection that is already open: close those to the stand now.
        script = tcp_close_script(address)
        rc, text = self.ps(script)
        res = tcp_close_result(text)
        self.say(f"tcp close rc={rc} tcp_closed={res['closed'] if res else None}"
                 f" tcp_live={res['live'] if res else None} codes={res['codes'] if res else None}")
        problem = None
        if rc != 0 or res is None:
            problem = "no usable output"
        elif res["live"] is None:
            problem = "output is the old format without tcp_live"
        elif res["live"] > 0:
            problem = f"{res['live']} live connection(s) remain (state:port) {res['rows']} codes={res['codes']}"
        if problem:
            # Do not leave the guest half-blocked: take the rule just created away (the one path).
            try:
                self.fw_unblock()
            except Exception as exc:  # noqa: BLE001
                self.say(f"rule removal after a failed tcp close also failed: {exc}")
            raise StepFail(f"closing open connections to the stand failed: {problem} rc={rc} "
                           f"out={(text or '')[-300:]!r} script={script!r}")
        time.sleep(3)

    def fw_unblock(self):
        """Remove the rule and check it is gone; StepFail when it is not."""
        if not self.fw_name:
            return
        rc, text = self.ps(fw_script(self.fw_name))
        self.say(f"firewall unblock rc={rc} rules={fw_count(text)}")
        if fw_count(text) != 0:
            raise StepFail("the block rule is still in the guest")
        self.fw_name = None

    def net_cut(self):
        self.fw_block()
        self.wait_offline()

    def wait_offline(self):
        """The cut is in force only when app A itself shows it: the Windows rule does not drop a connection
        that is already open, so A keeps getting from its long-poll until it reopens one. Polls A's UIA text for
        the composer line chatViewSendingDisabledOffline (all stand locales); the limit is net_cut_offline (the
        app's 45 s offline timer plus margin). Side B is NOT waited for: it is the Linux bundle on the host's
        Xvfb, outside the guest the firewall rule is in, so it never goes offline and must keep delivering."""
        limit = expect_core.wait("net_cut_offline", "windows")
        words = _arb_names("chatViewSendingDisabledOffline")
        if not poll(lambda: any(contains(self.a_text("A going offline"), w) for w in words), limit, STEP_POLL):
            raise StepFail(f"app A did not go offline within {limit}s (net_cut_offline) after the block")

    def b_send_offline(self):
        self.send_b(REACT_PEER_TEXT)
        time.sleep(expect_core.wait("net_offline_settle", "windows",
                                    self.cfg["sync_wait"]))
        self.frame_a("13-a-offline")   # evidence only
        if contains(self.a_text("A during the cut", need_tree=True),
                    REACT_PEER_TEXT.lower()):
            raise StepFail(expect_core.verdict("net_peer_leaked_while_cut",
                                               "windows"))

    def net_restore(self):
        self.fw_unblock()

    def recv_after_restore(self):
        # no restart of the app: it has to reconnect by itself
        if not self.wait_text("14-a-reconnected", REACT_PEER_TEXT.lower(),
                              expect_core.wait("net_reconnect", "windows",
                                               self.cfg["sync_wait"])):
            raise StepFail(expect_core.verdict(
                "net_peer_missing_after_restore", "windows"))

    def send_after_restore(self):
        before = self.room_event_ids()
        self.type_composer(expect_core.text("net_phone_text", "windows"))
        self.gi("key", "Enter")
        self.await_new_a_event(before, "A's message sent after the network "
                               "came back", tries=20)
        self.frame_b("15-b-received")   # evidence only

    def find_xvfb(self):
        n = self.disp[1:]
        try:
            with open(x_lock(n), encoding="ascii") as fh:
                lock = fh.read()
            pid = lock.strip()
            with open(os.path.join(os.sep, "proc", pid, "cmdline"), "rb") as fh:
                self.pid_x = own_xvfb_pid(self.disp, lock, fh.read())
        except (OSError, ValueError):
            self.pid_x = None
        if self.pid_x:
            self.owned[self.pid_x] = proc_start(self.pid_x)

    def cleanup(self):
        if self.fw_name:   # first: whatever happened, the guest net is restored
            try:
                self.fw_unblock()
            except Exception as exc:
                self.say(f"firewall cleanup: {exc}")
                self.cleanup_left = "firewall"
        stand_agent.stop(self)   # the stub of the agent steps, whatever happened
        # only what this run started, by recorded pid and start time
        left = stop_recorded(self.owned)
        if left:
            self.say(f"host cleanup: still alive {left}")
            self.cleanup_left = self.cleanup_left or "host " + \
                " ".join(str(p) for p in left)
        try:
            self.gi("close", "barechat")
        except Exception as exc:
            self.stop_guest_app(str(exc))

    def stop_guest_app(self, reason):
        """The session-1 close failed: stop this run's own barechat.exe from
        the agent's session 0 (SYSTEM), by full executable path, never by name
        alone. Anything left, or a failed call, makes the run FAIL cleanup."""
        import guest_agent
        exe = self.cfg["STAND_WIN_EXE_DIR"].rstrip("\\/") + "\\barechat.exe"
        script = STOP_APP_PS.replace("@EXE@", guest_agent.ps_quote(
            exe.replace("/", "\\").lower()))
        why = " ".join(reason.split())[:200]
        try:
            rc, text = self.ps(script)
        except Exception as exc:
            self.say(f"close failed: {why}; session 0 call failed: {exc}")
            self.cleanup_left = self.cleanup_left or \
                f"guest barechat {' '.join(str(exc).split())[:100]}"
            return
        stopped, left = [], []
        for ln in (text or "").splitlines():
            parts = ln.split()
            if len(parts) == 2 and parts[1].isdigit():
                if parts[0] == "STOPPED":
                    stopped.append(parts[1])
                elif parts[0] == "LEFT":
                    left.append(parts[1])
        self.say(f"close failed: {why}; stopped from session 0: "
                 + (" ".join(stopped) if stopped else
                    "nothing of ours was running") +
                 (f"; still running: {' '.join(left)}" if left else ""))
        if left:
            self.cleanup_left = self.cleanup_left or \
                "guest barechat " + " ".join(left)
        elif rc != 0:
            self.cleanup_left = self.cleanup_left or \
                f"guest barechat session 0 script rc={rc}"

    def leftover(self, *args):
        """The shared leftover tool with these arguments -> (rc, its line)."""
        res = subprocess.run([sys.executable, os.path.join(
            REPO, "scripts", "leftover_check.py"), *args],
            capture_output=True, text=True, timeout=60, env=self.env)
        return res.returncode, (res.stdout or res.stderr).strip()

    def end_check(self):
        """After cleanup nothing of ours may be left, whoever started it."""
        # only this run's own tree: the host is shared, and another session's
        # test process that appeared meanwhile is not ours to fail on
        rc, text = self.leftover("check", "--since", self.snap,
                                 "--within", str(os.getpid()))
        if rc != 0:
            self.say(f"leftover check: rc={rc} {text}")
            m = re.search(r"pid=([\d,]+)", text)
            self.cleanup_left = self.cleanup_left or "host " + (
                m.group(1) if m else f"check-rc{rc}")
        # the client and Xvfb are started detached (setsid, background), so
        # they sit outside our process tree: check the recorded pids directly
        alive = [p for p, t in self.owned.items()
                 if t and proc_start(p) == t]
        if alive:
            self.say(f"owned process still alive: {alive}")
            self.cleanup_left = self.cleanup_left or "host " + \
                " ".join(str(p) for p in alive)

    def wrapped(self, idx, name, fn=None):
        """The step plus its frame, its line and its row in the table."""
        fn = fn or getattr(self, name)

        def run():
            self.last_frame = None
            self.meter.begin()   # the step's wall time and guest calls: its ms column and log line (record)
            self.exec_t0 = guest_agent_snapshot()
            try:
                fn()
                if self.last_frame is None:
                    self.frame_a(f"s{idx:02d}-{name}")
            except StepSkip as exc:
                self.skipped.append(name)
                reason = " ".join(str(exc).split())[:160]
                self.record(name, "SKIP", self.last_frame,
                            "SKIP " + name + " " + reason,
                            reason=str(exc))
                return
            except Exception as exc:
                frame = self.last_frame
                try:
                    frame = self.frame_a(f"s{idx:02d}-{name}-fail")
                except Exception:
                    pass
                reason = " ".join(str(exc).split())[:160]
                self.record(name, "FAIL", frame, "FAIL " + name + " " + reason,
                            reason=str(exc))
                raise
            self.record(name, "OK", self.last_frame, "OK " + name)
        return run

    def record(self, name, result, frame, line, reason=""):
        self.rows.append((name, result, frame or "-"))
        # one cell: whitespace (tabs, newlines) collapsed, 300 chars, logins masked
        self.row_reason[name] = (mask_app_log(
            " ".join(str(reason).split())[:300]) or "-")
        # this process's own guest calls (UIA reads, self.ps); the tools' calls came in through tool()
        ex, calls = guest_agent_since(self.exec_t0)
        self.meter.add(ex, calls)
        self.exec_t0 = guest_agent_snapshot()
        wall = self.meter.end()
        # taken now: the re-check of the withdraw step restarts the app again. A time the step measured
        # itself (restart) stays; every other row, skips included, gets the step's wall ms.
        self.row_ms[name] = self.ms.pop(name, "") or wall
        # the log line carries the step's wall time and guest calls, so a slow run is split by step;
        # stdout keeps the bare line
        extra = self.meter.line()
        self.say(line + f" wall_ms={wall}" + (" " + extra if extra else ""))
        print(line, flush=True)

    def write_table(self):
        return run_core.write_table(
            os.path.join(self.out, "steps.tsv"), "windows",
            [tuple(row) + (str(self.row_ms.get(row[0], "")), self.row_reason.get(row[0], "-"))
             for row in self.rows])

    def steps(self):
        out = []
        for i, n in enumerate(STEPS):
            out.append((n, self.wrapped(i + 1, n)))
            if n == "restart_history":   # the agent steps: after the restart block
                for a in stand_agent.agent_step_names(os.environ):
                    out.append((a, self.wrapped(
                        i + 1, a, lambda fn=stand_agent.step_runner(a): fn(self))))
        for n in stand_media.media_step_names(os.environ):
            out.append((n, self.wrapped(
                len(out) + 1, n,
                lambda fn=stand_media.step_runner(n): fn(self))))
        return out

    def check_password_absent(self):
        """Last row, after the cleanup and whatever the outcome.

        purpose: Only the current run's leftovers fail the gate. Pre-existing
          files fail nothing but travel both into the log line and into the
          verdict line, so a file locked by a dead guest process cannot hold
          every later tick red while staying visible.
        Returns (fail_reason, warning): one of them is "".
        """
        try:
            fail, warn = password_files_status(self.guest_leftover_files(),
                                               self.guest_t0)
        except Exception as exc:
            reason = " ".join(str(exc).split())[:160]
            self.record(PASSWORD_STEP, "FAIL", "-", f"FAIL {PASSWORD_STEP} {reason}")
            self.write_table()
            return reason, ""
        if fail:
            self.record(PASSWORD_STEP, "FAIL", "-", f"FAIL {PASSWORD_STEP} {fail}")
            self.write_table()
            return fail, ""
        note = f"OK {PASSWORD_STEP}" + (f" (warning: {warn})" if warn else "")
        self.record(PASSWORD_STEP, "OK", "-", note)
        self.write_table()
        return "", warn

    def guest_leftover_files(self):
        """The guest input-scratch listing behind the password gate."""
        import guest_agent
        tmp = guest_agent.guest_tmp()
        rc, text = self.ps(
            f"Get-ChildItem -LiteralPath '{tmp}' -Filter 'input*' "
            "-ErrorAction SilentlyContinue | ForEach-Object "
            "{ 'LEFT ' + $_.Name + ' ' + $_.LastWriteTimeUtc.Ticks }\n"
            "'CHECKED'\n")
        if "CHECKED" not in text:
            raise StepFail("could not look at the guest input scratch")
        return [ln[5:].split() for ln in text.splitlines()
                if ln.startswith("LEFT ")]

    def prune_devices(self):
        """Delete the accounts' stale devices (shared tool/scenario/stand_prep.py); notes go to the log only."""
        try:
            sys.path.insert(0, os.path.join(REPO, "tool", "scenario"))
            import stand_prep
            env = dict(self.env)
            env.setdefault("STAND_HOMESERVER", self.cfg.get("STAND_HOMESERVER", ""))
            for line in stand_prep.prune_accounts([self.user(self.ua), self.user(self.ub)],
                                                  ["a", "b"], environ=env):
                self.say(line)
        except Exception as exc:  # noqa: BLE001
            self.say("peer prune: helper failed: %s" % type(exc).__name__)

    def execute(self):
        """Run all steps, always clean up and write the table -> (line, rc)."""
        self.guest_t0 = self.guest_now()
        rc, text = self.leftover("snapshot", self.snap)   # state before the run
        if rc != 0:
            line = f"SCENARIO: FAIL leftover snapshot rc={rc} {text}"
            self.say(line)
            return line, 1
        def on_signal(num, frame):
            raise KeyboardInterrupt(f"signal {num}")
        old = {n: signal.signal(n, on_signal)
               for n in (signal.SIGINT, signal.SIGTERM)}
        pw_reason, pw_warn = "", ""
        killed = ""
        if self.worker_run:   # the in-process UIA reads use the run's guest worker too
            os.environ["BC_GUEST_WORKER_RUN"] = self.worker_run
        try:
            self.prune_devices()   # stale devices of both accounts, before any setup; never changes the verdict
            res = run_steps(self.steps(), reset=self.reset_to_known,
                            on_skip=self.skip_row)
            ok, done, failed, reason = res
        except KeyboardInterrupt as exc:
            killed = str(exc) or "interrupted"
        finally:
            for n, h in old.items():
                signal.signal(n, signal.SIG_IGN)   # no second signal mid-cleanup
            try:
                self.cleanup()
                self.end_check()
                self.room_cleanup()
                self.b_api_logout()
                pw_reason, pw_warn = self.check_password_absent()
            finally:
                self.fetch_app_log()
                if hasattr(self, "meter"):   # (a test may build a Scenario without __init__)
                    self.say("steps " + self.meter.total_line())   # the run's wall ms and guest calls, summed over the steps
                try:   # the run's guest worker ends with the run (it also ends itself when idle)
                    import guest_worker
                    if self.worker_run:
                        guest_worker.stop_worker(self.worker_run)
                except Exception as exc:   # noqa: BLE001  never changes the verdict; the idle time-out ends it
                    self.say(f"guest worker stop: {type(exc).__name__}: {exc}")
                finally:
                    os.environ.pop("BC_GUEST_WORKER_RUN", None)
                table = self.write_table()
                for n, h in old.items():
                    signal.signal(n, h)
        if killed:
            # The outer timeout's SIGTERM raised here: run_steps lost its
            # counters, so the summary is rebuilt from the recorded rows and
            # the run still prints its SCENARIO line instead of leaving the
            # verdict "no SCENARIO line".
            ok, failed, others = False, "timeout", 0
            done = sum(1 for r in self.rows if r[1] == "OK")
            fail_rows = [r for r in self.rows if r[1] == "FAIL"]
            if fail_rows:
                failed, others = fail_rows[0][0], len(fail_rows) - 1
            line = summary_line(ok, done, failed, f"run killed mid-step: {killed}",
                                len(self.skipped), others)
        elif self.cleanup_left:
            line = f"SCENARIO: FAIL cleanup {self.cleanup_left}"
        elif pw_reason and ok:
            line = f"SCENARIO: FAIL step={PASSWORD_STEP} {pw_reason}"
            ok = False
        else:
            line = summary_line(ok, done, failed, reason, len(self.skipped),
                                res.other_failed)
            if pw_warn and ok:
                line += f" (warning: {pw_warn})"
        line += f" table={table}"
        self.say(line)
        return line, 0 if ok and not self.cleanup_left else 1


def main():
    try:
        cfg = load_config(os.environ)
    except StepFail as exc:
        print(summary_line(False, 0, "config", str(exc)))
        return 1
    sc = Scenario({**cfg, "STAND_OUT": cfg["STAND_OUT"]})
    line, rc = sc.execute()
    print(line)
    return rc


if __name__ == "__main__":
    sys.exit(main())
