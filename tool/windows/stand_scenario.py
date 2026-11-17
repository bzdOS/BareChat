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
#     STAND_OUT             host directory for frames and the log (local only)
#     BC_GUEST_DOMAIN, BC_GUEST_RUN_AS   as for the guest_* commands
#   optional: STAND_SYNC_WAIT seconds for the peer's sync (default 25)
# output:
#   one line per step, `OK <step>` or `FAIL <step> <reason>`, then the one
#   summary line `SCENARIO: OK steps=N` or `SCENARIO: FAIL step=<name> <reason>`;
#   exit 0/1; steps.tsv in STAND_OUT: step, result, frame path (a frame is
#   taken for every step, a step without its own gets one of side A)
# sideEffects:
#   - registers two throwaway accounts through scripts/stand_accounts.sh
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
import re
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlparse

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)

REQUIRED_ENV = ("STAND_HOMESERVER", "STAND_ACCOUNTS_FILE", "STAND_WIN_EXE_DIR",
                "STAND_LINUX_BUNDLE", "STAND_OUT", "BC_GUEST_DOMAIN",
                "BC_GUEST_RUN_AS")

# Order of the scenario; the runner and the tests share this one list.
BLOCKS = (
    ("signin", ("register", "login")),
    ("messages", ("chat_list", "chat_open", "encrypt", "b_join", "recv_ba",
                  "send_ab", "edit", "reply", "settings")),
    ("restart", ("restart", "restart_history")),
    ("reconnect", ("net_cut", "b_send_offline", "net_restore",
                   "recv_after_restore", "send_after_restore")),
)
STEPS = tuple(s for _, names in BLOCKS for s in names)
FW_PREFIX = "bc-scn-"   # prefix of the one guest firewall rule of a run

# Screen points of the guest (1280x720), measured on the release window.
MENU = (1232, 67)            # three-dot menu, top right
MENU_NEW_GROUP = (1100, 191)
MENU_SETTINGS = (1064, 503)
MENU_LOGOUT = (1070, 615)
LOGOUT_CONFIRM = (710, 393)
LOGIN_SERVER = (895, 227)
GROUP_NAME = (640, 284)
GROUP_INVITE = (640, 396)
GROUP_CREATE = (711, 464)
FIRST_ROOM = (400, 376)
BACK = (36, 67)
ROOM_MENU_SETTINGS = (1096, 355)
ENABLE_ENCRYPTION = (640, 189)
ENABLE_CONFIRM = (886, 393)
COMPOSER = (690, 633)
PEER_BUBBLE = (330, 207)     # first message of the room, written by side B
BUBBLE_REPLY = (413, 140)    # reply icon of the toolbar that opens on it
# Screen points of side B (Linux, 1280x800).
B_SEARCH = (640, 104)
B_ACCEPT = (352, 243)
B_ROOM = (400, 207)
B_COMPOSER = (640, 688)


# CONTRACT: raised by a step -> run_steps -> FAIL line naming the step
USER_PREFIX = "bc_win_"   # accounts of this scenario, through stand_accounts.sh


class StepFail(Exception):
    """A step's check failed; the message is the reason."""


# CONTRACT: environ -> dict of required settings, or StepFail naming the gaps
def load_config(environ):
    """Required settings from the environment; nothing is defaulted."""
    missing = [k for k in REQUIRED_ENV if not environ.get(k, "").strip()]
    if missing:
        raise StepFail("not set: " + ", ".join(missing))
    cfg = {k: environ[k].strip() for k in REQUIRED_ENV}
    cfg["sync_wait"] = int(environ.get("STAND_SYNC_WAIT", "25"))
    return cfg


# CONTRACT: display number -> the X lock file / socket path of that display
def x_lock(n):
    return os.path.join(tempfile.gettempdir(), f".X{n}-lock")


def x_socket(n):
    return os.path.join(tempfile.gettempdir(), ".X11-unix", f"X{n}")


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


# CONTRACT: PowerShell output -> number after the last rules=, or None
def fw_count(text):
    found = re.findall(r"rules=(\d+)", text or "")
    return int(found[-1]) if found else None


