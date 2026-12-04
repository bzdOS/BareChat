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
#   automatic check (OCR of Latin text in the frame) passed; the frames still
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
#   `SCENARIO: FAIL step=<name> <reason> [skipped=K]`;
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

REQUIRED_ENV = ("STAND_HOMESERVER", "STAND_ACCOUNTS_FILE", "STAND_WIN_EXE_DIR",
                "STAND_LINUX_BUNDLE", "STAND_OUT", "BC_GUEST_DOMAIN",
                "BC_GUEST_RUN_AS")

# Order of the scenario; the runner and the tests share this one list.
BLOCKS = (
    ("signin", ("keep_awake", "reset_app", "stand_reach", "login")),
    ("messages", ("chat_list", "chat_open", "encrypt", "b_join", "recv_ba",
                  "send_ab", "edit", "reply", "settings")),
    ("restart", ("unread_before_restart", "restart",
                 "e2ee_preview_after_restart", "restart_history")),
    ("reconnect", ("net_cut", "b_send_offline", "net_restore",
                   "recv_after_restore", "send_after_restore")),
    ("reaction", ("e2ee_reaction", "e2ee_reaction_withdraw")),
)
STEPS = tuple(s for _, names in BLOCKS for s in names)
# Steps that still run after an earlier step failed: the reaction step has a
# known defect, and what the withdrawal does to the app is a fact of its own.
RUN_AFTER_FAILURE = ("e2ee_reaction_withdraw",)
ROOM_CLEANUP_STEP = "room_cleanup"   # extra row, never part of the verdict
# The guest must reach the stand before the app is launched; a slower first
# connect than this is an environment fault, not a sign-in defect.
REACH_CONNECT_MAX = 5.0
REACH_FILE = "preflight.txt"
FW_PREFIX = "bc-scn-"   # prefix of the one guest firewall rule of a run

# Screen points of the guest (1280x720), measured on the release window.
MENU_MIN_X = 640            # the menu is a popup in the right half
MENU = (1232, 67)            # three-dot menu, top right
# overflow-menu items are found on a frame by their Russian label (l10n keys
# chatListNewGroupMenuItem, settings, logout in lib/l10n/intl_ru.arb)
MENU_NEW_GROUP_LABEL = "Новая группа"
MENU_SETTINGS_LABEL = "Настройки"
MENU_LOGOUT_LABEL = "Выйти"
MENU_CLOSE_WAIT = 1.5         # grace after an item click before the closed-check
MENU_STABLE_FRAMES = 4         # frames read until the menu label holds still
MENU_SAME_SPOT = 40           # px: label still at its menu spot means the menu is open
LOGOUT_CONFIRM = (710, 393)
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
FOCUS_MIN_BLUE = 50   # focused field border: blue exceeds red by this much
PROBE = "x"   # one harmless character typed to prove the password focus
PROBE_REFUSED = "password field not focused; password not typed"
PASSWORD_LABEL = "пароль"      # floating label of the unfocused password field
PASSWORD_HINT = "ваш пароль"   # what the focused empty password field shows
SECRET_REFUSED = "sign-in form not filled as expected; password not typed"
GROUP_NAME = (640, 284)
GROUP_INVITE = (640, 396)
GROUP_CREATE = (711, 464)   # Create of the narrow dialog: the fallback only
FIRST_ROOM = (400, 376)
BACK = (36, 67)
ROOM_MENU_SETTINGS = (1096, 355)
ENABLE_ENCRYPTION = (640, 189)
ENABLE_CONFIRM = (886, 393)
ENCRYPT_ENABLE_TRIES = 3   # enable presses, each judged by the frame read
ENCRYPT_SETTLE_CAP = 45    # s to wait for the enable request to answer
ENCRYPT_SETTLE_POLL = 3    # s between frame reads while it is in flight
# the confirm dialog's question: on the frame only while the dialog is open
# (the frozen UI of a request in flight shows it too)
ENCRYPT_DIALOG_TEXT = "сквозное шифрование для этой"
COMPOSER = (690, 633)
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
# Screen points of side B (Linux, 1280x800).
B_SEARCH = (640, 104)
# B_ROOM (the search result row's room name) was measured on frame
# 06-b-invite of run 20261122T184644Z. The inline "Принять" has no fixed
# point: other rows (the «ИИ-агент» row, run 20261204T152623Z) shift it, so
# it is found by its label on the frame that showed it.
B_ROOM = (165, 193)
B_COMPOSER = (640, 688)
# the composer pill on side B, measured on frame 07-b-sent of a real run
# (empty pill: x 405-971, y 665-713); its OCR is read before Return
B_COMPOSER_BOX = (405, 665, 971, 713)
# the send button right of the pill: blue Icons.send pixels x 990-1009,
# y 680-697 on frame 07-b-sent of a real run (1280x800); centre (999, 688)
B_SEND = (999, 688)
# B_COMPOSER above was NOT re-measured (no frame); B_SEARCH is confirmed
# working.
B_START_WAIT = 30            # seconds side B's window may take to appear
LOGIN_WAIT = 60              # seconds a sign-in may take after the password
LOGIN_POLL = 3               # seconds between frames while it does
STEP_WAIT = 45               # seconds a screen may take to show a step's result
STEP_POLL = 3                # seconds between frames while it does
B_SYNC_WAIT = 120            # bound on side B's first list sync: measured
                             # ~60 s with 60 rooms and 17 invites (run
                             # 20261128T153525Z), so twice that as headroom
# Words of an error under the form (heuristic, rus/eng); the message is the
# OCR text around the first of them, login masked.
LOGIN_ERROR_WORDS = ("неверн", "ошибк", "не удалось", "отклонен", "invalid",
                     "incorrect", "error", "forbidden", "failed",
                     "что-то пошло не так", "проверьте адрес",
                     "не ответил вовремя")
# The reaction and its withdrawal aim at what the frame shows (a peer bubble,
# the emoji row, the chip), never at fixed points.
WITHDRAW_CHIP_BOX = (250, 158, 310, 195)   # where the chip's blue lay once
WITHDRAW_CHIP_MIN_PX = 300          # blue pixels a reaction chip has at least
GUEST_FRAME = (1280, 720)           # size of a frame of the guest's screen
CHIP_BELOW_BUBBLE = 30              # px a chip may hang below its bubble
A_BUBBLE_BOX = (0, 100, 1280, 600)   # A: between the header and the composer
B_BUBBLE_BOX = (0, 70, 1280, 605)    # B: the same, in B's own frame
# The withdrawn message must not turn into a redaction bubble. LIMIT: the host
# tesseract is asked for rus+eng here; a wrong phrase can make the step red,
# never green — green rests on the chip, which does not depend on language.
DELETED_WORDS = ("сообщение удалено", "message deleted")
PEER_BUBBLE_GREY = (205, 235)       # grey level of a peer bubble
# The chat body ends above the composer divider (measured at y 601 on frame
# 10b-toolbar-a of run 20261122T202243Z); the composer text field below it is
# the same grey as a peer bubble and is always the lowest grey component.
CHAT_BODY_BOTTOM = 600
PEER_BUBBLE_MIN = (60, 20)          # smallest width, height of a peer bubble
EMOJI_MIN_ROW = 3                   # coloured glyphs that make a row of emoji
EMOJI_SIZE = (10, 40)               # px a glyph of the row may measure
HANG_WORDS = ("not responding", "stopped working", "problem caused",
              "не отвечает", "перестала работать", "прекращена")
# Unread badge of the chat-list row (a filled rounded pill with the count, in
# the theme's primary or, for a highlight, error colour; the row also says
# "1 unread" in small grey text). Size limits tell it from the avatar (taller)
# and from the lock icon (narrower than high, mostly empty).
UNREAD_PROBE = "unread probe"        # text side B sends; + the run id
UNREAD_SAT_MIN = 70                  # max-min of the channels of a pill pixel
UNREAD_W = (16, 70)                  # px a pill may measure, width
UNREAD_H = (12, 32)                  # px a pill may measure, height
UNREAD_FILL_MIN = 0.5                # share of its box a pill fills
UNREAD_X_MAX = 1230                  # right of this: the scrollbar / frame edge
LIST_ROW_MIN_Y = 150                 # a room name above this is the header
RESTART_POLL = 0.5                   # seconds between frames, restart block only
STALE_PREVIEWS = ("no messages yet", "пока нет сообщений")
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
def run_steps(steps, after_failure=()):
    """Run the steps in order; stop at the first failure, except that the
    steps named in after_failure still run. The result names the first one."""
    done = 0
    first = None
    for name, fn in steps:
        if first and name not in after_failure:
            break
        try:
            fn()
        except StepFail as exc:
            first = first or (name, str(exc))
            continue
        except Exception as exc:   # any other error is a failed step, not a crash
            first = first or (name, f"{type(exc).__name__}: {exc}")
            continue
        if not first:
            done += 1
    if first:
        return False, done, first[0], first[1]
    return True, done, "", ""


# CONTRACT: run_steps result, number of skipped steps -> the one summary line
def summary_line(ok, done, failed, reason, skipped=0):
    tail = f" skipped={skipped}" if skipped else ""
    if ok:
        return f"SCENARIO: OK steps={done}" + tail
    line = f"SCENARIO: FAIL step={failed}"
    if reason:
        line += " " + " ".join(reason.split())[:160]
    return line + tail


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


# CONTRACT: (ocr text, needle) -> needle is in the text, case and spacing folded
def contains(text, needle):
    fold = lambda s: re.sub(r"\s+", " ", s.lower()).strip()
    return fold(needle) in fold(text)


# Cyrillic letters the OCR returns for the Latin letters they resemble
_CONFUSABLES = str.maketrans("\u0432\u0430\u0435\u043e\u0440\u0441\u0445\u043d\u0442\u043a\u043c",
                             "baeopcxhtkm")


def contains_ascii_tolerant(text, needle):
    """contains() for an ASCII needle, with Cyrillic look-alikes in the OCR
    text mapped to Latin and the Latin side folded the same way."""
    fold = lambda s: re.sub(r"\s+", " ", s.lower().translate(_CONFUSABLES)
                            ).strip()
    return fold(needle) in fold(text)


# the empty B composer shows the placeholder «Сообщение»; lang=eng OCR reads
# it as coo6weune-like noise, so the hint is matched on the rus+eng read
COMPOSER_HINT = "сообщение"


def composer_empty(seen):
    """Composer-box OCR text -> True when the field provably holds nothing:
    the read is empty or is only the placeholder (a partial read of typed
    text is never "empty", so a retype never overwrites real content)."""
    text = seen.strip().lower()
    return not text or contains(text, COMPOSER_HINT)


# Room settings screen, encryption block. Both states hold the word
# «зашифрована», so the bare word proves nothing: the OFF line is «Эта комната
# не зашифрована — …» with the «Включить шифрование» button under it, the ON
# line is «Эта комната зашифрована.» and the button does not exist (lib
# barechat ui room_settings.dart, the if (_isEncrypted) / else branches).
ENCRYPTED_LINE = "комната зашифрована"
NOT_ENCRYPTED_LINE = "не зашифрована"
ENCRYPT_ENABLE_BUTTON = "включить шифрование"


# CONTRACT: room-settings OCR text -> the frame proves the encryption is ON:
#   the enabled line is on it, and neither the disabled line nor the button is
#   («не» is one letter-pair wide for the OCR — run 20261202T021748Z was
#   judged OK on the OFF frame, so a dropped «не» must not flip the state)
def encryption_on(seen):
    return (contains(seen, ENCRYPTED_LINE)
            and not contains(seen, NOT_ENCRYPTED_LINE)
            and not contains(seen, ENCRYPT_ENABLE_BUTTON))


# CONTRACT: room-settings OCR text -> the frame proves the encryption is still
#   OFF with the button on screen: only this state justifies pressing the
#   enable button again, because the button's place is then still true
def encryption_off_button(seen):
    return (contains(seen, NOT_ENCRYPTED_LINE)
            or contains(seen, ENCRYPT_ENABLE_BUTTON))


# the app is Russian ("1 реакция"); an English build says "reaction"
REACTION_WORDS = ("реакци", "reaction")


# CONTRACT: OCR text -> True when it holds the word for a reaction in either
#   UI language
def has_reaction_word(text):
    return any(contains(text, w) for w in REACTION_WORDS)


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


# CONTRACT: pixel access, x, y -> the pixel has the blue of an own bubble
def blue_px(px, x, y):
    return px[x, y][2] > px[x, y][0] + 50 and px[x, y][2] > px[x, y][1] + 25


# CONTRACT: png path, crop box -> for every own (blue) bubble in the right half
#   the number of white text lines inside it, top to bottom
def own_bubble_lines(path, box=(640, 40, 1280, 575)):
    """A message bubble has its text line plus the time and the status lines;
    one with only the last two is empty."""
    from PIL import Image
    img = Image.open(path).convert("RGB").crop(box)
    w, h = img.size
    px = img.load()
    blue = [sum(1 for x in range(w) if blue_px(px, x, y)) >= 40
            for y in range(h)]
    spans, top, gap = [], None, 0
    for y in range(h):
        if blue[y]:
            top, gap, last = (y if top is None else top), 0, y
        elif top is not None:
            gap += 1
            if gap > 6:
                spans.append((top, last))
                top = None
    if top is not None:
        spans.append((top, last))
    out = []
    for a, b in spans:
        if b - a < 15:   # a thin blue line is a border
            continue
        xs = [x for y in range(a, b + 1) for x in range(w) if blue_px(px, x, y)]
        x0, x1 = min(xs) + 4, max(xs) - 4
        rows = [y for y in range(a + 2, b - 1) if sum(
            1 for x in range(x0, x1) if min(px[x, y]) > 200) >= 3]
        lines = 0
        for i, y in enumerate(rows):
            if i == 0 or y - rows[i - 1] > 2:
                lines += 1
        out.append(lines)
    return out


