#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Headless runner for schema scenarios (tool/scenario/generated/*.g.tsv).

No display, no OCR: every step addresses an element by semantics-id and
every check reads state by the same id. The state comes from a Driver.
Drivers:
  ModelDriver    offline, in-memory model of the UI contract (default, no network).
  ConsoleDriver  adapter for the bc_console core binary (env BC_CONSOLE_BIN); needs a
                 stand given by the existing env names (BARECHAT_HS, WL_USER_A,
                 WL_USER_B, WL_ACCOUNTS). The password reaches the child on stdin
                 only (pass argument "-"), never argv. It never registers an account.
Steps whose wired column is "no" are reported UNWIRED and fail the run unless
--allow-unwired is given; there is no fallback to OCR.
Usage: headless_runner.py [--driver model|console] [--allow-unwired] file.g.tsv...
"""
import csv
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "generated"))
from ids_g import SEMANTICS_IDS as _IDS  # noqa: E402

ROOM_PREVIEW = _IDS["chatlist"]["room-preview"]
MESSAGE_BUBBLE = _IDS["chat"]["message-bubble"]
MESSAGE_LIST = _IDS["chat"]["message-list"]
COMPOSER_FIELD = _IDS["chat"]["chat-composer-field"]
SEND_BUTTON = _IDS["chat"]["chat-send-button"]
QUICK_REACTION = _IDS["chat"]["quick-reaction"]
REACTION_CHIP = _IDS["chat"]["reaction-chip"]
REMOVED_LABEL_KEY = "chatViewMessageRemovedLabel"
MENU_DELETE = _IDS["chat"]["chat-menu-delete"]
DELETE_CONFIRM = _IDS["chat"]["chat-delete-confirm"]

PASS, FAIL, UNWIRED, SKIP = "pass", "fail", "unwired", "skip"


def load(path):
    rows = []
    with open(path, encoding="utf-8") as fh:
        lines = [l for l in fh if not l.startswith("#")]
    for r in csv.DictReader(lines, delimiter="\t"):
        rows.append({k: (None if v == "-" else v) for k, v in r.items()})
    return rows


class Driver:
    def do(self, action, sid):
        raise NotImplementedError

    def read(self, sid):
        """Return dict(text=..., rect=(x,y,w,h)) or None when absent."""
        raise NotImplementedError

    def l10n(self, key):
        return key


class ModelDriver(Driver):
    """Offline model: state is a dict semantics-id -> element.

    Actions it can execute: relaunch-app, click-left, tap, enter-text (a tap on
    the send button sends the entered text), expect-text, expect-present. Any other action fails (never passes
    silently). tap on an element runs the transition registered for its id
    in `on_tap` (if any); the element must exist, otherwise the tap fails.
    """

    def __init__(self, elements, placeholder="No messages yet", on_tap=None,
                 stub_message="body number 0"):
        self.el = dict(elements)
        self.stub_message = stub_message  # text of the message an opened room shows
        self.placeholder = placeholder
        self.on_tap = dict(on_tap or {})
        self.dialog = None  # text of the open confirm dialog, if any
        self.log = []

    def do(self, action, sid, row=None):
        row = row or {}
        self.log.append((action, sid))
        if action == "relaunch-app":
            return True
        if action in ("click-left", "tap"):
            if sid not in self.el:
                return False
            if action == "tap" and sid in self.on_tap:
                self.on_tap[sid](self)
            return True
        if action == "enter-text":
            if sid not in self.el:
                return False
            self.el[sid]["text"] = row.get("value") or ""
            return True
        if action == "expect-present":
            return sid in self.el
        if action == "expect-text":
            el = self.el.get(sid) or {}
            shown = self.dialog if sid is None else el.get("text")
            key = row.get("l10n-key")
            want = row.get("value") if key is None else self.l10n(key)
            if want is None:
                return False
            # a list element (the message bubbles) holds several texts: any one may match
            if sid is not None and want in el.get("texts", ()):
                return True
            return shown is not None and shown == want
        return False

    def read(self, sid):
        return self.el.get(sid)

    def l10n(self, key):
        return {"noMessagesYet": self.placeholder}.get(key, key)


def _tap_sign_in(drv):
    # the modelled server rejects every credential pair
    drv.el[_IDS["login"]["error"]] = {"text": "loginErrorWrongPassword"}


def _tap_more_menu(drv):
    drv.el[_IDS["chatlist"]["menu-logout"]] = {}


def _tap_logout(drv):
    drv.dialog = "areYouSureYouWantToLogout"
    drv.el[_IDS["dialog"]["confirm"]] = {}


def _tap_confirm(drv):
    drv.dialog = None
    for sid in [k for k in drv.el if not k.startswith("login.")]:
        del drv.el[sid]
    drv.el.update(_login_elements())


def _tap_room_row(drv):
    # opening a room replaces the chat list with the chat screen
    for sid in [k for k in drv.el if k.startswith("chatlist.")]:
        del drv.el[sid]
    drv.el[MESSAGE_LIST] = {"rect": (0, 0, 400, 600)}
    drv.el[MESSAGE_BUBBLE] = {"text": drv.stub_message, "texts": [drv.stub_message],
                              "rect": (0, 0, 100, 20)}
    drv.el[COMPOSER_FIELD] = {"text": ""}
    drv.el[SEND_BUTTON] = {}


def _tap_send(drv):
    # the send button sends the composer text as a new bubble and empties the field;
    # an empty composer sends nothing
    field = drv.el.get(COMPOSER_FIELD)
    bubble = drv.el.get(MESSAGE_BUBBLE)
    if field is None or bubble is None or not field.get("text"):
        return
    bubble["texts"].append(field["text"])
    bubble["text"] = field["text"]
    field["text"] = ""


def _login_elements():
    lg = _IDS["login"]
    return {lg[k]: {"text": ""} for k in ("homeserver", "username", "password", "sign-in")}


def default_model(screen="chats"):
    el = {}
    if screen == "login":
        el.update(_login_elements())
    elif screen == "chatlist":
        el.update({
            ROOM_PREVIEW: {"text": "hello"},
            _IDS["chatlist"]["room-row"]: {},
            _IDS["chatlist"]["popup-room-options"]: {},
        })
    else:
        el.update({
            ROOM_PREVIEW: {"text": "hello"},
            MESSAGE_BUBBLE: {"rect": (0, 0, 100, 20)},
            MESSAGE_LIST: {"rect": (0, 0, 400, 600)},
            _IDS["chatlist"]["popup-room-options"]: {},
        })
    return ModelDriver(el, on_tap={
        _IDS["chatlist"]["room-row"]: _tap_room_row,
        SEND_BUTTON: _tap_send,
        _IDS["login"]["sign-in"]: _tap_sign_in,
        _IDS["chatlist"]["popup-room-options"]: _tap_more_menu,
        _IDS["chatlist"]["menu-logout"]: _tap_logout,
        _IDS["dialog"]["confirm"]: _tap_confirm,
    })


def model_for(rows):
    """Model whose starting screen is the one the scenario's first step uses."""
    first = next((r["semantics-id"] for r in rows if r.get("semantics-id")), "") or ""
    if first.startswith("login."):
        return default_model("login")
    return default_model("chatlist" if first == _IDS["chatlist"]["room-row"] else "chats")