# CONTRACT: (name -> callable) in order -> (ok, steps done, failed name, reason)
def run_steps(steps):
    """Run the steps in order; stop at the first failure."""
    done = 0
    for name, fn in steps:
        try:
            fn()
        except StepFail as exc:
            return False, done, name, str(exc)
        except Exception as exc:   # any other error is a failed step, not a crash
            return False, done, name, f"{type(exc).__name__}: {exc}"
        done += 1
    return True, done, "", ""


# CONTRACT: run_steps result -> the one summary line
def summary_line(ok, done, failed, reason):
    if ok:
        return f"SCENARIO: OK steps={done}"
    line = f"SCENARIO: FAIL step={failed}"
    if reason:
        line += " " + " ".join(reason.split())[:160]
    return line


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


# CONTRACT: ocr text of the window body -> the sign-in form is on screen
def login_form_visible(body_text):
    """The form shows the Latin word BareChat in its logo; no other screen does."""
    return contains(body_text, "barechat")


# CONTRACT: png path, crop box -> lower-cased OCR text, both polarities
def ocr(path, box=None):
    """Latin text of a frame; white-on-blue bubbles need the inverted pass."""
    from PIL import Image, ImageOps
    img = Image.open(path).convert("L")
    if box:
        img = img.crop(box)
    img = img.resize((img.width * 2, img.height * 2))
    out = []
    tmp = path + ".ocr.png"
    try:
        for variant in (img, ImageOps.invert(img)):
            variant.save(tmp)
            res = subprocess.run(["tesseract", tmp, "-", "--psm", "11"],
                                 capture_output=True, text=True, timeout=120)
            out.append(res.stdout)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    return " ".join(out).replace("\n", " ").lower()


