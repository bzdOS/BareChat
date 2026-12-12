# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_SCENARIO_LIB
# purpose: Pure parsing and verdict helpers shared by the device scenario
#   driver and the second-party peer: uiautomator XML nodes, label lookup,
#   console-tool JSON lines, timeline matching and the summary line.
# input: uiautomator dump XML text; one JSON line per console-tool call;
#   timeline event lists.
# output: plain Python values; account helpers call the shared stand script.
# sideEffects: only the account helpers run scripts/stand_accounts.sh, which
#   talks to the homeserver (register) or reads the credentials file (get).
# END_SCENARIO_LIB

import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario", "generated"))
from ids_g import SEMANTICS_IDS  # noqa: E402  (generated from the schema)
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario"))
import l10n_core  # noqa: E402  (the one arb reader of the three harnesses)
import peer_core  # noqa: E402  (the one console plumbing of the second account)
import run_core  # noqa: E402  (the run machinery of the three harnesses: step table, skip rule, steps.tsv, summary line)

LOGIN_IDS = SEMANTICS_IDS["login"]

PREFIX = "bc_and_"
BUSY_RC = 75  # device lock refusal; differs from a scenario FAIL (1) and a usage error (2)
STAND_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts", "stand_accounts.sh")


# purpose: Turn a short name into the full sandbox user name.
def full_name(short):
    return short if short.startswith(PREFIX) else PREFIX + short


# purpose: Drop sandbox logins (bc_<tag>_<name>) from a text; the cause text stays.
def _no_login(text):
    return re.sub(r"\bbc_[a-z]+_[a-z0-9]+\b ?", "", text)


