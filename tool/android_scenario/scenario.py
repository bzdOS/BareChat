#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_ANDROID_SCENARIO
# purpose: Drive the logged-in user scenario on a real Android device through
#   the on-screen keyboard and taps (no writes to the app's state), with a
#   second-party peer process on the host, in four blocks: sign-in; messages in
#   both directions in an encrypted room plus a new encrypted room whose creator
#   writes first and two new participants (the phone and a third host-side
#   user) decrypt; app restart keeps the session; a network cut for the app
#   only, with the second party writing meanwhile and both directions working
#   again after restore without restarting the app. Added gates: the chat-list
#   preview of the encrypted room after a restart, three cold starts in a row with no
#   repeated push dialog or permission prompt, and a reaction made by real input
#   that must leave the phone only as an encrypted event, add no empty own bubble,
#   and show on both sides.
# input: env (all required unless marked optional)
#   ANDROID_SERIAL      device serial as adb lists it
#   STAND_HOMESERVER    base URL of the test homeserver
#   STAND_ACCOUNTS_FILE credentials file (mode 600) for scripts/stand_accounts.sh
#   BC_CONSOLE_BIN      console client binary used by peer.py
#   SCENARIO_PHONE, SCENARIO_PEER, SCENARIO_THIRD  the three existing accounts the run signs in
#                       as. The scenario never registers an account; with none of these set (and
#                       no SCENARIO_EXISTING_ACCOUNTS suffix) the run is a refusal.
#   SCENARIO_EXISTING_ACCOUNTS  optional: 1 = derive the three names from SCENARIO_ACCOUNT_SUFFIX
#                       (phone/peer/third + suffix), accounts already in the credentials file.
#                       A missing account is a refusal. The registration step always shows as SKIP.
#   SCENARIO_FRAME_LIST_MENU, SCENARIO_FRAME_LIST_SEARCH  optional: 1 = extra frame of the open
#                       chat-list menu / the open chat-list search field. Default: off.
#   SCENARIO_DEVICE_LOCK  path of the device lock file, no default (unset: refusal before the
#                       run, rc 2). The run holds an exclusive flock on it from start to end and
#                       writes its pid and a description into it.
#   SCENARIO_LOCK_WAIT  optional: seconds to wait for a busy lock, default 0. When the lock stays
#                       busy: `device busy: lock <path> held by pid N (<what>)` and rc 75
#                       (not 1, which is a scenario FAIL).
#   SCENARIO_OUT_DIR    parent directory, no default (unset: refusal before the run); each
#                       run gets its own directory run-<mode>-<UTC stamp>-<pid> in it
#                       (mode release or capture). A run is built in a temporary
#                       sibling and moved into its own directory at the end, also
#                       when the run fails; nothing of an earlier run is read,
#                       overwritten or removed, and a driver that dies leaves no
#                       directory behind. Evidence, steps.tsv (mode, APK sha256)
#                       and the run journal scenario.log (everything the driver
#                       prints) go there.
#   APK_PATH, APK_SHA256  optional: install this APK first (uninstall, install);
#                       without it the already installed app is used
#   SCENARIO_MODE       optional: release or capture; default is read from the
#                       installed app (debuggable means capture)
# output: per step `OK <step>` or `FAIL <step> <reason>`, then one line
#   `SCENARIO: OK steps=N/N mode=.. apk=<sha256>` or `SCENARIO: FAIL ...`; the
#   table steps.tsv (step, result, method, evidence, reason, ms, execs) and the journal
#   scenario.log (the same lines as this output) in the run directory
#   run-<mode>-<stamp>-<pid>.
#   rc 0 only if every step is OK. The release build blocks screen capture, so
#   there the evidence is the uiautomator dump only; the capture build adds a
#   PNG per step and a one-colour PNG fails its step.
# sideEffects: adb input/install on the one named device; per-app network
#   block through `cmd connectivity` (restored in a finally and read back);
#   peer.py children; writes only under SCENARIO_OUT_DIR.
# usage (repeat mode): add `--repeat-block peer_to_phone N`: sign-in, then N peer-to-phone
#   deliveries with send time, event id, server check, dump and filtered app log each
#   usage: ANDROID_SERIAL=.. STAND_HOMESERVER=.. STAND_ACCOUNTS_FILE=..
#   BC_CONSOLE_BIN=.. SCENARIO_OUT_DIR=.. [APK_PATH=.. APK_SHA256=..]
#   python3 tool/android_scenario/scenario.py
# END_ANDROID_SCENARIO

import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import scenario_lib as lib
sys.path.insert(0, os.path.join(HERE, "..", "scenario"))
import run_core  # noqa: E402   StepMeter: per-step wall ms and device calls
import expect_core  # noqa: E402   texts, waits, verdicts of the net/edit/preview steps (message_texts.json)
import redaction_gate as gate  # noqa: E402
import agent_steps  # noqa: E402
import typing_core  # noqa: E402   typed text is checked typeable and read back from the field

PKG = lib.APP_PKG


def need(name):
    v = os.environ.get(name, "")
    if not v:
        print("scenario: env %s is not set" % name, file=sys.stderr)
        sys.exit(2)
    return v


class AdbHung(Exception):
    """A host adb call outlived its timeout; the message names the command and the seconds."""


METER = None   # the running Runner's StepMeter (set by Runner.__init__): adb_run counts every device call into it


def adb_kind(argv):
    """input = adb shell input ..., uia = the UI tree read (uiautomator dump and the cat of its file), other = any other adb."""
    words = list(argv[1:])
    if words[:1] == ["-s"]:
        words = words[2:]
    if words[:2] == ["shell", "input"]:
        return "input"
    if "uiautomator" in words or (words[:1] == ["exec-out"] and "/sdcard/scn.xml" in words) \
            or (words[:1] == ["shell"] and any("uiautomator dump" in w for w in words[1:])):
        return "uia"
    return "other"


def adb_run(argv, timeout, input=None):
    """The one host runner for adb: subprocess.run(argv, capture_output) with a timeout.
    A timeout becomes AdbHung('adb <first words, no serial> hung <N>s'), never a bare TimeoutExpired."""
    words = list(argv[1:])
    if words[:1] == ["-s"]:
        words = words[2:]
    if METER is not None:
        METER.add({adb_kind(argv): 1}, 1)
    try:
        return subprocess.run(list(argv), capture_output=True, timeout=timeout, input=input)
    except subprocess.TimeoutExpired:
        raise AdbHung("adb %s hung %ds" % (" ".join(words[:2]), timeout)) from None


DUMP_FILE = "/sdcard/scn.xml"
# One device shell line per screen read: remove the old file, dump, print the dump's own exit code
# behind a marker, print the file. Was three adb calls (rm, dump, cat); the file is still removed
# before every dump, so a dump that fails leaves nothing to be read as the screen.
DUMP_RC_MARK = "@@DUMP_RC:"
DUMP_SCRIPT = "rm -f %s; uiautomator dump %s; echo %s$?@@; cat %s" % (DUMP_FILE, DUMP_FILE, DUMP_RC_MARK, DUMP_FILE)
_DUMP_SPLIT = re.compile(r"(?s)^(.*?)" + re.escape(DUMP_RC_MARK) + r"(\d+)@@\r?\n(.*)$")
# How old a screen read may be and still stand for "the screen now" (no input since, see recent_nodes).
RECENT_READ_MAX_AGE_S = 1.0
# adb calls that only read the device: they do not drop the last screen read.
_READ_ONLY_SHELL = (("rm", "-f", DUMP_FILE), ("dumpsys",), ("pidof",), ("getprop",), ("date",), ("uiautomator", "dump"))


def adb_reads_only(args):
    """True for an adb call that cannot change what the screen shows (the screen read itself, pid and
    state queries, log reads); everything else, an unknown call included, counts as an action."""
    a = tuple(args)
    if a[:1] == ("shell",) and len(a) == 2 and a[1] == DUMP_SCRIPT:
        return True
    if a[:2] == ("exec-out", "cat") or a[:2] == ("logcat", "-d"):
        return True
    return a[:1] == ("shell",) and any(a[1:1 + len(p)] == p for p in _READ_ONLY_SHELL)


def split_dump_output(out):
    """(dump rc, dump's own text, xml) from the DUMP_SCRIPT output; (None, out, "") when the marker is missing."""
    m = _DUMP_SPLIT.match(out)
    if not m:
        return None, out, ""
    return int(m.group(2)), m.group(1), m.group(3)