class Scenario:
    """The impure side: the guest, the Linux client, the frames."""

    def __init__(self, cfg):
        self.cfg = cfg
        self.run = time.strftime("%H%M%S")
        self.out = cfg["STAND_OUT"]
        os.makedirs(self.out, mode=0o700, exist_ok=True)
        os.chmod(self.out, 0o700)
        self.log = os.path.join(self.out, f"scenario-{self.run}.log")
        self.room = f"scen-{self.run}"
        self.ua, self.ub = f"wa{self.run}", f"wb{self.run}"
        self.disp = None   # picked in b_join
        self.pid_x = None
        self.cleanup_left = ""
        self.pid_b = None
        self.fw_name = None      # set before the rule is made, cleared when gone
        self.last_frame = None
        self.rows = []           # (step, result, frame path)
        self.env = dict(os.environ)
        self.env["STAND_USER_PREFIX"] = USER_PREFIX
        for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY",
                  "ALL_PROXY"):
            self.env.pop(k, None)

    # -- plumbing ---------------------------------------------------------
    def say(self, text):
        with open(self.log, "a", encoding="utf-8") as fh:
            fh.write(text + "\n")

    def tool(self, script, *args, stdin=None):
        cmd = [sys.executable, os.path.join(HERE, script), *map(str, args)]
        res = subprocess.run(cmd, capture_output=True, text=True, env=self.env,
                             input=stdin, timeout=300)
        line = (res.stdout.strip().splitlines() or [""])[-1]
        self.say(f"{script} {args[0] if args else ''} -> {line}")
        if res.returncode != 0 or not line.startswith("OK"):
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

    def body_a(self, path):   # the window body, without title bar and taskbar
        return ocr(path, (0, 40, 1280, 665))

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

    def type_b(self, text):
        self.xdo("type", "--delay", "25", "--file", "-", stdin=text)

    def send_b(self, text):
        self.click_b(B_COMPOSER)
        self.type_b(text)
        self.xdo("key", "Return")

    def wait_text(self, shoot, name, needle, timeout=None):
        """Re-shoot until the frame's OCR holds needle; True/False."""
        t = self.cfg["sync_wait"] * 2 if timeout is None else timeout
        return poll(lambda: contains(ocr(shoot(name)), needle), t)

    # -- steps ------------------------------------------------------------
    def register(self):
        for suffix in (self.ua, self.ub):
            res = subprocess.run(
                [os.path.join(REPO, "scripts", "stand_accounts.sh"),
                 "register", suffix], capture_output=True, text=True,
                env=self.env)
            self.say(f"register {suffix}: rc={res.returncode}")
            if res.returncode != 0:
                raise StepFail(f"could not register {suffix}")

    def start_app(self):
        exe = self.cfg["STAND_WIN_EXE_DIR"].rstrip("\\/") + "\\barechat.exe"
        try:
            self.gi("close", "barechat")
            time.sleep(3)
        except StepFail:
            pass   # nothing was running
        self.tool("guest_launch.py", "--exe", exe, "--frame",
                  os.path.join(self.out, f"launch-{self.run}.png"),
                  "--wait", 15)

    def login(self):
        self.start_app()
        body = self.body_a(self.frame_a("01-start"))
        if not login_form_visible(body):   # an old session: sign out like a user
            self.click(BACK)   # a left-over run may sit inside a room
            time.sleep(2)
            self.click(MENU)
            time.sleep(1)
            self.click(MENU_LOGOUT)
            time.sleep(1.5)
            self.click(LOGOUT_CONFIRM)
            time.sleep(5)
            if not login_form_visible(self.body_a(self.frame_a("01b-out"))):
                raise StepFail("could not reach the sign-in form")
        self.click(LOGIN_SERVER)
        self.gi("key", "Ctrl+A")
        self.type_a(self.cfg["STAND_HOMESERVER"].rstrip("/"))
        self.gi("key", "Tab")
        self.type_a(self.user(self.ua))
        self.gi("key", "Tab")
        self.gi("type", "--stdin", stdin=self.secret(self.ua))
        self.gi("key", "Enter")
        time.sleep(14)
        if login_form_visible(self.body_a(self.frame_a("02-after-login"))):
            raise StepFail("the sign-in form is still on screen")

    def chat_list(self):
        self.click(MENU)
        time.sleep(1)
        self.click(MENU_NEW_GROUP)
        time.sleep(2)
        self.click(GROUP_NAME)
        self.type_a(self.room)
        self.click(GROUP_INVITE)
        self.type_a(f"@{self.user(self.ub)}:localhost")
        self.click(GROUP_CREATE)
        time.sleep(10)
        if not contains(ocr(self.frame_a("03-chat-list")), self.room):
            raise StepFail("the new room is not in the chat list")

    def chat_open(self):
        self.click(FIRST_ROOM)
        time.sleep(4)
        if not contains(ocr(self.frame_a("04-chat")), "scen"):
            raise StepFail("the room did not open")

    def encrypt(self):
        self.click(MENU)
        time.sleep(1)
        self.click(ROOM_MENU_SETTINGS)
        time.sleep(2.5)
        self.gi("scroll", 640, 400, 25)
        time.sleep(1)
        self.click(ENABLE_ENCRYPTION)
        time.sleep(1.5)
        self.click(ENABLE_CONFIRM)
        time.sleep(3)
        self.click(BACK)
        time.sleep(2)
        self.frame_a("05-encrypted")   # judged by recv_ba/send_ab: B decrypts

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
        self.find_xvfb()
        time.sleep(6)
        self.xdo("key", "ctrl+a")
        self.type_b(self.cfg["STAND_HOMESERVER"].rstrip("/"))
        self.xdo("key", "Tab")
        self.type_b(self.user(self.ub))
        self.xdo("key", "Tab")
        self.xdo("type", "--delay", "25", "--file", "-", stdin=self.secret(self.ub))
        self.xdo("key", "Return")
        time.sleep(15)
        self.click_b(B_SEARCH)
        self.type_b(self.room)
        time.sleep(2.5)
        self.frame_b("06-b-invite")
        self.click_b(B_ACCEPT)
        time.sleep(6)
        self.click_b(B_ROOM)
        time.sleep(4)
        if not contains(ocr(self.frame_b("06b-b-chat")), "scen-"):
            raise StepFail("side B did not open the room")

    def recv_ba(self):
        # A's client learns that B joined only from B's first message, so B
        # writes first (a Megolm session A makes earlier is not shared with B)
        time.sleep(self.cfg["sync_wait"])
        self.send_b("hello from B")
        self.frame_b("07-b-sent")
        if not self.wait_text(lambda n: self.frame_a(n), "07-a-received",
                              "hello from b"):
            raise StepFail("A did not show B's message")

    def send_ab(self):
        self.click(COMPOSER)
        self.type_a("hello from A")
        self.gi("key", "Enter")
        if not self.wait_text(self.frame_b, "08-b-received", "hello from a"):
            raise StepFail("B did not show A's message")

    def edit(self):
        self.type_a("to edit")
        self.gi("key", "Enter")
        time.sleep(3)
        self.gi("key", "Up")
        time.sleep(1)
        self.type_a(" v1")
        self.gi("key", "Enter")
        time.sleep(4)
        text = ocr(self.frame_a("09-edit-a"))
        if not contains(text, "to edit v1"):
            raise StepFail("the edited text is not shown")
        if not self.wait_text(self.frame_b, "09b-edit-b", "to edit v1"):
            raise StepFail("B did not show the edit")

    def reply(self):
        self.click(PEER_BUBBLE, right=True)   # opens the message toolbar
        time.sleep(1.5)
        self.click(BUBBLE_REPLY)
        time.sleep(1.5)
        self.click(COMPOSER)
        self.type_a("reply from A")
        self.gi("key", "Enter")
        time.sleep(3)
        if not self.wait_text(self.frame_b, "10-reply-b", "reply from a"):
            raise StepFail("B did not show the reply")

    def settings(self):
        self.click(BACK)
        time.sleep(2)
        self.click(MENU)
        time.sleep(1)
        self.click(MENU_SETTINGS)
        time.sleep(3)
        # the run's unique suffix: OCR misreads the underscores of the full name
        if not contains(ocr(self.frame_a("11-settings")), self.ua):
            raise StepFail("the settings page does not show the account")
        self.click(BACK)
        time.sleep(2)

    def restart(self):
        self.gi("close", "barechat")
        time.sleep(4)
        self.start_app()
        text = ocr(self.frame_a("12-restart"))
        if login_form_visible(ocr(os.path.join(self.out,
                                f"12-restart-{self.run}.png"),
                                (0, 40, 1280, 665))):
            raise StepFail("the sign-in form after the restart")
        if not contains(text, self.room):
            raise StepFail("the room is not in the list after the restart")

    def restart_history(self):
        self.click(FIRST_ROOM)
        time.sleep(4)
        text = ocr(self.frame_a("12b-history"))
        for needle in ("hello from b", "hello from a"):
            if not contains(text, needle):
                raise StepFail(f"history after the restart lacks: {needle}")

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
        self.click(COMPOSER)
        self.type_a("after restore from A")
        self.gi("key", "Enter")
        if not self.wait_text(self.frame_b, "15-b-received",
                              "after restore from a",
                              self.cfg["sync_wait"] * 4):
            raise StepFail("B did not show A's message sent after the "
                           "network came back")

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

    def cleanup(self):
        if self.fw_name:   # first: whatever happened, the guest net is restored
            try:
                self.fw_unblock()
            except Exception as exc:
                self.say(f"firewall cleanup: {exc}")
                self.cleanup_left = "firewall"
        if self.pid_b:
            subprocess.run(["kill", str(self.pid_b)], capture_output=True)
        if self.pid_x:   # only the server this run started, found by its pid
            subprocess.run(["kill", str(self.pid_x)], capture_output=True)
        try:
            self.gi("close", "barechat")
        except StepFail:
            pass

    def wrapped(self, idx, name, fn=None):
        """The step plus its frame, its line and its row in the table."""
        fn = fn or getattr(self, name)

        def run():
            self.last_frame = None
            try:
                fn()
                if self.last_frame is None:
                    self.frame_a(f"s{idx:02d}-{name}")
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
        self.say(line)
        print(line, flush=True)

    def write_table(self):
        path = os.path.join(self.out, "steps.tsv")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("step\tresult\tframe\n")
            for row in self.rows:
                fh.write("\t".join(row) + "\n")
        return path

    def steps(self):
        return [(n, self.wrapped(i + 1, n)) for i, n in enumerate(STEPS)]

    def execute(self):
        """Run all steps, always clean up and write the table -> (line, rc)."""
        try:
            ok, done, failed, reason = run_steps(self.steps())
        finally:
            self.cleanup()
            self.write_table()
        if self.cleanup_left:
            line = f"SCENARIO: FAIL cleanup {self.cleanup_left}"
        else:
            line = summary_line(ok, done, failed, reason)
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