# Verbs the console driver may run. `register` is deliberately absent: a run
# never creates an account, and _call refuses any verb outside this set.
CONSOLE_VERBS = frozenset(("login", "rooms", "open-room", "send", "timeline", "sync",
                           "react", "redact"))
# TODO(console-verbs): leave / forget / room-info exist in bc_console; map room_cleanup
# and encryption checks here (add the verb to CONSOLE_VERBS and a branch in ConsoleDriver.do).
CONSOLE_TIMEOUT = 180  # same bound as tool/android_scenario/peer.py
OPEN_LIMIT = "20"


class ConsoleDriver(Driver):
    """Runs the steps against the real core through the bc_console binary.

    Same step interface as ModelDriver (do/read/l10n). Mapping:
      enter-text login.*            remembered only; the account is WL_USER_A
      tap login.sign-in             `login`
      tap chatlist.room-row         `rooms`, then `open-room` on the first room
      enter-text chat composer      remembered; tap chat send button -> `send`
      read chat.message-bubble/list `timeline` of the open room
      wait-sync                     `sync` (one sync round of the console client)
      expect-backend-call send:<t>  `timeline` of the open room must hold body <t>
      expect-backend-call redact:<ref>
                                    the `timeline` event <ref> resolves to must be redacted
      expect-backend-call react:<ref> <key>
                                    the `timeline` event <ref> resolves to must show reaction
                                    <key> with count >= 1
      long-press chat.message-bubble  selects the target event: the newest event whose body
                                    equals the step value, else the newest message event
      tap chat.quick-reaction       `react` on the selected event with the step value as key
      tap chat.reaction-chip        un-react: `redact` of the signed-in user's own reaction event
                                    on the selected event (key = step value, else the key last
                                    reacted); fails when there is none
      expect-text/-present chat.reaction-chip
                                    the selected event shows reaction <value> (count >= 1); a
                                    numeric value is a count some reaction must have; no value =
                                    any reaction
      expect-absent chat.message-bubble <text>
                                    no non-redacted message event has that body
      expect-absent chat.reaction-chip <key>
                                    the selected event has no reaction <key> with count >= 1 (no
                                    key: no reaction at all); any other id fails
      expect-text chat.message-bubble chatViewMessageRemovedLabel
                                    the selected event is redacted
      (the selected event is the long-pressed one, else the newest message event)
      tap chat.chat-menu-delete     needs a selected event (menu only, no console action)
      tap chat.chat-delete-confirm  `redact` on the selected event
      expect-count                  a seeded-model figure that is meaningless on a real room;
                                    an explicit SKIP, never a pass
    Stub refs resolve at run time: $sent<N> is the event id the N-th `send` returned,
    $react<N> the id the N-th `react` returned, $e0 the selected event, else the newest
    message event of the open room. An unresolvable ref fails the step.
    Any other action fails with a reason (UNWIRED in spirit, never a fake pass).
    The password is fetched from the stand accounts script (scripts/stand_accounts.sh
    get <suffix> --password, file WL_ACCOUNTS, override WL_ACCOUNTS_CMD), sent on the
    child's stdin and scrubbed from every reason text. `why` holds the reason of the
    last failed do/read.
    """

    def __init__(self, env=None, run=subprocess.run):
        e = dict(os.environ if env is None else env)
        self.bin = e.get("BC_CONSOLE_BIN") or sys.exit("console driver needs env BC_CONSOLE_BIN")
        self.hs = e["BARECHAT_HS"]
        self.suffix = e["WL_USER_A"]
        self.accounts_cmd = e.get("WL_ACCOUNTS_CMD") or os.path.join(
            os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts", "stand_accounts.sh")
        self.accounts_file = e.get("WL_ACCOUNTS", "")
        self.store = e.get("WL_CONSOLE_STORE") or None
        self.run = run
        self.why = ""
        self.skip = ""  # set by do() when a step is skipped on purpose (driver-only)
        self.log = []
        self.room_id = None
        self.composer = ""
        self.refs = {}  # stub ref ($sent1, $react1) -> real event id
        self.target = None  # event id picked by long-press
        self._sends = self._reacts = 0
        self._last_key = None
        self._user = None
        self._pw = None
        self._env = {k: v for k, v in e.items() if k.lower() not in (
            "http_proxy", "https_proxy", "all_proxy")}
        self._env["BARECHAT_HS"] = self.hs
        self._env["STAND_HOMESERVER"] = self.hs
        self._env["STAND_ACCOUNTS_FILE"] = self.accounts_file

    def _scrub(self, text):
        text = text or ""
        return text.replace(self._pw, "***") if self._pw else text

    def _account(self):
        """Resolve user name and password once (the password is never printed)."""
        if self._pw is not None:
            return
        got = []
        for extra in ([], ["--password"]):
            r = self.run([self.accounts_cmd, "get", self.suffix] + extra, env=self._env,
                         capture_output=True, text=True, timeout=120)
            if r.returncode != 0:
                raise RuntimeError("accounts script failed (exit %s)" % r.returncode)
            got.append(r.stdout.strip())
        if not got[0] or not got[1]:
            raise RuntimeError("accounts script returned an empty user or password")
        self._user, self._pw = got

    def _call(self, verb, *args):
        """One bc_console call; returns the parsed JSON dict or raises RuntimeError(reason)."""
        if verb not in CONSOLE_VERBS:
            raise RuntimeError("verb %r is not allowed (no register, no unmapped verb)" % verb)
        self._account()
        argv = [self.bin, verb, self._user, "-"] + list(args)  # "-" = password on stdin
        self.log.append(argv)
        r = self.run(argv, input=self._pw + "\n", env=self._env, capture_output=True,
                     text=True, timeout=CONSOLE_TIMEOUT)
        v = None
        for line in reversed((r.stdout or "").strip().splitlines()):
            if line.strip().startswith("{"):
                try:
                    v = json.loads(line)
                    break
                except ValueError:
                    pass
        if r.returncode != 0:
            err = v.get("error") if isinstance(v, dict) else None
            raise RuntimeError("%s exit %s%s" % (verb, r.returncode, ": " + self._scrub(str(err)) if err else ""))
        if not isinstance(v, dict):
            raise RuntimeError("%s: no JSON in output" % verb)
        if v.get("ok") is False:
            raise RuntimeError("%s: %s" % (verb, self._scrub(str(v.get("error", "ok=false")))))
        return v

    def _events(self):
        v = self._call("timeline", self.room_id, "50")
        evs = v.get("events")
        if not isinstance(evs, list):
            raise RuntimeError("timeline: events missing")
        return [e for e in evs if isinstance(e, dict)]

    def _timeline(self):
        return [e.get("body", "") for e in self._events()
                if e.get("body") and not e.get("redacted")]

    def _selected(self, evs):
        """The selected event (long-press, else the newest message), from a fresh timeline."""
        return self._event(evs, self._resolve("$e0", evs))

    @staticmethod
    def _reaction_matches(ev, want):
        """Reactions of ev matching want: a numeric want is a count, anything else a key."""
        rs = [r for r in ev.get("reactions") or [] if r.get("count", 0) >= 1]
        if want is None:
            return rs
        if want.isdigit():
            return [r for r in rs if r.get("count") == int(want)]
        return [r for r in rs if r.get("key") == want]

    def _own(self, ev):
        s = ev.get("sender") or ""
        u = self._user or "\0"
        return s == u or s == "@" + u or s.startswith("@" + u + ":")

    @staticmethod
    def _newest(evs):
        """Newest of the events (by server timestamp; ties: first listed, the core lists newest first)."""
        best = None
        for e in evs:
            if best is None or (e.get("origin_server_ts") or 0) > (best.get("origin_server_ts") or 0):
                best = e
        return best

    def _message_events(self, evs):
        return [e for e in evs if e.get("type") == "m.room.message" and e.get("body")
                and not e.get("redacted")]

    def _resolve(self, ref, evs):
        """Real event id for a scenario ref; raises RuntimeError when there is none."""
        if ref in self.refs:
            return self.refs[ref]
        if ref == "$e0":
            if self.target:
                return self.target
            m = self._newest(self._message_events(evs))
            if m is None or not m.get("event_id"):
                raise RuntimeError("ref $e0: the room has no message event")
            return m["event_id"]
        if ref.startswith("$sent") or ref.startswith("$react"):
            raise RuntimeError("ref %s: no such send/react ran in this scenario (or it returned no event id)" % ref)
        return ref  # already a real event id

    def _event(self, evs, event_id):
        for e in evs:
            if e.get("event_id") == event_id:
                return e
        raise RuntimeError("event %s not in the room timeline" % event_id)

    def do(self, action, sid, row=None):
        row = row or {}
        self.why = ""
        self.skip = ""
        try:
            return self._do(action, sid, row)
        except RuntimeError as ex:
            self.why = str(ex)
        except (OSError, subprocess.SubprocessError) as ex:
            self.why = "%s: %s" % (type(ex).__name__, self._scrub(str(ex)))
        return False

    def _do(self, action, sid, row):
        lg = _IDS["login"]
        if action == "relaunch-app":
            return True  # every verb is a fresh process; TODO restart on the same store dir
        if action == "enter-text":
            if sid == COMPOSER_FIELD:
                self.composer = row.get("value") or ""
                return True
            if sid in (lg["homeserver"], lg["username"], lg["password"]):
                return True  # the stand and account come from the env, not from schema values
        elif action == "tap":
            if sid == lg["sign-in"]:
                self._call("login")
                return True
            if sid == _IDS["chatlist"]["room-row"]:
                rooms = self._call("rooms").get("rooms")
                if not isinstance(rooms, list) or not rooms or "room_id" not in rooms[0]:
                    raise RuntimeError("rooms: no room to open")
                self.room_id = rooms[0]["room_id"]
                self._call("open-room", OPEN_LIMIT, self.room_id)
                return True
            if sid == SEND_BUTTON:
                if self.room_id is None:
                    raise RuntimeError("send: no room is open")
                if self.composer:
                    v = self._call("send", self.room_id, self.composer)
                    self._sends += 1
                    if v.get("event_id"):
                        self.refs["$sent%d" % self._sends] = v["event_id"]
                    self.composer = ""
                return True
            if sid == QUICK_REACTION:
                key = row.get("value")
                if self.room_id is None or not self.target or not key:
                    raise RuntimeError("react: needs an open room, a long-pressed event and a key")
                v = self._call("react", self.room_id, self.target, key)
                self._reacts += 1
                self._last_key = key
                if v.get("event_id"):
                    self.refs["$react%d" % self._reacts] = v["event_id"]
                return True
            if sid == MENU_DELETE:
                if not self.target:
                    raise RuntimeError("delete: no event is selected")
                return True
            if sid == DELETE_CONFIRM:
                if self.room_id is None or not self.target:
                    raise RuntimeError("delete: no event is selected")
                self._call("redact", self.room_id, self.target)
                return True
            if sid == REACTION_CHIP:
                if self.room_id is None:
                    raise RuntimeError("un-react: no room is open")
                evs = self._events()
                target = self._resolve("$e0", evs)
                key = row.get("value") or self._last_key
                if not key:
                    raise RuntimeError("un-react: the step has no key and nothing was reacted")
                own = [e for e in evs if e.get("type") == "m.reaction" and not e.get("redacted")
                       and (e.get("relates_to") or {}).get("event_id") == target
                       and (e.get("relates_to") or {}).get("key") == key and self._own(e)]
                if not own or not own[0].get("event_id"):
                    raise RuntimeError("un-react: no own reaction %r on event %s" % (key, target))
                self._call("redact", self.room_id, self._newest(own)["event_id"])
                return True
        elif action == "long-press":
            if sid == MESSAGE_BUBBLE:
                if self.room_id is None:
                    raise RuntimeError("long-press: no room is open")
                msgs = self._message_events(self._events())
                want = [e for e in msgs if e.get("body") == row.get("value")]
                m = self._newest(want or msgs)
                if m is None or not m.get("event_id"):
                    raise RuntimeError("long-press: no message event in the room")
                self.target = m["event_id"]
                return True
        elif action == "wait-sync":
            self._call("sync")
            return True
        elif action == "expect-backend-call":
            kind, _, arg = (row.get("value") or "").partition(":")
            if kind == "send" and arg:
                if self.room_id is None:
                    raise RuntimeError("send: no room is open")
                if arg in self._timeline():
                    return True
                self.why = "message %r not in the room" % arg
                return False
            if kind in ("redact", "react") and arg:
                if self.room_id is None:
                    raise RuntimeError("%s: no room is open" % kind)
                ref, _, key = arg.partition(" ")
                evs = self._events()
                ev = self._event(evs, self._resolve(ref, evs))
                if kind == "redact":
                    if ev.get("redacted") is True:
                        return True
                    self.why = "event %s is not redacted" % ev.get("event_id")
                    return False
                if not key:
                    raise RuntimeError("react: the step has no key")
                if "reactions" not in ev:
                    raise RuntimeError("timeline carries no reactions field")
                n = sum(r.get("count", 0) for r in ev["reactions"] if r.get("key") == key)
                if n >= 1:
                    return True
                self.why = "event %s has no reaction %r (reactions: %s)" % (
                    ev.get("event_id"), key, json.dumps(ev["reactions"], ensure_ascii=False))
                return False
            self.skip = "driver-only, skipped for console: backend call %r has no console observation" % (
                row.get("value"),)
            return True
        elif action == "expect-count":
            self.skip = ("driver-only, skipped for console: count of %s (%s) is a seeded-model "
                         "figure, the real room differs" % (sid, row.get("value")))
            return True
        elif action == "expect-absent":
            if self.room_id is None:
                raise RuntimeError("expect-absent: no room is open")
            val = row.get("value")
            if sid == MESSAGE_BUBBLE and val:
                if val not in self._timeline():
                    return True
                self.why = "message %r is still in the room" % val
                return False
            if sid == REACTION_CHIP:
                evs = self._events()
                ev = self._selected(evs)
                if "reactions" not in ev:
                    raise RuntimeError("timeline carries no reactions field")
                left = self._reaction_matches(ev, val)
                if not left:
                    return True
                self.why = "event %s still shows reaction %s" % (
                    ev.get("event_id"), json.dumps(left, ensure_ascii=False))
                return False
            raise RuntimeError("expect-absent has no console check for %s (value %r)" % (sid, val))
        elif action in ("expect-present", "expect-text") and sid == REACTION_CHIP:
            if self.room_id is None:
                raise RuntimeError("%s: no room is open" % action)
            evs = self._events()
            ev = self._selected(evs)
            if "reactions" not in ev:
                raise RuntimeError("timeline carries no reactions field")
            val = row.get("value")
            if self._reaction_matches(ev, val):
                return True
            self.why = "event %s shows no reaction %r (reactions: %s)" % (
                ev.get("event_id"), val, json.dumps(ev["reactions"], ensure_ascii=False))
            return False
        elif (action == "expect-text" and sid == MESSAGE_BUBBLE
              and row.get("l10n-key") == REMOVED_LABEL_KEY):
            if self.room_id is None:
                raise RuntimeError("expect-text: no room is open")
            evs = self._events()
            ev = self._selected(evs)
            if ev.get("redacted") is True:
                return True
            self.why = "event %s is not redacted, no removed label" % ev.get("event_id")
            return False
        elif action == "expect-present":
            return self.read(sid) is not None
        elif action == "expect-text":
            el = self.read(sid) if sid is not None else None
            key = row.get("l10n-key")
            want = row.get("value") if key is None else self.l10n(key)
            if el is None or want is None:
                self.why = self.why or "nothing to compare"
                return False
            if want in el.get("texts", ()) or el.get("text") == want:
                return True
            self.why = "text %r not shown" % want
            return False
        self.why = "console driver has no verb for %s on %s" % (action, sid)
        return False

    def read(self, sid):
        self.why = ""
        if sid in (MESSAGE_BUBBLE, MESSAGE_LIST):
            if self.room_id is None:
                self.why = "no room is open"
                return None
            try:
                evs = self._events()
                texts = [e["body"] for e in evs if e.get("body") and not e.get("redacted")]
                newest = self._newest([e for e in evs if e.get("body") and not e.get("redacted")])
            except RuntimeError as ex:
                self.why = str(ex)
                return None
            except (OSError, subprocess.SubprocessError) as ex:
                self.why = "%s: %s" % (type(ex).__name__, self._scrub(str(ex)))
                return None
            return {"text": newest["body"] if newest else "", "texts": texts}
        self.why = "console driver cannot read " + str(sid)
        return None


def _inside(inner, outer):
    ix, iy, iw, ih = inner
    ox, oy, ow, oh = outer
    return ix >= ox and iy >= oy and ix + iw <= ox + ow and iy + ih <= oy + oh


def run_step(drv, s):
    if s["wired"] != "yes":
        return UNWIRED, "no widget carries the id"
    if s["action"] != "check":
        if drv.do(s["action"], s["semantics-id"], s):
            skip = getattr(drv, "skip", "")
            return (SKIP, skip) if skip else (PASS, "")
        return FAIL, getattr(drv, "why", "") or "action failed"
    el = drv.read(s["semantics-id"])
    if el is None:
        return FAIL, getattr(drv, "why", "") or "element absent"
    a = s["assert"]
    if a == "text-not-equals":
        return (FAIL, "text equals %r" % el.get("text")) if el.get("text") == drv.l10n(s["l10n-key"]) else (PASS, "")
    if a == "rect-inside":
        outer = drv.read(s["within-semantics-id"])
        if outer is None:
            return FAIL, "container absent"
        return (PASS, "") if _inside(el["rect"], outer["rect"]) else (FAIL, "rect outside")
    return FAIL, "unknown assert " + str(a)


def run_scenario(drv, rows):
    return [(s["step"], *run_step(drv, s)) for s in rows]


def make_driver(name, rows=()):
    if name == "model":
        return model_for(rows)
    if name == "console":
        for v in ("BARECHAT_HS", "WL_USER_A", "WL_USER_B", "BC_CONSOLE_BIN"):
            if not os.environ.get(v):
                sys.exit("console driver needs env " + v)
        return ConsoleDriver()
    sys.exit("unknown driver " + name)


def main(argv):
    allow = "--allow-unwired" in argv
    name = "model"
    if "--driver" in argv:
        name = argv[argv.index("--driver") + 1]
    files = [a for a in argv if a.endswith(".tsv")]
    bad = skipped = 0
    for f in files:
        rows = load(f)
        for step, res, why in run_scenario(make_driver(name, rows), rows):
            print("%s\t%s\t%s\t%s" % (os.path.basename(f), step, "SKIP" if res == SKIP else res, why))
            skipped += res == SKIP
            if res == FAIL or (res == UNWIRED and not allow):
                bad += 1
    print("summary: %d problem(s), %d skipped" % (bad, skipped))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