class Device:
    def __init__(self, serial, outdir, mode="release"):
        self.serial, self.outdir, self.seq, self.mode = serial, outdir, 0, mode
        self.made, self.flat = [], []
        self.dump_failures = []
        # Budget for consecutive unreadable dumps (None: off). While on, nodes() raises
        # lib.BlindScreenBudget once the failed dumps of this step have used the budget.
        self.blind_budget_s, self.blind_spent, self.clock = None, 0.0, time.monotonic
        # The last good screen read (nodes, xml, clock at its end); dropped by any adb call that can
        # change the screen. See recent_nodes().
        self._read = None

    def adb(self, *args, binary=False):
        self._note_adb(args)
        r = adb_run(["adb", "-s", self.serial] + list(args), 120)
        return r.stdout if binary else r.stdout.decode("utf-8", "replace")

    def _note_adb(self, args):
        if not adb_reads_only(args):
            self._read = None

    def adb_full(self, *args):
        """Like adb(), but returns (returncode, stdout, stderr) as text."""
        self._note_adb(args)
        r = adb_run(["adb", "-s", self.serial] + list(args), 120)
        return r.returncode, r.stdout.decode("utf-8", "replace"), r.stderr.decode("utf-8", "replace")

    def adb_stdin(self, script):
        """Run `script` in an `adb shell` that reads it from STDIN (so the text is no host argv word). Returns the rc."""
        self._read = None
        r = adb_run(["adb", "-s", self.serial, "shell"], 120, input=script.encode("utf-8"))
        return r.returncode

    def adb_state(self):
        """State of this serial in `adb devices` ('device', 'offline', ...), '' when absent."""
        r = adb_run(["adb", "devices"], 60)
        for line in r.stdout.decode("utf-8", "replace").splitlines()[1:]:
            f = line.split()
            if len(f) >= 2 and f[0] == self.serial:
                return f[1]
        return ""

    def ensure_attached(self):
        """For a host:port serial not in state 'device', run one `adb connect`, then re-check.
        Returns '' when attached (or the serial is not host:port), else the reason."""
        if ":" not in self.serial:
            return ""
        try:
            state = self.adb_state()
            if state != "device":
                adb_run(["adb", "connect", self.serial], 60)
                state = self.adb_state()
        except AdbHung as e:
            return str(e)
        if state != "device":
            return "device %s not attached (adb state: %s)" % (self.serial, state or "absent")
        return ""

    def save_accept_logcat(self, since, kind="accept"):
        """Accept-related app log from `since` (device time) to now, user names scrubbed."""
        self.seq += 1
        base = "%02d-%s-logcat.txt" % (self.seq, kind)
        if not lib.stamp_ok(since):  # never call logcat -T with an empty or malformed value
            with open(os.path.join(self.outdir, base), "w", encoding="utf-8") as f:
                f.write("# accept logcat NOT taken: bad device time stamp %r\n" % (since,))
            self.made.append(base)
            return
        try:
            r = adb_run(["adb", "-s", self.serial, "logcat", "-d", "-T", since], 120)
            rc, err, out = r.returncode, r.stderr.decode("utf-8", "replace"), r.stdout.decode("utf-8", "replace")
        except Exception as e:  # a timeout or missing adb must also show in the file
            rc, err, out = "exception", repr(e), ""
        text = lib.accept_log_file(rc, err, out, since)
        with open(os.path.join(self.outdir, base), "w", encoding="utf-8") as f:
            f.write(text)
        self.made.append(base)

    def keyboard_shown(self):
        return "mInputShown=true" in self.adb("shell", "dumpsys", "input_method")

    def nodes(self):
        """A screen read. With a blind budget set, raises BlindScreenBudget instead of dumping
        again once consecutive failed dumps have spent the budget (a step on a screen that cannot
        be read must end, not re-dump it for minutes)."""
        if self.blind_budget_s is not None and self.blind_spent >= self.blind_budget_s:
            raise lib.BlindScreenBudget(self.blind_spent, self.blind_budget_s, self.dump_failures)
        t0 = self.clock()
        self._read = None
        ns = self._take()
        self.blind_spent = 0.0 if ns else self.blind_spent + (self.clock() - t0)
        self._read = (ns, self.last_xml, self.clock()) if ns else None
        return ns

    def recent_nodes(self):
        """The screen as the last good read saw it, or None. Only when no adb call that can change the
        screen came after that read and it ended at most RECENT_READ_MAX_AGE_S ago: a second dump taken
        right behind the first would show the same screen at the price of one more dump. None means
        read again with nodes(). A reuse puts that read's xml back in last_xml."""
        r = self._read
        if r is None or self.clock() - r[2] > RECENT_READ_MAX_AGE_S:
            return None
        self.last_xml, self.dump_failures = r[1], []
        return r[0]

    def nodes_or_recent(self):
        """recent_nodes() when there is one, else a fresh nodes() read."""
        ns = self.recent_nodes()
        return ns if ns is not None else self.nodes()

    def _take(self):
        # A dump that did not run must never look like a taken dump: the old
        # file is removed before every attempt, so an empty read means "no
        # fresh dump" and the step retries instead of reading the previous
        # screen as its evidence (measured: four dumps around a message
        # arrival and an app restart came back byte-identical).
        failures = []
        for _ in range(3):
            # One device shell line: the file is removed first, so a dump that fails leaves no
            # file for the read to find. The dump's own exit code comes back behind a marker.
            _rc, out, err = self.adb_full("shell", DUMP_SCRIPT)
            rc, text, xml = split_dump_output(out)
            text = text + err
            # AOSP prints "UI hierchary dumped to: <path>" (sic); match the part both spellings share.
            ns = lib.parse_dump(xml) if rc == 0 and " dumped to" in text else []
            if ns:
                self.last_xml = xml
                self.dump_failures = []
                return ns
            failures.append("rc=%s %s" % (rc if rc is not None else "no-exit-code-marker (adb rc %s)" % _rc,
                                          text[:200].replace("\n", " ")))
            time.sleep(1)
        self.last_xml = ""
        self.dump_failures = failures
        return []

    def save_xml(self, label, xml):
        """Write an already taken dump as NN-label.xml; no adb call, so no timing change."""
        self.seq += 1
        base = "%02d-%s.xml" % (self.seq, label)
        with open(os.path.join(self.outdir, base), "w", encoding="utf-8") as f:
            f.write(xml)
        self.made.append(base)
        return base

    def save_a11y_events(self, base):
        """After a failed dump: ~3 s of `uiautomator events` (which accessibility events the app keeps
        sending) into NN-label-a11y-events.txt. Evidence only; never raises."""
        try:
            out = self.adb("shell", "timeout", "3", "uiautomator", "events")
            body = "\n".join(str(out).splitlines()[:400]) + "\n"
        except Exception as e:
            body = "events capture failed: %s\n" % (e,)
        name = base + "-a11y-events.txt"
        with open(os.path.join(self.outdir, name), "w", encoding="utf-8") as f:
            f.write("uiautomator events for 3s after a failed dump; each line is one accessibility event the app sent\n")
            f.write(body)
        self.made.append(name)

    def evidence(self, label, reuse_read=False):
        """Save the current dump; in capture mode also the screen picture, which must not be one colour.
        reuse_read: the caller read the screen a moment ago and did nothing since (recent_nodes): that read
        is the evidence, no second dump."""
        self.seq += 1
        base = "%02d-%s" % (self.seq, label)
        budget, self.blind_budget_s = self.blind_budget_s, None  # evidence is taken even when the budget is spent
        try:
            ns = self.recent_nodes() if reuse_read else None
            if ns is None:
                ns = self.nodes()
        finally:
            self.blind_budget_s = budget
        with open(os.path.join(self.outdir, base + ".xml"), "w", encoding="utf-8") as f:
            f.write(self.last_xml)
        self.made.append(base + ".xml")
        if self.last_xml == "" and self.dump_failures:
            with open(os.path.join(self.outdir, base + "-dump-failed.txt"), "w", encoding="utf-8") as f:
                f.write("uiautomator dump failed; the .xml next to this file is empty, not a screen\n")
                f.write("\n".join(self.dump_failures) + "\n")
            self.made.append(base + "-dump-failed.txt")
            self.save_a11y_events(base)
        if self.mode == "capture":
            # A sleeping display gives an all-black picture while the dump still works.
            self.adb("shell", "input", "keyevent", "KEYCODE_WAKEUP")
            png = self.adb("exec-out", "screencap", "-p", binary=True)
            with open(os.path.join(self.outdir, base + ".png"), "wb") as f:
                f.write(png)
            self.made.append(base + ".png")
            if lib.is_flat_png(png):
                self.flat.append(base + ".png")
        return base + ".xml", ns

    def tap_node(self, node):
        x, y = lib.center(node)
        self.adb("shell", "input", "tap", str(x), str(y))

    def long_press(self, node):
        x, y = lib.center(node)
        self.adb("shell", "input", "swipe", str(x), str(y), str(x), str(y), "900")

    def type_text(self, text):
        """`adb shell input text` types ASCII only and passes the text through the device shell: anything it cannot
        type is refused here with the text named (typing_core.TypingFail), never silently dropped."""
        typing_core.check_typeable(text, "the focused field")
        self.adb("shell", "input", "text", text.replace(" ", "%s"))

    def clear_field(self, node):
        """Focus a field with a tap and delete its content with the keyboard."""
        self.tap_node(node)
        time.sleep(0.7)
        n = len(node["text"]) + 5
        self.adb("shell", "input", "keyevent", "KEYCODE_MOVE_END")
        self.adb("shell", "input", "keyevent", *(["KEYCODE_DEL"] * n))

    def wait_for(self, pred, secs=15, step=0.5):
        end = time.time() + secs
        ns = []
        first = True
        while time.time() < end:
            try:
                # The first read may be the one taken right before (recent_nodes): same screen.
                ns = lib.screen_now(self) if first else self.nodes()
                first = False
            except lib.BlindScreenBudget:
                return []  # dump_failures stays set: the caller reads it as a blind screen
            if pred(ns):
                return ns
            time.sleep(step)
        return ns


# The first reaction in a fresh chat appeared after 5 to 7.5 s in measurements on
# two revisions; there is no local echo, the phone waits for the sync.
REACTION_SHOW_LIMIT_MS = 10000
REACTION_REDACT_LIMIT_MS = 10000
# How long past the limit the step keeps looking, only to record a late arrival.
LATE_WINDOW_S = 20
DELETE_SHOW_LIMIT_MS = 10000
# The phone's send can lag its own screen: poll the server view this long, once a second.
WIRE_POLL_BUDGET_S = 15
WIRE_POLL_STEP_S = 1
# reaction_visible_both_sides: fresh dumps for this long. Device.nodes() itself retries a failed
# dump three times (about 10 s with the 1 s pauses and the dump cost under load); the budget
# allows one more full cycle after the first failure. The reaction is already on the phone's
# screen (reaction_input_phone saw it), so this only waits out a dump that could not be taken.
BOTH_SIDES_POLL_BUDGET_S = 20
# Bounded recovery after a failed media step: BACK presses before the room is reopened.
MEDIA_RECOVER_BACKS = 3
ENV_DELETE_LIMIT = "SCENARIO_DELETE_SHOW_LIMIT_MS"
ENV_SHOW_LIMIT = "SCENARIO_REACTION_SHOW_LIMIT_MS"
ENV_REDACT_LIMIT = "SCENARIO_REACTION_REDACT_LIMIT_MS"
# The scenario host also builds the app, and a dump cycle under that load can
# outrun a step budget by itself (04.12: first poll already held the label, the
# poll itself took 19331 ms of the 10000 ms budget at load 5.97). Wait for the
# load to drop before measuring, and take a second sample when the first one
# cannot tell app latency from dump cost.
SETTLE_LOAD = 3.0
SETTLE_CAP_S = 120


class ScenarioKilled(BaseException):
    """SIGTERM (the autobuild's `timeout` on rc=124) arrived while the steps ran."""

    def __init__(self, signame="SIGTERM"):
        super().__init__(signame)
        self.signame = signame


def _raise_killed(signum, _frame):
    raise ScenarioKilled(signal.Signals(signum).name)


def message_plan(self):
    """The message-operation steps of Runner.plan (self: the runner, a plain function so a stub runner works too), in the order of tool/scenario/message_steps.json (the one list the three
    stand harnesses share); this table only says what each canonical step runs, needs and whether it is dirty."""
    table = {
        "message_react": (self.s_reaction_input, ["reopen_encrypted_chat", "encrypted_peer_to_phone"], {}),
        "message_react_wire_encrypted": (self.s_reaction_wire, ["message_react"], {}),
        "message_react_no_empty_own_bubble": (self.s_reaction_no_empty_bubble, ["message_react"], {}),
        "message_react_visible_both_sides": (self.s_reaction_both_sides, ["message_react"], {}),
        "message_react_redact_app_alive": (self.s_reaction_redact_app_alive, ["message_react"],
                                           {"dirty": True}),
        "message_react_redacted_no_trace": (self.s_reaction_redacted_no_trace,
                                            ["message_react_redact_app_alive"], {}),
        "message_react_redacted_no_trace_after_restart": (self.s_reaction_redacted_no_trace_after_restart,
                                                          ["message_react_redacted_no_trace"], {}),
        "message_delete_both_sides": (self.s_delete_message, ["reopen_encrypted_chat"], {}),
    }
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario", "message_steps.json"),
              encoding="utf-8") as f:
        shared = json.load(f)
    pname = {x["name"]: x["platform_names"]["android"] for x in shared["steps"] if "android" in x["platform_names"]}
    out = []
    for canon in shared["platform_order"]["android"]:
        fn, needs, kw = table[canon]
        out.append(dict(name=pname[canon], fn=fn, needs=[pname.get(n, n) for n in needs], **kw))
    return out