# CONTRACT: png path, crop box -> height of the tallest run of rows that hold a
#   narrow strip of blue, left half of the window: the reaction chip of a peer
#   bubble (peer bubbles are grey, so nothing else is blue there)
def reaction_chip_height(path, box=(0, 100, 640, 575)):
    from PIL import Image
    img = Image.open(path).convert("RGB").crop(box)
    w, h = img.size
    px = img.load()
    best = run = 0
    for y in range(h):
        n = sum(1 for x in range(w) if blue_px(px, x, y))
        run = run + 1 if 15 <= n <= 120 else 0
        best = max(best, run)
    return best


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


# CONTRACT: png path -> (x, y) centre of the lowest grey peer bubble in the
#   chat body (above CHAT_BODY_BOTTOM, never the composer), or None; the own bubble is blue and is never taken
def find_peer_bubble(path, step=1):
    box = peer_bubble_box(path, step)
    if box is None:
        return None
    return round((box[0] + box[2]) / 2), round((box[1] + box[3]) / 2)


# CONTRACT: png path -> (x0, y0, x1, y1) of the lowest grey peer bubble above
#   CHAT_BODY_BOTTOM (the grey composer field below it is not scanned), or None
def peer_bubble_box(path, step=1):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    w, h = img.size
    px = img.load()
    lo, hi = PEER_BUBBLE_GREY
    cells = set()
    for y in range(40, min(h, CHAT_BODY_BOTTOM), step):
        for x in range(0, w, step):
            r, g, b = px[x, y]
            if lo <= r <= hi and max(r, g, b) - min(r, g, b) <= 6:
                cells.add((x, y))
    best = None
    for x0, y0, x1, y1, n in components(cells, step):
        bw, bh = x1 - x0, y1 - y0
        if bw < PEER_BUBBLE_MIN[0] or bh < PEER_BUBBLE_MIN[1]:
            continue
        if n * step * step < 0.4 * bw * bh:   # a frame or a line, not a bubble
            continue
        if best is None or y1 > best[3]:
            best = (x0, y0, x1, y1)
    return best


# the open message context menu is a flat light-grey panel (238) about 280 px
# wide and over 400 px tall; the page behind it is 249, so the panel shows as
# one long run of 238 grey in each of its rows (a real frame: 410 such rows,
# the hover-bar frame: 21)
MENU_GREY, MENU_GREY_TOL = 238, 2
MENU_WIDTH = (250, 320)
MENU_MIN_ROWS = 300


# CONTRACT: png path -> True when the message context menu is open in the
#   frame (at least MENU_MIN_ROWS rows hold a MENU_WIDTH run of grey)
def message_menu_open(path):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    w, h = img.size
    px = img.load()
    rows = 0
    for y in range(40, h):
        run = best = 0
        for x in range(w):
            r, g, b = px[x, y]
            if abs(r - MENU_GREY) <= MENU_GREY_TOL and r == g == b:
                run += 1
                best = max(best, run)
            else:
                run = 0
        if MENU_WIDTH[0] <= best <= MENU_WIDTH[1]:
            rows += 1
    return rows >= MENU_MIN_ROWS


# CONTRACT: png path, y of the right click, pick -> (x, y) centre of the
#   pick-th (from 0, left to right) coloured glyph of the row of emoji above
#   y, or None when no row of at least EMOJI_MIN_ROW glyphs is there
def find_reaction_emoji(path, y, pick=1, **_):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    w, h = img.size
    px = img.load()
    top, bottom = max(40, y - 160), max(40, y - 2)
    cells = set()
    for yy in range(top, min(h, bottom)):
        for xx in range(w):
            r, g, b = px[xx, yy]
            if max(r, g, b) - min(r, g, b) >= 60:
                cells.add((xx, yy))
    lo, hi = EMOJI_SIZE
    glyphs = [((x0 + x1) / 2, (y0 + y1) / 2)
              for x0, y0, x1, y1, n in components(cells)
              if lo <= x1 - x0 <= hi and lo <= y1 - y0 <= hi]
    rows = []
    for g in sorted(glyphs, key=lambda p: p[1]):
        if rows and abs(rows[-1][0][1] - g[1]) <= 8:
            rows[-1].append(g)
        else:
            rows.append([g])
    rows = [r for r in rows if len(r) >= EMOJI_MIN_ROW]
    if not rows:
        return None
    row = sorted(max(rows, key=len))
    if pick >= len(row):
        return None
    return round(row[pick][0]), round(row[pick][1])


# CONTRACT: png path, peer = the right-clicked point -> (x, y) centre of the
#   dark low-saturation glyph right of the last coloured emoji of the toolbar
#   row above peer, or None when there is no such row or no such glyph
def find_reply_arrow(path, peer):
    from PIL import Image
    n = 0
    while find_reaction_emoji(path, peer[1], pick=n) is not None:
        n += 1
    if n == 0:
        return None
    lx, ly = find_reaction_emoji(path, peer[1], pick=n - 1)
    img = Image.open(path).convert("RGB")
    w, h = img.size
    px = img.load()
    cells = {(x, y)
             for y in range(max(0, ly - 14), min(h, ly + 15))
             for x in range(lx + 12, min(w, lx + 60))
             if max(px[x, y]) < 120 and max(px[x, y]) - min(px[x, y]) < 40}
    # the arrow is the FIRST dark glyph right of the last emoji; icons after
    # it (forum, copy) are separate components and must not be averaged in
    comps = [c for c in components(cells) if c[4] >= 15]
    if not comps:
        return None
    x0, y0, x1, y1, _n = min(comps, key=lambda c: c[0])
    return round((x0 + x1) / 2), round((y0 + y1) / 2)