# purpose: Run the shared stand account script with this scenario's prefix.
# input: args: list (command, suffix, optional --password).
# output: stdout stripped; raises RuntimeError on failure (no secret in the message).
def stand(args):
    e = dict(os.environ, STAND_USER_PREFIX=PREFIX)
    args = [a[len(PREFIX):] if i == 1 and a.startswith(PREFIX) else a for i, a in enumerate(args)]
    r = subprocess.run(["bash", STAND_SCRIPT] + args, env=e, capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        raise RuntimeError("stand_accounts %s: %s" % (args[0], _no_login(r.stderr.strip())[-160:]))
    return r.stdout.strip()


# purpose: Ensure each suffix is registered on the stand.
# output: (ok_count, failed_names).
def ensure(suffixes):
    ok, failed = 0, []
    for s in suffixes:
        try:
            stand(["register", s])
            ok += 1
        except RuntimeError as ex:
            failed.append("%s(%s)" % (s, _no_login(str(ex)).replace("stand_accounts: ", "")[-100:]))
    return ok, failed


# purpose: Is the existing-accounts mode switched on (env SCENARIO_EXISTING_ACCOUNTS=1)?
def existing_mode(env):
    return env.get("SCENARIO_EXISTING_ACCOUNTS", "") == "1"


# purpose: Check that each short name is already recorded in the credentials
#   file, without registering anything. Only the user-name part of a line is
#   read; the password is never kept.
# output: (ok_count, failed_names); a missing name or file is a failure.
def use_existing(suffixes, accounts_file):
    try:
        with open(accounts_file, encoding="utf-8") as f:
            have = {ln.split("=", 1)[0] for ln in f if "=" in ln}
    except OSError:
        have = set()
    ok, failed = 0, []
    for s in suffixes:
        if full_name(s) in have:
            ok += 1
        else:
            failed.append("%s(not in the accounts file)" % s)
    return ok, failed


# purpose: One request from the host to the homeserver before the peer setup. A stand that does
#   not answer (refused, timeout) or answers an error is an environment fault and gets its own
#   step row "env: ...", so an outage never reads as a failed peer setup. Never retried.
# input: base: homeserver base URL; timeout: seconds; opener(url, timeout) -> http status
#   (default: urllib with proxies off, an HTTP error answers its code).
# output: (ok, note): ok only for http 200; note "http 200 0.12s" or
#   "env: stand unreachable (http 000 ConnectionRefusedError) <url>" / "env: stand answered http N".
def stand_reach(base, timeout=20, opener=None, clock=time.monotonic):
    url = (base or "").rstrip("/") + "/_matrix/client/versions"
    if not base:
        return False, "env: STAND_HOMESERVER is empty"
    if opener is None:
        opener = _open_status
    t0 = clock()
    try:
        code = int(opener(url, timeout))
    except Exception as e:
        return False, "env: stand unreachable (http 000 %s) %s" % (type(e).__name__, url)
    took = clock() - t0
    if code != 200:
        return False, "env: stand answered http %d in %.2fs %s" % (code, took, url)
    return True, "http 200 %.2fs" % took


def _open_status(url, timeout):
    import urllib.error
    import urllib.request
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with op.open(url, timeout=timeout) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code


# purpose: Is an optional step switched on (env name set to 1)? Off by default.
def optional_on(env, name):
    return env.get(name, "") == "1"


SKIP_MARK = "SKIP: "


# purpose: Is this step row a deliberate skip (reason starts with SKIP: )?
def is_skip(row):
    return bool(row[1]) and (row[3] or "").startswith(SKIP_MARK)


# purpose: Password of a recorded user, via the shared script. output: str.
def password(short):
    return stand(["get", short, "--password"])


# purpose: Parse a uiautomator dump into flat node dicts.
# input: xml: str. output: list of {cls,text,desc,rid,bounds,focused,checked}.
def parse_dump(xml):
    try:
        root = ET.fromstring(xml)
    except ET.ParseError:
        return []
    nodes = []
    for n in root.iter("node"):
        m = re.findall(r"\d+", n.get("bounds", ""))
        bounds = tuple(int(v) for v in m) if len(m) == 4 else (0, 0, 0, 0)
        nodes.append({
            "cls": n.get("class", "").split(".")[-1],
            "text": n.get("text", ""),
            "desc": n.get("content-desc", ""),
            "rid": n.get("resource-id", ""),
            "pkg": n.get("package", ""),
            "bounds": bounds,
            "focused": n.get("focused") == "true",
            "checked": n.get("checked") == "true",
        })
    return nodes


# purpose: Centre point of a node, for a tap.
def center(node):
    x1, y1, x2, y2 = node["bounds"]
    return (x1 + x2) // 2, (y1 + y2) // 2


# purpose: Does a node have visible area (off-screen scrolled nodes do not)?
def visible(node):
    x1, y1, x2, y2 = node["bounds"]
    return x2 > x1 and y2 > y1


# purpose: First node whose text or content-description contains any needle
#   (case-insensitive); optional class filter. Needles list several locales.
# output: node dict or None.
def find(nodes, needles, cls=None):
    if isinstance(needles, str):
        needles = [needles]
    low = [n.lower() for n in needles]
    for node in nodes:
        if not visible(node) or (cls and node["cls"] != cls):
            continue
        hay = (node["text"] + "\n" + node["desc"]).lower()
        if any(n in hay for n in low):
            return node
    return None


# purpose: Visible nodes of one class, in document order.
def of_class(nodes, cls):
    return [n for n in nodes if n["cls"] == cls and visible(n)]


# purpose: Does any node's text/description contain the needle?
def has_text(nodes, needle):
    return find(nodes, needle) is not None


# parse_console (one console-tool JSON line -> dict with "ok") and message_received (a decrypted message from
# `sender` holding `needle` is in a timeline; a still-encrypted event never counts) live once, in
# tool/scenario/peer_core.py, the shared console plumbing of every scenario's second account.
parse_console = peer_core.parse_console
message_received = peer_core.message_received


# START_UTD_EVENTS
# purpose: Which timeline events a reader could not decrypt, and the one
#   summary line of a peer wait that names them.
# input: events: console-timeline dicts, each with "type", "event_id" and
#   (newer console) "redacted"; a missing "redacted" counts as not redacted;
#   peer_summary also takes cmd (wait|wait3), state (ok|FAIL), room key and
#   whether the expected message was received.
# output: undecryptable -> the count; utd_ids -> their event ids in timeline
#   order; peer_summary -> `peer <cmd> <state> room=<key> got=<n>
#   undecryptable=<n>[ utd_events=<id,id> utd_detail=<d;d>][ redacted_encrypted=<n>]`
#   (utd_detail: see utd_detail; phone/peer are the caller's user ids). A
#   redacted m.room.encrypted event stays that type with emptied content and
#   can never be decrypted, so it is NOT undecryptable: it is counted in
#   redacted_encrypted (printed only when non-zero) so the evidence still shows
#   it. A green step that reports a count alone cannot tell whether the
#   undecryptable event is the expected message, so the ids go into the reason
#   line.
# sideEffects: none.
# END_UTD_EVENTS
def undecryptable(events):
    return len(utd_ids(events))


def utd_ids(events):
    return [e.get("event_id") or "" for e in events
            if e.get("type") == "m.room.encrypted" and not e.get("redacted")]


def redacted_encrypted(events):
    return sum(1 for e in events if e.get("type") == "m.room.encrypted" and e.get("redacted"))


# purpose: Who sent an undecryptable event, as a role and never as an id.
# input: sender: the event's full user id; phone, peer: the full user ids or the
#   bare localparts the caller knows (either form matches). output: `phone`,
#   `peer` or `other`.
def sender_role(sender, phone="", peer=""):
    def is_it(who):
        return bool(who) and (sender == who or sender.startswith("@" + who + ":"))
    if is_it(phone):
        return "phone"
    if is_it(peer):
        return "peer"
    return "other"


# purpose: One compact detail per undecryptable event, so a green run says
#   whose event it is and why it failed: `<event_id>:<role>/<device_id>/
#   sess=<first 8 of the megolm session id>/<algorithm>/age=<s>s`. age is
#   relative to the newest origin_server_ts in the list; a field the console
#   did not pass is `?`. Prints no user id and no key material beyond the
#   session id prefix.
def utd_detail(events, phone="", peer=""):
    newest = max([e.get("origin_server_ts") or 0 for e in events] or [0])
    out = []
    for e in events:
        if e.get("type") != "m.room.encrypted" or e.get("redacted"):
            continue
        enc = e.get("encrypted") or {}
        ts = e.get("origin_server_ts")
        age = "%ds" % max(0, (newest - ts) // 1000) if ts else "?"
        out.append("%s:%s/%s/sess=%s/%s/age=%s" % (
            e.get("event_id") or "", sender_role(e.get("sender") or "", phone, peer),
            enc.get("device_id") or "?", (enc.get("session_id") or "?")[:8],
            enc.get("algorithm") or "?", age))
    return out


def peer_summary(cmd, state, key, got, events, phone="", peer=""):
    utd = utd_ids(events)
    red = redacted_encrypted(events)
    return "peer %s %s room=%s got=%d undecryptable=%d%s%s%s" % (
        cmd, state, key, got, len(utd), " utd_events=" + ",".join(utd) if utd else "",
        " utd_detail=" + ";".join(utd_detail(events, phone, peer)) if utd else "",
        " redacted_encrypted=%d" % red if red else "")


# purpose: Render one step verdict line.
# output: `OK <step>` or `FAIL <step> <reason>`.
def mark(step, ok, reason="", ms=None):
    tail = "" if ms is None else " ms=%d" % ms
    if ok and reason.startswith(SKIP_MARK):
        return "SKIP %s %s" % (step, reason[len(SKIP_MARK):])
    if ok:
        return "OK " + step + tail
    return ("FAIL %s %s" % (step, reason or "no reason given")).rstrip() + tail


# purpose: Name what a step's evidence was taken with in each build mode.
# input: mode: `release` (screen capture is blocked, only the dump is real)
#   or `capture` (picture plus dump). output: the method label for the table.
def evidence_method(mode):
    if mode == "capture":
        return "png+uiautomator-dump"
    if mode == "release":
        return "uiautomator-dump"
    raise ValueError("unknown mode " + repr(mode))


# purpose: Tell the build mode from `dumpsys package` text of the app: the
#   capture build is a debug build, the release build is not debuggable.
# output: `capture` or `release`.
def mode_from_package_dump(text):
    for line in text.splitlines():
        if line.strip().startswith("flags=") and "DEBUGGABLE" in line:
            return "capture"
    return "release"


# purpose: Is a PNG a single flat colour (what a blocked screen capture gives)?
#   Decodes 8-bit grey/RGB/RGBA non-interlaced images fully and compares every
#   pixel with the first; anything it cannot decode is reported as flat so a
#   picture that cannot be read never counts as evidence.
# output: True when every pixel equals the first one or the data is unreadable.
def is_flat_png(data):
    import zlib
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        return True
    pos, idat, ihdr = 8, b"", None
    while pos + 8 <= len(data):
        n = int.from_bytes(data[pos:pos + 4], "big")
        kind = data[pos + 4:pos + 8]
        body = data[pos + 8:pos + 8 + n]
        if kind == b"IHDR":
            ihdr = body
        elif kind == b"IDAT":
            idat += body
        elif kind == b"IEND":
            break
        pos += 12 + n
    if not ihdr or len(ihdr) < 13:
        return True
    w, h = int.from_bytes(ihdr[0:4], "big"), int.from_bytes(ihdr[4:8], "big")
    depth, ctype, interlace = ihdr[8], ihdr[9], ihdr[12]
    chans = {0: 1, 2: 3, 6: 4}.get(ctype)
    if depth != 8 or chans is None or interlace or w == 0 or h == 0:
        return True
    try:
        raw = zlib.decompress(idat)
    except zlib.error:
        return True
    stride = w * chans
    if len(raw) < h * (stride + 1):
        return True
    prev = bytearray(stride)
    first = None
    for y in range(h):
        off = y * (stride + 1)
        ft, line = raw[off], bytearray(raw[off + 1:off + 1 + stride])
        for i in range(stride):
            a = line[i - chans] if i >= chans else 0
            b = prev[i]
            c = prev[i - chans] if i >= chans else 0
            if ft == 1:
                line[i] = (line[i] + a) & 255
            elif ft == 2:
                line[i] = (line[i] + b) & 255
            elif ft == 3:
                line[i] = (line[i] + ((a + b) >> 1)) & 255
            elif ft == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 255
            elif ft != 0:
                return True
        if first is None:
            first = bytes(line[:chans])
        if line != bytearray(first * w):
            return False
        prev = line
    return True


# purpose: Read the state word out of `cmd connectivity get-package-networking-enabled`.
# output: True (allowed), False (blocked) or None (unreadable).
def pkg_networking_allowed(text):
    low = text.lower()
    if "allow" in low or "enabled" in low and "disabled" not in low:
        return True
    if "deny" in low or "block" in low or "disabled" in low:
        return False
    return None


# purpose: Read `cmd connectivity get-chain3-enabled`. output: True/False/None.
def chain3_enabled(text):
    low = text.lower()
    if "disabled" in low or "false" in low:
        return False
    if "enabled" in low or "true" in low:
        return True
    return None


# START_BUILD_PROVENANCE
# purpose: Device provenance step verdict. The scenario already records the
#   APK sha256 in the header, but without a step that FAILs on mismatch a
#   stale install still reads green. `provenance_verdict` is the pure helper
#   the driver calls for the first step `build_provenance` (apk_sha256 from
#   pm path + sha256sum, no run-as, vs the expected APK file or its sha256
#   from env/manifest). It also guards against a tampered/missing path.
# input: expected_sha: lower-case hex sha256 of the APK that should be on
#   device ("" when unknown); installed_sha: sha256 of base.apk on device
#   ("" when unreadable). output: (ok, reason) for the step.
# END_BUILD_PROVENANCE
def provenance_verdict(expected_sha: str, installed_sha: str) -> tuple[bool, str]:
    exp = (expected_sha or "").strip().lower()
    got = (installed_sha or "").strip().lower()
    if not got:
        return False, "installed APK sha unreadable (pm path / sha256sum failed)"
    if not exp:
        return True, f"installed apk_sha256={got} (no expected sha to compare)"
    if got == exp:
        return True, f"installed apk_sha256={got} matches expected {exp[:12]}"
    return False, f"apk sha mismatch: installed {got[:12]} != expected {exp[:12]}"

# purpose: Rows are (step, ok, evidence_files, reason). Table text: a header
#   comment line with mode and apk hash, then step x result x method x
#   evidence x reason, tab separated.
#   ms: per-row wall ms; execs: per-row "execs input=2 uia=1 calls=40" text (StepMeter.line), "-" when none.
#   Trailing columns (step result method evidence reason ms execs), each left out when its argument is None.
def steps_table(rows, mode, apk_sha, ms=None, execs=None):
    method = evidence_method(mode)
    ms = None if ms is None else list(ms)
    execs = None if execs is None else list(execs)
    if execs is not None and ms is None:
        raise ValueError("the execs column needs the ms column before it")
    table = []
    for i, (name, ok, files, reason) in enumerate(rows):
        res = "OK" if ok else "FAIL"
        if is_skip((name, ok, files, reason)):
            res, reason = "SKIP", reason[len(SKIP_MARK):]
        table.append([name, res, method, ",".join(files) or "-", reason or ""]
                     + ([] if ms is None else [str(ms[i]) if i < len(ms) and ms[i] is not None else ""])
                     + ([] if execs is None else [execs[i] if i < len(execs) and execs[i] else "-"]))
    return run_core.table_text("android", table, "# mode=%s apk_sha256=%s" % (mode, apk_sha),
                               drop=(ms is None) + (execs is None))


def screen_now(dev):
    """A screen read for `dev`: its recent read when it keeps one (Device.nodes_or_recent), else a fresh
    nodes(); a device object without the read cache always reads fresh."""
    return dev.nodes_or_recent() if hasattr(dev, "nodes_or_recent") else dev.nodes()


def evidence_of_read(dev, label):
    """dev.evidence(label) taking the read the caller just made as the evidence when `dev` keeps one
    (Device.recent_nodes: no input since, read at most RECENT_READ_MAX_AGE_S ago), else a fresh dump."""
    return dev.evidence(label, reuse_read=True) if hasattr(dev, "recent_nodes") else dev.evidence(label)


# purpose: Wait for something observable on the screen instead of sleeping a fixed time. The
#   screen is read at once; when `pred` holds it returns at once, else it pauses `interval_s`
#   (never past the bound) and reads again. The last read is taken at or after `secs`, so a miss
#   ends after the same bound the fixed sleep had and hands back that last read.
# input: fetch() -> screen; pred(screen) -> bool; now() clock; sleep(s); secs: the bound.
# output: (screen, held). sideEffects: reads and sleeps only.
def poll_until(fetch, pred, now, sleep, secs, interval_s=0.4):
    end = now() + secs
    while True:
        ns = fetch()
        if pred(ns):
            return ns, True
        left = end - now()
        if left <= 0:
            return ns, False
        sleep(min(interval_s, left))


# purpose: The one result line of a run. output: `SCENARIO: OK steps=N/N ...`
#   or `SCENARIO: FAIL steps=K/N ... failed=a,b`; no rows is a FAIL.
def final_line(rows, mode, apk_sha):
    sk = sum(1 for r in rows if is_skip(r))
    k = sum(1 for r in rows if r[1]) - sk
    n = len(rows) - sk
    return run_core.summary_line(bool(n and k == n), k, "", skipped=sk, ran=n, extra="mode=%s apk=%s" % (mode, apk_sha),
                                 failed_names=[r[0] for r in rows if not r[1]])


# purpose: Run steps declared as data. A plan entry is a dict: name, fn, needs (list of
#   step names that must have passed), dirty (a failure leaves the app in an unknown
#   state, so reset() runs before the next step), cleanup_for (run whenever that step was
#   attempted, pass or fail, regardless of needs). A step whose needs did not all pass is
#   skipped with "needs <root failed step> failed". output: {name: True/False/None}
#   (None = skipped). run(name, fn) -> bool, skip(name, why) and reset() are callbacks.
# purpose: A step's consecutive unreadable dumps (uiautomator "could not get idle state") used up
#   the step's blind budget; raised by Device.nodes() instead of dumping the blind screen again.
class BlindScreenBudget(Exception):
    def __init__(self, spent_s, budget_s, failures=()):
        self.spent_s, self.budget_s = spent_s, budget_s
        super().__init__("no readable screen: dumps failed for %d s (budget %d s)%s" % (
            int(spent_s), int(budget_s), ": " + str(failures[-1])[:80] if failures else ""))


# Budget of one media step for consecutive failed dumps: the length of one UI wait of the media
# steps (media_fixtures.UI_WAIT_S), never longer than an existing wait.
MEDIA_BLIND_BUDGET_S = 25


# purpose: Run the plan. An entry with `recover` (a callable taking the failed step's name and
#   returning True when the screen is clean again) gets it called after each failure of that
#   entry; when it returns False, every later entry with `recover` is skipped at once with
#   "chat not recoverable after <step>" instead of waiting on its own.
def _takes_name(fn):
    import inspect
    try:
        return len(inspect.signature(fn).parameters) >= 1
    except (TypeError, ValueError):
        return False


def run_plan(plan, run, skip, reset=None, recover=None):
    # The rules are tool/scenario/run_core.py's; an Android entry is a dict in a list, cleanup_for=X is
    # "always, after X was attempted", and a reset failure is ignored.
    table = {}
    for e in plan:
        table[e["name"]] = run_core.entry(
            () if e.get("cleanup_for") else e.get("needs", ()), bool(e.get("dirty")), recover=bool(e.get("recover")),
            **({"always": True, "after_attempt": (e["cleanup_for"],)} if e.get("cleanup_for") else {}))
    out = run_core.run_steps(
        [(e["name"], e["fn"]) for e in plan], table, lambda name, fn: (bool(run(name, fn)), ""), skip,
        reset=(lambda after, passed: reset(after) if _takes_name(reset) else reset()) if reset else None,
        recover=recover, reset_failure="ignore", skip_text="needs {root} failed", ignore_unscheduled=False)
    return out.tri()


ARB_LOCALES = ["intl_ru.arb", "intl_en.arb"]


# purpose: Strings of the given arb keys in every locale the scenario runs in.
def arb_strings(keys, root=None):
    return l10n_core.strings(keys, root, tuple(f[len("intl_"):-len(".arb")] for f in ARB_LOCALES))


# Needle lists per UI concept; the device may run in any supported locale, so
# each lists the strings of the locales the scenario has been seen under.
N_CHAT_LIST = [x + " (" for x in arb_strings(["chats"])]
APP_PKG = "im.barechat"
N_BACK = arb_strings(["chatViewShortcutBackToRooms"])
N_SEND = arb_strings(["send"])
N_ALLOW = ["Разрешить", "Allow"]
N_PUSH_UNAVAILABLE = arb_strings(["pushNotificationsNotAvailable"])
N_OK = arb_strings(["ok"])
N_EDIT = arb_strings(["edit"])
N_REPLY = arb_strings(["reply"])
N_MORE = arb_strings(["more"])
N_SETTINGS = arb_strings(["settings"])
N_EDITING = arb_strings(["chatViewEditingLabel"])
N_REPLYING = arb_strings(["chatViewReplyingToLabel"])
N_ENCRYPTED = arb_strings(["encrypted"])
N_COPY_USER = arb_strings(["memberListCopyUserId"])
N_INVITES_CHIP = arb_strings(["chatListInvitesTooltip"])
# The 48dp popup button of the filter row (tooltip chatListMoreFiltersTooltip); newer builds keep
# Invites, Direct and Groups only in its menu.
N_MORE_FILTERS = arb_strings(["chatListMoreFiltersTooltip"])
N_CLEAR = arb_strings(["clear"])
N_ACCEPT = arb_strings(["accept"])
# "All" filter chip (chatListFilterAll in intl_ru/intl_en); matched exactly, never as a substring.
N_ALL_CHIP = arb_strings(["all"])
# App button that scrolls the chat list to its top (chatListScrollToTopTooltip in intl_ru/intl_en).
N_SCROLL_TO_TOP = arb_strings(["chatListScrollToTopTooltip"])
N_FILTERED_HEADER = ["· Приглашения", "· Invites"]
N_LIST_MENU = ["Фильтры", "Filters", "Ещё", "More options", "Больше", "More"]
N_SEARCH = arb_strings(["search"])
THUMBS_UP = "\U0001F44D"


# purpose: Has the chat list ever been filled by a sync? True when the "Synced ..." status
#   line is in the dump, or at least one room row is (a Button whose text has a name line and
#   a preview line). A dump with only the header and a spinner is the first sync not yet
#   delivered.
N_SYNCED_LINE = ["Синхронизировано", "Synced"]


def list_synced(nodes):
    if find(nodes, N_SYNCED_LINE) is not None:
        return True
    return any(n["cls"] == "Button" and visible(n) and "\n" in (n["desc"] or n["text"]).strip()
               for n in nodes)


# purpose: Fail reason of the invites step when no filter control is found. A list that never
#   synced is its own cause and is named with the seconds waited; otherwise the old reason.
# input: nodes: fresh dump; waited: seconds since the list was first reached.
# output: reason text.
def no_invites_filter_reason(nodes, waited):
    if not list_synced(nodes):
        return "first sync not delivered after %d s" % int(waited)
    return "no pending-invites filter"


# purpose: The Accept button of the invite row of the named room.
# input: nodes: dump; room: wanted room name, or None for the first Accept button.
# output: (button or None, names of the invite rows that have a visible Accept button).
def accept_button_for(nodes, room):
    chosen, names = None, []
    for n in nodes:
        if n["cls"] != "Button" or not visible(n):
            continue
        if not any(w.lower() in (n["text"] + "\n" + n["desc"]).lower() for w in N_ACCEPT):
            continue
        row = invite_row_name(nodes, n)
        names.append(row)
        if chosen is None and (room is None or row == room):
            chosen = n
    return chosen, names


# purpose: Select the pending-invites filter, from the chip in the filter row when it is visible
#   (older builds), else through the "More filters" menu (newer builds). Neither present is a failure.
#   After the menu button is tapped the dump is polled for the fresh Invites entry: up to 4 dumps,
#   1 s before each (the menu animates and the list rebuilds about once a second, so one dump is
#   not enough). If none of those dumps shows ANY fresh node the popup never opened (closed by a
#   rebuild, or every dump came back empty): the menu button is tapped ONE more time and the poll
#   repeated; never a third tap. A menu that opened without an Invites entry is a real defect and
#   returns None at once, with no second tap.
# input: dev with nodes() and tap_node(node); sleep: pause function.
# output: "chip", "menu", or None when neither the chip nor the menu button is in the dump, or the
#   menu opened without an Invites entry, or the menu never opened.
# sideEffects: taps through dev.tap_node (the menu button at most twice, then the entry).
def open_invites_filter(dev, sleep=time.sleep):
    chip = find(dev.nodes(), N_INVITES_CHIP, cls="Button")
    if chip:
        dev.tap_node(chip)
        return "chip"
    before = dev.nodes()
    menu = find(before, N_MORE_FILTERS)
    if not menu:
        return None
    # only a node the open menu added counts: the list header also names Invites while the filter is on
    seen = {(n["desc"], n["text"], n["bounds"]) for n in before}
    for attempt in range(2):
        dev.tap_node(menu)
        opened = False
        for _ in range(4):
            sleep(1)
            fresh = [n for n in dev.nodes() if (n["desc"], n["text"], n["bounds"]) not in seen]
            entry = find(fresh, N_INVITES_CHIP)
            if entry:
                dev.tap_node(entry)
                return "menu"
            if fresh:
                opened = True
                break
        if opened:
            return None
        if attempt == 0:
            again = find(dev.nodes(), N_MORE_FILTERS)
            if not again:
                return None
            menu = again
    return None


# purpose: Turn the Invites filter off: tap the Clear button when present (older builds), else the
#   "All" chip (exact text or description match). "Off" is proven only by TWO consecutive dumps
#   without the Invites list header: a single dump can be stale or partial, including the first one.
#   At most two taps; only the filter is touched, nothing else. When neither Clear nor All is in the
#   dump (a long list scrolled the filter row away) the list is swiped back towards its top, at most
#   6 swipes, stopping as soon as Clear/All is visible.
# input: dev with nodes(), tap_node(node) and adb(*args); sleep: pause function.
# output: "" when the filter is confirmed off, else a failure reason.
# sideEffects: taps through dev.tap_node; up to 6 scroll swipes through dev.adb per attempt.
def clear_invites_filter(dev, sleep=time.sleep):
    low = [n.lower() for n in N_ALL_CHIP]

    def pick_target(ns):
        target = find(ns, N_CLEAR, cls="Button")
        if not target:
            for n in ns:
                if visible(n) and (n["desc"].strip().lower() in low or n["text"].strip().lower() in low):
                    return n
        return target

    def off_confirmed(first):
        # `first` is a dump already taken; a second fresh dump must agree.
        if find(first, N_FILTERED_HEADER):
            return False, first
        sleep(1)
        second = dev.nodes()
        return not find(second, N_FILTERED_HEADER), second

    for attempt in range(2):
        off, ns = off_confirmed(dev.nodes())
        if off:
            return ""
        target = pick_target(ns)
        if not target:
            # a long list (160 invites) is scrolled far away: the app's own scroll-to-top button
            up = find(ns, N_SCROLL_TO_TOP, cls="Button")
            if up:
                dev.tap_node(up)
                sleep(1.2)
                ns = dev.nodes()
                target = pick_target(ns)
        swipes = 0
        while not target and swipes < 6:
            # a long list scrolled the filter row off the top: swipe back towards it
            dev.adb("shell", "input", "swipe", "200", "300", "200", "800", "300")
            swipes += 1
            sleep(1.2)
            ns = dev.nodes()
            target = pick_target(ns)
        if not target:
            return "Invites filter still on and neither a Clear button nor the All chip is on screen"
        dev.tap_node(target)
        sleep(2)
        off, _ = off_confirmed(dev.nodes())
        if off:
            return ""
    return "Invites filter still on after tapping Clear/All twice"


# purpose: Get to the chat list with no list filter active, and prove it. Backs out of an open
#   BareChat screen (back button when shown, else the back key), clears the Invites filter, and returns ""
#   only after TWO consecutive fresh dumps both show the chat list without the filter header.
#   Navigation only: it never repeats an app action. The system back key is NEVER sent on an empty
#   dump (re-dumped after a pause, counts as a try) nor on a screen of another package (launcher):
#   back on the root chat list leaves the app. A foreign screen brings the app to the front with
#   the launcher intent (no force-stop, no data clear) and the reason says the app was not in front.
# input: dev with nodes(), tap_node(node), adb(*args); sleep: pause function; tries: navigation rounds;
#   allow_filter: True when an active Invites filter is acceptable (the invite-accept step needs it).
# output: "" when the chat list is confirmed, else a reason naming what was last seen, e.g.
#   "chat still open (Назад к комнатам)" or "invites filter still on".
# sideEffects: taps the back button or sends the back key (recognised BareChat screens only); may tap
#   Clear/All; may launch the app through monkey when another package is in front.
def ensure_chat_list(dev, sleep=time.sleep, tries=5, allow_filter=False):
    last = "no screen dump taken"
    for _ in range(tries):
        ns = dev.nodes()
        if not ns:
            last = "no screen dump taken"
            sleep(2)
            continue
        pkgs = {n["pkg"] for n in ns if n["pkg"]}
        if pkgs and APP_PKG not in pkgs:
            last = "app was not in front (%s shown); brought back" % ", ".join(sorted(pkgs))
            dev.adb("shell", "monkey", "-p", APP_PKG, "-c", "android.intent.category.LAUNCHER", "1")
            sleep(2)
            continue
        if is_chat_list(ns):
            if find(ns, N_FILTERED_HEADER) and not allow_filter:
                last = clear_invites_filter(dev, sleep) or "invites filter was on, re-checking"
                continue
            again = dev.nodes()
            if is_chat_list(again) and (allow_filter or not find(again, N_FILTERED_HEADER)):
                return ""
            last = "chat list not stable across two dumps"
            continue
        if find(ns, N_BACK):
            last = "chat still open (%s)" % N_BACK[0]
        elif is_login_screen(ns):
            last = "login screen shown instead of the chat list"
        else:
            last = "chat list not shown"
        back = find(ns, N_BACK + ["Назад", "Back"], cls="Button")
        if back:
            dev.tap_node(back)
        else:
            dev.adb("shell", "input", "keyevent", "KEYCODE_BACK")
        sleep(2)
    return last


# purpose: The one way the scenario hides the soft keyboard. Back is sent if and only if the IME is
#   shown (the IME consumes Back while it is up, so the app never sees it). NEVER the escape key
#   (keyevent 111): the app binds Escape in the chat-list search field to "clear the search", so an
#   Escape "hide" erased the query the step had just typed (agent_search, runs 0dccbfcc, d6f6553a).
# input: dev with keyboard_shown(), adb(*args); sleep/now: pause and monotonic clock.
# output: "" when the keyboard is hidden or was not shown; else the reason it is still shown (no retry).
# sideEffects: at most one KEYCODE_BACK through dev.adb; waits at most 1 s for the IME to go.
def hide_keyboard(dev, sleep=time.sleep, now=time.monotonic):
    if not dev.keyboard_shown():
        return ""
    dev.adb("shell", "input", "keyevent", "KEYCODE_BACK")
    _s, hidden = poll_until(dev.keyboard_shown, lambda shown: not shown, now, sleep, 1.0, 0.1)
    return "" if hidden else "the keyboard is still shown 1 s after the back key"


# purpose: Pick the server, username and password fields of the login screen.
#   Keyboard up is dismissed with the back key and the screen dumped again,
#   because the keyboard can push the password field off screen. A field is
#   identified by a resource-id or description naming it, else by order. With
#   fewer than three fields nothing is guessed.
# input: dev with keyboard_shown(), adb(*args), nodes(); sleep: pause function.
# output: (fields dict {server,user,password} or None, reason str naming the
#   fields found: count and bounds, empty when fields were found).
# sideEffects: may send the back key through dev.adb (lib.hide_keyboard).
def login_fields(dev, sleep=time.sleep):
    hide_keyboard(dev, sleep)
    nodes = dev.nodes()
    by_id = {}
    for name, wid in (("server", "homeserver"), ("user", "username"), ("password", "password")):
        hit = [n for n in nodes if n["rid"].split("/")[-1] == LOGIN_IDS[wid]]
        if len(hit) == 1:
            by_id[name] = hit[0]
    if len(by_id) == 3:
        return by_id, ""
    print("login_fields: semantics ids missing (%s); falling back to field text"
          % ", ".join(sorted({"server", "user", "password"} - set(by_id))), file=sys.stderr)
    edits = of_class(nodes, "EditText")
    if len(edits) < 3:
        found =", ".join(str(e["bounds"]) for e in edits) or "none"
        return None, "login needs 3 input fields (server, user, password), found %d: %s" % (len(edits), found)
    keys = (("server", ("server", "homeserver", "host")), ("user", ("user", "login", "name")),
            ("password", ("pass", "pwd")))
    picked = {}
    for name, words in keys:
        hit = [e for e in edits if any(w in (e["rid"] + " " + e["desc"]).lower() for w in words)
               and e not in picked.values()]
        if len(hit) == 1:
            picked[name] = hit[0]
    if len(picked) < 3:
        picked = {"server": edits[0], "user": edits[-2], "password": edits[-1]}
    return picked, ""


# purpose: Is this the login screen (homeserver, user and password fields
#   plus a sign-in button)? Needs no label: three editable fields and a Button.
def is_login_screen(nodes):
    if any(n["rid"].split("/")[-1] == LOGIN_IDS["sign-in"] for n in nodes):
        return True
    return len(of_class(nodes, "EditText")) >= 2 and any(
        n["cls"] == "Button" and visible(n) and n["desc"] in ("Войти", "Sign in", "Log in", "Login")
        for n in nodes)


# purpose: Is the chat list showing (header `Chats (N)`)?
def is_chat_list(nodes):
    return find(nodes, N_CHAT_LIST) is not None and not is_login_screen(nodes)


# purpose: Is a room still only an invite on this screen? True when a chat-list row
#   carries the invitation badge (ПРИГЛАШЕНИЕ / INVITATION), or the invite preview
#   screen (Preview button plus Decline button) is showing. The pending-invites filter
#   chip "Приглашения (N)" does not count: it never contains the badge word.
N_INVITE_BADGE = [x.lower() for x in arb_strings(["chatListInviteBadge"])]  # matched against lowercased text
N_PREVIEW = arb_strings(["previewLabel"])
N_DECLINE = arb_strings(["decline"])


def invite_rows(nodes):
    return len([n for n in nodes if n["cls"] == "Button" and visible(n)
                and any(b in (n["text"] + "\n" + n["desc"]).lower() for b in N_INVITE_BADGE)])


# purpose: Room name of the invite row that holds the given button: the smallest row Button
#   (badge text) whose bounds contain the button's centre; first line of its text. "" if none.
def invite_row_name(nodes, btn):
    cx, cy = center(btn)
    best = None
    for n in nodes:
        if n["cls"] != "Button" or n is btn or not visible(n):
            continue
        if not any(b in (n["text"] + "\n" + n["desc"]).lower() for b in N_INVITE_BADGE):
            continue
        x1, y1, x2, y2 = n["bounds"]
        if x1 <= cx <= x2 and y1 <= cy <= y2:
            if best is None or (x2 - x1) * (y2 - y1) < (best["bounds"][2] - best["bounds"][0]) * (best["bounds"][3] - best["bounds"][1]):
                best = n
    if best is None:
        return ""
    return (best["desc"] or best["text"]).split("\n")[0].strip()


# purpose: True while the named room is still an invite: its row carries the badge, or the
#   invite preview screen is up and shows that name. Other rooms are ignored.
def room_still_invite(nodes, name):
    if not name:
        return True
    for n in nodes:
        if n["cls"] == "Button" and visible(n):
            t = n["desc"] or n["text"]
            if t.split("\n")[0].strip() == name and any(b in t.lower() for b in N_INVITE_BADGE):
                return True
    if find(nodes, N_PREVIEW, cls="Button") is not None:
        return any(n["cls"] != "Button" and (n["text"] or n["desc"]).strip() == name for n in nodes)
    return False


_USER_RE = re.compile(r"bc_[A-Za-z0-9]+_[A-Za-z0-9]+")


# purpose: Replace test user names (bc_<word>_<suffix>) by a placeholder.
def scrub_user_names(text):
    return _USER_RE.sub("<user>", text)


# purpose: Lines of a logcat dump worth keeping for an accept: flutter tag, "accept invite", sync.
def accept_log_lines(text):
    out = [l for l in text.splitlines()
           if "flutter" in l.lower() or "accept invite" in l.lower() or "sync" in l.lower()]
    return scrub_user_names("\n".join(out) + ("\n" if out else ""))


# purpose: Text of an accept logcat evidence file: adb rc/stderr header, keyword lines first,
#   then ALL lines since the tap (last `cap`), user names scrubbed. Never silently empty.
def accept_log_file(rc, stderr, stdout, since, cap=3000):
    out = ["# adb rc=%s since=%s" % (rc, since)]
    out += ["# adb stderr: " + l for l in (stderr or "").splitlines()]
    lines = (stdout or "").splitlines()
    if not lines:
        if rc == 0:
            out.append("# logcat returned no lines")
    else:
        # Keyword lines come from the whole window (the login's first sync round is early in it);
        # the cap applies to each section on its own.
        kw = [l for l in lines if "flutter" in l.lower()
              or "accept invite" in l.lower() or "sync" in l.lower()]
        if len(kw) > cap:
            out.append("# keyword lines truncated to last %d of %d" % (cap, len(kw)))
            kw = kw[-cap:]
        if len(lines) > cap:
            out.append("# truncated to last %d of %d lines" % (cap, len(lines)))
            lines = lines[-cap:]
        out.append("# keyword lines (flutter/accept invite/sync): %d" % len(kw))
        out += kw
        out.append("# all lines since the tap: %d" % len(lines))
        out += lines
    return scrub_user_names("\n".join(out) + "\n")


_ROUND_RE = re.compile(r"sync round end first=(true|false) round=\d+ outcome=\w+")
_INV_RE = re.compile(r"\binv=(\d+)")
_ECHO_RE = re.compile(r"\becho=(\d+)")


# purpose: One numbers-only line about the core's /sync rounds in a logcat text: round count,
#   invited rooms per round, echo count per round, failed rounds. Repeated lines count once
#   (the evidence file lists keyword lines twice). Nothing of the log text is copied.
def sync_rounds_summary(logcat_text, cap=30):
    seen, inv, echo, first_inv, errors = set(), [], [], "n/a", 0
    for line in (logcat_text or "").splitlines():
        m = _ROUND_RE.search(line)
        if not m or line in seen:
            continue
        seen.add(line)
        mi = _INV_RE.search(line)
        if not mi:  # a failed or ended round carries no shape
            errors += 1
            continue
        inv.append(int(mi.group(1)))
        me = _ECHO_RE.search(line)
        echo.append(int(me.group(1)) if me else 0)
        if m.group(1) == "true" and first_inv == "n/a":
            first_inv = mi.group(1)
    if not inv and not errors:
        return " sync_rounds=0 (no core round line in logcat)"
    n = len(inv)
    cut = " (last %d of %d)" % (cap, n) if n > cap else ""
    return " sync_rounds=%d%s first_inv=%s inv_per_round=%s echo_per_round=%s errors=%d" % (
        n, cut, first_inv, ",".join(map(str, inv[-cap:])), ",".join(map(str, echo[-cap:])), errors)


# purpose: Membership word from a member-state GET: the event's own value, "none" on 404.
def membership_value(status, body):
    if status == 404:
        return "none"
    return str((body or {}).get("membership") or "unknown")


# purpose: Text of the peer-side evidence file of a failed accept: one `<room name>: <membership>`
#   line per room, from (name, membership or None) pairs; None = the peer could not read it.
def accept_fail_peer_text(pairs):
    if not pairs:
        return "# peer view of the phone user's membership: no invited room known to the scenario\n"
    return scrub_user_names("".join("%s: %s\n" % (n, m or "unavailable") for n, m in pairs))


def accept_ok(nodes, accepted, want):
    if accepted != want:
        return False
    return not (want == 1 and invite_pending(nodes))


def invite_pending(nodes):
    if find(nodes, N_INVITE_BADGE, cls="Button") is not None:
        return True
    return (find(nodes, N_PREVIEW, cls="Button") is not None
            and find(nodes, N_DECLINE, cls="Button") is not None)


# purpose: Is a chat open (back button plus composer field)?
def is_room_open(nodes):
    return find(nodes, N_BACK) is not None and len(of_class(nodes, "EditText")) >= 1


# purpose: Is `text` shown as a message (Button/View description)?
def message_visible(nodes, text):
    return any(text in n["desc"] and visible(n) and n["cls"] in ("Button", "View") for n in nodes)


# purpose: Number of visible nodes that carry `text` as a message body.
def message_count(nodes, text):
    return sum(1 for n in nodes if visible(n) and n["cls"] == "Button" and text in n["desc"])


# purpose: Is `text` shown as an encrypted message (message node that also
#   carries the encrypted marker)?
def encrypted_message_visible(nodes, text):
    for n in nodes:
        if visible(n) and text in n["desc"] and any(e in n["desc"] for e in N_ENCRYPTED):
            return True
    return False


# purpose: Is a reaction with `emoji` shown on a message?
def reaction_visible(nodes, emoji):
    return any(visible(n) and emoji in n["desc"] and ("react" in n["desc"].lower() or "реакц" in n["desc"].lower())
               and not n["desc"].startswith(("Реагировать", "React:", "React "))
               for n in nodes)


# purpose: Is a dump a blind one: the fetch returned an empty list (the dump
#   itself failed, e.g. "could not get idle state"), so the screen was never read.
def blind_dump(dump):
    return isinstance(dump, list) and dump == []


# purpose: Poll screen dumps until `check` accepts one, for at most `timeout_s`
#   seconds from `start` (the moment of the action). `fetch` returns a dump,
#   `now` the clock, `sleep` waits. The first dump is taken at once. A blind
#   poll (`blind(dump)` true, default: an empty list) says nothing about the
#   screen: `check` is not asked and it is not a "read screen without the
#   change" (a "gone" check on an empty dump would pass by itself).
# input: polls: optional list, gets one (t, is_blind, error_text) per poll;
#   error: optional callable giving the last dump error text of the device.
# output: (found, last_without, first_with, last_dump): the interval in seconds
#   since `start` in which the change appeared (last_without is the time of the
#   last READ poll without it, 0.0 when the very first dump already had it),
#   or found False with first_with the elapsed time at the last dump.
def poll_dumps(fetch, check, now, sleep, start, timeout_s, interval_s=1.0,
               blind=blind_dump, polls=None, error=None):
    last_without = 0.0
    while True:
        dump = fetch()
        t = now() - start
        is_blind = bool(blind(dump))
        if polls is not None:
            polls.append((t, is_blind, (error() if error and is_blind else "")))
        if not is_blind and check(dump):
            return True, last_without, t, dump
        if not is_blind:
            last_without = t
        if t >= timeout_s:
            return False, last_without, t, dump
        sleep(interval_s)


# purpose: Words for a poll_dumps result, for the evidence column.
def poll_text(found, lo, hi, what):
    if found:
        return "%s shown after %.1f-%.1fs" % (what, lo, hi)
    return "%s not shown within %.1fs" % (what, hi)


# purpose: Latency limit of a step in milliseconds: the env value when it is a
#   positive integer, else the default (a bad value never disables the limit).
# input: env: mapping; name: variable; default_ms: int. output: int ms.
def latency_limit_ms(env, name, default_ms):
    raw = str(env.get(name, "")).strip()
    if raw.isdigit() and int(raw) > 0:
        return int(raw)
    return default_ms


# purpose: Measure when a screen condition starts to hold, and tell a late
#   arrival from a loss and from an unreadable screen. Polls up to limit_s, then
#   (without changing the verdict) up to late_s more to see whether it came
#   after all. No retries: one pass. Blind polls (see poll_dumps) are no answer
#   from the app: a delay over the limit is "late" only when a READ poll without
#   the change was taken at or after the limit; when every poll after the last
#   read one (up to the first read poll that has it) was blind, the window that
#   decides the verdict could not be read and the sample is inconclusive.
# input: fetch/check/now/sleep/start as poll_dumps; limit_s, late_s: seconds;
#   blind/error as poll_dumps; info: optional dict, filled with `status`
#   (seen | never | inconclusive | unreadable), `blind_polls`, `read_polls`,
#   `last_error`.
# output: (delay_ms, last screen dump); delay_ms is None when never seen or
#   when the status is inconclusive/unreadable (no usable delay).
def measure_latency(fetch, check, now, sleep, start, limit_s, late_s,
                    blind=blind_dump, error=None, info=None):
    polls = []
    found, lo, hi, dump = poll_dumps(fetch, check, now, sleep, start, limit_s,
                                     blind=blind, polls=polls, error=error)
    if not found and late_s > 0:
        found, lo, hi, dump = poll_dumps(fetch, check, now, sleep, start, limit_s + late_s,
                                         blind=blind, polls=polls, error=error)
    blinds = [p for p in polls if p[1]]
    reads = [p for p in polls if not p[1]]
    errs = [p[2] for p in blinds if p[2]]
    status = "seen" if found else "never"
    if blinds and not reads:
        status = "unreadable"
    elif blinds:
        if found and hi > limit_s and lo < limit_s:
            status = "inconclusive"   # lo is the last read poll without it; all after it were blind
            if not any(lo <= p[0] < hi for p in blinds):
                status = "seen"      # a slow gap between two read polls, not a blind window
        elif not found and lo < limit_s:
            status = "inconclusive"   # nothing read at or after the limit
    if info is not None:
        info.update(status=status, blind_polls=len(blinds), read_polls=len(reads),
                    last_error=errs[-1] if errs else "")
    if status in ("inconclusive", "unreadable"):
        return None, dump
    return (int(round(hi * 1000)) if found else None), dump


# purpose: Honest words for a blind-aware latency sample that is not a measured
#   delay: the screen could not be read, which says nothing about the app.
# input: info: the dict filled by measure_latency; limit_ms; what: subject;
#   load: host load text. output: note, or "" when the status is seen/never.
def blind_note(info, limit_ms, what, load="-"):
    st = (info or {}).get("status")
    n, err = info.get("blind_polls", 0) if info else 0, (info or {}).get("last_error") or "-"
    if st == "unreadable":
        return ("%s: screen unreadable: %d blind poll(s), last dump error: %s "
                "(host load %s) - not judged as app latency" % (what, n, err, load))
    if st == "inconclusive":
        return ("%s: %d blind poll(s) (no dump taken, last dump error: %s) covered the time around the "
                "limit of %d ms, host load %s - dump failures, not app latency" % (what, n, err, limit_ms, load))
    return ""


# purpose: Verdict and words for a measured delay against its limit.
# input: delay_ms: int or None (never seen); limit_ms: int; what: subject text;
#   verb: `shown` or `gone`. output: (ok, note). Three texts: in time (measured
#   delay and limit), late (measured delay and limit, "late"), never seen
#   ("loss: not seen within <limit> ms").
def latency_verdict(delay_ms, limit_ms, what, verb="shown"):
    if delay_ms is not None and delay_ms <= limit_ms:
        return True, "%s %s after %d ms (limit %d ms)" % (what, verb, delay_ms, limit_ms)
    if delay_ms is None:
        return False, "%s loss: not seen within %d ms, not seen later either" % (what, limit_ms)
    return False, "%s not %s within %d ms, %s late after %d ms" % (what, verb, limit_ms, verb, delay_ms)


# purpose: Host load average text for the latency line.
# input: path: loadavg file (injected by tests). output: first field with two
#   decimals, or `-` when the file is unreadable or malformed.
def host_load(path="/proc/loadavg"):
    v = host_load_value(path)
    return "-" if v is None else "%.2f" % v


# START_LATENCY_HONESTY
# purpose: Host load average as a float for comparisons.
# input: path: loadavg file (injected by tests). output: float of the first
#   field, or None when the file is unreadable or malformed.
def host_load_value(path="/proc/loadavg"):
    try:
        with open(path) as f:
            return float(f.read().split()[0])
    except (OSError, ValueError, IndexError):
        return None


# purpose: Sleep until the host load drops under `threshold`, at most `cap_s`;
#   returns the seconds actually waited. The scenario host also builds the app:
#   one dump cycle under that load can outrun a step budget by itself, so a
#   sample taken on a busy host re-measures the noise, not the app.
# input: threshold: load to wait for; cap_s: maximum wait; sleep/now: injectable
#   clock; path: loadavg file (injected by tests).
# output: seconds waited.
def wait_host_load(threshold, cap_s, sleep=time.sleep, now=time.monotonic, path="/proc/loadavg"):
    start = now()
    while now() - start < cap_s:
        v = host_load_value(path)
        if v is not None and v < threshold:
            break
        sleep(5)
    return now() - start


# purpose: Is a latency number unusable as app latency: the state was already
#   present at the FIRST poll and that single poll took longer than the limit —
#   the budget was spent inside the dump cycle, so "not shown within the limit"
#   was never observed.
# input: first_poll: the passing poll was the first fetch; delay_ms/limit_ms.
# output: True when the measurement cannot tell app latency from dump cost.
def latency_inconclusive(first_poll, delay_ms, limit_ms):
    return bool(first_poll) and delay_ms is not None and delay_ms > limit_ms


# purpose: Honest words for an inconclusive latency measurement: name the dump
#   overhead and the host load instead of claiming a late appearance.
# input: delay_ms/limit_ms: the poll cycle time and the limit; what: subject
#   text; load: host load text.
# output: note text.
def inconclusive_note(delay_ms, limit_ms, what, load="-"):
    return ("%s was already shown at the first poll, and that poll itself took %d ms "
            "(limit %d ms, host load %s) — dump overhead, not app latency") % (what, delay_ms, limit_ms, load)


# END_LATENCY_HONESTY


# purpose: Machine-readable latency line for the build journal.
# input: load: load text, or None to read the host's now.
# output: `DELAY <step> <delay_ms|-> <limit_ms> load=<x.xx|->`; `-` delay means never seen.
def latency_line(step, delay_ms, limit_ms, load=None):
    if load is None:
        load = host_load()
    return "DELAY %s %s %d load=%s" % (step, "-" if delay_ms is None else str(delay_ms), limit_ms, load)


# purpose: Is the composer in edit mode showing `old` as the text being edited?
def edit_mode(nodes, old):
    return any(visible(n) and any(e in n["desc"] for e in N_EDITING) and old in n["desc"] for n in nodes)


# purpose: Is the composer in reply mode quoting `quoted`?
def reply_mode(nodes, quoted):
    return any(visible(n) and any(e in n["desc"] for e in N_REPLYING) and quoted in n["desc"] for n in nodes)


# purpose: Is the settings screen showing (own user id row)?
def settings_visible(nodes, user_prefix):
    return any(visible(n) and any(c in n["desc"] for c in N_COPY_USER) and user_prefix in n["desc"] for n in nodes)


# purpose: Is the system notification-permission dialog showing?
def allow_dialog(nodes):
    return find(nodes, N_ALLOW, cls="Button") is not None and any(
        "BareChat" in n["text"] and visible(n) for n in nodes)


# purpose: Is the in-app "push unavailable" dialog showing?
def push_unavailable_dialog(nodes):
    return find(nodes, N_PUSH_UNAVAILABLE) is not None


N_DENY = ["Запретить", "Не разрешать", "Don't allow", "Don’t allow"]
N_NO_MESSAGES = arb_strings(["noMessagesYet"])
N_REACT_CHIP = ["реакц", "react"]


# purpose: Is a system permission prompt on screen (any node owned by the
#   platform permission controller package)? A re-ask of an already declined
#   permission shows up here even when its texts differ by locale.
def permission_prompt(nodes):
    return any("permissioncontroller" in n.get("pkg", "").lower() for n in nodes)


# purpose: The deny button of the system permission prompt, by resource id first
#   (locale independent), by label second. output: node or None.
def deny_button(nodes):
    for n in nodes:
        if visible(n) and n["rid"].split("/")[-1] in ("permission_deny_button", "permission_deny_and_dont_ask_again_button"):
            return n
    return find(nodes, N_DENY, cls="Button")


# purpose: Identifier of the post-login "Your recovery key" dialog's Close action. The dialog is
#   the shared revealable-secret one (lib/barechat/ui/history_backup_prompt.dart passes
#   DialogIds.recoveryClose), so the id names this dialog and not the access-token one.
# input: none (generated from schema/barechat.xml). output: the Semantics identifier the dump
#   carries as resource-id.
# sideEffects: none.
RECOVERY_CLOSE_ID = SEMANTICS_IDS["dialog"]["recovery-close"]


# purpose: Is the post-login recovery-key dialog on screen? Its Close action is the dialog's
#   only identified node, so its presence is the dialog's presence.
# input: nodes: a fresh uiautomator dump (parse_dump list).
# output: the Close node, or None when the dialog is absent.
# sideEffects: none.
def recovery_key_dialog(nodes):
    return recovery_close_button(nodes)


# purpose: The dialog's Close action, by Semantics identifier; never by its localised label.
# input: nodes: the dump showing the recovery dialog.
# output: the Close node, or None when it is not on screen.
# sideEffects: none.
def recovery_close_button(nodes):
    return node_by_id(nodes, RECOVERY_CLOSE_ID)


# purpose: Dismiss the recovery-key dialog with Close so the post-login walk reaches the list;
#   the key is never copied or revealed.
# input: dev with tap_node(node); nodes: the current dump; sleep: pause after the tap.
# output: (True, "") after one Close tap, else (False, reason).
# sideEffects: one tap on the Close node and one sleep.
def close_recovery_key_dialog(dev, nodes, sleep=time.sleep):
    btn = recovery_close_button(nodes)
    if btn is None:
        return False, "close button not found"
    dev.tap_node(btn)
    sleep(1)
    return True, ""


# purpose: Verdict of one cold start from everything the dumps showed during it.
# input: reached_list: chat list was shown; push_dialog / permission: a dump
#   at any moment showed the in-app dialog / the system prompt;
#   first: this is the first start after sign-in (dialogs allowed there);
#   blind_polls / read_polls: polls where no dump was taken (accessibility not
#   idle) vs polls where the screen was read and showed no list.
# output: (ok, reason).
def cold_start_verdict(reached_list, push_dialog, permission, first, blind_polls=0, read_polls=0):
    # A blind poll (every dump rejected, accessibility never idle) says nothing
    # about the screen and must not be worded as "the list is absent"; only a
    # taken dump can claim that (measured: 8 blind polls over 100 s in a run
    # where the capture right after the window showed the full list).
    if not reached_list and read_polls == 0 and blind_polls:
        return False, ("chat list not observed: %d poll(s), every dump rejected with "
                       "\"could not get idle state\", the screen was never read" % blind_polls)
    seen = [w for w, f in (("push-unavailable dialog", push_dialog), ("system permission prompt", permission)) if f]
    if first:
        if not reached_list:
            return False, "chat list not reached"
        return True, ("shown on first start: " + ", ".join(seen)) if seen else ""
    if seen:
        return False, "shown again on a later cold start: " + ", ".join(seen)
    if not reached_list:
        if read_polls:
            return False, "chat list not reached (%d screen read(s) showed no list%s)" % (
                read_polls, ", %d poll(s) blind" % blind_polls if blind_polls else "")
        return False, "chat list not reached"
    return True, ""


# purpose: Does the chat-list row of the room show the last message text rather
#   than the empty-room placeholder? output: (ok, reason); reason names what
#   the row showed (room row text only, no secrets).
def room_preview(nodes, room_name, last_text):
    row = None
    for n in nodes:
        if n["cls"] == "Button" and visible(n) and room_name in n["desc"]:
            row = n
            break
    if row is None:
        return False, "room row not in the list"
    x1, y1, x2, y2 = row["bounds"]
    # A row cut by the list edge keeps only its title line in the row box: the
    # preview node below it is outside the box and reads as empty. That is a
    # frame problem, not an app answer: the caller scrolls and looks again.
    full = max([r["bounds"][3] - r["bounds"][1] for r in nodes
                if r["cls"] == "Button" and r["rid"].endswith("room-row") and visible(r)] or [0])
    if full and (y2 - y1) < full * 0.9:
        return False, "room row is clipped at the list edge (%d of %d px), preview not in view" % (y2 - y1, full)
    # The preview is its own node laid over the row's box, not part of the row button.
    shown = "\n".join(n["desc"] + "\n" + n["text"] for n in nodes if visible(n)
                      and n["bounds"][0] >= x1 and n["bounds"][1] >= y1 and n["bounds"][2] <= x2 and n["bounds"][3] <= y2)
    if last_text in shown:
        return True, ""
    if any(m in shown for m in N_NO_MESSAGES):
        return False, "row shows the no-messages placeholder instead of the last message"
    return False, "row does not show the last message: %s" % shown.strip()[:80].replace("\n", " | ")


N_OWN_SENDER = arb_strings(["you"])
N_META_LINE = ["Зашифровано", "Encrypted", "Отправлено", "Sent", "Доставлено", "Delivered",
               "Прочитано", "Read", "Параметры", "Options", "Нажмите", "Tap", "Редактировано", "Edited"]


# purpose: Number of visible own message bubbles that carry no text of their own:
#   the first line names the own sender and every other line is only status or
#   hint (encrypted, sent, delivered, tap for details). A reaction that was stored
#   as a message shows up as exactly this.
def empty_own_bubbles(nodes):
    n = 0
    for node in nodes:
        if not visible(node) or node["cls"] != "Button":
            continue
        lines = [x.strip() for x in node["desc"].split("\n") if x.strip()]
        if len(lines) < 2 or lines[0] not in N_OWN_SENDER:
            continue
        if all(any(m.lower() in x.lower() for m in N_META_LINE) for x in lines[1:]):
            n += 1
    return n


# purpose: What the server shows for one sender in a room's raw /messages chunk.
# input: chunk: list of raw events; sender_user: localpart of the sender.
# output: (plain_reactions, encrypted_from_sender, other_plain_from_sender):
#   events of type m.reaction (must be 0 in an encrypted room), events of type
#   m.room.encrypted from the sender, and other cleartext events of the sender.
def raw_summary(chunk, sender_user):
    mine = [e for e in chunk if str(e.get("sender", "")).startswith("@" + sender_user + ":")]
    plain_react = sum(1 for e in chunk if e.get("type") == "m.reaction")
    enc = sum(1 for e in mine if e.get("type") == "m.room.encrypted")
    other = sum(1 for e in mine if e.get("type") not in ("m.room.encrypted", "m.reaction")
                and e.get("type", "").startswith("m.room.message"))
    return plain_react, enc, other


# purpose: Count decrypted reaction events from a sender in a console timeline.
def reactions_from(events, sender_user):
    return sum(1 for e in events if e.get("type") == "m.reaction"
               and str(e.get("sender", "")).startswith("@" + sender_user + ":"))


# purpose: Read the counters out of a peer `raw` summary line.
# output: dict of ints or None when the line is not a raw summary.
def parse_raw_line(line):
    m = re.search(r"plain_reactions=(\d+) encrypted_from_sender=(\d+)", line or "")
    if not m:
        return None
    return {"plain_reactions": int(m.group(1)), "encrypted_from_sender": int(m.group(2))}


# purpose: One line per room event for failure evidence: type, sender, event_id. Never the
#   body or any other content field. output: text, one event per line, newest first as given.
def raw_list_text(chunk):
    out = ["%s %s %s" % (e.get("type", "-"), e.get("sender", "-"), e.get("event_id", "-")) for e in chunk]
    return "\n".join(out) + ("\n" if out else "")


# purpose: Text of an app-log evidence file: last `cap` lines, user names scrubbed, every line
#   that could carry a token or password dropped (and counted in the header).
def app_log_evidence(stdout, rc=0, stderr="", cap=2000):
    bad = ("access_token", "password", "authorization", "bearer", "secret")
    lines = [l for l in (stdout or "").splitlines() if not any(w in l.lower() for w in bad)]
    dropped = len((stdout or "").splitlines()) - len(lines)
    out = ["# adb rc=%s; %d line(s) with secret words dropped" % (rc, dropped)]
    out += ["# adb stderr: " + l for l in (stderr or "").splitlines()]
    if len(lines) > cap:
        out.append("# truncated to last %d of %d lines" % (cap, len(lines)))
        lines = lines[-cap:]
    if not lines:
        out.append("# logcat returned no lines")
    return scrub_user_names("\n".join(out + lines) + "\n")


# purpose: Text of the peer-side evidence file of a failed step: for each peer call its arguments,
#   exit code, stdout and stderr. Lines with a secret word are dropped, every value in `secrets`
#   (passwords the run holds) is replaced, user names are scrubbed. calls: (args, rc, out, err).
def peer_calls_file(calls, secrets=(), cap=400):
    bad = ("access_token", "password", "authorization", "bearer", "secret")
    out = []
    dropped = 0
    for args, rc, so, se in calls:
        out.append("# peer %s rc=%s" % (" ".join(str(a) for a in args), rc))
        for tag, text in (("stdout", so), ("stderr", se)):
            lines = (text or "").splitlines()
            keep = [l for l in lines if not any(w in l.lower() for w in bad)]
            dropped += len(lines) - len(keep)
            if len(keep) > cap:
                out.append("# %s truncated to last %d of %d lines" % (tag, cap, len(keep)))
                keep = keep[-cap:]
            out += ["%s: %s" % (tag, l) for l in keep]
    text = "\n".join(out + ["# %d line(s) with secret words dropped" % dropped]) + "\n"
    for sec in sorted({x for x in secrets if x}, key=len, reverse=True):
        text = text.replace(sec, "<secret>")
    return scrub_user_names(text)


# purpose: Values of the peer environment that are secrets (names with password, secret, token or key).
def peer_env_secrets(env):
    return [v for k, v in (env or {}).items()
            if isinstance(v, str) and len(v) >= 4
            and any(w in k.lower() for w in ("pass", "secret", "token", "key"))]


# purpose: The measured cause of a failed peer/console call, for a step's failure reason: "rc=N: <cause>".
#   cause = the JSON `error` of the last JSON stdout line, else of the last JSON in a `--- stdout` section of
#   console notes inside stderr, else the helper's last ` FAIL` stdout line, else the last non-log stderr
#   line, else the last stdout line. Secrets (peer env values from peer_env_secrets) become <secret>, sy[td]_ matrix
#   tokens <T>; the cause is cut to 200 chars. Same contract as tool/windows/stand_media.py `_cause`
#   (not imported: tool/windows is not on this package's path and may not be edited from here).
# input: rc (int or None), stdout, stderr (str), secrets (iterable of str). output: str.
def peer_cause(rc, stdout, stderr, secrets=()):
    lines = [x.strip() for x in (stdout or "").splitlines() if x.strip()]
    cause = _json_cause(lines) or _console_note_cause(stderr)
    if not cause:
        fails = [x for x in lines if " FAIL" in x]
        cause = (fails[-1] if fails else "") or _stderr_cause(stderr) or (lines[-1] if lines else "")
    cause = str(cause)
    for sec in secrets:
        if sec:
            cause = cause.replace(sec, "<secret>")
    cause = re.sub(r"sy[td]_[A-Za-z0-9_]+", "<T>", cause)[:200]
    return ("rc=%s" % rc if rc is not None else "") + (": " if rc is not None and cause else "") + cause


# purpose: The cause out of the last JSON object line of `lines` (stripped), "" if none.
def _json_cause(lines):
    for ln in reversed(lines):
        if ln.startswith("{"):
            try:
                v = json.loads(ln)
            except ValueError:
                continue
            if isinstance(v, dict):
                return v.get("error") or v.get("last_error") or _json_brief(v)
    return ""


# purpose: The console tool's own JSON verdict inside the stderr notes peer.py console() writes: the
#   lines between a `--- stdout` marker and the next `--- stderr` marker; the last JSON found wins.
def _console_note_cause(stderr):
    cause = ""
    inside = False
    block = []
    for raw in (_ANSI.sub("", x).strip() for x in (stderr or "").splitlines()):
        if raw == "--- stdout":
            inside, block = True, []
        elif raw.startswith("--- stderr") or raw.startswith("--- (stderr"):
            if inside:
                cause = _json_cause(block) or cause
            inside, block = False, []
        elif inside and raw:
            block.append(raw)
    if inside:
        cause = _json_cause(block) or cause
    return cause


# purpose: A compact description of a result JSON that has no error key: `queued local_id=<id>` for a
#   queued send, else `k=v` pairs. output: str (may be empty for an empty dict).
def _json_brief(v):
    parts = ["%s=%s" % (k, v[k]) for k in v if k != "queued"]
    if v.get("queued"):
        parts.insert(0, "queued")
    return " ".join(parts)


_ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
_TRACING = re.compile(r"^\d{4}-\d\d-\d\dT[\d:.]+Z?\s+(INFO|WARN|DEBUG|TRACE|ERROR)\b")


# purpose: The cause out of a stderr text: ANSI stripped, tracing INFO/WARN/DEBUG/TRACE lines skipped.
#   Prefers the last non-log line (a panic) or ERROR line, whichever comes last; if only skipped log lines
#   remain, the last line. output: str.
def _stderr_cause(stderr):
    errs = [_ANSI.sub("", x).strip() for x in (stderr or "").splitlines()]
    errs = [x for x in errs if x]
    keep = []
    for x in errs:
        m = _TRACING.match(x)
        if not m or m.group(1) == "ERROR":
            keep.append(x)
    if keep:
        return keep[-1]
    return errs[-1] if errs else ""


# purpose: Condense `dumpsys package` lines of the notification permission.
# output: e.g. `granted=false flags=USER_SET|USER_SENSITIVE_WHEN_DENIED`, or
#   `absent` when the permission is not listed.
def notif_flags(text):
    for line in text.splitlines():
        if "POST_NOTIFICATIONS" in line and "granted=" in line:
            g = re.search(r"granted=(\w+)", line)
            f = re.search(r"flags=\[([^\]]*)\]", line)
            fl = "|".join((f.group(1).split() if f else [])) or "none"
            return "granted=%s flags=%s" % (g.group(1) if g else "?", fl)
    return "absent"


# purpose: Keep only barechat/sync log lines and drop anything that could carry
#   a secret. output: text.
def filter_log(text):
    out = []
    for line in text.splitlines():
        low = line.lower()
        if "barechat" not in low and "sync" not in low:
            continue
        if any(w in low for w in ("access_token", "password", "authorization", "bearer", "secret")):
            continue
        out.append(line)
    return "\n".join(out) + ("\n" if out else "")


# purpose: First pid out of `pidof` output; "" when the process is absent.
def parse_pid(text):
    m = re.search(r"\d+", text or "")
    return m.group(0) if m else ""


# purpose: Lines of a logcat dump that show the app process dying: a fatal
#   exception or a native crash signal. A match is a crash, whatever else is alive.
def crash_lines(text):
    pats = ("fatal exception", "fatal signal", "sigsegv", "sigabrt", "sigbus", "backtrace:")
    return [l.strip()[:160] for l in (text or "").splitlines() if any(p in l.lower() for p in pats)]


# purpose: Does the screen show the system crash window ("... has stopped" / "isn't responding")?
def crash_window(nodes):
    needles = ("keeps stopping", "has stopped", "isn't responding", "постоянно останавлива",
               "перестало работать", "не отвечает")
    return any(visible(n) and any(x in (n["text"] + " " + n["desc"]).lower() for x in needles) for n in nodes)


# purpose: The own-reaction chip: a visible button with `emoji` that reads as a reaction.
#   Once a message has a reaction its node is a plain view, so the chip is looked up on
#   its own, not through the message.
def own_reaction_chip(nodes, emoji):
    c = [n for n in nodes if n["cls"] == "Button" and reaction_visible([n], emoji)]
    return c[0] if c else None


SETUP = "setup: "


# purpose: Reason text for a step that could not perform its action (not an app failure).
def setup_failure(why):
    return SETUP + why


# purpose: Is a step reason a setup failure rather than an app failure?
def is_setup_failure(reason):
    return reason.startswith(SETUP)


# purpose: Must the app be brought back after the redact step? True when the process
#   is gone or was replaced, or the log shows a crash; the verdict itself is not changed.
def needs_recovery(pid_before, pid_after, log):
    b, a = parse_pid(pid_before), parse_pid(pid_after)
    return (not a) or a != b or bool(crash_lines(log))


# purpose: Verdict of the redact-reaction step. pid_before/pid_after: pidof output
#   taken before and after; log: logcat dump since the step began; nodes: dump after.
# output: (ok, reason).
def redact_alive_verdict(pid_before, pid_after, log, nodes, still_shown):
    b, a = parse_pid(pid_before), parse_pid(pid_after)
    bad = []
    if not b:
        bad.append("no process before the redact")
    elif not a:
        bad.append("process died (was pid %s)" % b)
    elif a != b:
        bad.append("process restarted (pid %s -> %s)" % (b, a))
    cl = crash_lines(log)
    if cl:
        bad.append("crash in log: " + cl[0])
    if crash_window(nodes):
        bad.append("crash window on screen")
    if still_shown:
        bad.append("reaction still shown after redact")
    return (not bad), "; ".join(bad) if bad else "pid %s alive, no crash in log" % a


# purpose: Summary of repeated deliveries. rows: (delay_seconds or None for
#   not delivered within the window, later_delay or None).
# output: `k/N delivered delays=..s,.. late=..`.
def repeat_summary(rows):
    k = sum(1 for d, _ in rows if d is not None)
    delays = ",".join("%.0fs" % d if d is not None else "none" for d, _ in rows)
    late = ",".join(("%.0fs" % x) if x is not None else "never" for d, x in rows if d is None) or "-"
    return "%d/%d delivered delays=%s late=%s" % (k, len(rows), delays, late)


# One directory per run: run-<mode>-<UTC stamp>-<pid> under a parent taken from
# the environment. A run is built in a temporary sibling and moved into its own
# directory at the end, also when the run fails; nothing of an earlier run is
# read, overwritten or removed, and a crashed driver leaves no directory
# behind. The run journal scenario.log is written into the same directory.
MODES = ("release", "capture")
RUN_PREFIX = "run-"
JOURNAL_NAME = "scenario.log"


def out_parent(environ):
    parent = environ.get("SCENARIO_OUT_DIR", "")
    if not parent:
        raise SystemExit("scenario: SCENARIO_OUT_DIR is required (parent of run-<mode>-<stamp>-<pid>), not set")
    return parent


def begin_run(parent):
    os.makedirs(parent, exist_ok=True)
    work = os.path.join(parent, ".work-%d" % os.getpid())
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    os.chmod(work, 0o700)
    return work


def discard_run(work):
    shutil.rmtree(work, ignore_errors=True)


def run_dir_name(mode, stamp, pid):
    if mode not in MODES:
        raise ValueError("unknown mode %r" % (mode,))
    return "%s%s-%s-%d" % (RUN_PREFIX, mode, stamp, pid)


def commit_run(parent, work, mode, stamp=None):
    if stamp is None:
        stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    final = os.path.join(parent, run_dir_name(mode, stamp, os.getpid()))
    if os.path.lexists(final):
        raise FileExistsError("scenario: run directory already exists: %s" % final)
    os.rename(work, final)
    return final


# START_RUN_JOURNAL
# purpose: The run journal: every line the scenario driver prints also lands in
#   scenario.log inside the run's own directory, so a run directory is
#   self-contained (journal, steps.tsv, evidence).
# input: text written to the wrapper; the wrapped stream stays the output.
# output: every write goes to both the file and the wrapped stream.
# sideEffects: opens the file for appending; close() flushes and closes it.
# END_RUN_JOURNAL
class Tee:
    def __init__(self, path, stream):
        self.file = open(path, "a", encoding="utf-8")
        self.stream = stream

    def write(self, text):
        self.stream.write(text)
        return self.file.write(text)

    def flush(self):
        self.stream.flush()
        self.file.flush()

    def close(self):
        try:
            self.file.flush()
        finally:
            self.file.close()


def journal_file(work):
    return os.path.join(work, JOURNAL_NAME)


# START_DEVICE_LOCK
# purpose: One scenario run at a time per device: an exclusive flock on a file
#   whose path comes from SCENARIO_DEVICE_LOCK (required, no default); the
#   holder writes its pid and a short description into that file.
# input: env: mapping with SCENARIO_DEVICE_LOCK and optional SCENARIO_LOCK_WAIT
#   (seconds, default 0 = refuse at once, else wait at most that long).
# output: lock_config -> (path, wait, error); acquire_lock -> (fd, None) or
#   (None, "device busy: lock <path> held by pid N (<what>)"); release_lock.
# sideEffects: creates the lock file; writes the holder line into it.
# END_DEVICE_LOCK
def lock_config(env):
    path = env.get("SCENARIO_DEVICE_LOCK", "")
    if not path:
        return None, 0, "scenario: env SCENARIO_DEVICE_LOCK is not set"
    raw = env.get("SCENARIO_LOCK_WAIT", "") or "0"
    try:
        wait = float(raw)
        if wait < 0:
            raise ValueError(raw)
    except ValueError:
        return None, 0, "scenario: SCENARIO_LOCK_WAIT must be a number of seconds, got %r" % raw
    return path, wait, None


def lock_holder(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            text = f.read().strip()
    except OSError:
        text = ""
    pid, _, what = text.partition(" ")
    if not pid.isdigit():
        return "?", text or "unknown run"
    return pid, what or "unknown run"


def acquire_lock(path, wait, what, sleep=time.sleep, clock=time.monotonic):
    fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o644)
    deadline = clock() + wait
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except OSError:
            if clock() >= deadline:
                os.close(fd)
                pid, what_held = lock_holder(path)
                return None, "device busy: lock %s held by pid %s (%s)" % (path, pid, what_held)
            sleep(min(1.0, max(0.0, deadline - clock())))
    os.ftruncate(fd, 0)
    os.write(fd, ("%d %s\n" % (os.getpid(), what)).encode("utf-8"))
    return fd, None


def release_lock(fd):
    try:
        os.ftruncate(fd, 0)
    finally:
        os.close(fd)  # closing drops the flock


_STAMP_RE = re.compile(r"\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}\Z")


def stamp_ok(stamp):
    """True when `stamp` is a device logcat -T time `MM-DD HH:MM:SS.mmm`; empty or an error text is not."""
    return isinstance(stamp, str) and _STAMP_RE.match(stamp) is not None


# START_DELETE_MESSAGE
# purpose: Pure decisions of the "delete an ordinary message" step: the strings of
#   the menu action and the removed-message markers come from the app's arb files,
#   the screen check, the peer count and the combined verdict are plain functions.
# input: parsed nodes, peer chunk of raw events. output: booleans, counts, (ok, note).
# sideEffects: arb_strings reads the arb files.
# END_DELETE_MESSAGE

# The own deleted message is shown with the "message removed" label and the short
# tag (the sender-deleted label belongs to the receiver's view, not to this one).
DELETED_OWN_KEYS = ["chatViewMessageRemovedLabel", "chatViewRedactedTag"]


# START_NODE_BY_ID
# purpose: Pick a node by its Semantics identifier (Android resource-id), never by text.
# input: parsed nodes, id such as "chat.chat-menu-delete". output: first visible node or None.
# sideEffects: none.
# END_NODE_BY_ID
DELETE_MENU_ID = SEMANTICS_IDS["chat"]["chat-menu-delete"]
DELETE_CONFIRM_ID = SEMANTICS_IDS["chat"]["chat-delete-confirm"]


def node_by_id(nodes, sem_id):
    for node in nodes:
        if visible(node) and node["rid"].split("/")[-1] == sem_id:
            return node
    return None


# purpose: Number of visible nodes (any class: the real bubble is a View, synthetic ones
#   Buttons) whose description carries a deleted marker.
def deleted_bubble_count(nodes, markers):
    return sum(1 for n in nodes if visible(n)
               and any(m.lower() in n["desc"].lower() for m in markers))


# purpose: Does the screen show OUR message as deleted: no visible node still carries
#   the text, and more deleted-marker bubbles are visible than before the delete
#   (a deleted bubble has no sender line, so ownership is proven by the count growing).
# input: nodes after, text, markers, before_count = deleted_bubble_count before deleting.
# output: (ok, reason).
def own_deleted_state(nodes, text, markers, before_count):
    if any(visible(n) and text in (n["desc"] + "\n" + n["text"]) for n in nodes):
        return False, "original text still shown"
    now = deleted_bubble_count(nodes, markers)
    if now > before_count:
        return True, "own bubble shows the deleted label"
    return False, "no new bubble with the deleted label (before=%d, now=%d)" % (before_count, now)


# purpose: Number of events from `sender_user` that the server reports as redacted.
def redacted_from(chunk, sender_user):
    return sum(1 for e in chunk if str(e.get("sender", "")).startswith("@" + sender_user + ":")
               and (e.get("unsigned") or {}).get("redacted_because"))


# purpose: Peer verdict: more redacted events from the phone than before the delete.
def peer_saw_redaction(before, after):
    return after is not None and before is not None and after > before


# purpose: Read the counter out of a peer `redacted` line, or None.
def parse_redacted_line(line):
    m = re.search(r"redacted_from_sender=(\d+)", line or "")
    return int(m.group(1)) if m else None


# purpose: Combined verdict of the delete step.
# input: screen_ok/screen_why from own_deleted_state; peer_ok: peer saw the
#   redaction; delay_ms/limit_ms as latency_verdict; first_pass/load: when the
#   passing poll was the first one and it alone outran the limit, the latency
#   leg is named as dump overhead (inconclusive_note), not as a late show;
#   blind_info: measure_latency's info, an inconclusive/unreadable status is
#   named by blind_note (blind polls, host load), never as a late show.
# output: (ok, note).
def delete_verdict(screen_ok, screen_why, peer_ok, delay_ms, limit_ms, first_pass=False, load="-",
                   blind_info=None):
    what = "deleted message label on the phone"
    lat_ok, lat_note = latency_verdict(delay_ms, limit_ms, what)
    if blind_note(blind_info, limit_ms, what, load):
        lat_ok = False
        lat_note = blind_note(blind_info, limit_ms, what, load)
    elif latency_inconclusive(first_pass, delay_ms, limit_ms):
        lat_ok = False
        lat_note = inconclusive_note(delay_ms, limit_ms, what, load)
    bad = []
    if not lat_ok:
        bad.append(lat_note)
    if not screen_ok:
        bad.append(screen_why)
    if not peer_ok:
        bad.append("peer does not see the message as redacted")
    if bad:
        return False, "; ".join(bad)
    return True, lat_note + "; peer sees the message redacted"


OFFLINE_BANNER_KEYS = ["chatViewSendingDisabledOffline"]


# purpose: Why `text` is not (yet) shown as an encrypted message: '' when it is;
#   else what the screen showed (offline banner / text absent / not encrypted).
def encrypted_message_reason(nodes, text, root=None):
    if encrypted_message_visible(nodes, text):
        return ""
    banner = any(b in n["desc"] for n in nodes if visible(n) for b in arb_strings(OFFLINE_BANNER_KEYS, root))
    if not message_visible(nodes, text):
        return "text not visible" + ("; offline banner shown" if banner else "")
    return "text visible but not encrypted" + ("; offline banner shown" if banner else "")