class Runner:
    def __init__(self, dev, peer_env):
        self.cur_step = ""
        self.dev, self.peer_env = dev, peer_env
        self.reach = lib.stand_reach
        self.rows, self.notes = [], []
        self.row_ms = []  # parallel to rows: step start to result, ms (steps.tsv ms column)
        self._ensure_meter()
        self.clock = time.monotonic
        self._step_t0 = None
        self.stamp = time.strftime("%H%M%S")
        self.push_dialogs = 0
        self.expect_preview = ""
        self.login_notes = []
        self.peer_text, self.raw_before, self.bubbles_before = "", None, None
        self.reaction_shown = False
        self.latency = []  # (step, delay_ms or None, limit_ms)
        self.peer_calls = []  # (args, rc, stdout, stderr) of the running step, for failure evidence

    def _ensure_meter(self):
        """The StepMeter of this runner (also for a Runner a test built without __init__) and the table's execs list; makes adb_run count into it."""
        global METER
        if getattr(self, "meter", None) is None:
            self.meter = run_core.StepMeter(lambda: self.clock())   # clock looked up late: a test swaps r.clock
            self.row_execs = []  # parallel to rows: the step's device calls "execs input=2 uia=1 calls=40" or "-" (steps.tsv last column)
        METER = self.meter

    def peer(self, *args):
        r = subprocess.run([sys.executable, os.path.join(HERE, "peer.py")] + list(args),
                           env=self.peer_env, capture_output=True, text=True, timeout=400)
        self.peer_calls.append((args, r.returncode, r.stdout, r.stderr))
        self.peer_last = (r.returncode, r.stderr)
        if r.returncode != 0:  # a failed call carries its measured cause, never a bare last line
            return False, lib.peer_cause(r.returncode, r.stdout, r.stderr, lib.peer_env_secrets(self.peer_env))
        return True, (r.stdout.strip().splitlines() or [""])[-1]

    def peer_full(self, *args, timeout=400):
        """Whole stdout of a peer command (evidence only). `timeout` bounds the child process."""
        r = subprocess.run([sys.executable, os.path.join(HERE, "peer.py")] + list(args),
                           env=self.peer_env, capture_output=True, text=True, timeout=timeout)
        self.peer_calls.append((args, r.returncode, r.stdout, r.stderr))
        self.peer_last = (r.returncode, r.stderr)
        return r.returncode == 0, r.stdout

    def peer_prune(self):
        """Delete the account devices earlier runs left behind, before this run makes its own. Never raises."""
        try:
            ok, out = self.peer_full("prune", timeout=600)
            for line in out.splitlines():
                print(line)
            if not ok:
                print("peer prune: helper failed")
        except Exception as e:  # must not change the verdict
            print("peer prune: %s" % type(e).__name__)

    def peer_logout(self):
        """End the peer and third console sessions of this run. Never raises, never touches the rows."""
        try:
            ok, out = self.peer_full("logout")
            for line in out.splitlines():
                print(line)
            if not ok:
                print("peer logout: helper failed")
        except Exception as e:  # must not change the verdict
            print("peer logout: %s" % type(e).__name__)

    def failure_evidence(self, label):
        """Never raises: a broken evidence write must not change or hide the step's verdict."""
        try:
            return self._failure_evidence(label)
        except Exception as e:
            return "; evidence not saved: %s" % type(e).__name__

    def _failure_evidence(self, label):
        """Evidence only, never a verdict: peer's last 200 events (type, sender, event_id), the app's
        logcat (its pid, last 2000 lines) and the phone's UI tree. Names the files in a note suffix."""
        d = self.dev
        names = []

        def put(kind, text):
            d.seq += 1
            fn = "%02d-%s-%s.txt" % (d.seq, label, kind)
            with open(os.path.join(d.outdir, fn), "w", encoding="utf-8") as f:
                f.write(text)
            d.made.append(fn)
            names.append(fn)
        try:
            ok, out = self.peer_full("rawlist", "enc")
            put("peer-raw", out if ok else "# peer rawlist failed\n" + out)
        except Exception as e:
            put("peer-raw", "# peer rawlist not taken: %s\n" % type(e).__name__)
        try:
            pid = lib.parse_pid(d.adb("shell", "pidof", PKG))
            args = ["logcat", "-d"] + (["--pid=" + pid] if pid else [])
            text = d.adb(*args)
            head = "# pid=%s%s\n" % (pid or "-", "" if pid else " (app not running: whole log)")
            put("logcat", head + lib.app_log_evidence(text))
        except Exception as e:
            put("logcat", "# logcat not taken: %s\n" % type(e).__name__)
        try:
            d.nodes()
            put("ui", getattr(d, "last_xml", "") or "# no UI dump\n")
        except Exception as e:
            put("ui", "# ui dump not taken: %s\n" % type(e).__name__)
        return "; evidence: " + ", ".join(names)

    def record(self, name, ok, files, note=""):
        self._step_t0 = None
        self._ensure_meter()
        ms = self.meter.end()   # 0 for a row of a step never begun (skip)
        self.rows.append((name, ok, files, note))
        self.row_ms.append(ms)
        self.row_execs.append(self.meter.line() or "-")
        print(lib.mark(name, ok, note, ms), flush=True)

    def skip(self, name, why):
        self.record(name, False, [], "skipped: " + why)

    def step_failure_evidence(self, name, since):
        """A failed step leaves the phone log of its time window and the peer calls' output in the
        run dir. Never raises, never changes the verdict. Returns the file names made."""
        d, made = self.dev, []
        slug = re.sub(r"[^A-Za-z0-9_.-]+", "-", name).strip("-") or "step"
        try:
            if not any(f.endswith("-logcat.txt") for f in d.made):
                before = len(d.made)
                d.save_accept_logcat(since, slug)
                made += d.made[before:]
        except Exception as e:
            made.append("(logcat not saved: %s)" % type(e).__name__)
        try:
            if self.peer_calls:
                d.seq += 1
                fn = "%02d-%s-peer.txt" % (d.seq, slug)
                text = lib.peer_calls_file(self.peer_calls, lib.peer_env_secrets(self.peer_env))
                with open(os.path.join(d.outdir, fn), "w", encoding="utf-8") as f:
                    f.write(text)
                d.made.append(fn)
                made.append(fn)
        except Exception as e:
            made.append("(peer output not saved: %s)" % type(e).__name__)
        return made

    def step(self, name, fn):
        self.cur_step = name
        self._step_t0 = self.clock()
        self._ensure_meter()
        self.meter.begin()   # the one place a step starts; record() ends it
        self.dev.made, self.dev.flat = [], []
        self.peer_calls = []
        try:
            since = self.dev.adb("shell", "date", "'+%m-%d %H:%M:%S.000'").strip()
        except Exception:
            since = ""
        try:
            ok, _dump, note = fn()
        except Exception as e:  # a crashing step is a failed step, not a crashed run
            ok, note = False, "exception: %s" % str(e)[:80]
        if not self.dev.made:
            self.dev.evidence("final-" + name)
        if ok and self.dev.flat:
            ok, note = False, "screen picture is one colour: " + ",".join(self.dev.flat)
        if not ok:
            self.step_failure_evidence(name, since)
        self.record(name, ok, list(self.dev.made), note)
        return ok

    # --- helpers on a screen -------------------------------------------------
    def flags(self, label):
        """Notification permission state after a step; saved as evidence and returned as text."""
        d = self.dev
        txt = d.adb("shell", "dumpsys", "package", PKG)
        lines = [x for x in txt.splitlines() if "POST_NOTIFICATIONS" in x and "granted=" in x]
        d.seq += 1
        fn = "%02d-notif-flags-%s.txt" % (d.seq, label)
        with open(os.path.join(d.outdir, fn), "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
        d.made.append(fn)
        return lib.notif_flags(txt)

    def composer(self, ns):
        """The chat's input field. A failed uiautomator dump reads as no nodes at all (run
        7e11a785: "list index out of range" in the delete step), so wait up to 20 s of fresh
        dumps for the field and, if it never shows, name the dump error instead of crashing."""
        fields = lib.of_class(ns, "EditText")
        if not fields:
            ns = self.dev.wait_for(lambda n: bool(lib.of_class(n, "EditText")), 20)
            fields = lib.of_class(ns, "EditText")
        if not fields:
            fails = getattr(self.dev, "dump_failures", None)
            raise RuntimeError("composer not found: " + ("uiautomator dump failed (%s)" % fails[-1][:60]
                                                         if fails else "no input field on screen"))
        return fields[-1]

    def send_composer(self):
        """Press the on-screen send button; fall back to the keyboard's enter key."""
        d = self.dev

        def composer_empty(n):
            return bool(lib.of_class(n, "EditText")) and lib.of_class(n, "EditText")[-1]["text"] == ""
        # Was a fixed 1.5 s: the send button shows once the text is in; same bound.
        ns, _ = self.poll_screen(lambda n: lib.find(n, lib.N_SEND, cls="Button") is not None, 1.5)
        btn = lib.find(ns, lib.N_SEND, cls="Button")
        if btn:
            d.tap_node(btn)
            # Was a fixed 2 s: the composer empties once the app took the send; same bound.
            ns, _ = self.poll_screen(composer_empty, 2)
            if composer_empty(ns):
                return
            self.notes.append("send button tap left the text in the composer; sent with enter key")
        d.adb("shell", "input", "keyevent", "KEYCODE_ENTER")
        time.sleep(2)

    def compose(self, text, replace_existing=False):
        d = self.dev
        ns = d.nodes()
        field = self.composer(ns)
        if replace_existing:
            d.clear_field(field)
        else:
            d.tap_node(field)
            time.sleep(0.7)
        try:
            d.type_text(text)
        except AdbHung:
            # adb to the device can stall for minutes; a hung injection may or
            # may not have typed the text, so empty the composer and type again
            time.sleep(5)
            d.clear_field(self.composer(d.nodes()))
            d.type_text(text)
        # the text must be in the composer before it is sent (a send of nothing is not "sent")
        typing_core.verify_landed(d, typing_core.last_edit, text, "the message composer")
        self.send_composer()

    def message_node(self, ns, text):
        cands = [n for n in ns if n["cls"] == "Button" and text in n["desc"] and lib.visible(n)
                 and n["bounds"][3] - n["bounds"][1] > 40]
        if cands:
            return cands[-1]
        # A file bubble carries only "Encrypted, Message options" in its own description; the file
        # name is the text of a child node inside it. Take the bubble that contains such a child.
        inner = [n for n in ns if lib.visible(n) and (text in n["text"] or text in n["desc"])
                 and n["rid"] != "chat.message-bubble"]
        bubbles = [b for b in ns if b["cls"] == "Button" and b["rid"] == "chat.message-bubble"
                   and lib.visible(b) and b["bounds"][3] - b["bounds"][1] > 40
                   and any(b["bounds"][0] <= c["bounds"][0] and b["bounds"][1] <= c["bounds"][1]
                           and c["bounds"][2] <= b["bounds"][2] and c["bounds"][3] <= b["bounds"][3]
                           for c in inner)]
        return bubbles[-1] if bubbles else None

    def hide_keyboard(self):
        """Deliberately does nothing: the escape key on this app also leaves the chat, and
        every action used here works with the keyboard up. Kept so call sites read clearly."""
        time.sleep(0.5)

    def poll_screen(self, pred, secs, interval_s=0.4):
        """Read the screen until `pred` holds, at most `secs` (lib.poll_until). Returns (nodes, held)."""
        return lib.poll_until(self.dev.nodes, pred, lambda: getattr(self, "clock", time.monotonic)(),
                              lambda t: time.sleep(t), secs, interval_s)

    def open_menu_for(self, text):
        d = self.dev
        self.hide_keyboard()
        ns = d.wait_for(lambda n: self.message_node(n, text) is not None, 20)
        node = self.message_node(ns, text)
        if not node:
            return None
        d.long_press(node)
        time.sleep(1.5)
        return d.nodes()

    def menu_item(self, needles=None, max_swipes=6, pick=None, ident=None):
        # ident: the item's Semantics identifier (resource-id); then no text is matched at all.
        d = self.dev
        if ident is not None:
            def pick(ns):
                return lib.node_by_id(ns, ident)
        elif pick is None:
            def pick(ns):
                return lib.find(ns, needles, cls="Button")
        for _ in range(max_swipes + 1):
            ns = lib.screen_now(d)  # open_menu_for has just read this screen; a swipe drops that read
            n = pick(ns)
            if n:
                return n
            d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
            time.sleep(0.8)
        return None

    def open_room(self, room_name):
        """Get to the chat list (back out of whatever is open), then open the room by its title."""
        d = self.dev
        self.nav_reason = lib.ensure_chat_list(d, sleep=time.sleep)
        for _ in range(8):
            ns = d.nodes()
            n = lib.find(ns, room_name, cls="Button")
            if n and lib.is_chat_list(ns):
                d.tap_node(n)
                # Was a fixed 3 s: the room is open once its screen and title show; same bound.
                ns, _ = self.poll_screen(lambda x: lib.is_room_open(x) and lib.find(x, room_name) is not None, 3)
                return ns
            d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
            time.sleep(0.8)
        return d.nodes()

    # --- steps ---------------------------------------------------------------
    def s_login(self):
        d = self.dev
        self.login_device_stamp = d.adb("shell", "date", "'+%m-%d %H:%M:%S.000'").strip()  # window start for sync rounds
        user = lib.full_name(os.environ["SCENARIO_PHONE"])
        pw = lib.password(os.environ["SCENARIO_PHONE"])
        d.adb("shell", "am", "force-stop", PKG)
        # Fresh-state check: the app's data must be proven empty before the login screen is expected.
        if "Success" not in d.adb("shell", "pm", "clear", PKG):
            name, _ = d.evidence("fresh-state-unproven")
            return False, name, "fresh-state check failed: pm clear did not report Success"
        d.adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
        ns = d.wait_for(lib.is_login_screen, 25)
        if not lib.is_login_screen(ns):
            name, _ = d.evidence("login-screen-missing")
            return False, name, "login screen not shown after a proven reset"
        lib.evidence_of_read(d, "login-screen")
        # Each field is looked up again right before use (keyboard down, fresh dump);
        # a missing field fails the step at once, nothing is typed into a guess.
        for key, value in (("server", need("STAND_HOMESERVER")), ("user", user), ("password", pw)):
            fields, why = lib.login_fields(d)
            if fields is None:
                name, _ = d.evidence("login-fields-missing")
                return False, name, why
            if key == "password":
                # an obscured field exposes no text (text="" before and after typing): never read back, only
                # checked typeable (the value is never named); the sign-in below is the proof it landed
                if not value:
                    return False, "-", "the password for the sign-in is empty"
                typing_core.check_secret_typeable(value, "the password field")
                d.clear_field(fields[key])
                d.type_text(value)
                continue
            d.clear_field(fields[key])
            d.type_text(value)
            # read back from a fresh dump (the keyboard moves the layout, so the field is found by its content)
            typing_core.verify_landed(d, typing_core.edit_holding(value), value, "the %s field" % key)
        lib.hide_keyboard(d)
        ns = d.nodes()
        btn = [n for n in ns if n["cls"] == "Button" and n["desc"] in ("Войти", "Sign in", "Log in", "Login")][0]
        d.tap_node(btn)
        # Walk through whatever follows sign-in until the chat list shows.
        end = time.time() + 60
        dumpname = "-"
        while time.time() < end:
            ns = d.nodes()
            if lib.allow_dialog(ns):
                dumpname, _ = d.evidence("push-permission-dialog")
                self.push_dialogs += 1
                # Decline: the cold-start steps then check an already declined permission
                # is not asked for again.
                deny = lib.deny_button(ns)
                if deny:
                    self.login_notes.append("tapped %s" % deny["rid"].split("/")[-1])
                    d.tap_node(deny)
                else:
                    # Never fall back to allowing: the later steps need a declined permission.
                    self.login_notes.append("no deny button on the permission prompt")
                    d.tap_node(lib.find(ns, lib.N_ALLOW, cls="Button"))
            elif lib.push_unavailable_dialog(ns):
                dumpname, _ = d.evidence("push-unavailable-dialog")
                ok = lib.find(ns, lib.N_OK, cls="Button")
                if ok:
                    d.tap_node(ok)
            elif lib.recovery_key_dialog(ns):
                # Server-triggered post-login recovery-key dialog: record the first-start
                # dump like push-unavailable, dismiss with Close, keep waiting for the list.
                dumpname, _ = d.evidence("recovery-key-dialog")
                closed, cwhy = lib.close_recovery_key_dialog(d, ns)
                self.login_notes.append(
                    "recovery-key dialog: " + ("closed" if closed else cwhy))
            elif lib.is_chat_list(ns):
                self.list_reached_at = time.time()
                break
            time.sleep(2)
        name, ns = lib.evidence_of_read(d, "after-login")
        fl = self.flags("after-login")
        note = "; ".join(self.login_notes + ["notification permission " + fl])
        if "no deny button on the permission prompt" in self.login_notes:
            return False, name, note
        if not lib.is_chat_list(ns) and lib.is_login_screen(ns):
            note += ("; sign-in did not complete: the login screen is still shown after the password was typed "
                     "(the password field is obscured and not read back; the value is not printed)")
        return lib.is_chat_list(ns), name, note

    def s_frame_list_menu(self):
        d = self.dev
        node = lib.find(d.nodes(), lib.N_LIST_MENU)
        if not node:
            name, _ = d.evidence("list-menu-missing")
            return False, name, "no filter/more menu control in the dump"
        d.tap_node(node)
        time.sleep(1.5)
        name, _ = d.evidence("list-menu-open")
        d.adb("shell", "input", "keyevent", "KEYCODE_BACK")
        return True, name, ""

    def s_frame_list_search(self):
        d = self.dev
        node = lib.find(d.nodes(), lib.N_SEARCH)
        if not node:
            name, _ = d.evidence("list-search-missing")
            return False, name, "no search control in the dump"
        d.tap_node(node)
        time.sleep(1.5)
        name, _ = d.evidence("list-search-open")
        d.adb("shell", "input", "keyevent", "KEYCODE_BACK")
        return True, name, ""

    # Accepts the invite of THIS run's encrypted room (name from rooms.json, resolved when the step
    # runs): the account may hold many invites of older runs, the first one in the list is not ours.
    def s_accept_enc_invite(self):
        return self.s_accept_invite(room=self.rooms["names"]["enc"])

    def s_accept_invite(self, want=1, label="invites-accepted", room=None):
        d = self.dev
        want_room = room
        step_start = time.time()
        # Seconds the list has been up without a sync: from the login step when it ran.
        waited_from = getattr(self, "list_reached_at", None) or step_start
        window_start = d.adb("shell", "date", "'+%m-%d %H:%M:%S.000'").strip()
        def filter_row_shown(nodes):
            return (lib.find(nodes, lib.N_INVITES_CHIP, cls="Button")
                    or lib.find(nodes, lib.N_MORE_FILTERS))
        # Was a fixed 4 s: the filter row shows once the list is up; same bound.
        ns, _ = self.poll_screen(lambda n: bool(filter_row_shown(n)), 4)
        shown = filter_row_shown(ns)
        for _ in range(6):  # the filter row scrolls away with a long list; bring it back
            if shown:
                break
            d.adb("shell", "input", "swipe", "200", "300", "200", "800", "300")
            time.sleep(1.2)
            ns = d.nodes()
            shown = filter_row_shown(ns)
        how = lib.open_invites_filter(d, time.sleep) if shown else None
        if not how:
            name, _ = d.evidence("invites-no-chip")
            reason = lib.no_invites_filter_reason(d.nodes(), time.time() - waited_from)
            return False, name, reason + self.accept_fail_evidence(self.evidence_window(window_start))
        time.sleep(2)
        accepted = 0
        stuck = False
        accepted_rooms = []
        seen_invites = set()
        # Walk record: invite names per dump, in order. The list is only ever dragged slowly (a fast
        # swipe is a fling that skips rows); a dump sharing no row with the previous one is a gap.
        walk_screens, gaps, prev_names, at_end = [], 0, None, False
        for _ in range(40):
            ns = d.nodes()
            acc_btn, names = lib.accept_button_for(ns, want_room)
            seen_invites.update(names)
            walk_screens.append([n for n in names if n])
            cur = [n for n in names if n]
            if not acc_btn and prev_names and cur and not set(prev_names) & set(cur):
                gaps += 1
                d.adb("shell", "input", "swipe", "200", "300", "200", "450", "1500")  # back up by half
                time.sleep(2.5)
                ns = d.nodes()
                acc_btn, names = lib.accept_button_for(ns, want_room)
                seen_invites.update(names)
                walk_screens.append([n for n in names if n])
                cur = [n for n in names if n]
            if acc_btn:
                room = lib.invite_row_name(ns, acc_btn)
                stamp = d.adb("shell", "date", "'+%m-%d %H:%M:%S.000'").strip()
                d.tap_node(acc_btn)
                time.sleep(1.5)
                d.evidence("accept-after-tap")  # a failure snackbar shows for a few seconds
                time.sleep(1.5)
                # A tap is not an accept: the invite row must be gone within 19 s. No second tap:
                # a re-tap that "works" would hide an app that ignored the first one.
                gone = False
                for _ in range(8):
                    ns = d.nodes()
                    if not lib.room_still_invite(ns, room):
                        gone = True
                        break
                    time.sleep(2)
                d.save_accept_logcat(stamp)
                if not gone:
                    stuck = True
                    break
                accepted += 1
                accepted_rooms.append(room)
                if accepted == want:
                    break
                prev_names = None  # the list changed under us
                continue
            if prev_names is not None and cur == prev_names:
                at_end = True  # two dumps with the same rows: the end of the list
                break
            prev_names = cur
            d.adb("shell", "input", "swipe", "200", "600", "200", "300", "1500")
            time.sleep(2.5)
        name, ns = d.evidence(label)
        if want_room:
            # Only the named room's invite counts; a leftover invite of another room must not
            # fail (or pass) this step.
            verdict = accepted == want and not lib.room_still_invite(ns, want_room)
        else:
            verdict = lib.accept_ok(ns, accepted, want)  # frame still showing an invite is FAIL
        # Turn the filter off again (Clear button on older builds, the All chip on newer ones).
        clear_fail = lib.clear_invites_filter(d)
        if clear_fail:
            verdict = False
        why = "accepted %d invite(s)" % accepted
        if accepted_rooms:
            why += " (room: %s)" % ", ".join(repr(r) for r in accepted_rooms)
        if want_room and not accepted:
            others = sorted(r for r in seen_invites if r)
            why += "; no Accept button for room %r; invites seen: %s" % (
                want_room, ", ".join(repr(r) for r in others) or "none")
            why += "; walk: %d screens, gaps: %d" % (len(walk_screens), gaps)
            lines = ["screen %d: %s" % (i + 1, ", ".join(repr(n) for n in sc) or "(no invite rows)")
                     for i, sc in enumerate(walk_screens)]
            if not at_end:
                lines.append("(walk ended without reaching the list end)")
            try:
                d.seq += 1
                fname = "%02d-invite-walk.txt" % d.seq
                with open(os.path.join(d.outdir, fname), "w", encoding="utf-8") as f:
                    f.write("\n".join(lines) + "\n")
                d.made.append(fname)
                why += " (per-screen names in %s)" % fname
            except Exception:
                why += " [" + " | ".join(lines)[:600] + "]"
        if stuck:
            why += "; invite still shown 19 s after the Accept tap (tap sent once, not repeated)"
        if clear_fail:
            why += "; " + clear_fail
        if not verdict:
            why += self.accept_fail_evidence(self.evidence_window(window_start))
        return verdict, name, why

    def peer_membership(self):
        """(room name, membership the peer sees for the phone user) per known room; read-only."""
        names = (getattr(self, "rooms", None) or {}).get("names") or {}
        out = []
        for key, name in names.items():
            try:
                ok, line = self.peer("member", key)
            except Exception:
                ok, line = False, ""
            out.append((name, line if ok and line else None))
        return out

    def evidence_window(self, window_start):
        """Login step's device time when it is a valid stamp (the first sync round is then inside), else the step's own."""
        login = getattr(self, "login_device_stamp", None)
        return login if lib.stamp_ok(login) else window_start

    def accept_fail_evidence(self, window_start):
        """Evidence only: app logcat of the whole window and the peer side's view; names the files."""
        d = self.dev
        d.save_accept_logcat(window_start, "accept-fail")
        log_file = d.made[-1]
        peer_file = "%02d-accept-fail-peer.txt" % d.seq
        with open(os.path.join(d.outdir, peer_file), "w", encoding="utf-8") as f:
            f.write(lib.accept_fail_peer_text(self.peer_membership()))
        d.made.append(peer_file)
        try:
            with open(os.path.join(d.outdir, log_file), encoding="utf-8") as f:
                rounds = lib.sync_rounds_summary(f.read())
        except OSError:
            rounds = " sync_rounds=0 (logcat file unreadable)"
        return "; evidence: %s, %s;%s" % (log_file, peer_file, rounds)

    def s_open_enc(self, key="enc"):
        # The first tap on a row sometimes only settles the list; try again before failing.
        for _ in range(3):
            ns = self.open_room(self.rooms["names"][key])
            if lib.is_room_open(ns):
                break
            time.sleep(2)
        name, ns = self.dev.evidence("open-%s-chat" % key)
        ok = lib.is_room_open(ns) and lib.find(ns, self.rooms["names"][key]) is not None
        if ok:
            return True, name, ""
        nav = getattr(self, "nav_reason", "")
        if lib.find(ns, self.rooms["names"][key], cls="Button") is None:
            return False, name, "room row %r not found; %s" % (self.rooms["names"][key], nav or "chat list was confirmed")
        return False, name, "room did not open"

    def s_phone_to_peer(self):
        text = "secret %s" % self.stamp
        self.compose(text)
        self.hide_keyboard()
        # The sent bubble is drawn after the send round-trip; one dump taken
        # at once can precede it. Wait for it (bounded), still requiring the
        # encrypted marker, so a bubble without the marker still fails.
        self.dev.wait_for(lambda n: lib.encrypted_message_visible(n, text), 20)
        name, ns = self.dev.evidence("sent-enc")
        shown = lib.encrypted_message_visible(ns, text)
        self.expect_preview = text  # the last message the room has until the peer answers
        ok, line = self.peer("wait", "enc", os.environ["SCENARIO_PHONE"], text, "90")
        return shown and ok, name, line

    def s_peer_to_phone(self, key="enc", text=None, label="peer-to-phone", secs=45):
        d = self.dev
        text = text or "peer-enc %s" % self.stamp
        self.peer_text = text
        ok, line = self.peer("reply", key, text)
        d.wait_for(lambda n: lib.message_visible(n, text), secs)
        name, ns = d.evidence(label)
        if ok and key == "enc":
            # The server accepted the event, so it is the room's last message whatever the phone shows.
            self.expect_preview = text
        blind = lambda n: n == [] and bool(getattr(d, "dump_failures", None))
        if blind(ns):
            # A failed uiautomator dump is no answer from the app: read again a bounded number of times.
            for i in range(3):
                time.sleep(3)
                name, ns = d.evidence(label + "-retry")
                if not blind(ns):
                    break
        if blind(ns):
            last = str((getattr(d, "dump_failures", None) or ["?"])[-1])[:120]
            return False, name, "phone screen unreadable: uiautomator dump failed (%s); %s" % (last, line)
        got = lib.encrypted_message_visible(ns, text)
        return ok and got, name, line

    def s_new_room_setup(self):
        ok, line = self.peer("newroom")
        if not ok:
            return False, "-", line
        self.rooms = json.load(open(os.path.join(self.peer_env["SCENARIO_DIR"], "rooms.json")))
        self.hide_keyboard()
        why = lib.ensure_chat_list(self.dev, sleep=time.sleep, allow_filter=True)
        if why:
            name, _ = self.dev.evidence("new-room-no-chat-list")
            return False, name, why
        return self.s_accept_invite(1, "new-room-invite-accepted", room=self.rooms["names"]["new"])

    def s_new_room_phone(self):
        d = self.dev
        self.s_open_enc("new")
        text = "first %s" % self.stamp
        ok, line = self.peer("reply", "new", text)
        d.wait_for(lambda n: lib.message_visible(n, text), 45)
        name, ns = d.evidence("new-room-first-message")
        return ok and lib.encrypted_message_visible(ns, text), name, line

    def s_new_room_third(self):
        ok, line = self.peer("wait3", "new", os.environ["SCENARIO_PEER"], "first %s" % self.stamp, "90")
        name, _ = self.dev.evidence("new-room-third")
        return ok, name, line

    def s_relaunch(self):
        d = self.dev
        d.adb("shell", "am", "force-stop", PKG)
        time.sleep(1)
        d.adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
        end = time.time() + 40
        ns = []
        while time.time() < end:
            ns = d.nodes()
            if lib.permission_prompt(ns):
                d.evidence("relaunch-permission-prompt")
                deny = lib.deny_button(ns)
                if deny:
                    d.tap_node(deny)
                time.sleep(2)
                continue
            if lib.is_chat_list(ns) or lib.is_login_screen(ns):
                break
            time.sleep(2)
        name, ns = d.evidence("after-relaunch")
        return lib.is_chat_list(ns) and not lib.is_login_screen(ns), name, ""


    def s_home(self, failed=None, sleep=time.sleep):
        """Known start state for the next step: relaunch, then no chat-list filter left on.
        Never counts as a step row. Returns s_relaunch's (ok, name, note) shape."""
        ok, name, note = self.s_relaunch()
        cleared = ""
        d = self.dev
        if lib.is_chat_list(d.nodes()):
            fail = lib.clear_invites_filter(d, sleep)
            cleared = "invites filter cleared" if not fail else "invites filter NOT cleared: " + fail
        note = "; ".join(x for x in (note, cleared) if x) or "relaunched, chat list without filter"
        print("reset after %s: %s" % (failed or "step", note))
        return ok, name, note

    def s_preview_after_restart(self):
        d = self.dev
        text = self.expect_preview
        ok, why, name = False, "", "-"
        # after the sync lands, the fresh room sits under the invite rows of the reused accounts:
        # scroll the whole list, not just the first screenful
        top = None  # the first room row's desc: the same twice in a row means the list ended
        for _ in range(30):
            ns = d.nodes()
            if lib.is_chat_list(ns):
                ok, why = lib.room_preview(ns, self.rooms["names"]["enc"], text)
                if ok:
                    break
                if "not in the list" in why or "clipped" in why:
                    first = next((n["desc"] for n in ns if n["cls"] == "Button"
                                  and n["rid"].endswith("room-row") and lib.visible(n)), None)
                    if first is not None and first == top:
                        break  # the list cannot scroll further; the row is genuinely absent
                    top = first
                    d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")
            time.sleep(3)
        name, _ = d.evidence("preview-after-restart")
        return ok, name, why

    def s_cold_start(self, n):
        d = self.dev
        d.adb("shell", "am", "force-stop", PKG)
        time.sleep(1)
        d.adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
        end = time.time() + 45
        reached, push, perm, settle = False, False, False, None
        blind_polls = 0  # a poll where no dump was taken: the screen was never read
        read_polls = 0  # a poll where the screen was read and showed no chat list
        pressed = []
        while time.time() < end or (settle and time.time() < settle):
            ns = d.nodes()
            if ns:
                read_polls += 1
            elif d.dump_failures:
                blind_polls += 1
            if lib.push_unavailable_dialog(ns):
                push = True
                d.evidence("cold-%d-push-unavailable-dialog" % n)
                ok_btn = lib.find(ns, lib.N_OK, cls="Button")
                if ok_btn:
                    d.tap_node(ok_btn)
            if lib.permission_prompt(ns):
                perm = True
                d.evidence("cold-%d-permission-prompt" % n)
                deny = lib.deny_button(ns)
                if deny:
                    pressed.append(deny["rid"].split("/")[-1])
                    d.tap_node(deny)
                else:
                    pressed.append("NO-DENY-BUTTON")
            if lib.is_chat_list(ns) and not reached:
                reached = True
                settle = time.time() + 10  # a late dialog still counts
            time.sleep(2)
        name, _ = d.evidence("cold-start-%d" % n)
        fl = self.flags("cold-%d" % n)
        ok, why = lib.cold_start_verdict(reached, push, perm, n == 1,
                                         blind_polls=blind_polls, read_polls=read_polls)
        if "NO-DENY-BUTTON" in pressed:
            ok, why = False, (why + "; " if why else "") + "prompt had no deny button"
        extra = "prompt=%s pressed=%s; notification permission %s" % (
            "yes" if perm else "no", ",".join(sorted(set(pressed))) or "-", fl)
        return ok, name, (why + "; " if why else "") + extra

    def s_reaction_input(self):
        d = self.dev
        ok, line = self.peer("raw", "enc", os.environ["SCENARIO_PHONE"])
        self.raw_before = lib.parse_raw_line(line) if ok else None
        self.bubbles_before = lib.empty_own_bubbles(d.nodes())
        self.own_bubbles_before = gate.own_bubble_count(lib.screen_now(d))  # same screen as the read above
        ns = self.open_menu_for(self.peer_text)
        if ns is None:
            name, _ = d.evidence("reaction-no-message")
            return False, name, "message to react to not found"
        thumb = [n for n in ns if n["cls"] == "Button" and lib.THUMBS_UP in n["desc"]]
        if not thumb:
            name, _ = d.evidence("reaction-no-menu")
            return False, name, "no quick reaction in menu"
        d.tap_node(thumb[0])
        limit = lib.latency_limit_ms(os.environ, ENV_SHOW_LIMIT, REACTION_SHOW_LIMIT_MS)
        start = time.monotonic()
        info = {}
        delay, _ = lib.measure_latency(
            d.nodes, lambda ns: lib.reaction_visible(ns, lib.THUMBS_UP),
            time.monotonic, time.sleep, start, limit / 1000.0, LATE_WINDOW_S,
            blind=self.dump_blind, error=self.dump_error, info=info)
        name, _ = lib.evidence_of_read(d, "reaction")
        ok, note = lib.latency_verdict(delay, limit, "reaction on the phone")
        if lib.blind_note(info, limit, "reaction on the phone", lib.host_load()):
            # Unreadable screen in the deciding window: FAIL with the honest text, no retry here.
            ok, note = False, lib.blind_note(info, limit, "reaction on the phone", lib.host_load())
        self.latency.append(("reaction_input_phone", delay, limit))
        self.reaction_shown = ok
        return ok, name, note

    def dump_blind(self, ns):
        """A poll answer that is no screen: empty list while the device reports dump failures."""
        return ns == [] and bool(getattr(self.dev, "dump_failures", None))

    def dump_error(self):
        fails = getattr(self.dev, "dump_failures", None)
        return fails[-1][:120] if fails else ""

    def s_reaction_wire(self):
        ok, name, note = self._reaction_wire()
        if not ok:
            note += self.failure_evidence("reaction-wire-fail")
        return ok, name, note

    def _reaction_wire(self):
        # The phone's send can lag the visible reaction: poll the server view instead of one read.
        start = time.monotonic()
        attempts, after, line = 0, None, ""
        while True:
            attempts += 1
            ok, line = self.peer("raw", "enc", os.environ["SCENARIO_PHONE"])
            after = lib.parse_raw_line(line) if ok else None
            if after and self.raw_before and (
                    after["plain_reactions"] > self.raw_before["plain_reactions"]
                    or after["encrypted_from_sender"] > self.raw_before["encrypted_from_sender"]):
                break
            if time.monotonic() - start >= WIRE_POLL_BUDGET_S or not self.raw_before:
                break
            time.sleep(WIRE_POLL_STEP_S)
        elapsed_ms = int((time.monotonic() - start) * 1000)
        name, _ = self.dev.evidence("reaction-wire")
        if not after or not self.raw_before:
            return False, name, "raw /messages not read: %s" % line
        plain = after["plain_reactions"] - self.raw_before["plain_reactions"]
        enc = after["encrypted_from_sender"] - self.raw_before["encrypted_from_sender"]
        grew = enc >= 1
        self.latency.append(("reaction_wire_encrypted_only", elapsed_ms if grew else None,
                             WIRE_POLL_BUDGET_S * 1000))
        if plain > 0:
            return False, name, "reaction left the phone as cleartext m.reaction (%d new)" % plain
        if not grew:
            return False, name, ("no new m.room.encrypted event from the phone after the reaction; "
                                 "encrypted_from_sender before=%d after=%d, %d polls over %d ms"
                                 % (self.raw_before["encrypted_from_sender"],
                                    after["encrypted_from_sender"], attempts, elapsed_ms))
        return True, name, "plain_reactions=0 new_encrypted=%d after %d polls, %d ms" % (
            enc, attempts, elapsed_ms)

    def s_reaction_no_empty_bubble(self):
        ns = self.dev.nodes()
        name, _ = self.dev.evidence("reaction-bubbles")
        n = lib.empty_own_bubbles(ns)
        return n == 0, name, "own bubbles without text: before=%s after=%d" % (self.bubbles_before, n)

    def s_reaction_both_sides(self):
        ok, line = self.peer("react", "enc", os.environ["SCENARIO_PHONE"], "60")
        # One snapshot is not enough: uiautomator can fail to take a dump while
        # the app keeps sending accessibility events ("could not get idle
        # state"; run 20261204T124250Z: three failed attempts, empty file, host
        # load 15), and the empty dump read as "reaction not shown". Poll fresh
        # dumps for BOTH_SIDES_POLL_BUDGET_S; a failed dump is no verdict.
        taken = []   # whether any poll dump came back non-empty

        def fetch():
            n = self.dev.nodes()
            taken.append(bool(n))
            return n

        start = time.monotonic()
        found, _lo, hi, _ns = lib.poll_dumps(
            fetch, lambda n: lib.reaction_visible(n, lib.THUMBS_UP),
            time.monotonic, time.sleep, start, BOTH_SIDES_POLL_BUDGET_S)
        name, ns_ev = lib.evidence_of_read(self.dev, "reaction-both-sides")
        shown = found or lib.reaction_visible(ns_ev, lib.THUMBS_UP)
        if found:
            note = "; reaction seen on the phone after %d ms" % int(round(hi * 1000))
        elif shown:
            note = "; reaction shown on the evidence dump"
        elif not any(taken) and not ns_ev:
            note = ("; no ui dump could be taken within %d s (uiautomator dump failed), "
                    "the reaction on the phone is not judged" % BOTH_SIDES_POLL_BUDGET_S)
        else:
            note = "; reaction not shown on the phone within %d s" % BOTH_SIDES_POLL_BUDGET_S
        return ok and shown, name, line + note

    def s_reaction_redact_app_alive(self):
        d = self.dev
        chip = lib.own_reaction_chip(d.nodes(), lib.THUMBS_UP)
        if chip is None:
            name, _ = d.evidence("redact-no-reaction")
            return False, name, lib.setup_failure("own reaction chip not found on the screen")
        d.adb("logcat", "-c")
        pid_before = d.adb("shell", "pidof", PKG)
        limit = lib.latency_limit_ms(os.environ, ENV_REDACT_LIMIT, REACTION_REDACT_LIMIT_MS)
        d.tap_node(chip)  # tapping the own reaction takes it back
        start = time.monotonic()
        info = {}
        delay, _ = lib.measure_latency(
            d.nodes, lambda ns: lib.own_reaction_chip(ns, lib.THUMBS_UP) is None,
            time.monotonic, time.sleep, start, limit / 1000.0, LATE_WINDOW_S,
            blind=self.dump_blind, error=self.dump_error, info=info)
        lat_ok, lat_note = lib.latency_verdict(delay, limit, "own reaction", "gone")
        if lib.blind_note(info, limit, "own reaction", lib.host_load()):
            lat_ok, lat_note = False, lib.blind_note(info, limit, "own reaction", lib.host_load())
        self.latency.append(("reaction_redact_app_alive", delay, limit))
        pid_after = d.adb("shell", "pidof", PKG)
        log = d.adb("logcat", "-d")
        name, ns2 = d.evidence("reaction-redacted")
        ok, why = lib.redact_alive_verdict(pid_before, pid_after, log, ns2,
                                           lib.own_reaction_chip(ns2, lib.THUMBS_UP) is not None)
        if lib.needs_recovery(pid_before, pid_after, log):
            # Keep the later steps meaningful: restart the app and return to the chat.
            # The verdict stays FAIL whatever the recovery gives.
            rec_ok, _, _ = self.s_relaunch()
            if rec_ok:
                rec_ok, _, _ = self.s_open_enc("enc")
            why += "; app restarted, chat %s" % ("reopened" if rec_ok else "NOT reopened")
        if not lat_ok:
            ok, why = False, lat_note + "; " + why
        elif ok:
            why += "; " + lat_note
        return ok, name, why

    def s_delete_message(self):
        ok, name, note = self._delete_message()
        if not ok:
            note += self._delete_snap_evidence()
            note += self.failure_evidence("delete-fail")
        return ok, name, note

    def _delete_snap_evidence(self):
        """Failed delete only: the menu-time screen (send status of the bubble) and the first poll
        after the confirm tap, both taken from dumps the step made anyway. Never raises."""
        names = []
        try:
            for key, label in (("menu", "delete-menu"), ("first_poll", "delete-first-poll")):
                xml = getattr(self, "delete_snaps", {}).get(key)
                if xml:
                    names.append(self.dev.save_xml(label, xml))
        except Exception as e:
            return "; delete snapshots not saved: %s" % type(e).__name__
        return "; delete snapshots: %s" % ", ".join(names) if names else ""

    def _delete_measure(self, text):
        """One delete-and-measure sample on a fresh message: compose, delete, measure
        how long the phone needs to show the label, check the peer's server view.
        Returns a dict with the verdict legs; `inconclusive` marks a sample whose
        first poll already held the label and itself outran the limit (dump cost,
        not app latency); `failed` carries a setup-failure note when deletion
        could not even be attempted."""
        d = self.dev
        self.delete_snaps = {}
        self.compose(text)
        self.hide_keyboard()
        d.wait_for(lambda n: lib.message_visible(n, text), 30)
        ok_b, line_b = self.peer("redacted", "enc", os.environ["SCENARIO_PHONE"])
        before = lib.parse_redacted_line(line_b) if ok_b else None
        ns = self.open_menu_for(text)
        self.delete_snaps["menu"] = getattr(d, "last_xml", "")
        markers = lib.arb_strings(lib.DELETED_OWN_KEYS)
        deleted_before = lib.deleted_bubble_count(ns, markers) if ns is not None else 0
        if ns is None:
            name, _ = d.evidence("delete-no-message")
            fails = getattr(d, "dump_failures", None)
            why = ("message to delete not found: uiautomator dump failed (%s)" % fails[-1][:120]
                   if fails else "message to delete not found")
            return {"name": name, "failed": lib.setup_failure(why)}
        action = self.menu_item(ident=lib.DELETE_MENU_ID)
        if action is None:
            name, _ = d.evidence("delete-no-menu")
            return {"name": name, "failed": "no delete action in the message menu"}
        d.tap_node(action)
        time.sleep(1.5)
        confirm = self.menu_item(ident=lib.DELETE_CONFIRM_ID)
        if confirm is None:
            # No confirm tap means no deletion; going on would only end as a misleading
            # "peer does not see the message as redacted". Keep the dialog dump and stop here.
            name, _ = d.evidence("delete-confirm-missing")
            return {"name": name, "failed": "delete confirm button not found in dialog; evidence: %s" % name}
        d.tap_node(confirm)
        limit = lib.latency_limit_ms(os.environ, ENV_DELETE_LIMIT, DELETE_SHOW_LIMIT_MS)
        start = time.monotonic()
        polls = [0]

        def fetch():
            got = d.nodes()
            polls[0] += 1
            self.delete_snaps.setdefault("first_poll", getattr(d, "last_xml", ""))
            return got
        info = {}
        delay, _ = lib.measure_latency(
            fetch, lambda ns: lib.own_deleted_state(ns, text, markers, deleted_before)[0],
            time.monotonic, time.sleep, start, limit / 1000.0, LATE_WINDOW_S,
            blind=self.dump_blind, error=self.dump_error, info=info)
        name, ns2 = lib.evidence_of_read(d, "delete-message")
        screen_ok, screen_why = lib.own_deleted_state(ns2, text, markers, deleted_before)
        # The peer's server view can lag the phone's own label: poll it like the wire check.
        peer_start = time.monotonic()
        while True:
            ok_a, line_a = self.peer("redacted", "enc", os.environ["SCENARIO_PHONE"])
            after = lib.parse_redacted_line(line_a) if ok_a else None
            peer_ok = lib.peer_saw_redaction(before, after)
            if peer_ok or before is None or time.monotonic() - peer_start >= WIRE_POLL_BUDGET_S:
                break
            time.sleep(WIRE_POLL_STEP_S)
        return {"name": name, "delay": delay, "limit": limit, "screen_ok": screen_ok,
                "screen_why": screen_why, "peer_ok": peer_ok,
                "blind_info": info,
                "inconclusive": bool(lib.blind_note(info, limit, "x"))
                or lib.latency_inconclusive(polls[0] == 1, delay, limit)}

    def settle(self):
        """Wait for the host load to drop under SETTLE_LOAD, at most SETTLE_CAP_S;
        returns seconds waited. The unit harness stubs this out like compose/peer."""
        return lib.wait_host_load(SETTLE_LOAD, SETTLE_CAP_S)

    def _delete_message(self):
        self.settle()
        r = self._delete_measure("delete-me %s" % self.stamp)
        if r.get("inconclusive"):
            self.settle()
            r2 = self._delete_measure("delete-me2 %s" % self.stamp)
            if not r2.get("inconclusive"):
                r = r2
        if "failed" in r:
            return False, r["name"], r["failed"]
        self.latency.append(("delete_message", r["delay"], r["limit"]))
        ok, note = lib.delete_verdict(r["screen_ok"], r["screen_why"], r["peer_ok"], r["delay"], r["limit"],
                                      first_pass=r["inconclusive"], load=lib.host_load(),
                                      blind_info=r.get("blind_info"))
        return ok, r["name"], note

    def _no_trace(self, label):
        ok_p, line = self.peer("react", "enc", os.environ["SCENARIO_PHONE"], "1")
        peer_n = gate.peer_reaction_count(line) if ok_p or "decrypted_reactions" in line else None
        name, ns = self.dev.evidence(label)
        ok, why = gate.verdict(ns, getattr(self, "own_bubbles_before", None), peer_n)
        return ok, name, "; ".join(why) if why else "own bubbles=%d peer_reactions=%s" % (gate.own_bubble_count(ns), peer_n)

    def s_reaction_redacted_no_trace(self):
        return self._no_trace("redacted-no-trace")

    def s_reaction_redacted_no_trace_after_restart(self):
        ok, _, note = self.s_relaunch()
        if ok:
            ok, _, note = self.s_open_enc("enc")
        if not ok:
            name, _ = self.dev.evidence("redacted-restart-no-chat")
            return False, name, lib.setup_failure("app restart did not return to the chat")
        return self._no_trace("redacted-no-trace-after-restart")

    # --- network cut for the app only (restored by net_restore in a finally) ---
    def net_state(self):
        d = self.dev
        return (lib.chain3_enabled(d.adb("shell", "cmd", "connectivity", "get-chain3-enabled")),
                lib.pkg_networking_allowed(d.adb("shell", "cmd", "connectivity", "get-package-networking-enabled", PKG)))

    def logcat_on_fail(self, step, fn):
        """Wrap a step: remember the device time at its start; when it fails (or raises), save the
        app log from that time with kind net-<step> and name the file in the note. Nothing on OK."""
        kind = "net-" + (step[4:] if step.startswith("net_") else step)

        def run():
            d = self.dev
            stamp = d.adb("shell", "date", "'+%m-%d %H:%M:%S.000'").strip()
            try:
                ok, name, note = fn()
            except Exception:
                d.save_accept_logcat(stamp, kind)
                raise
            if not ok:
                d.save_accept_logcat(stamp, kind)
                note = "%s; evidence: %s" % (note, d.made[-1])
            return ok, name, note
        return run

    def room_guard(self, ns, key="enc"):
        """'' when the dump shows the room `key` open (back button, composer, its title); else what was
        searched and what the dump had. The net steps act only inside that room."""
        title = self.rooms["names"][key]
        if lib.is_room_open(ns) and lib.find(ns, title) is not None:
            return ""
        shown = sorted({n["desc"][:40] for n in ns if n["desc"]})[:8]
        return "room %r not open (back button + composer + title searched); screen had: %s" % (title, shown)

    def s_net_cut(self):
        d = self.dev
        # Earlier steps (media) may leave the app on another screen (the share picker); open the
        # room first and cut nothing when that fails.
        ok, name, note = self.s_open_enc("enc")
        if not ok:
            return False, name, "setup: " + note
        d.adb("shell", "cmd", "connectivity", "set-chain3-enabled", "true")
        d.adb("shell", "cmd", "connectivity", "set-package-networking-enabled", "false", PKG)
        chain, allowed = self.net_state()
        name, _ = d.evidence("net-cut")
        return chain is True and allowed is False, name, "chain3=%s package_allowed=%s" % (chain, allowed)

    def s_net_offline_peer_message(self):
        d = self.dev
        text = expect_core.text("net_peer_text", "android", stamp=self.stamp)
        ok, line = self.peer("reply", "enc", text)
        time.sleep(expect_core.wait("net_offline_settle", "android"))
        name, ns = d.evidence("net-offline")
        got = lib.message_visible(ns, text)
        return ok and not got, name, line if not got else expect_core.verdict("net_peer_leaked_while_cut", "android")

    def s_net_restore(self):
        d = self.dev
        d.adb("shell", "cmd", "connectivity", "set-package-networking-enabled", "true", PKG)
        d.adb("shell", "cmd", "connectivity", "set-chain3-enabled", "false")
        chain, allowed = self.net_state()
        name, _ = d.evidence("net-restored")
        return chain is False and allowed is True, name, "chain3=%s package_allowed=%s" % (chain, allowed)

    def s_net_peer_after(self):
        d = self.dev
        text = expect_core.text("net_peer_text", "android", stamp=self.stamp)
        bad = self.room_guard(d.nodes())
        if bad:
            name, _ = d.evidence("net-peer-message-arrived")
            return False, name, bad
        ns = d.wait_for(lambda n: lib.message_visible(n, text),
                        expect_core.wait("net_reconnect", "android"))
        name, ns = d.evidence("net-peer-message-arrived")
        return lib.encrypted_message_visible(ns, text), name, lib.encrypted_message_reason(ns, text)

    def s_net_phone_after(self):
        text = expect_core.text("net_phone_text", "android", stamp=self.stamp)
        bad = self.room_guard(self.dev.nodes())
        if bad:
            name, _ = self.dev.evidence("net-phone-sent")
            return False, name, bad
        self.compose(text)
        self.hide_keyboard()
        name, ns = self.dev.evidence("net-phone-sent")
        shown = lib.message_visible(ns, text)
        ok, line = self.peer("wait", "enc", os.environ["SCENARIO_PHONE"], text,
                            str(expect_core.wait("net_phone_after_peer_wait", "android")))
        return shown and ok, name, line

    def s_repeat_peer_to_phone(self, i):
        """One delivery attempt: the peer sends, the phone waits 45 s, a late arrival is waited for up to 120 s."""
        d = self.dev
        text = "rep%d %s" % (i, self.stamp)
        d.adb("logcat", "-c")
        t0 = time.time()
        sent_at = time.strftime("%H:%M:%S")
        ok, line = self.peer("reply", "enc", text)
        m = re.search(r"event_id=(\S+)", line)
        event_id = m.group(1) if m else "-"
        delay, late = None, None
        while time.time() - t0 < 120:
            ns = d.nodes()
            if lib.message_visible(ns, text):
                took = time.time() - t0
                if took <= 45:
                    delay = took
                else:
                    late = took
                break
            time.sleep(1)
        name, _ = d.evidence("repeat-%d" % i)
        log = lib.filter_log(d.adb("logcat", "-d"))
        fn = "repeat-%d.logcat.txt" % i
        with open(os.path.join(d.outdir, fn), "w", encoding="utf-8") as f:
            f.write(log)
        d.made.append(fn)
        rok, rline = self.peer("rawevent", "enc", event_id) if event_id != "-" else (False, "no event id")
        self.repeat_rows.append((delay, late))
        why = "sent=%s event_id=%s send_ok=%s delay=%s late=%s server: %s log_lines=%d" % (
            sent_at, event_id, ok, "%.0fs" % delay if delay is not None else "none",
            "%.0fs" % late if late is not None else "never", rline, len(log.splitlines()))
        return delay is not None, name, why

    def run_repeat(self, n):
        if not self.stand_reach():
            return
        self.peer_prune()
        peer_ok, line = self.peer("setup")
        if not peer_ok:
            self.record("peer_setup", False, [], line)
            return
        self.rooms = json.load(open(os.path.join(self.peer_env["SCENARIO_DIR"], "rooms.json")))
        self.repeat_rows = []
        plan = [dict(name="login", fn=self.s_login, needs=[]),
                dict(name="accept_invite", fn=self.s_accept_enc_invite, needs=["login"]),
                dict(name="open_encrypted_chat", fn=self.s_open_enc, needs=["accept_invite"])]
        plan += [dict(name="peer_to_phone_%d" % i, fn=lambda i=i: self.s_repeat_peer_to_phone(i),
                      needs=["open_encrypted_chat"]) for i in range(1, n + 1)]
        lib.run_plan(plan, self.step, self.skip)

    # The stand answers before anything else runs; an outage is its own env row (see lib.stand_reach).
    def stand_reach(self):
        ok, note = self.reach(self.peer_env.get("STAND_HOMESERVER", ""))
        self.record("stand_reach", ok, [], note)
        return ok

    def run(self):
        if not self.stand_reach():
            return
        self.peer_prune()
        peer_ok, line = self.peer("setup")
        if not peer_ok:
            self.record("peer_setup", False, [], line)
            return
        self.rooms = json.load(open(os.path.join(self.peer_env["SCENARIO_DIR"], "rooms.json")))
        self.execute(self.plan())

    def execute(self, plan):
        """Run the plan: a failed dirty step relaunches the app, a failed media step runs the
        bounded chat recovery and, when that fails, the later media steps are skipped at once."""
        try:
            return lib.run_plan(plan, self.step, self.skip, reset=self.s_home,
                                recover=self.recover_media_chat)
        finally:
            for why in agent_steps.cleanup(self):  # the agent stub and its adb reverse never outlive the plan
                self.notes.append("agent cleanup: " + why)

    # The step table: data, not code. needs = steps that must have passed; dirty = a failure
    # leaves the app in an unknown state (crash, stuck start), so the app is force-stopped and
    # reset (s_home: relaunch, list filter cleared) before the next step; cleanup_for = runs whenever that step ran.
    # (The same table could live in schema/barechat.xml <scenario>; not migrated here.)
    def plan(self):
        def e(name, fn, needs=(), **kw):
            return dict(name=name, fn=fn, needs=list(needs), **kw)
        p = [e("login", self.s_login),
             e("accept_invite", self.s_accept_enc_invite, ["login"], dirty=True)]
        if lib.optional_on(self.peer_env, "SCENARIO_FRAME_LIST_MENU"):
            p.append(e("frame_list_menu", self.s_frame_list_menu, ["login"]))
        if lib.optional_on(self.peer_env, "SCENARIO_FRAME_LIST_SEARCH"):
            p.append(e("frame_list_search", self.s_frame_list_search, ["login"]))
        p += [e("open_encrypted_chat", self.s_open_enc, ["accept_invite"]),
              e("encrypted_phone_to_peer", self.s_phone_to_peer, ["open_encrypted_chat"]),
              e("encrypted_peer_to_phone", self.s_peer_to_phone, ["open_encrypted_chat"]),
              e("new_room_phone_accepts", self.s_new_room_setup, ["login"], dirty=True),
              e("new_room_creator_first_phone_decrypts", self.s_new_room_phone, ["new_room_phone_accepts"], dirty=True),
              e("new_room_creator_first_third_decrypts", self.s_new_room_third, ["new_room_phone_accepts"], dirty=True),
              e("relaunch_session_kept", self.s_relaunch, ["login"]),
              e("preview_after_restart", self.s_preview_after_restart,
                ["relaunch_session_kept", "encrypted_phone_to_peer"])]
        p += [e("cold_start_%d" % i, lambda i=i: self.s_cold_start(i), ["login"], dirty=True)
              for i in (1, 2, 3)]
        p += [e("reopen_encrypted_chat", lambda: self.s_open_enc("enc"), ["accept_invite"]),
              ] + message_plan(self) + self.media_plan() + [
              e(x["name"], x["fn"], x["needs"], dirty=x.get("dirty", False)) for x in agent_steps.plan_entries(self)
              ] + [
              e("net_cut", self.logcat_on_fail("net_cut", self.s_net_cut), ["reopen_encrypted_chat"]),
              e("net_offline_peer_message", self.logcat_on_fail("net_offline_peer_message", self.s_net_offline_peer_message), ["net_cut"]),
              e("net_restore", self.logcat_on_fail("net_restore", self.s_net_restore), cleanup_for="net_cut"),
              e("net_peer_message_after_restore", self.logcat_on_fail("net_peer_message_after_restore", self.s_net_peer_after),
                ["net_restore", "encrypted_peer_to_phone"]),
              e("net_phone_message_after_restore", self.logcat_on_fail("net_phone_message_after_restore", self.s_net_phone_after),
                ["net_restore", "encrypted_phone_to_peer"])]
        return p

    # --- media step isolation ----------------------------------------------------
    def media_guard(self, fn):
        """Run a media step with the blind budget on: consecutive failed dumps beyond the budget
        end the step as FAIL "(no readable screen)" instead of re-dumping the blind screen."""
        def run():
            d = self.dev
            d.blind_budget_s, d.blind_spent = lib.MEDIA_BLIND_BUDGET_S, 0.0
            try:
                return fn()
            except lib.BlindScreenBudget as e:
                return False, "-", "%s (no readable screen)" % e
            finally:
                d.blind_budget_s = None
        return run

    def recover_media_chat(self, after):
        """After a failed media step: bring the app to an open chat with a readable composer.
        Stop a running recording (semantics: the chat-send-button labelled Stop recording), BACK a
        bounded number of times, reopen the room and prove the composer by its semantics id. Still
        unreadable: force-stop and relaunch the app (the login stays) and reopen the room. Prints
        one RECOVER line (found / done / outcome). Returns True when the composer is readable."""
        import media_fixtures as mf
        d, found, did = self.dev, [], []
        room = self.rooms["names"]["enc"]
        stop = lib.arb_strings(["chatInputStopRecordingTooltip"])
        attach_id, send_id = mf.IDS["chat-composer-attach-file"], mf.IDS["chat-send-button"]

        def fresh():
            d.blind_budget_s, d.blind_spent = lib.MEDIA_BLIND_BUDGET_S, 0.0

        def read():
            try:
                return d.nodes()
            except lib.BlindScreenBudget:
                return []

        def composer(ns):
            return mf._by_id(ns, attach_id) is not None and mf._node_with_desc(ns, send_id, stop) is None

        def reopen():
            try:
                self.open_room(room)
            except lib.BlindScreenBudget:
                return []
            return d.wait_for(lambda n: mf._by_id(n, attach_id) is not None, 20)

        ok = False
        try:
            fresh()
            ns = read()
            if not ns:
                found.append("screen unreadable (dump failed)")
            elif mf._node_with_desc(ns, send_id, stop) is not None:
                found.append("recording running (Stop recording shown)")
                d.tap_node(mf._node_with_desc(ns, send_id, stop))
                did.append("tapped Stop recording")
                time.sleep(1)
            elif composer(ns):
                found.append("composer readable")
            else:
                found.append("composer not on screen (%s)" % mf._screen_summary(ns))
            if not composer(ns) or "tapped Stop recording" in did:
                for _ in range(MEDIA_RECOVER_BACKS):
                    d.adb("shell", "input", "keyevent", "KEYCODE_BACK")
                    time.sleep(1)
                did.append("BACK x%d" % MEDIA_RECOVER_BACKS)
                fresh()
                ns = reopen()
                did.append("reopened room")
                ok = composer(ns)
                if not ok:
                    found.append("composer still not readable after BACK")
                    d.adb("shell", "am", "force-stop", PKG)
                    time.sleep(1)
                    d.adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
                    time.sleep(3)
                    did.append("force-stop and relaunch")
                    fresh()
                    ns = reopen()
                    ok = composer(ns)
            else:
                ok = True
        except Exception as e:
            found.append("recovery error %s" % str(e)[:60])
        finally:
            d.blind_budget_s = None
        print("RECOVER after %s: found %s; did %s; outcome %s" % (
            after, "; ".join(found) or "-", ", ".join(did) or "nothing",
            "composer readable" if ok else "chat not recoverable"), flush=True)
        return ok

    def media_plan(self):
        """Media steps per kind, after delete_message_both_sides. On unless SCENARIO_MEDIA=0;
        any value other than unset/0/1 is refused."""
        sw = self.peer_env.get("SCENARIO_MEDIA", "")
        if sw not in ("", "0", "1"):
            raise SystemExit("scenario: SCENARIO_MEDIA must be unset, 0 (off) or 1 (on), got %r" % sw)
        if sw == "0":
            return []
        import media_fixtures as mf
        need = ["reopen_encrypted_chat"]
        lg = self.peer_env.get("SCENARIO_MEDIA_LARGE", "")
        if lg not in ("", "0", "1"):
            raise SystemExit("scenario: SCENARIO_MEDIA_LARGE must be unset, 0 (off) or 1 (on), got %r" % lg)
        return [dict(name=n, fn=self.media_guard(lambda n=n: mf.step_runner(n)(self)), needs=list(need), recover=True)
                for n in mf.step_names(lg != "0")]


def installed_sha(dev):
    path = dev.adb("shell", "pm", "path", PKG).strip().splitlines()
    path = path[0].replace("package:", "").strip() if path else ""
    out = dev.adb("shell", "sha256sum", path).split() if path else []
    return out[0] if out else ""


def pkg_installed(dev):
    return PKG in dev.adb("shell", "pm", "list", "packages", PKG).split() or \
        ("package:" + PKG) in dev.adb("shell", "pm", "list", "packages", PKG).split()


def reset_app(dev):
    """Uninstall PKG and prove it is gone; else `pm clear` and prove the data is gone.
    Returns '' when the reset is proven, else the reason."""
    dev.adb("uninstall", PKG)
    if not pkg_installed(dev):
        return ""
    out = dev.adb("shell", "pm", "clear", PKG).strip()
    if "Success" not in out:
        return "uninstall left %s installed and pm clear said %r" % (PKG, out[:60])
    return ""


def install(dev):
    # purpose: Install APK_PATH, tolerating a stale package a failed uninstall left behind.
    #   A bare `adb install` over an existing package fails silently (the wrapper keeps
    #   stdout only), and the tick then died at provenance with a misleading hash mismatch
    #   (tick 2c0c2e1: on-device d52ecd vs built 74ab2c). `-r` reinstalls over the stale
    #   package; any other install failure is reported with adb's own words, not as a
    #   provenance mismatch.
    """Install APK_PATH when given. Returns the on-device sha256 ('' when not provable)."""
    apk, want = os.environ.get("APK_PATH", ""), os.environ.get("APK_SHA256", "")
    if apk:
        got = hashlib.sha256(open(apk, "rb").read()).hexdigest()
        if want and not got.startswith(want.lower()):
            print("scenario: apk sha256 mismatch", file=sys.stderr)
            return ""
        why = dev.ensure_attached() or reset_app(dev)
        if why:
            dev.reset_failure = why
            return ""
        rc, out, err = dev.adb_full("install", "-r", apk)
        if "Success" not in out:
            dev.reset_failure = "adb install failed rc=%s: %s" % (rc, " ".join((out + " " + err).split())[:160])
            return ""
        on_dev = installed_sha(dev)
        return on_dev if on_dev == got else ""
    return installed_sha(dev)


def main():
    lock_path, lock_wait, err = lib.lock_config(os.environ)
    if err:
        print(err, file=sys.stderr)
        return 2
    parent = lib.out_parent(os.environ)
    need("STAND_HOMESERVER"); need("STAND_ACCOUNTS_FILE"); need("BC_CONSOLE_BIN"); need("ANDROID_SERIAL")
    fd, busy = lib.acquire_lock(lock_path, lock_wait, "scenario mode=%s serial=%s" % (
        os.environ.get("SCENARIO_MODE", "auto"), os.environ["ANDROID_SERIAL"]))
    if busy:
        print(busy, file=sys.stderr)
        return lib.BUSY_RC
    try:
        return run_locked(parent)
    finally:
        lib.release_lock(fd)


def run_locked(parent):
    signal.signal(signal.SIGTERM, _raise_killed)
    outdir = lib.begin_run(parent)
    os.environ["SCENARIO_DIR"] = outdir
    tee = lib.Tee(lib.journal_file(outdir), sys.stdout)
    sys.stdout = tee
    try:
        return run_main(parent, outdir)
    except ScenarioKilled:
        raise  # run_main committed (or failed to); never discard the evidence of a killed run
    except BaseException:
        lib.discard_run(outdir)
        raise
    finally:
        sys.stdout = tee.stream
        tee.close()


def account_names(rid, env):
    """The fixed existing account suffixes: SCENARIO_PHONE/PEER/THIRD from the environment;
    in existing-accounts mode with a suffix, phone/peer/third + suffix. -> (phone, peer, third) or None."""
    got = tuple((env.get(k, "") or "").strip() for k in ("SCENARIO_PHONE", "SCENARIO_PEER", "SCENARIO_THIRD"))
    if all(got):
        return got
    if rid and lib.existing_mode(env):
        return ("phone" + rid, "peer" + rid, "third" + rid)
    return None


def prepare_accounts(rid, env):
    """Check that the fixed existing accounts are in the accounts file. Never registers. -> (ok, failed)."""
    names = account_names(rid, env)
    if names is None:
        return 0, ["SCENARIO_PHONE/SCENARIO_PEER/SCENARIO_THIRD(not set; this scenario never registers accounts)"]
    return lib.use_existing(list(names), env.get("STAND_ACCOUNTS_FILE", ""))


def _expected_sha_from_env() -> str:
    want = (os.environ.get("APK_SHA256", "") or "").strip().lower()
    if want:
        return want
    apk = (os.environ.get("APK_PATH", "") or "").strip()
    if apk:
        try:
            import hashlib as _hl
            p = apk
            if os.path.isfile(p):
                return _hl.sha256(open(p, "rb").read()).hexdigest().lower()
        except Exception:
            pass
    return ""


def run_with_peer_logout(r, body):
    """Run the steps, then always (also after a failed step or an exception) log the console
    peer and third out so the run leaves no devices on the stand."""
    try:
        body()
    finally:
        r.peer_logout()


def run_main(parent, outdir):
    need("STAND_HOMESERVER"); need("STAND_ACCOUNTS_FILE"); need("BC_CONSOLE_BIN")
    dev = Device(need("ANDROID_SERIAL"), outdir)
    try:
        return run_main_checked(parent, outdir, dev)
    except AdbHung as e:  # a hung host adb outside a step: named FAIL, no traceback
        print("FAIL " + str(e))
        print("SCENARIO: FAIL steps=0/1 mode=unknown apk=none failed=adb")
        lib.discard_run(outdir)
        return 1


def run_main_checked(parent, outdir, dev):
    sha = install(dev)
    if getattr(dev, "reset_failure", ""):
        print("FAIL reset_app " + dev.reset_failure)
        print("SCENARIO: FAIL steps=0/1 mode=unknown apk=none failed=reset_app")
        lib.discard_run(outdir)
        return 1
    if not sha:
        print("FAIL install_provenance installed APK hash missing or different from the given file")
        print("SCENARIO: FAIL steps=0/1 mode=unknown apk=none failed=install_provenance")
        lib.discard_run(outdir)
        return 1
    detected = lib.mode_from_package_dump(dev.adb("shell", "dumpsys", "package", PKG))
    mode = os.environ.get("SCENARIO_MODE", detected)
    if mode != detected:
        print("FAIL mode SCENARIO_MODE=%s but the installed app is %s" % (mode, detected))
        print("SCENARIO: FAIL steps=0/1 mode=%s apk=%s failed=mode" % (mode, sha))
        lib.discard_run(outdir)
        return 1
    dev.mode = mode
    # Provenance step: pm path + sha256sum of installed base.apk without run-as, FAIL on mismatch.
    expected_sha = _expected_sha_from_env()
    # expected_sha comes only from APK_SHA256 / APK_PATH; there is no default path in code, so
    # a stale file under build/ can never decide the verdict (no expected sha means nothing to compare).
    # Build the Runner early so the provenance step enters steps.tsv like every other step.
    rid = os.environ.get("SCENARIO_ACCOUNT_SUFFIX", "")
    ok, failed = prepare_accounts(rid, os.environ)
    if failed:
        print("FAIL accounts " + "; ".join(failed))
        print("SCENARIO: FAIL steps=0/1 mode=%s apk=%s failed=accounts" % (mode, sha))
        lib.discard_run(outdir)
        return 1
    os.environ["SCENARIO_PHONE"], os.environ["SCENARIO_PEER"], os.environ["SCENARIO_THIRD"] = account_names(rid, os.environ)
    r = Runner(dev, dict(os.environ))
    # First step: build provenance via installed APK sha (no run-as). Red when another APK is on device.
    prov_ok, prov_why = lib.provenance_verdict(expected_sha, sha)
    # Persist dumpsys version line alongside the sha for forensics (versionName/versionCode readable without run-as).
    try:
        ver_dump = dev.adb("shell", "dumpsys", "package", PKG)
        m = __import__("re").search(r"versionName=\S+.*versionCode=\S+|versionName=\S+|versionCode=\S+", ver_dump)
        if m:
            prov_why += " " + m.group(0).strip().replace("\n", " ")
    except Exception:
        pass
    r.record("build_provenance", prov_ok, [], prov_why)
    r.record("register_accounts", True, [],
             lib.SKIP_MARK + "existing accounts from the accounts file, nothing registered")
    args = sys.argv[1:]
    killed = None
    try:
        if args[:2] == ["--repeat-block", "peer_to_phone"] and len(args) == 3 and args[2].isdigit():
            run_with_peer_logout(r, lambda: r.run_repeat(int(args[2])))
            print("REPEAT peer_to_phone: " + lib.repeat_summary(getattr(r, "repeat_rows", [])))
        elif args:
            print("scenario: usage: scenario.py [--repeat-block peer_to_phone N]", file=sys.stderr)
            return 2
        else:
            run_with_peer_logout(r, r.run)
    except ScenarioKilled as e:
        # Keep the run: later SIGTERMs must not interrupt the commit.
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        killed = e
        running = getattr(r, "cur_step", "") if getattr(r, "_step_t0", None) is not None else ""
        where = running or ("after " + r.rows[-1][0] if r.rows else "-")
        r.record("scenario_killed", False, [], "killed by %s during step %s" % (e.signame, where))
    for n in r.notes:
        print("note: " + n, file=sys.stderr)
    with open(os.path.join(outdir, "steps.tsv"), "w", encoding="utf-8") as f:
        f.write(lib.steps_table(r.rows, mode, sha, getattr(r, "row_ms", None),
                                  getattr(r, "row_execs", None) if getattr(r, "row_ms", None) is not None else None))
    for step, delay, limit in r.latency:
        print(lib.latency_line(step, delay, limit))
    if getattr(r, "meter", None) is not None:
        print("steps " + r.meter.total_line())   # wall ms and device calls summed over the steps
    print(lib.final_line(r.rows, mode, sha))
    print("RESULT: " + lib.commit_run(parent, outdir, mode))
    if killed is not None:
        return 124
    return 0 if r.rows and all(row[1] for row in r.rows) else 1


if __name__ == "__main__":
    sys.exit(main())