# START_FIND_REACTION_CHIP
# CONTRACT: png path -> (x, y) centre of the one reaction chip on the lowest
#   peer bubble, or None when the frame is not GUEST_FRAME, there is no peer
#   bubble, no chip in its band, or more than one: without certainty nothing
#   is clicked.
# Band: bx0..bx1 by by0..by1+CHIP_BELOW_BUBBLE of that bubble. A blue patch of
#   at least WITHDRAW_CHIP_MIN_PX counts only lying ENTIRELY inside it: a link,
#   an avatar or a button reaching out of the band is not a chip, whatever its
#   centre says, and must not keep a withdrawn reaction "visible". The scan
#   stays wider than the band on purpose — cut to the band it would only see
#   the part of such a block inside the band and take it for a chip.
def find_reaction_chip(path):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    w, h = img.size
    if (w, h) != GUEST_FRAME:
        return None
    bubble = peer_bubble_box(path)
    if bubble is None:
        return None
    bx0, by0, bx1, by1 = bubble
    px = img.load()
    cells = {(x, y) for y in range(40, min(h, 665)) for x in range(w // 2)
             if blue_px(px, x, y)}
    chips = [c for c in components(cells)
             if c[4] >= WITHDRAW_CHIP_MIN_PX
             and bx0 <= c[0] and c[2] <= bx1
             and by0 <= c[1] and c[3] <= by1 + CHIP_BELOW_BUBBLE]
    if len(chips) != 1:
        return None
    x0, y0, x1, y1, n = chips[0]
    return round((x0 + x1) / 2), round((y0 + y1) / 2)
# END_FIND_REACTION_CHIP


# START_FIND_B_REACTION_CHIP
# CONTRACT: png path (B's own frame, any size) -> (x, y) centre of the lightest
#   reaction pill inside an own (blue) bubble on the right half of the frame,
#   or None. The pill is a solid light patch 20..80 x 14..40 px, at least
#   half filled, blue on both sides of it, with one to three dark or red
#   glyphs (the heart, a count) inside; a badge with a word ("изменено")
#   has many more and is not a chip; the white text of the bubble is made of small separate
#   glyphs and is never that big. Several pills: the first from the top.
def find_b_reaction_chip(path):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    w, h = img.size
    px = img.load()
    x_lo = w // 2
    blue = {(x, y) for y in range(40, h) for x in range(x_lo, w)
            if blue_px(px, x, y)}
    bubbles = [c for c in components(blue)
               if c[2] - c[0] >= 60 and c[3] - c[1] >= 30]
    found = []
    for bx0, by0, bx1, by1, _ in bubbles:
        light = {(x, y) for y in range(by0, by1) for x in range(bx0, bx1)
                 if min(px[x, y]) >= 200 and max(px[x, y]) - min(px[x, y]) <= 40
                 and max(px[x, y]) < 252}
        for x0, y0, x1, y1, n in components(light):
            bw, bh = x1 - x0, y1 - y0
            if not (20 <= bw <= 56 and 14 <= bh <= 40) or n < 0.5 * bw * bh:
                continue
            if not (x0 > bx0 + 2 and x1 < bx1 - 2 and y0 > by0 + 2
                    and y1 < by1 - 2):
                continue
            ym = (y0 + y1) // 2
            if not (blue_px(px, x0 - 3, ym) and blue_px(px, x1 + 2, ym)):
                continue
            marks = {(x, y) for y in range(y0, y1) for x in range(x0, x1)
                     if (max(px[x, y]) < 150
                         and max(px[x, y]) - min(px[x, y]) <= 40)
                     or (px[x, y][0] > 170 and px[x, y][1] < 100
                         and px[x, y][2] < 110)}
            glyphs = [g for g in components(marks) if g[4] >= 4]
            if sum(g[4] for g in glyphs) >= 12 and 1 <= len(glyphs) <= 3:
                found.append((y0, round((x0 + x1) / 2), round((y0 + y1) / 2)))
    if not found:
        return None
    found.sort()
    return found[0][1], found[0][2]
# END_FIND_B_REACTION_CHIP


# CONTRACT: tesseract argument tail, per-call timeout -> completed process.
#   OMP is pinned to one thread: the login frame OCRs in 0.32s single-threaded
#   against 0.94s with tesseract's own thread pool (measured on the build host,
#   2560x1440 frame), and a stalled pool must not multiply. One fresh retry on
#   a timeout: run 20261203T041240Z lost the whole login step to one call that
#   held its 120s while the same call takes under a second today.
def tesseract_run(args, timeout):
    env = dict(os.environ, OMP_THREAD_LIMIT="1")
    try:
        return subprocess.run(["tesseract"] + args, capture_output=True,
                              text=True, timeout=timeout, env=env)
    except subprocess.TimeoutExpired:
        return subprocess.run(["tesseract"] + args, capture_output=True,
                              text=True, timeout=timeout, env=env)


# CONTRACT: png path, lang -> tesseract tsv of the frame at scale 2
def tsv_of(path, lang="rus+eng"):
    from PIL import Image
    img = Image.open(path).convert("L")
    big = path + ".tsv.png"
    try:
        img.resize((img.width * 2, img.height * 2)).save(big)
        res = tesseract_run([big, "-", "-l", lang, "--psm", "11", "tsv"], 120)
    finally:
        if os.path.exists(big):
            os.unlink(big)
    return res.stdout


def _border_lines(img, x0, x1, y0, y1, min_dark=200, dark=175):
    """Horizontal field borders in the window: [(y, left, right)] of every
    line (y = its first row; a tooltip touching a border makes it thick) with
    at least min_dark dark pixels in a row, dense over its span (a row of text
    is not); left and right are the ends of the widest dark cluster (gaps up to
    150 px: the floating label cuts a gap into the top border)."""
    gray = img.convert("L").crop((x0, y0, x1, y1))
    w, h = gray.size
    data = gray.load()
    rows = []
    for y in range(h):
        xs = [x for x in range(w) if data[x, y] < dark]
        if len(xs) < min_dark:
            continue
        clusters, cur = [], [xs[0]]
        for x in xs[1:]:
            if x - cur[-1] > 150:
                clusters.append(cur)
                cur = []
            cur.append(x)
        clusters.append(cur)
        best = max(clusters, key=len)
        if len(best) >= min_dark and len(best) >= 0.65 * (best[-1] - best[0]):
            rows.append((y + y0, best[0] + x0, best[-1] + x0))
    lines, cur = [], []
    for r in rows:
        if cur and r[0] - cur[-1][0] > 1:
            lines.append(cur)
            cur = []
        cur.append(r)
    if cur:
        lines.append(cur)
    return [(g[0][0], min(r[1] for r in g), max(r[2] for r in g))
            for g in lines]


def _field_pairs(lines, start):
    """Consecutive (top, bottom) border pairs from lines[start]: the bottom is
    the first later line 36..72 px below the top with the same left edge (lines
    nearer than that are the selection or the text inside the field); stops
    when a top finds no bottom."""
    out, i = [], start
    while i < len(lines):
        a = lines[i]
        j = next((k for k in range(i + 1, len(lines))
                  if 36 <= lines[k][0] - a[0] <= 72
                  and abs(lines[k][1] - a[1]) <= 4), None)
        if j is None:
            break
        b = lines[j]
        out.append((min(a[1], b[1]), a[0], max(a[2], b[2]), b[0] + 1))
        i = j + 1
    return out


# CONTRACT: png path, names -> {name: (x0, y0, x1, y1)} box on the frame of the
#   sign-in field of each of `names` ("server", "user", "password"). The form
#   is found by its structure: a stack of bordered boxes 300..600 px wide with
#   one left and right edge, the top one being the homeserver field, then the
#   username and password fields, the form's own order. The stack counts as
#   the form only when OCR of the server box reads its label or its address
#   (grey and red channel: a focused field's small blue label is read only in
#   red). A field not found raises StepFail naming it; there is no
#   fixed-point fallback, and a frame without the form raises.
def find_login_fields(path, names=("server", "user", "password")):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    lines = [ln for ln in _border_lines(img, 0, img.width, 0, img.height)
             if 300 <= ln[2] - ln[1] <= 600]
    rejected = []
    for k, a in enumerate(lines):
        if any(a is r for r in rejected):
            continue
        # the form is a stack of bordered boxes of one width; a tooltip or a
        # line of warning text over the form does not match that width
        lines_k = [ln for ln in lines[k:]
                   if abs(ln[1] - a[1]) <= 6 and abs(ln[2] - a[2]) <= 6]
        pairs = _field_pairs(lines_k, 0)
        if len(pairs) < 2:
            continue
        found = dict(zip(("server", "user", "password"), pairs))
        if not _server_box_reads(img, found["server"]):
            # the lower boxes of a stack that is not a form must not be
            # tried as the server field
            rejected.extend(lines_k)
            continue
        for name in names:
            if name not in found:
                raise StepFail("sign-in field not found on the frame: "
                               f"{LOGIN_FIELD_NAMES[name]}")
        return {n: found[n] for n in names}
    raise StepFail("sign-in field not found on the frame: homeserver")


# CONTRACT: PIL RGB image, server field box -> True when OCR of the box (and
#   the strip over its top border) reads the field's label or the address in
#   it. The grey and the red channel are both tried: small blue text (the
#   floating label of a focused field, the address) is dark in red only.
def _server_box_reads(img, box):
    x0, y0, x1, y1 = box
    crop = img.crop((x0 - 10, max(0, y0 - 18), x1 + 10, y1 + 2))
    for chan in (crop.convert("L"), crop.split()[0]):
        big = os.path.join(tempfile.gettempdir(),
                           f"bc-srv-{os.getpid()}-{id(chan)}.png")
        try:
            chan.resize((chan.width * 3, chan.height * 3)).save(big)
            for psm in ("7", "6"):
                res = tesseract_run([big, "-", "-l", "rus+eng", "--psm", psm], 60)
                if re.search(r"http|://|домашн|сервер|homeserver",
                             res.stdout.lower()):
                    return True
        finally:
            if os.path.exists(big):
                os.unlink(big)
    return False


# CONTRACT: png path, field box -> True when the field border is drawn in the
#   focus colour (blue; an unfocused field has a grey border)
def field_focused(path, box):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    x = box[2] - 40
    for y in range(box[1] - 1, box[1] + 3):
        r, _, b = img.getpixel((x, y))
        if b - r >= FOCUS_MIN_BLUE:
            return True
    return False


# The New Group dialog sits over a dimmed list: its field borders are grey 176
# (a real frame), so a darker-than-175 test misses them while the dimmed page
# outside the dialog is darker still. The search is therefore cut to the
# dialog's own columns, around the click points of its fields.
GROUP_DIALOG_HALF = 140
GROUP_FIELD_NAMES = ("name", "topic", "invite")
GROUP_FIELD_LABELS = {"name": "Room name", "invite": "Invite users"}


# The dialog grew wide when it got the Encrypt switch with its long subtitle
# (about 735 px on a 1280 frame): its fields are then about 690 px wide and
# fill the whole narrow search window, so every border line there measures the
# window width and the width filter drops all of them. The wide search looks
# at a window that lies inside the dialog (the dimmed page beside the dialog
# is darker than a field border and would join every border line) and takes
# only lines that end inside that window: a line touching the window edge is
# the dimmed page above the dialog or the search bar, not a field.
GROUP_DIALOG_WIDE_HALF = 355
GROUP_FIELD_MIN_WIDTH = 200


# CONTRACT: png path -> {"name", "topic", "invite": (x0, y0, x1, y1)} boxes of
#   the three bordered fields of the New Group dialog, found on the frame (a
#   stack of three boxes of one width inside the dialog columns: first the
#   narrow dialog, 200..270 px, then the wide one, whose fields end inside
#   the cx +- GROUP_DIALOG_WIDE_HALF window); the boxes are the real extents
#   of the fields; StepFail when the stack is not on the frame
def find_group_fields(path):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    cx = GROUP_NAME[0]
    narrow = [ln for ln in _border_lines(img, cx - GROUP_DIALOG_HALF,
                                         cx + GROUP_DIALOG_HALF, 100, 600,
                                         min_dark=150, dark=190)
              if 200 <= ln[2] - ln[1] <= 270]
    boxes = _group_stack(narrow)
    if boxes is None:
        wx0, wx1 = cx - GROUP_DIALOG_WIDE_HALF, cx + GROUP_DIALOG_WIDE_HALF
        wide = [ln for ln in _border_lines(img, wx0, wx1, 100, 600,
                                           min_dark=150, dark=190)
                if ln[1] > wx0 + 2 and ln[2] < wx1 - 3
                and ln[2] - ln[1] >= GROUP_FIELD_MIN_WIDTH]
        boxes = _group_stack(wide)
    if boxes is None:
        raise StepFail("New Group dialog fields not found on the frame")
    return dict(zip(GROUP_FIELD_NAMES, boxes))


# The Create button is a filled blue (focus colour) block at the bottom right of
# the dialog; the Cancel text beside it is the same blue but thin, so the
# button is read as the rightmost run of columns with a tall blue stack.
GROUP_CREATE_BLUE_MIN = 80    # blue exceeds red by this much in the fill
GROUP_CREATE_COL_MIN = 20     # blue pixels in a column of the button
GROUP_CREATE_ROW_MIN = 40     # blue pixels in a row of the button
GROUP_CREATE_AREA = (285, 380, 995, 620)   # inside the dialog, below the fields


# CONTRACT: png path -> (x, y) centre of the filled blue Create button of the
#   New Group dialog on the frame (the click space is the frame space); the
#   button is at the dialog's bottom right, so its position follows the
#   dialog's width; StepFail when no such button is on the frame
def find_group_create(path):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    x0, y0, x1, y1 = GROUP_CREATE_AREA
    px = img.load()
    blue = [[(px[x, y][2] - px[x, y][0] >= GROUP_CREATE_BLUE_MIN
              and px[x, y][0] < 70) for x in range(x0, x1)]
            for y in range(y0, y1)]
    cols = [sum(blue[y][x] for y in range(y1 - y0)) >= GROUP_CREATE_COL_MIN
            for x in range(x1 - x0)]
    right = max((x for x in range(len(cols)) if cols[x]), default=None)
    if right is None:
        raise StepFail("Create button not found on the frame")
    left = right
    while left > 0 and cols[left - 1]:
        left -= 1
    if right - left < 40:
        raise StepFail("Create button not found on the frame")
    rows = [y for y in range(y1 - y0)
            if sum(blue[y][left:right + 1]) >= GROUP_CREATE_ROW_MIN]
    if not rows:
        raise StepFail("Create button not found on the frame")
    return (x0 + (left + right) // 2, y0 + (rows[0] + rows[-1]) // 2)


# CONTRACT: border lines [(y, left, right)] -> three field boxes top to bottom
#   or None
def _group_stack(lines):
    for k in range(len(lines)):   # a stray line above the stack is skipped
        pairs = _field_pairs(lines, k)
        if len(pairs) >= 3:
            return pairs[:3]
    return _group_boxes_on_grid(lines)


# CONTRACT: border lines [(y, left, right)] -> three field boxes (x0, y0, x1,
#   y1) or None. A field with a floated label (focused, or holding text) has
#   a gap in its top border, so that line is too short to be seen: the stack
#   is then read from the complete pairs (top and bottom line) plus single
#   lines, each single line being taken as the top or as the bottom of a
#   field of the same height, whichever puts it on the stack's pitch.
def _group_boxes_on_grid(lines):
    # a field is about 47 px high: a pair taller than 52 is the bottom of one
    # field with the top of the next
    best = []
    for k in range(len(lines)):
        pairs = []
        for p in _field_pairs(lines, k):
            if p[3] - p[1] > 52:
                break
            pairs.append(p)
        if len(pairs) > len(best):
            best = pairs
    uniq = []
    pairs = best
    for p in pairs:
        if not any(abs(p[1] - q[1]) <= 2 for q in uniq):
            uniq.append(p)
    if not uniq:
        # every top border has a floated label: three bottom lines one pitch
        # apart (a field is 47 px high by default)
        for a in lines:
            nxt = [b for b in lines if 50 <= b[0] - a[0] <= 62]
            for b in nxt:
                c = [c for c in lines if abs((c[0] - b[0]) - (b[0] - a[0])) <= 3]
                if c:
                    return [(ln[1], ln[0] - 46, ln[2], ln[0] + 1)
                            for ln in (a, b, c[0])]
        return None
    uniq.sort(key=lambda p: p[1])
    h = sorted(p[3] - p[1] for p in uniq)[len(uniq) // 2]
    pitch = uniq[1][1] - uniq[0][1] if len(uniq) > 1 else 56
    base = uniq[0][1]
    boxes = list(uniq)
    used = {p[1] for p in uniq} | {p[3] - 1 for p in uniq}
    for y, left, right in lines:
        if any(abs(y - u) <= 2 for u in used):
            continue
        on_grid = lambda top: min(abs((top - base) - pitch * k)
                                  for k in range(-3, 4)) <= 4
        if on_grid(y - h + 1) and not on_grid(y):
            boxes.append((left, y - h + 1, right, y + 1))
        elif on_grid(y):
            boxes.append((left, y, right, y + h))
        used.add(y)
    boxes.sort(key=lambda b: b[1])
    return boxes[:3] if len(boxes) >= 3 else None


# CONTRACT: png path, field box, text -> True when OCR of the inside of the
#   field holds the text (OCR misreads letters of a login: the digits of the
#   text, 4 or more, are accepted on their own)
def field_has_text(path, box, text):
    inner = (box[0] + 6, box[1] + 6, box[2] - 6, box[3] - 6)
    got = ocr(path, inner, 3)
    if contains(got, text):
        return True
    digits = re.sub(r"\D", "", text)
    return len(digits) >= 4 and digits in re.sub(r"\D", "", got)


# the composer is a grey pill, no border, on a 249 page: 226 when idle (frame
# s06-b_join-fail), 217 when it has the focus (frame s08-send_ab-fail of run
# 20261123T053326Z, where a peer bubble sat 18 px above it)
COMPOSER_FILLS = (226, 217)
COMPOSER_MIN_WIDTH = 300


# CONTRACT: png path -> (x0, y0, x1, y1) of the message composer pill: the
#   lowest block, in the lower part of the window, of rows in which the pill
#   grey (226, neutral) covers most of a span 300 px or more wide (typed text
#   and the hint interrupt the fill, they do not end the block). None when no
#   such block is on the frame.
def find_composer(path):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    gray = img.convert("L")
    top, bottom, x0, x1 = 540, 665, 250, 1100
    rows = []
    for y in range(top, bottom):
        xs = [x for x in range(x0, x1)
              if min(abs(gray.getpixel((x, y)) - f)
                     for f in COMPOSER_FILLS) <= 4
              and max(img.getpixel((x, y))) - min(img.getpixel((x, y))) <= 4]
        if not xs:
            continue
        clusters, cur = [], [xs[0]]   # icons beside the pill are 20+ px away
        for x in xs[1:]:
            if x - cur[-1] > 14:
                clusters.append(cur)
                cur = []
            cur.append(x)
        clusters.append(cur)
        xs = max(clusters, key=lambda c: c[-1] - c[0])
        if len(xs) >= 150 and xs[-1] - xs[0] >= COMPOSER_MIN_WIDTH \
                and len(xs) >= 0.6 * (xs[-1] - xs[0]):
            rows.append((y, xs[0], xs[-1]))
    if rows:   # a grey bubble just above has another left edge than the pill
        rows = [r for r in rows if abs(r[1] - rows[-1][1]) <= 30]
    blocks, cur = [], []
    for r in rows:
        if cur and r[0] - cur[-1][0] > 24:   # a band of text rows is a gap
            blocks.append(cur)
            cur = []
        cur.append(r)
    if cur:
        blocks.append(cur)
    # the composer ends at the window's bottom edge (y 657 of 665), a bubble
    # of the same grey higher up does not
    blocks = [b for b in blocks if 25 <= b[-1][0] - b[0][0] + 1 <= 80
              and b[-1][0] >= 640]
    if not blocks:
        return None
    b = blocks[-1]
    # the median edges: a few rows reach a neighbouring icon or the watermark
    med = lambda v: sorted(v)[len(v) // 2]
    return (med([r[1] for r in b]), b[0][0], med([r[2] for r in b]),
            b[-1][0] + 1)


# CONTRACT: png path -> composer box; StepFail when the frame has none
def composer_box(path):
    box = find_composer(path)
    if box is None:
        raise StepFail("message composer not found on the frame")
    return box


# CONTRACT: png path, field box -> True when dark dots (a masked secret) are
#   in the lower part of the field. Never OCR: the pixels are only counted.
def field_has_secret(path, box):
    from PIL import Image
    img = Image.open(path).convert("L")
    x0, y0, x1, y1 = box
    top = y0 + (y1 - y0) * 4 // 10   # the floated label is above this
    crop = img.crop((x0 + 12, top, x1 - 40, y1 - 4))
    dark = sum(crop.histogram()[:90])
    return dark >= SECRET_MIN_DARK


SECRET_MIN_DARK = 60   # eight dots are far above this, an empty field is 0


# CONTRACT: png path, password crop box -> number of mask dots in the field,
#   or None when the pixels cannot tell (unreadable frame, dots merged into a
#   blob, a run touching the crop edge). Pixels only: nothing is read as text,
#   so the secret cannot reach any output. 0 only when the field is truly bare.
def count_masks(path, box):
    try:
        from PIL import Image
        img = Image.open(path).convert("L")
        x0, y0, x1, y1 = box
        top = y0 + (y1 - y0) * 4 // 10
        left, right = x0 + 12, x1 - 40
        crop = img.crop((left, top, right, y1 - 4))
        w, h = crop.size
        px = crop.load()
        cols = [any(px[x, y] < 90 for y in range(h)) for x in range(w)]
    except Exception:
        return None
    if sum(crop.histogram()[:90]) < SECRET_MIN_DARK:
        return 0
    runs, start = [], None
    for x, dark in enumerate(cols + [False]):
        if dark and start is None:
            start = x
        elif not dark and start is not None:
            runs.append((start, x))
            start = None
    if not runs or runs[0][0] == 0 or runs[-1][1] >= w:
        return None
    rows = [y for y in range(h) if any(px[x, y] < 90 for x in range(w))]
    height = rows[-1] - rows[0] + 1   # a dot is about as wide as it is tall
    widths = sorted(b - a for a, b in runs)
    if widths[-1] > 1.6 * height + 1:
        return None   # touching dots: the count would be too low
    return len(runs)


# CONTRACT: mask count (or None), expected length -> "empty" when clearly
#   wrong, "ok", or "unknown"
def mask_verdict(count, expected):
    if count is None:
        return "unknown"
    if count == 0 or (count == 1 and expected >= 3):
        return "empty"
    return "ok"


# CONTRACT: field box -> (x, y) centre
def field_centre(box):
    return (box[0] + box[2]) // 2, (box[1] + box[3]) // 2


# CONTRACT: field name, field box -> crop box of the text area inside it
def field_crop(name, box):
    l, t, r, b = LOGIN_FIELD_INSET[name]
    return box[0] + l, box[1] + t, box[2] + r, box[3] + b


# CONTRACT: tesseract tsv text (scale 2) -> [(line key, text, x0, y0, x1, y1)]
#   of every word, in screen pixels
def tsv_words(tsv):
    out = []
    for line in tsv.splitlines()[1:]:
        f = line.split("\t")
        if len(f) < 12 or not f[11].strip():
            continue
        try:
            x, y, w, h = (int(f[i]) for i in (6, 7, 8, 9))
            key = tuple(int(f[i]) for i in (1, 2, 3, 4))
        except ValueError:
            continue
        out.append((key, f[11], x // 2, y // 2, (x + w) // 2, (y + h) // 2))
    return out


# CONTRACT: tesseract tsv text (scale 2), room name -> y on the screen of the
#   middle of the first word holding the name, or None
def row_y_from_tsv(tsv, name):
    for _, text, _, y0, _, y1 in tsv_words(tsv):
        if name.lower() in text.lower():
            return (y0 + y1) // 2
    return None


# CONTRACT: tesseract tsv text (scale 2), room name -> crop box (x0, y0, x1, y1)
#   of that room's one row (name line + preview line), or None. Measured on
#   frame 12a-preview of run 20261122T205350Z (1280x720): rows are ~68 px apart,
#   the name's box top is ~284 and the preview line ends ~330, so the band runs
#   from 10 px above the name's top to 45 px below it and stops short of the
#   next row's name. The fixed band of the old code read the SECOND row (an
#   older run's room), because this run's room is the first row.
def room_row_band(tsv, name):
    for _, text, _, y0, _, _ in tsv_words(tsv):
        if name.lower() in text.lower():
            return (0, max(0, y0 - 10), 1280, y0 + 45)
    return None


# CONTRACT: png path, row band (x0, y0, x1, y1) -> (x, y) centre of the unread
#   badge in the band, or None. The badge is a saturated filled pill (see
#   UNREAD_*): 4-connected saturated pixels whose box is within UNREAD_W/H, is
#   at least as wide as high and is filled to UNREAD_FILL_MIN. An avatar (too
#   high), a lock icon (narrow, hollow) and the frame edge are not one.
def find_unread_badge(path, band):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    w, h = img.size
    x0, y0, x1, y1 = band
    px = img.load()
    cells = {(x, y) for y in range(max(0, y0), min(h, y1))
             for x in range(max(0, x0), min(w, x1, UNREAD_X_MAX))
             if max(px[x, y]) - min(px[x, y]) >= UNREAD_SAT_MIN}
    for cx0, cy0, cx1, cy1, n in components(cells):
        bw, bh = cx1 - cx0 + 1, cy1 - cy0 + 1
        if UNREAD_W[0] <= bw <= UNREAD_W[1] and UNREAD_H[0] <= bh <= UNREAD_H[1] \
                and bw >= bh and n >= UNREAD_FILL_MIN * bw * bh:
            return round((cx0 + cx1) / 2), round((cy0 + cy1) / 2)
    return None


# CONTRACT: ocr text of a room row -> True when it says "unread" (the small
#   "1 unread" text next to the badge)
def has_unread_word(text):
    return contains(text, "unread")


# CONTRACT: tesseract tsv text (scale 2), label, min x -> (x, y) centre on the
#   screen of the words of the label (consecutive, one line, case folded,
#   right of min x), or None
def label_centre_from_tsv(tsv, label, min_x=0):
    need = [w.lower() for w in label.split()]
    words = [w for w in tsv_words(tsv) if w[2] >= min_x]
    for i in range(len(words) - len(need) + 1):
        run = words[i:i + len(need)]
        if all(r[0] == run[0][0] for r in run) and \
                [r[1].lower().strip(".,:;") for r in run] == need:
            x0 = min(r[2] for r in run)
            x1 = max(r[4] for r in run)
            y0 = min(r[3] for r in run)
            y1 = max(r[5] for r in run)
            return ((x0 + x1) // 2, (y0 + y1) // 2)
    return None


# CONTRACT: tesseract tsv text (scale 2), room name -> (x, y) centre on the
#   screen of the first word holding the name, or None
def word_centre_from_tsv(tsv, name):
    for _, text, x0, y0, x1, y1 in tsv_words(tsv):
        if name.lower() in text.lower():
            return ((x0 + x1) // 2, (y0 + y1) // 2)
    return None


# With a room search on, side B's list shows the room name three times: in the
# search field (y about 103), in the line "1 комната соответствует «name»" (y
# about 163) and as the row title (y about 194); measured on frame 06e-b-rows
# of run 20261123T045710Z. The search field lies above this y.
B_ROW_MIN_Y = 125
MATCH_HINT_WORDS = ("соответству", "matches")


# CONTRACT: tesseract tsv text (scale 2), room name, min y -> (x, y) centre on
#   the screen of the row title: a word that IS the name (case folded, «»
#   quotes and punctuation stripped), with its top at or below min_y, on a line
#   that holds no match-hint word. The lowest such word, or None.
def room_title_centre(tsv, name, min_y=B_ROW_MIN_Y):
    strip = lambda s: re.sub(r"^[\W_]+|[\W_]+$", "", s.lower())
    words = tsv_words(tsv)
    hint_lines = {key for key, text, *_ in words
                  if any(h in text.lower() for h in MATCH_HINT_WORDS)}
    found = [w for w in words if strip(w[1]) == strip(name)
             and w[3] >= min_y and w[0] not in hint_lines]
    if not found:
        return None
    _, _, x0, y0, x1, y1 = max(found, key=lambda w: w[3])
    return ((x0 + x1) // 2, (y0 + y1) // 2)


SYNC_HEADER = re.compile(r"(чаты|chats)\s*[(\[{]\s*\d+", re.I)


# CONTRACT: tesseract tsv text (scale 2) of a list frame -> True while the list
#   is in its first sync: the header «Чаты (N)» / "Chats (N)" is there and no
#   word of two or more letters or digits sits below it (the spinner is no
#   word). Signed in and syncing, not a failure.
def list_syncing(tsv):
    words = tsv_words(tsv)
    head = " ".join(w[1] for w in words if w[3] < B_ROW_MIN_Y)
    below = [w for w in words if w[3] >= B_ROW_MIN_Y
             and len(re.findall(r"\w", w[1])) >= 2]
    return bool(SYNC_HEADER.search(head)) and not below


# CONTRACT: tesseract tsv text (scale 2) of a list frame -> True when the
#   list is up AND its first sync has finished: the header «Чаты (N)» /
#   "Chats (N)" is there and a word of two or more letters or digits sits
#   below it (a row, not the spinner). A frame without the header (the form
#   still leaving, a blank window) is not ready either: searching for the
#   room before then lands the clicks nowhere (run 20261128T153525Z).
def list_ready(tsv):
    words = tsv_words(tsv)
    head = " ".join(w[1] for w in words if w[3] < B_ROW_MIN_Y)
    return bool(SYNC_HEADER.search(head)) and not list_syncing(tsv)


# CONTRACT: lower-cased OCR text of side B's list -> True while a filter chip
#   is on (the clear link or the "shown 0 of" line is there)
def b_filter_active(text):
    return contains(text, "очистить") or contains(text, "показано 0 из")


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


# CONTRACT: png path -> number of own bubbles that hold no message text
def empty_own_bubbles(path):
    return sum(1 for n in own_bubble_lines(path) if n <= 2)


# START_BUBBLE_COUNT
# CONTRACT: png path, box -> number of message bubbles in the box: runs of rows
#   with a wide span of own blue (right half) or peer grey (left half). A step
#   that withdraws a reaction must not grow it: a redaction bubble would.
def bubble_count(path, box):
    from PIL import Image
    img = Image.open(path).convert("RGB")
    px = img.load()
    lo, hi = PEER_BUBBLE_GREY
    x0, y0, x1, y1 = box
    mid = (x0 + x1) // 2
    total = 0
    for half, test in (((x0, mid), lambda p: lo <= p[0] <= hi
                        and max(p) - min(p) <= 6),
                       ((mid, x1), lambda p: p[2] > p[0] + 50
                        and p[2] > p[1] + 25)):
        gap, inside = 0, False
        for y in range(y0, y1):
            n = sum(1 for x in range(*half) if test(px[x, y]))
            if n >= 60:
                if not inside:
                    total += 1
                inside, gap = True, 0
            elif inside:
                gap += 1
                if gap > 6:
                    inside = False
    return total
# END_BUBBLE_COUNT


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


# CONTRACT: ocr text of a room row -> the preview shows no last message
def preview_is_empty(text):
    return any(contains(text, s) for s in STALE_PREVIEWS)


# CONTRACT: ocr text of the window body -> the sign-in form is on screen
def login_form_visible(body_text):
    """Two signs, because the form has two looks. Focused or filled, the
    homeserver field shows Latin text (the example hint, or the typed
    address): "http" or "://". Unfocused and empty it shows only the Cyrillic
    label, and then the Latin title "Вход в BareChat" is the sign. The launch
    splash also says BareChat ("Starting BareChat...") and must not count,
    hence "starting" vetoes the title; no other screen shows the word."""
    return ((contains(body_text, "barechat")
             and not contains(body_text, "starting"))
            or contains(body_text, "http") or contains(body_text, "://"))


def homeserver_host(url):
    """Host part of a homeserver address: no scheme, port or path."""
    rest = url.strip().split("://", 1)[-1]
    return rest.split("/", 1)[0].rsplit(":", 1)[0].lower()


def host_in_text(host, text):
    """The host (ip digits and dots, or a name) is read in the OCR text of the
    homeserver field; spaces OCR puts inside it do not count."""
    return bool(host) and host in text.lower().replace(" ", "")


def app_log_files(run, launches):
    """Output files of this cycle's launches, in launch order: every launch
    (the first and each restart) has its own pair, named by the run id and
    the launch index, so a file of an earlier cycle is never in the list."""
    return [f"barechat-app-{run}_{n}-{kind}.txt"
            for n in range(1, launches + 1) for kind in ("stdout", "stderr")]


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


def mask_logins(text):
    """Every login-shaped word of the OCR text becomes <login>."""
    return re.sub(r"\b\w{2}_win_\w+", "<login>", text)


def signin_state(user, text):
    """OCR text after the password was sent -> (state, detail): "gone" (no
    form), "error" (an error text on the form; detail is its masked snippet),
    "progress" (the server-confirmed line shows, the button spins) or "form"."""
    if not login_form_visible(text):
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


# The OCR reads Latin letters as look-alike Cyrillic ones (real run: "anna"
# came back as "аппа"); fold both cases to Latin before filtering.
_HOMOGLYPHS = {ord(c): l for cs, l in zip(
    "авеёкмнопрстух", "abeekmhonpctyx") for c in (cs, cs.upper())}


def login_in_text(user, text):
    """The typed login is in the OCR text. OCR misreads letters at the start
    of the login (the real run read bc_ as be_), so the first 3 characters
    are not compared; the rest, with the run digits, must match exactly."""
    fold = lambda s: re.sub(r"[^a-z0-9]", "", s.lower().translate(_HOMOGLYPHS))
    want = fold(user)
    # A short login (no bc_ prefix, no run digits) has nothing to skip:
    # dropping 3 of 4 letters would leave a one-letter check. Compare it whole.
    if len(want) > 6:
        want = want[3:]
    return want in fold(text)


def form_ready_for_secret(user, text):
    """OCR text of the sign-in form: the login is in the form and the password
    field is there, showing its label. An unfocused empty field shows only the
    label "Пароль"; the hint "ваш пароль" appears once it has focus."""
    return login_in_text(user, text) and contains(text, PASSWORD_LABEL)


def probe_landed_in_password_crop(user, user_crop, password_crop):
    """Sides A and B, from the two field crops alone. Refuse when the username crop
    shows the login followed by the probe, or when the password crop still
    shows its hint or label (an empty focused field; the tooltip under the
    field is outside the crop)."""
    fold = lambda s: re.sub(r"[^a-z0-9]", "", s.lower())
    if (fold(user)[3:] + PROBE) in fold(user_crop):
        return False
    return not contains(password_crop, PASSWORD_LABEL)


# CONTRACT: png path, crop box -> lower-cased OCR text, both polarities
def ocr(path, box=None, scale=2, lang="eng"):
    """Latin text of a frame; white-on-blue bubbles need the inverted pass."""
    from PIL import Image, ImageOps
    img = Image.open(path).convert("L")
    if box:
        img = img.crop(box)
    img = img.resize((img.width * scale, img.height * scale))
    out = []
    fd, tmp = tempfile.mkstemp(suffix=".ocr.png")
    os.close(fd)
    try:
        for variant in (img, ImageOps.invert(img)):
            variant.save(tmp)
            res = tesseract_run([tmp, "-", "-l", lang, "--psm", "11"], 120)
            out.append(res.stdout)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    return " ".join(out).replace("\n", " ").lower()


# START_SCENARIO_ROOM_NAME
# purpose: Room name of one scenario run, unique across days.
# CONTRACT: time.struct_time -> "scen-<DDHHMMSS>", one OCR word of digits and
#   one hyphen. The day of the month is in it because the fixed account pair
#   keeps every earlier run's room on the server: HHMMSS alone met an older
#   room started at the same second of another day. Local time, like run.
def scenario_room_name(now):
    return time.strftime("scen-%d%H%M%S", now)
# END_SCENARIO_ROOM_NAME


class Scenario:
    """The impure side: the guest, the Linux client, the frames."""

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
        self.t_relaunch = None   # time.monotonic() right after start_app()
        self.listed_ms = None    # relaunch -> room listed, restart's own
        self.env = dict(os.environ)
        self.env["STAND_USER_PREFIX"] = USER_PREFIX
        # one tag per run: every process we spawn and the leftover checker carry it
        self.env["LEFTOVER_RUN_TAG"] = f"stand-{self.run}-{os.getpid()}-{int(self.t0)}"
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

    def fetch_app_log(self):
        """The app's stdout and stderr (redirected by guest_launch into the
        guest scratch) -> app.log in the run directory, logins masked. Never
        raises: a file that cannot be read is named in scenario.log."""
        try:
            import guest_agent
            tmp = guest_agent.guest_tmp().rstrip("\\")
            parts = []
            for name in app_log_files(self.run, self.launches):
                path = tmp + "\\" + name
                try:
                    try:
                        raw = self.read_guest(path)
                    except Exception as first:
                        # The running app still holds the file open: the
                        # agent's own open fails with a sharing violation.
                        # Read a share-tolerant copy instead.
                        try:
                            raw = self.read_shared_copy(path)
                        except Exception as second:
                            raise type(first)(
                                f"{first}; shared copy: {second}")
                except Exception as exc:
                    self.say(f"app.log: guest file {path} could not be "
                             f"read: {mask_app_log(' '.join(str(exc).split()))[:200]}")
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

    def tool(self, script, *args, stdin=None):
        cmd = [sys.executable, os.path.join(HERE, script), *map(str, args)]
        res = subprocess.run(cmd, capture_output=True, text=True, env=self.env,
                             input=stdin, timeout=300, errors="replace")
        lines = res.stdout.strip().splitlines()
        line = (lines or [""])[-1]
        self.say(f"{script} {args[0] if args else ''} -> {line}")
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

    def body_a(self, path):   # window body, no title bar/taskbar; the guest
        # UI is Russian and the callers look for Cyrillic words too
        return ocr(path, (0, 40, 1280, 665), lang="rus+eng")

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

    def xdo(self, *args, stdin=None):
        subprocess.run(["xdotool", *args], env={**self.env,
                       "DISPLAY": self.disp}, input=stdin, text=True,
                       check=True, timeout=60)

    def click_b(self, pt):
        self.xdo("mousemove", *map(str, pt))
        time.sleep(0.4)
        self.xdo("click", "1")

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
            self.click_b(B_COMPOSER)
            time.sleep(FIELD_FOCUS_SETTLE)
            self.type_b(text, delay=delay)
            time.sleep(FIELD_FOCUS_SETTLE)
            shot = self.frame_b(f"{prefix}-b-typed")
            seen = ocr(shot, B_COMPOSER_BOX, 3, lang="rus+eng")
            if contains_ascii_tolerant(seen, text):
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
        self.click_b(B_SEND)

    def wait_b_room_ready(self, prefix):
        """Wait until B's timeline has loaded before typing: the spinner
        «Загрузка сообщений» stood on B's frames from the moment the room
        opened to the end of run 20261127T193809Z (>= 80 s) and the send
        was lost while the view was still loading."""
        def ready(name):
            return not contains(ocr(self.frame_b(name), lang="rus+eng"),
                                "Загрузка")
        if not poll(lambda: ready(f"{prefix}-b-ready"),
                    self.cfg["sync_wait"] * 8, STEP_POLL):
            raise StepFail("side B timeline still loading: «Загрузка "
                           "сообщений» never left B's frames")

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

    def wait_text(self, shoot, name, needle, timeout=None, lang=None):
        """Re-shoot until the frame's OCR holds needle (a str, or a tuple of
        alternatives); True/False."""
        t = self.cfg["sync_wait"] * 2 if timeout is None else timeout
        needles = (needle,) if isinstance(needle, str) else needle
        kw = {"lang": lang} if lang else {}
        return poll(lambda: any(contains(ocr(shoot(name), **kw), n)
                                for n in needles), t)

    # -- steps ------------------------------------------------------------
    def start_app(self):
        exe = self.cfg["STAND_WIN_EXE_DIR"].rstrip("\\/") + "\\barechat.exe"
        try:
            self.gi("close", "barechat")
            time.sleep(3)
        except StepFail:
            pass   # nothing was running
        self.launches += 1   # counted before the call: a failed launch is pulled
        self.tool("guest_launch.py", "--exe", exe, "--frame",
                  os.path.join(self.out, f"launch-{self.run}.png"),
                  "--wait", 15, "--log-tag", f"{self.run}_{self.launches}")

    def keep_awake(self):
        """First step: set the guest so session 1 does not lock by itself and
        read every setting back; a session that is locked already is an
        environment fault (the settings cannot unlock it), found before any
        launch time is spent."""
        self.tool("guest_keep_awake.py")

    def stand_reach(self):
        """Before the app is launched: the interactive session 1 must not be
        locked (LogonUI or LockApp running there), and one request from inside the guest to
        the homeserver the app will be given. The result line goes to the
        run's preflight.txt. An unanswered or slow first connection fails the
        run as an environment fault ("env: ..."); it is never retried."""
        url = self.cfg["STAND_HOMESERVER"].rstrip("/") + "/_matrix/client/versions"
        # Session 1 must sit on the console: a detached session (qwinsta
        # state "Disc"/«Диск» — the column follows the guest locale, both
        # spellings are matched) launches the app without a desktop and
        # every frame comes back black. tscon from the guest agent (SYSTEM)
        # rebinds it; the preflight line records what was seen.
        try:
            rc, s1_out = self.ps(
                '$q = (qwinsta) -join "`n"\n'
                "if ($q -notmatch '(?m)\\s1\\s+') { 'S1=?' }\n"
                "elseif ($q -match '(?m)\\s1\\s+(Диск|Disc)\\s*$') {\n"
                "  tscon 1 /dest:console 2>&1 | Out-Null\n"
                "  Start-Sleep -Seconds 2\n"
                '  $r = (qwinsta) -join "`n"\n'
                "  if ($r -match '(?m)\\s1\\s+(Диск|Disc)\\s*$')"
                " { 'S1=Disc tscon=fail' } else { 'S1=Disc tscon=ok' }\n"
                "} else { 'S1=console' }\n")
        except Exception as exc:
            rc, s1_out = -1, f"{type(exc).__name__}: {exc}"
        s1 = " ".join((s1_out or "").split())
        if "tscon=fail" in s1:
            raise StepFail("env: guest session 1 detached from console "
                           "(qwinsta Disc) and tscon 1 /dest:console did "
                           "not rebind it")
        if "S1=?" in s1:
            raise StepFail("env: guest session 1 row not found in qwinsta "
                           "output; console binding unknown")
        try:
            rc, out = self.ps(
                "'LOCKED=' + @(Get-Process LogonUI -ErrorAction "
                "SilentlyContinue | Where-Object SessionId -eq 1).Count\n"
                "'LOCKAPP=' + @(Get-Process LockApp -ErrorAction "
                "SilentlyContinue | Where-Object SessionId -eq 1).Count\n"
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
            self.gi("close", "barechat")
            time.sleep(3)
        except StepFail:
            pass   # nothing was running; guest_reset_app refuses if it still is
        self.tool("guest_reset_app.py")

    def fields_a(self, path, names=("server", "user", "password")):
        """Sign-in field boxes of side A: by UIA AutomationId first; OCR of
        the frame (find_login_fields) only when an id is missing or the read
        fails, and that fallback is logged."""
        try:
            import uia_reader
            found, missing = uia_reader.login_boxes(
                uia_reader.read_tree(self.ps), names)
        except Exception as e:  # noqa: BLE001 - any read failure -> fallback
            found, missing = {}, [f"read failed: {type(e).__name__}: {e}"]
        if not missing:
            self.say("login fields by UIA id: " + " ".join(names))
            return found
        self.say("login fields: UIA ids missing (" + "; ".join(missing)
                 + "); falling back to OCR of the frame")
        return find_login_fields(path, names)

    def focus_field(self, name, names, frame_name):
        """Click the field of a fresh frame and confirm on another fresh frame
        that it took focus; click again up to FOCUS_TRIES times, then fail."""
        self.verify_focus(f"{LOGIN_FIELD_NAMES[name]} field",
                          lambda p: self.fields_a(p, names)[name],
                          frame_name)

    def verify_focus(self, label, locate, frame_name, tail="", focused=None):
        """The one focus step of every input: locate(frame path) gives the
        field box on a fresh frame, click its centre, confirm the focus colour
        on another fresh frame; click again up to FOCUS_TRIES times, then fail
        naming the field. Frames: <frame_name>-pre and <frame_name>-<n>."""
        for attempt in range(FOCUS_TRIES):
            box = locate(self.frame_a(f"{frame_name}-pre"))
            self.click(field_centre(box))
            time.sleep(FIELD_FOCUS_SETTLE)
            shot = self.frame_a(f"{frame_name}-{attempt + 1}")
            if (focused or field_focused)(shot, locate(shot)):
                return
        raise StepFail(f"{label} did not take focus after {FOCUS_TRIES} "
                       f"clicks{tail}")

    def type_and_verify(self, label, locate, text, frame_name, typed_frame,
                        mismatch, tail="", secret=False, tries=TYPE_TRIES,
                        click=True, expect=None, focused=None):
        """The one typing step of an input: focus the field (verify_focus),
        type, read the field back on a fresh frame and compare it with text.
        A mismatch selects all and types again, up to `tries` times, then
        StepFail with `mismatch`. A secret is judged only by dots being in the
        field (field_has_secret): it is never read by OCR nor put in a message.
        Nothing is typed unless the focus is confirmed. click=False keeps the
        focus the caller has (an edit box opened by a key): no click, and the
        text read back is `expect` (the whole field after the typing), which
        is also what a retry types after Ctrl+A. `focused` replaces the
        focus-colour test for a field that has none."""
        for attempt in range(tries):
            if click:
                self.verify_focus(label, locate, frame_name, tail, focused)
            if attempt:
                self.gi("key", "Ctrl+A")   # replace what the lost typing left
            self.type_a(expect if attempt and expect is not None else text)
            time.sleep(FIELD_FOCUS_SETTLE)
            shot = self.frame_a(typed_frame)
            box = locate(shot)
            if (field_has_secret(shot, box) if secret else
                    field_has_text(shot, box, text if expect is None
                                   else expect)):
                return
        raise StepFail(mismatch)

    def type_composer(self, text, click=True, expect=None):
        """Type into the message composer and prove it before Enter: the box
        is found on a fresh frame (composer_box; StepFail if it is not on the
        frame, nothing is typed blind), the text is read back, and a mismatch
        is retyped. The composer has no focus colour, so the read-back is the
        proof that the typing landed."""
        self.type_and_verify(
            "composer", composer_box, text, "composer-focus", "composer-typed",
            "the typed text is not in the message composer; nothing was sent",
            click=click, expect=expect, focused=lambda p, b: True)

    def login(self):
        self.start_app()
        shot = self.frame_a("01-start")
        body = self.body_a(shot)
        if not login_form_visible(body):   # an old session: sign out like a user
            self.click(BACK)   # a left-over run may sit inside a room
            time.sleep(2)
            self.click_menu_item(MENU_LOGOUT_LABEL)
            time.sleep(1.5)
            self.click(LOGOUT_CONFIRM)
            time.sleep(5)
            shot = self.frame_a("01b-out")
            if not login_form_visible(self.body_a(shot)):
                raise StepFail("could not reach the sign-in form")
        fields = self.fields_a(shot, ("server",))
        self.click(field_centre(fields["server"]))
        time.sleep(FIELD_FOCUS_SETTLE)   # keys sent at once are lost
        self.gi("key", "Ctrl+A")
        self.type_a(self.cfg["STAND_HOMESERVER"].rstrip("/"))
        time.sleep(FIELD_FOCUS_SETTLE)
        # a tooltip of the server field stays while the pointer is over it
        self.click(PARK_POINT)
        time.sleep(FIELD_FOCUS_SETTLE)
        # the plain-HTTP warning line appears now and moves the form: look again
        self.fields_a(self.frame_a("01a-server-typed"), ("server", "user"))
        self.focus_field("user", ("server", "user"), "01b-user-focus")
        self.type_a(self.user(self.ua))
        time.sleep(1)
        # the username field on its own: whole-window OCR missed a login in a
        # focused field (frame of a real run), a crop of it reads it
        shot = self.frame_a("01c-user-typed")
        fields = self.fields_a(shot)
        server_box = field_crop("server", fields["server"])
        user_box = field_crop("user", fields["user"])
        pass_box = field_crop("password", fields["password"])
        server = ocr(shot, server_box, 2, lang="rus+eng")
        if not host_in_text(homeserver_host(self.cfg["STAND_HOMESERVER"]),
                            server):
            raise StepFail("homeserver not in field")
        typed = ocr(shot, user_box, 2, lang="rus+eng")
        if not login_in_text(self.user(self.ua), typed):
            raise StepFail("username not in field")
        form = ocr(shot, (0, 40, 1280, 665), lang="rus+eng")
        if not form_ready_for_secret(self.user(self.ua), form + " " + typed):
            raise StepFail(SECRET_REFUSED)
        self.focus_field("password", ("server", "user", "password"),
                         "01c2-pass-focus")
        self.type_a(PROBE)
        time.sleep(1)
        shot = self.frame_a("01d-probe")
        if not probe_landed_in_password_crop(
                self.user(self.ua),
                ocr(shot, user_box, 2, lang="rus+eng"),
                ocr(shot, pass_box, 2, lang="rus+eng")):
            raise StepFail(PROBE_REFUSED)
        self.gi("key", "BackSpace")
        secret = self.secret(self.ua)
        self.gi("type", "--stdin", stdin=secret)
        time.sleep(1)
        typed_frame = self.frame_a("01e-pass-typed")
        count = count_masks(typed_frame, pass_box)
        shown = "unknown" if count is None else count
        self.say(f"password masks in field: {shown}, expected {len(secret)}")
        if mask_verdict(count, len(secret)) == "empty":
            raise StepFail(f"password not in field: {count} masks, "
                           f"expected {len(secret)}")
        self.warm_up_path()
        self.gi("key", "Enter")
        self.await_signin(
            self.user(self.ua),
            lambda: self.body_a(self.frame_a("02-after-login")),
            masks=lambda: count_masks(self.last_frame, pass_box))

    def await_signin(self, user, grab, masks=None):
        """Poll frames until the sign-in form is gone, an error shows under
        it, or LOGIN_WAIT runs out. The elapsed time is counted from the
        waits, so a slow OCR only makes the real wait longer."""
        waited = 0
        while True:
            time.sleep(LOGIN_POLL)
            waited += LOGIN_POLL
            state, detail = signin_state(user, grab())
            if state == "gone":
                self.say(f"sign-in took about {waited}s")
                return
            if state == "error":
                raise StepFail(f"sign-in refused: {detail}")
            if waited >= LOGIN_WAIT:
                what = ("sign-in still in progress" if state == "progress"
                        else "sign-in form still on screen")
                extra = ""
                if masks is not None and state != "progress":
                    n = masks()
                    extra = (", password mask count unknown" if n is None
                             else ", password field emptied after Enter"
                             if n == 0 else
                             f", password still filled ({n} masks)")
                raise StepFail(f"{what} after {waited}s{extra}")

    def await_frame(self, shoot, ok, fail, noun, timeout=None,
                    poll=STEP_POLL):
        """Bounded poll for a step that a single frame cannot decide: shoot()
        a frame every STEP_POLL seconds until ok(frame path) is true, for up
        to timeout seconds (STEP_WAIT when not given). ok may raise StepFail
        itself to fail at once. The elapsed time is the sum of the waits
        (slow OCR only lengthens it). poll is the wait between frames."""
        limit = STEP_WAIT if timeout is None else timeout
        waited = 0
        while True:
            if ok(shoot()):
                self.say(f"{noun} shown after {waited}s")
                return
            if waited >= limit:
                raise StepFail(f"{fail} after {waited}s")
            time.sleep(poll)
            waited += poll

    def await_text_a(self, name, needle, fail, noun=None):
        """await_frame on side A's frame: its OCR holds needle."""
        self.await_frame(lambda: self.frame_a(name),
                         lambda path: contains(ocr(path), needle),
                         fail, noun or needle)

    def focus_group_field(self, name, frame_name):
        """Click a field of the New Group dialog found on a fresh frame and
        confirm on another fresh frame that it took focus; click again up to
        FOCUS_TRIES times, then fail. Real run 20261123T004406Z: the click and
        the typing of the room name were lost, the field stayed empty."""
        self.verify_focus(f"{GROUP_FIELD_LABELS[name]} field of the New Group "
                          "dialog",
                          lambda p: find_group_fields(p)[name], frame_name,
                          GROUP_NOT_CREATED)

    def fill_group_dialog(self):
        """Fill room name and invite with type_and_verify: each is read back
        from its field before Create is pressed."""
        self.type_and_verify(
            f"{GROUP_FIELD_LABELS['name']} field of the New Group dialog",
            lambda p: find_group_fields(p)["name"], self.room,
            "03a-name-focus", "03a-name-typed",
            "the room name is not in the Room name field after typing"
            + GROUP_NOT_CREATED, GROUP_NOT_CREATED)
        self.type_and_verify(
            f"{GROUP_FIELD_LABELS['invite']} field of the New Group dialog",
            lambda p: find_group_fields(p)["invite"],
            f"@{self.user(self.ub)}:{self.server_domain()}",
            "03a-invite-focus", "03a-invite-typed",
            "the invitee is not in the Invite users field after typing"
            + GROUP_NOT_CREATED, GROUP_NOT_CREATED)

    def group_dialog_open(self, path):
        """Is the New Group dialog (its field stack) still on the frame."""
        try:
            find_group_fields(path)
        except StepFail:
            return False
        return True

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
        dialog = self.frame_a("03a-group-dialog")
        self.room_attempted = True
        try:
            create = find_group_create(dialog)
        except StepFail:   # the narrow dialog's button, where it was proven
            create = GROUP_CREATE
            self.say("Create button not found on the frame; clicking the "
                     "fixed point")
        self.click(create)
        time.sleep(2)
        shot = self.frame_a("03b-after-create")
        if self.group_dialog_open(shot):   # no retry: it would hide the defect
            raise StepFail("Create press not registered: New Group dialog "
                           "still open after click" + GROUP_NOT_CREATED)
        try:
            self.await_text_a("03-chat-list", self.room,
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
                "(the create dialog did not create it)")) from exc

    def a_has_room(self):
        """Does a room named like the scenario room exist among A's joined."""
        tok = self.api("POST", "/login", body={
            "type": "m.login.password", "password": self.secret(self.ua),
            "identifier": {"type": "m.id.user", "user": self.user(self.ua)}}
        )["access_token"]
        try:
            for rid in self.api("GET", "/joined_rooms", tok)["joined_rooms"]:
                st = self.api("GET", f"/rooms/{quote(rid, safe='')}/state", tok)
                if any(e.get("type") == "m.room.name"
                       and e["content"].get("name") == self.room for e in st):
                    return True
            return False
        finally:
            try:
                self.api("POST", "/logout", tok, {})
            except Exception as exc:
                self.say(f"A api logout: {exc}")

    def own_room_id(self, tok):
        """The id of THIS run's room among the joined rooms of the token's
        account -> id|None. Exact name and a creation time after the start of
        this run: a room of an earlier run that has the same name is never
        taken."""
        since = int((self.t0 - 60) * 1000)
        for rid in self.api("GET", "/joined_rooms", tok)["joined_rooms"]:
            st = self.api("GET", f"/rooms/{quote(rid, safe='')}/state", tok)
            named = any(e.get("type") == "m.room.name"
                        and e["content"].get("name") == self.room for e in st)
            fresh = any(e.get("type") == "m.room.create"
                        and e.get("origin_server_ts", 0) >= since for e in st)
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
                tok = self.api("POST", "/login", body={
                    "type": "m.login.password", "password": self.secret(suffix),
                    "identifier": {"type": "m.id.user",
                                   "user": self.user(suffix)}})["access_token"]
                if self.room_id is None:
                    self.room_id = self.own_room_id(tok)
                if self.room_id is None:
                    failed.append(f"{label}: this run's room id is unknown")
                    continue
                rid = quote(self.room_id, safe="")
                self.api("POST", f"/rooms/{rid}/leave", tok, {})
                self.api("POST", f"/rooms/{rid}/forget", tok, {})
                done.append(label)
            except Exception as exc:
                failed.append(f"{label}: {type(exc).__name__} "
                              + mask_app_log(" ".join(str(exc).split()))[:80])
            finally:
                if tok:
                    try:
                        self.api("POST", "/logout", tok, {})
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

    def tsv_a(self, path):
        """Tesseract TSV of a frame of side A, scale 2, Russian and English."""
        return tsv_of(path)

    def menu_label_stable(self, label):
        """Frames of the open menu until two reads put the label at the same
        spot (an animating menu or a lagging frame moves it). Returns the
        stable centre and a note of every frame read."""
        reads, prev_bytes, prev = [], None, None
        for i in range(MENU_STABLE_FRAMES):
            shot = self.frame_a("11a-menu" if i == 0 else f"11a{i + 1}-menu")
            with open(shot, "rb") as fh:
                data = fh.read()
            if prev_bytes is not None and data == prev_bytes:
                centre = prev   # the same frame reads the same
            else:
                centre = label_centre_from_tsv(self.tsv_a(shot), label,
                                               MENU_MIN_X)
            name = os.path.basename(shot)
            self.say(f"menu item {label}: label centre {centre} in {name}")
            reads.append(f"{centre} in {name}")
            if centre is None:
                raise StepFail(f"menu item {label} not found")
            if prev is not None and max(abs(centre[0] - prev[0]),
                                        abs(centre[1] - prev[1])
                                        ) <= MENU_SAME_SPOT:
                return centre, "; ".join(reads)
            prev_bytes, prev = data, centre
        raise StepFail(f"menu item {label}: label position never settled "
                       f"over {MENU_STABLE_FRAMES} frames ({'; '.join(reads)})")

    def click_menu_item(self, label):
        """Open the overflow menu, find the item on a frame by its label."""
        self.click(MENU)
        time.sleep(1)
        centre, note = self.menu_label_stable(label)
        self.menu_click_note = ""
        self.say(f"menu item {label}: click at {centre}, label centre {note}")
        self.click(centre)
        # The click is only delivered once the menu closed: the item's label
        # gone from where the menu had it. The same word elsewhere (a page
        # title, a dialog button) is not the menu still open. One bounded
        # retry, then the step fails under its own cause.
        for attempt in range(2):
            time.sleep(MENU_CLOSE_WAIT)
            shot = self.frame_a("11b-menu" if attempt == 0 else "11c-menu")
            post = label_centre_from_tsv(self.tsv_a(shot), label, MENU_MIN_X)
            if post is None or max(abs(post[0] - centre[0]),
                                   abs(post[1] - centre[1])) > MENU_SAME_SPOT:
                return
            self.say(f"menu item {label}: click {attempt + 1} left the menu open")
            if attempt == 0:
                # A click the app handles late closes the menu and opens the
                # dialog after this frame; a blind second click would then
                # land on the dialog's barrier and dismiss it. Wait once more
                # and click again only if the screen has not moved since.
                with open(shot, "rb") as fh:
                    before = fh.read()
                time.sleep(MENU_CLOSE_WAIT)
                with open(self.frame_a("11b2-menu"), "rb") as fh:
                    moved = fh.read() != before
                if moved:
                    self.menu_click_note = (
                        f"menu closed without dialog? click at {centre}, "
                        f"label centre was {note}; the click tool delivered "
                        f"it where the label was, so the app is the layer "
                        f"to look at if no dialog followed")
                    self.say(f"menu item {label}: screen moved, no second "
                             f"click; {self.menu_click_note}")
                    return
                centre = post
                self.say(f"menu item {label}: second click at {centre}, "
                         f"label centre {post} in {os.path.basename(shot)}")
                self.click(centre)
        raise StepFail(f"menu item click not delivered: click at {centre}, "
                       f"label centre was {note}; the menu stayed open, so "
                       f"the click did not reach the item (click tool or "
                       f"position layer)")

    def open_room(self):
        """Click the row of the scenario room, found in the frame by its name."""
        path = self.frame_a("04a-list")
        from PIL import Image
        img = Image.open(path).convert("L")
        big = path + ".tsv.png"
        try:
            img.resize((img.width * 2, img.height * 2)).save(big)
            res = tesseract_run([big, "-", "--psm", "11", "tsv"], 120)
        finally:
            if os.path.exists(big):
                os.unlink(big)
        y = row_y_from_tsv(res.stdout, self.room)
        if y is None:
            raise StepFail("the room is not in the list on screen")
        self.click((FIRST_ROOM[0], y))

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
        """After the confirm click: read the frame until it proves ON or the
        dialog is gone (the app answered), at most ENCRYPT_SETTLE_CAP s. The
        enable request is a blocking call that freezes the UI while a slow
        server holds it, so a dialog on the frame means "in flight", and no
        press may be repeated meanwhile."""
        waited = 0
        while True:
            time.sleep(ENCRYPT_SETTLE_POLL)
            waited += ENCRYPT_SETTLE_POLL
            seen = self.body_a(self.frame_a("05-encrypted"))
            if encryption_on(seen) or not contains(seen, ENCRYPT_DIALOG_TEXT):
                return seen
            if waited >= ENCRYPT_SETTLE_CAP:
                return seen

    def encrypt(self):
        """Enable the room's end-to-end encryption, proven on the frame.

        The clicks are not proof: run 20261202T021748Z judged this step OK
        on frame 05-encrypted that still read «Эта комната не зашифрована»
        with the enable button untouched — the app stayed in the room
        settings and recv_ba failed on it as a consequence. So the settings
        frame is read back (rus+eng, the body): the step passes only when
        the frame proves the ON state — the enabled line, and neither the
        disabled line nor the button. When the frame provably still shows
        the OFF state, the enable button is pressed again (bounded, every
        attempt in the log); the button's coordinates hold, because the
        same settings screen is still under them. A frame that shows
        neither state fails at once: a re-click there could hit an unknown
        screen."""
        self.click(MENU)
        time.sleep(1)
        self.click(ROOM_MENU_SETTINGS)
        time.sleep(2.5)
        self.gi("scroll", 640, 400, 25)
        time.sleep(1)
        seen = ""
        for attempt in range(1, ENCRYPT_ENABLE_TRIES + 1):
            self.click(ENABLE_ENCRYPTION)
            time.sleep(1.5)
            self.click(ENABLE_CONFIRM)
            seen = self.encrypt_settle()
            if encryption_on(seen):
                break
            log = self.encrypt_app_log()
            if "enable_encryption" in log and "TimedOut" in log:
                raise StepFail("env: stand did not answer PUT "
                               "m.room.encryption (app.log: enable_encryption "
                               "TimedOut)")
            if contains(seen, ENCRYPT_DIALOG_TEXT):
                raise StepFail(f"the enable request did not finish in "
                               f"{ENCRYPT_SETTLE_CAP} s: the dialog is still "
                               f"on the frame {seen.strip()[:160]!r}")
            if not encryption_off_button(seen):
                raise StepFail(f"the frame after enabling reads "
                               f"{seen.strip()[:160]!r}: neither the enabled "
                               "line nor the «Включить шифрование» button is "
                               "on it")
            if attempt < ENCRYPT_ENABLE_TRIES:
                self.say(f"encryption not enabled after attempt {attempt}: "
                         f"the frame still reads {seen.strip()[:160]!r}; "
                         "pressing «Включить шифрование» again")
        else:
            raise StepFail(f"encryption still not enabled after "
                           f"{ENCRYPT_ENABLE_TRIES} attempts: the frame "
                           f"reads {seen.strip()[:160]!r}")
        self.click(BACK)
        time.sleep(2)

    def b_join(self):
        self.disp = free_display(os.path.exists)
        script = os.path.join(REPO, "tool", "linux", "stand_session.sh")
        home = os.path.join(self.out, f"homeB-{self.run}")
        res = subprocess.run([script, self.cfg["STAND_LINUX_BUNDLE"], home,
                              self.disp], capture_output=True, text=True,
                             env=self.env, timeout=120)
        m = re.search(r"pid=(\d+)", res.stdout)
        if res.returncode != 0 or not m:
            raise StepFail("side B did not start: " + res.stderr.strip()[-100:])
        self.pid_b = int(m.group(1))
        self.owned[self.pid_b] = proc_start(self.pid_b)
        self.find_xvfb()
        self.b_sign_in()
        # The first sync of side B's list is not instant (run 20261128T153525Z:
        # ~60 s at 60 rooms / 17 invites; the fixed sleep(15) then sent the
        # search into «Чаты (0)» + spinner): wait until the header is there
        # and a row sits below it, bounded, before searching for the room.
        self.await_frame(lambda: self.frame_b("06-b-sync"),
                         lambda path: list_ready(self.tsv_b(path)),
                         "side B list did not finish its first sync",
                         "B list synced", timeout=B_SYNC_WAIT)
        self.click_b(B_SEARCH)
        self.type_b(self.room)
        time.sleep(2.5)
        self.b_accept_and_open()

    def b_accept_and_open(self):
        """Accept the invite, wait until it is gone, open the room: the chat
        view shows the composer hint and no invite button."""
        # The invite must be SEEN before the accept click counts: while the
        # list is still first-syncing the screen holds no «Принять», and the
        # gone check below would pass vacuously — an empty screen is not an
        # accepted invite (run 20261128T153525Z: clicks into «Чаты (0)»,
        # b_room_centre then failed "no row").
        seen = []

        def invite_shown(path):
            seen.append(path)
            return contains(ocr(path, lang="rus+eng"), "принять")
        self.await_frame(lambda: self.frame_b("06-b-invite"), invite_shown,
                         "side B invite button never showed",
                         "invite button")
        # The button is found by its label on that very frame: a fixed point
        # hit the «ИИ-агент» row that search put above the room row.
        accept = label_centre_from_tsv(self.tsv_b(seen[-1]), "Принять")
        if accept is None:
            raise StepFail(
                "side B invite: «Принять» not found on the frame")
        self.click_b(accept)

        def accepted(path):
            # gone AND still the chat list: another page (the agent key page)
            # has no «принять» either, which proves nothing
            text = ocr(path, lang="rus+eng")
            return not contains(text, "принять") and \
                contains(text, self.room)
        self.await_frame(lambda: self.frame_b("06a-b-accepted"), accepted,
                         "side B invite was not accepted", "invite gone")
        self.b_clear_filter()
        self.click_b(self.b_room_centre())

        def in_chat(path):
            text = ocr(path, lang="rus+eng")
            return contains(text, "сообщение") and \
                not contains(text, "принять")
        self.await_frame(lambda: self.frame_b("06b-b-chat"), in_chat,
                         "side B did not open the room", "B chat")

    def tsv_b(self, path):
        """Tesseract TSV of a frame of side B (same recipe as side A's)."""
        return self.tsv_a(path)

    def b_clear_filter(self):
        """A filter chip left on (the click after the accept can hit one) hides
        the room: clear it, then check on a fresh frame that it is gone."""
        path = self.frame_b("06c-b-list")
        if not b_filter_active(ocr(path, lang="rus+eng")):
            return
        centre = label_centre_from_tsv(self.tsv_b(path), "Очистить")
        if centre is None:
            raise StepFail("side B list is filtered, no clear link found")
        self.click_b(centre)
        self.await_frame(lambda: self.frame_b("06d-b-unfiltered"),
                         lambda p: not b_filter_active(
                             ocr(p, lang="rus+eng")),
                         "side B list filter was not cleared", "no filter")

    def b_room_centre(self):
        """Centre of the scenario room's row on a fresh frame of side B, found
        by its name; a fixed point once hit a filter chip instead."""
        waited = 0
        while True:
            path = self.frame_b("06e-b-rows")
            tsv = self.tsv_b(path)
            centre = room_title_centre(tsv, self.room)
            if centre is not None:
                return centre
            if not list_syncing(tsv):
                raise StepFail(f"side B list has no row for {self.room}")
            if waited >= STEP_WAIT:
                raise StepFail("side B list: still first-sync spinner "
                               f"after {waited}s (header Chats (N), no rows)")
            time.sleep(STEP_POLL)
            waited += STEP_POLL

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
        """Wait for the sign-in form itself, not just a window, then focus it."""
        end = time.time() + B_START_WAIT
        while True:
            self.b_focus()
            if login_form_visible(ocr(self.frame_b("06a-b-login"))):
                return
            if time.time() >= end:
                raise StepFail("side B did not show its sign-in form")
            time.sleep(1)

    def b_type_user(self, user):
        """Type the login into B's field; retype when it did not land."""
        for attempt in range(3):
            self.b_focus()
            fields = find_login_fields(self.frame_b("06a-b-login"), ("user",))
            self.click_b(field_centre(fields["user"]))
            time.sleep(FIELD_FOCUS_SETTLE)
            if attempt:
                self.xdo("key", "ctrl+a")
            self.type_b(user)
            time.sleep(1)
            text = ocr(self.frame_b("06a-b-login"))
            if not login_form_visible(text):
                raise StepFail("B's sign-in form not on screen")
            if login_in_text(user, text):
                return
        raise StepFail("the login is not in the field after 3 tries")

    def b_sign_in(self):
        """Fill B's sign-in form; the form leaving the frame proves it landed."""
        self.b_form()
        self.xdo("key", "ctrl+a")
        self.type_b(self.cfg["STAND_HOMESERVER"].rstrip("/"))
        self.b_type_user(self.user(self.ub))
        self.b_focus()
        filled = self.frame_b("06b-b-form-filled")
        if not form_ready_for_secret(self.user(self.ub), ocr(
                filled, lang="rus+eng")):
            raise StepFail(SECRET_REFUSED)
        # B's form is the same Flutter form in the same 1280x720 window, so
        # LOGIN_FIELD_INSET holds for B. Measured on real side-B frames
        # 06b-b-form-filled / 06c-b-probe (1280x800: window plus a black band):
        # username crop about (421, 240, 857, 275), password crop about
        # (422, 300, 806, 341); the tooltip lies below the password field.
        fields = find_login_fields(filled, ("user", "password"))
        user_box = field_crop("user", fields["user"])
        pass_box = field_crop("password", fields["password"])
        self.click_b(field_centre(fields["password"]))
        time.sleep(FIELD_FOCUS_SETTLE)
        self.type_b(PROBE)
        time.sleep(1)
        shot = self.frame_b("06c-b-probe")
        if not probe_landed_in_password_crop(
                self.user(self.ub),
                ocr(shot, user_box, 2, lang="rus+eng"),
                ocr(shot, pass_box, 2, lang="rus+eng")):
            raise StepFail(PROBE_REFUSED)
        self.xdo("key", "BackSpace")
        secret = self.secret(self.ub)
        self.xdo("type", "--delay", "25", "--file", "-", stdin=secret)
        # side A's gate: the keystrokes may be dispatched (xdotool rc 0) and
        # still not delivered to the app yet; count the masks instead of
        # waiting LOGIN_WAIT for a form that cannot leave
        time.sleep(1)
        typed = self.frame_b("06d-b-pass-typed")
        count = count_masks(typed, pass_box)
        shown = "unknown" if count is None else count
        self.say(f"password masks in field: {shown}, expected {len(secret)}")
        if mask_verdict(count, len(secret)) == "empty":
            raise StepFail(f"input_not_delivered: B password field holds "
                           f"{shown} masks after typing, expected "
                           f"{len(secret)}")
        self.xdo("key", "Return")
        self.await_signin(self.user(self.ub),
                          lambda: ocr(self.frame_b("06-login-gone"),
                                      lang="rus+eng"),
                          masks=lambda: count_masks(self.last_frame,
                                                    pass_box))

    def recv_ba(self):
        # A's client learns that B joined only from B's first message, so B
        # writes first (a Megolm session A makes earlier is not shared with B)
        time.sleep(self.cfg["sync_wait"])
        before = self.room_event_ids()
        self.b_event = None
        self.send_b("hello from B")
        self.frame_b("07-b-sent")
        self.await_b_event(before, "B's message")
        if not self.wait_text(lambda n: self.frame_a(n), "07-a-received",
                              "hello from b"):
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
            import guest_agent
            tmp = guest_agent.guest_tmp().rstrip("\\")
            text = ""
            for name in app_log_files(self.run, self.launches):
                try:
                    text += self.read_guest(tmp + "\\" + name).decode(
                        "utf-8-sig", "replace") + "\n"
                except Exception:
                    pass
            sender = f"@{self.user(self.ub)}:{self.server_domain()}"
            return (f"b_event={eid or 'unknown'} "
                    + recv_diagnosis(text, since, eid, sender)
                    + (" (since=origin_server_ts)" if since
                       else " (since=start: event has no origin_server_ts)"))
        except Exception as exc:
            return f"diagnosis unavailable: {' '.join(str(exc).split())[:80]}"

    def send_ab(self):
        before = self.room_event_ids()
        self.type_composer("hello from A")
        self.gi("key", "Enter")
        self.await_new_a_event(before, "A's message")
        self.frame_b("08-b-received")   # for the record, OCR does not decide

    def edit(self):
        before = self.room_event_ids()
        self.type_composer("to edit", click=False)
        self.gi("key", "Enter")
        time.sleep(3)
        self.gi("key", "Up")
        time.sleep(1)
        # the edit box opens holding the old text: the whole box is proven
        self.type_composer(" v1", click=False, expect="to edit v1")
        self.gi("key", "Enter")
        self.await_text_a("09-edit-a", "to edit v1",
                          "the edited text is not shown", "edit")
        self.await_new_a_event(before, "A's edit")
        self.frame_b("09b-edit-b")   # for the record, OCR does not decide

    def require_room_a(self, frame, when="reply"):
        """StepFail unless A's header still shows the scenario room."""
        text = ocr(self.frame_a(frame), HEADER_BOX, lang="rus+eng")
        if not contains(text, self.room):
            raise StepFail(f"A left the scenario room during {when}: "
                           f"header shows {text.strip()[:80]}")

    # CONTRACT: frame name, finder(png path) -> the finder's (x, y) on the hover
    # bar after a right click, else None; when the finder fails and the full
    # message menu is open (the click beat the hover bar) press Escape once and
    # look again in frame name + "2"; self.hover_menu_seen tells if the menu was seen
    def hover_toolbar_item(self, frame, finder):
        path = self.frame_a(frame)
        found = finder(path)
        self.hover_menu_seen = False
        if found is None and message_menu_open(path):
            # the click beat the hover bar: the full menu is open. Escape is
            # safe here (it pops the chat route only on a closed menu); the
            # cursor stays over the bubble, so the hover bar shows next.
            self.hover_menu_seen = True
            self.say("right-click opened the message menu before the hover "
                     "bar: Escape, use the hover bar")
            self.gi("key", "Escape")
            time.sleep(1)
            found = finder(self.frame_a(frame + "2"))
        return found

    def reply(self):
        known = self.room_event_ids()
        peer = find_peer_bubble(self.frame_a("10-before-reply-a"))
        if peer is None:
            raise StepFail("no peer bubble in the frame to reply to")
        self.click(peer, right=True)   # opens the message toolbar
        time.sleep(1.5)
        arrow = self.hover_toolbar_item(
            "10b-toolbar-a", lambda path: find_reply_arrow(path, peer))
        if arrow is None:
            if self.hover_menu_seen:
                raise StepFail("no reply arrow in the toolbar after the right "
                               "click; the message menu opened instead and "
                               "Escape did not bring the hover bar")
            raise StepFail("no reply arrow in the toolbar after the right click")
        self.click(arrow)
        time.sleep(1.5)
        self.require_room_a("10c-room-a")
        self.type_composer("reply from A")
        self.gi("key", "Enter")
        time.sleep(3)
        self.frame_a("10a-reply-a")
        # Judged by the room data, not by OCR of B's frame: a desktop
        # notification of another room carries the same words. The room is
        # encrypted, so the proof is a new event of A in THIS room (a body
        # is checked too when the event is readable).
        mine = self.await_new_a_event(known, "the reply", fail=False)
        if not reply_event_arrived(mine):
            raise StepFail("the reply did not arrive in the scenario room")

    def settings(self):
        self.click(BACK)
        time.sleep(2)
        self.click_menu_item(MENU_SETTINGS_LABEL)
        # the run's unique suffix: OCR misreads the underscores of the full name
        self.await_text_a("11-settings", self.ua,
                          "the settings page does not show the account",
                          "settings")
        self.click(BACK)
        time.sleep(2)

    def unread_before_restart(self):
        """A is on the chat list, B sends one text into the room, and the
        room's row on A's list must carry an unread badge."""
        shot = self.frame_a("11t-list")
        band = room_row_band(self.tsv_a(shot), self.room)
        if band is None or band[1] < LIST_ROW_MIN_Y:   # not on the list yet
            self.click(BACK)
            time.sleep(2)
        before = self.room_event_ids()
        self.b_event = None
        self.send_b(f"{UNREAD_PROBE} {self.run}", prefix="11")
        self.frame_b("11b-b-sent")
        self.await_b_event(before, "B's unread probe")

        def badge(path):
            band = room_row_band(self.tsv_a(path), self.room)
            if band is None:
                return False
            if find_unread_badge(path, band) is not None:
                return True
            return has_unread_word(ocr(path, band, lang="rus+eng"))
        self.await_frame(lambda: self.frame_a("11u-unread-list"), badge,
                         "no unread badge on the room row of the list",
                         "unread badge")

    def restart(self):
        self.gi("close", "barechat")
        time.sleep(4)
        self.start_app()
        self.t_relaunch = time.monotonic()
        self.listed_ms = None
        def room_listed(path):
            if login_form_visible(ocr(path, (0, 40, 1280, 665))):
                raise StepFail("the sign-in form after the restart")
            return contains(ocr(path), self.room)
        self.await_frame(lambda: self.frame_a("12-restart"), room_listed,
                         "the room is not in the list after the restart",
                         "room after restart", poll=RESTART_POLL)
        self.listed_ms = round((time.monotonic() - self.t_relaunch) * 1000)
        self.ms["restart"] = self.listed_ms
        self.say(f"relaunch -> room listed: {self.listed_ms} ms")

    def restart_history(self):
        self.open_room()
        needles = ("hello from b", "hello from a")
        seen = []

        def both(path):
            text = ocr(path)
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
        url = self.cfg["STAND_HOMESERVER"].rstrip("/") + "/_matrix/client/v3" + path
        req = urllib.request.Request(
            url, method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Content-Type": "application/json"})
        if token:
            req.add_header("Authorization", "Bearer " + token)
        op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with op.open(req, timeout=self.api_timeout) as resp:
            return json.loads(resp.read() or b"{}")

    def room_event_ids(self):
        """Ids of the scenario room's events now, taken before A acts."""
        return {e.get("event_id") for e in self.b_messages()}

    def await_new_a_event(self, before_ids, what, tries=3, fail=True):
        """A's events in the scenario room that are not in before_ids.

        Judged by the room data, not by OCR of B's frame: a desktop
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
        ans = self.api("POST", "/login", body={
            "type": "m.login.password", "password": self.secret(self.ub),
            "identifier": {"type": "m.id.user", "user": self.user(self.ub)}})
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
            ev = self._b_call(
                "GET", f"/rooms/{quote(rid, safe='')}/state/m.room.name/")
        except urllib.error.HTTPError as exc:
            if exc.code == 404:   # a room without a name
                return False
            raise
        if "name" in ev:
            return ev["name"] == self.room
        # an answer without a name (an older server, an emptied name): the
        # full state of this one room decides
        st = self._b_call("GET", f"/rooms/{quote(rid, safe='')}/state")
        return any(e.get("type") == "m.room.name"
                   and e["content"].get("name") == self.room for e in st)

    def _b_room_id(self):
        """The scenario room's id as B sees it, looked up once and kept while
        it is still among B's joined rooms and the room name is unchanged."""
        joined = self._b_call("GET", "/joined_rooms")["joined_rooms"]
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
        rid = quote(self._b_room_id(), safe="")
        return self._b_call("GET", f"/rooms/{rid}/messages?dir=b&limit=30")["chunk"]

    def b_api_logout(self):
        """End of the run: the one logout of B's kept session, best effort."""
        tok, self.b_tok, self.b_rid = self.b_tok, None, None
        if tok:
            try:
                self.api("POST", "/logout", tok, {})
            except Exception as exc:
                self.say(f"B api logout: {exc}")

    def e2ee_preview_after_restart(self):
        frame = self.frame_a("12a-preview")
        band = room_row_band(self.tsv_a(frame), self.room)
        if band is None:
            raise StepFail("the scenario room is not in the chat list after "
                           "the restart")
        # Russian stale previews ("Пока нет сообщений") need rus+eng OCR
        text = ocr(frame, band, lang="rus+eng")
        self.say(f"preview ocr: {text[:120]}")
        if preview_is_empty(text):
            raise StepFail("the encrypted room preview says there are no "
                           "messages after the restart")
        if not any(contains(text, w) for w in
                   ("reply from a", "after", UNREAD_PROBE)):
            raise StepFail("the room preview does not show the last message")

    def e2ee_reaction(self):
        # the room is open since the reconnect block; B's bubble is the first
        before = self.b_messages()
        known = {e.get("event_id") for e in before}
        shot = self.frame_a("16a-before-react")
        empty_before = empty_own_bubbles(shot)
        peer = find_peer_bubble(shot)
        if peer is None:
            raise StepFail("no peer bubble in the frame to react to")
        self.click(peer, right=True)
        time.sleep(1.5)
        emoji = self.hover_toolbar_item(
            "16b-toolbar", lambda path: find_reaction_emoji(path, peer[1]))
        if emoji is None:
            raise StepFail("no row of emoji after the right click")
        self.click(emoji)
        time.sleep(3)
        sender = f"@{self.user(self.ua)}:{self.server_domain()}"
        # A swallowed click leaves the row open and sends nothing (run
        # 20261204T122942Z: three identical frames after the click, app
        # rendering, no event from A). A tap that took effect closes the row at
        # once, so an open row AND no event from A on the wire means the click
        # never landed: click once more on a fresh frame. The wire is read
        # first so a merely slow tap is never toggled off by the second click.
        still_open = (find_reaction_emoji(self.frame_a("16c-panel"), peer[1])
                      is not None)
        if still_open and not any(
                e.get("sender") == sender
                for e in new_events(self.b_messages(), known)):
            again = find_reaction_emoji(self.frame_a("16c-retry"), peer[1])
            if again is not None:
                self.say("emoji click not taken (row open, no event from A "
                         "on the wire): click once more")
                self.click(again)
                time.sleep(3)
                still_open = (find_reaction_emoji(
                    self.frame_a("16c-panel2"), peer[1]) is not None)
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
        frame = self.frame_a("16c-after-react")
        empty_after = empty_own_bubbles(frame)
        if empty_after > empty_before:
            problems.append(f"point 2: A shows {empty_after} empty own "
                            f"bubble(s) after the reaction, {empty_before} "
                            "before")
        if reaction_chip_height(frame) < 15 and not any(
                has_reaction_word(ocr(frame, (0, 100, 640, 575), k,
                                      lang="rus+eng"))
                for k in (3, 5)):
            problems.append("point 3: A shows no reaction on B's message")
        if not poll(lambda: self.b_shows_reaction(self.frame_b("16d-b-reaction")),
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

    def b_shows_reaction(self, frame):
        """B's frame shows the reaction: the chip (a light pill with a heart in
        B's own bubble) OR a reaction word (REACTION_WORDS, rus+eng, at either
        OCR scale of the whole frame). The word is accepted only while the
        older chat that prints "1 реакция" may be on master; the newer chat
        prints only the chip."""
        if find_b_reaction_chip(frame) is not None:
            return True
        return any(has_reaction_word(ocr(frame, None, k, lang="rus+eng"))
                   for k in (2, 3))

    def b_chip_gone(self, frame=None):
        """Withdrawn on B: neither the chip nor a reaction word is on the
        frame (see b_shows_reaction). Measured on run 20261122T214737Z:
        "1 реакция" is read at scales 2-4 on the frame with the reaction and
        at none on the frame without it."""
        frame = frame or self.frame_b("17d-b-chip")
        return not self.b_shows_reaction(frame)

    # START_WITHDRAW_VIEW
    def withdraw_view_problems(self, tag, frame_a, frame_b, chips=True):
        """No "Сообщение удалено" on A's frame and B's, and (when `chips`) no
        reaction; `tag` names the moment. The bubble count is NOT judged: a
        removed chip shrinks B's bubble and scrolls one more bubble of A into
        view (3->4 on run 20261122T214737Z) without any new message. A missing
        chip is judged by pixels (A) and by the reaction word (B), the deleted
        text by OCR: a wrong phrase can make the step red, never green. B's
        frame is judged at its own size (1280x800 on that run)."""
        from PIL import Image
        out = []
        if chips and find_reaction_chip(frame_a):
            out.append(f"(c) reaction chip on A {tag}")
        with Image.open(frame_a) as im:
            a_ok = im.size == GUEST_FRAME
        if not a_ok:
            out.append(f"(c) A {tag} could not be judged: frame size is not "
                       f"{GUEST_FRAME[0]}x{GUEST_FRAME[1]}")
        elif any(contains(ocr(frame_a, (0, 40, 1280, 665), lang="rus+eng"), w)
                 for w in DELETED_WORDS):
            out.append(f"deleted-message bubble on A {tag}")
        if chips and not self.b_chip_gone(frame_b):
            out.append(f"(c) reaction chip on B {tag}")
        if any(contains(ocr(frame_b, lang="rus+eng"), w)
               for w in DELETED_WORDS):
            out.append(f"deleted-message bubble on B {tag}")
        return out
    # END_WITHDRAW_VIEW

    def e2ee_reaction_withdraw(self):
        # A takes back its own reaction; the app has to stay alive and the
        # chip has to go from both sides
        since = self.guest_clock()
        before = self.frame_a("17a-before-withdraw")
        chip = find_reaction_chip(before)
        if chip is None:
            raise StepFail("no reaction chip in the frame to take back")
        peer = find_peer_bubble(before)
        self.click(chip)
        time.sleep(3)
        alive, responding = self.app_state()
        if not alive:
            name = self.save_crash_evidence(since)
            raise StepFail("(a) A's app process is gone after the withdrawal; "
                           f"guest crash evidence in {name}")
        problems = []
        try:
            frame = self.frame_a("17b-after-withdraw")
        except StepFail as exc:
            raise StepFail(f"(b) no screenshot of A's window: {exc}")
        # The toolbar may stay open after the withdraw (17b of run
        # 20261122T214737Z). Escape only while the emoji row is still found:
        # on a closed toolbar it would pop the chat route.
        peer = find_peer_bubble(frame) or peer
        if peer is not None and find_reaction_emoji(frame, peer[1]) is not None:
            self.say("emoji row still open after the withdraw: Escape")
            self.gi("key", "Escape")
            time.sleep(1)
        if not responding:
            problems.append("(b) A's window does not respond")
        elif any(contains(ocr(frame, lang="rus+eng"), w) for w in HANG_WORDS):
            problems.append("(b) A shows a hang or error window")
        # CONTRACT: a frame that is not GUEST_FRAME proves nothing about the
        #   chip (find_reaction_chip answers None for it), so "gone" needs a
        #   frame of the right size; a wrong-sized last frame fails the step
        seen = {}

        def chip_gone_on_a():
            from PIL import Image
            path = self.frame_a("17c-a-chip")
            with Image.open(path) as im:
                seen["size"] = im.size
            if seen["size"] != GUEST_FRAME:
                return False
            return find_reaction_chip(path) is None
        if not poll(chip_gone_on_a, self.cfg["sync_wait"]):
            if seen.get("size") != GUEST_FRAME:
                problems.append(
                    "(c) the chip on A could not be judged: frame size "
                    f"{seen.get('size')} is not "
                    f"{GUEST_FRAME[0]}x{GUEST_FRAME[1]}")
            else:
                problems.append("(c) the chip is still shown on A")
        if not poll(lambda: self.b_chip_gone(), self.cfg["sync_wait"] * 2):
            problems.append("(c) the chip is still shown on B")
        problems += self.withdraw_view_problems(
            "after withdraw", frame, self.frame_b("17g-b-after"),
            chips=False)
        if not self.app_state()[0]:
            name = self.save_crash_evidence(since)
            problems.append(f"(a) app process gone later; evidence {name}")
        else:
            try:   # the same three facts after a restart of A
                self.restart()
                self.open_room()
                time.sleep(4)
                problems += self.withdraw_view_problems(
                    "after restart", self.frame_a("17h-a-restart"),
                    self.frame_b("17i-b-restart"))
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

    def b_send_offline(self):
        self.send_b("offline from B")
        time.sleep(self.cfg["sync_wait"])
        if contains(ocr(self.frame_a("13-a-offline")), "offline from b"):
            raise StepFail("A got B's message during the cut: the block "
                           "does not work")

    def net_restore(self):
        self.fw_unblock()

    def recv_after_restore(self):
        # no restart of the app: it has to reconnect by itself
        if not self.wait_text(lambda n: self.frame_a(n), "14-a-reconnected",
                              "offline from b", self.cfg["sync_wait"] * 4):
            raise StepFail("A did not show B's message after the network "
                           "came back")

    def send_after_restore(self):
        before = self.room_event_ids()
        self.type_composer("after restore from A")
        self.gi("key", "Enter")
        self.await_new_a_event(before, "A's message sent after the network "
                               "came back", tries=20)
        self.frame_b("15-b-received")   # for the record, OCR does not decide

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
        # only what this run started, by recorded pid and start time
        left = stop_recorded(self.owned)
        if left:
            self.say(f"host cleanup: still alive {left}")
            self.cleanup_left = self.cleanup_left or "host " + \
                " ".join(str(p) for p in left)
        try:
            self.gi("close", "barechat")
        except StepFail:
            pass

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
            try:
                fn()
                if self.last_frame is None:
                    self.frame_a(f"s{idx:02d}-{name}")
            except StepSkip as exc:
                self.skipped.append(name)
                reason = " ".join(str(exc).split())[:160]
                self.record(name, "SKIP", self.last_frame,
                            "SKIP " + name + " " + reason)
                return
            except Exception as exc:
                frame = self.last_frame
                try:
                    frame = self.frame_a(f"s{idx:02d}-{name}-fail")
                except Exception:
                    pass
                reason = " ".join(str(exc).split())[:160]
                self.record(name, "FAIL", frame, "FAIL " + name + " " + reason)
                raise
            self.record(name, "OK", self.last_frame, "OK " + name)
        return run

    def record(self, name, result, frame, line):
        self.rows.append((name, result, frame or "-"))
        # taken now: the re-check of the withdraw step restarts the app again
        self.row_ms[name] = self.ms.pop(name, "")
        self.say(line)
        print(line, flush=True)

    def write_table(self):
        path = os.path.join(self.out, "steps.tsv")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("step\tresult\tframe\tms\n")
            for row in self.rows:
                fh.write("\t".join(row + (str(self.row_ms.get(row[0], "")),))
                         + "\n")
        return path

    def steps(self):
        return [(n, self.wrapped(i + 1, n)) for i, n in enumerate(STEPS)]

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
        try:
            ok, done, failed, reason = run_steps(self.steps(), RUN_AFTER_FAILURE)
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
                table = self.write_table()
                for n, h in old.items():
                    signal.signal(n, h)
        if self.cleanup_left:
            line = f"SCENARIO: FAIL cleanup {self.cleanup_left}"
        elif pw_reason and ok:
            line = f"SCENARIO: FAIL step={PASSWORD_STEP} {pw_reason}"
            ok = False
        else:
            line = summary_line(ok, done, failed, reason, len(self.skipped))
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
    if shutil.which("tesseract") is None:
        print(summary_line(False, 0, "config", "tesseract is not installed"))
        return 1
    sc = Scenario({**cfg, "STAND_OUT": cfg["STAND_OUT"]})
    line, rc = sc.execute()
    print(line)
    return rc


if __name__ == "__main__":
    sys.exit(main())
