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
The fleet-hub steps (`fleet-hub.*` semantics ids) are read at the client: the
ConsoleDriver asks `bc_console hub-view` for the hub catalog at BC_HUB_DIR and
records every row the scenario read; after the run those rows are written to
tree-<K>.txt (config from --config or BC_HUB_CONFIG) for verify_kconfig.py.
Usage: headless_runner.py [--driver model|console] [--config k1|k2|k3|k4]
       [--allow-unwired] [--modelled] file.g.tsv...
--modelled keeps only the tables of the scenarios the ModelDriver runs (MODEL_SCENARIOS).
"""
import atexit
import base64
import csv
import hashlib
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import join_state_core as J  # noqa: E402
import invite_join_core as IJ  # noqa: E402
import unread_restart_core as UR  # noqa: E402
import burst_core as BU  # noqa: E402
import peer_core as _pc  # noqa: E402

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "generated"))
from ids_g import SEMANTICS_IDS as _IDS  # noqa: E402

FLEET_HUB = _IDS["fleet-hub"]
HUB_SPACE = FLEET_HUB["space"]
HUB_PROJECT_ROOM = FLEET_HUB["project-room"]
HUB_AGENT_CONTACT = FLEET_HUB["agent-contact"]
HUB_TASK_CARD = FLEET_HUB["task-card"]
HUB_TASK_STATUS = FLEET_HUB["task-status"]
HUB_TASK_THREAD = FLEET_HUB["task-thread"]
HUB_AGENT_STEP = FLEET_HUB["agent-step"]
HUB_BOARD = FLEET_HUB["hub-board"]
HUB_TASK_BUTTON = FLEET_HUB["hub-task-button"]
HUB_PREFIX = "fleet-hub."
HUB_ENTRY = _IDS["hub-overview"]["entry"]

ROOM_PREVIEW = _IDS["chatlist"]["room-preview"]
MESSAGE_BUBBLE = _IDS["chat"]["message-bubble"]
MESSAGE_LIST = _IDS["chat"]["message-list"]
COMPOSER_FIELD = _IDS["chat"]["chat-composer-field"]
SEND_BUTTON = _IDS["chat"]["chat-send-button"]
ATTACH_FILE = _IDS["chat"].get("chat-composer-attach-file")
QUICK_REACTION = _IDS["chat"]["quick-reaction"]
REACTION_CHIP = _IDS["chat"]["reaction-chip"]
IGNORE_USER = _IDS["member-list"]["ignore-user"]
UNIGNORE_USER = _IDS["member-list"]["unignore-user"]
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


# START_MODEL_SCENARIOS
# purpose: the scenarios the offline ModelDriver runs, by table name without the platform.
# intent: the tables of the other scenarios need the real widgets or the real core and are
#   run by test/barechat/schema_scenarios_test.dart and the console driver. A step added to
#   a scenario listed here must be modelled in the same change: test/tool/test_headless_runner.py
#   runs every listed table and the trunk gate runs that test.
# END_MODEL_SCENARIOS
MODEL_SCENARIOS = frozenset((
    "b-send-offline", "chat-open-toolbar", "exit-guard", "login", "logout",
    "net-cut", "net-restore", "open-room", "receive-after-restore", "receive-message",
    "restart", "send-after-restore", "send-message",
))

# The peer whose name the model shows with a received message.
PEER_NAME = "yuki"
# The older messages an opened room shows below the newest one (the widget fixture's stub backend).
STUB_OLDER = ("body number 1", "body number 2")


def is_modelled(path):
    """True when the table belongs to a scenario the ModelDriver runs."""
    return os.path.basename(path).split(".")[0] in MODEL_SCENARIOS


class ModelDriver(Driver):
    """Offline model: state is a dict semantics-id -> element.

    Actions it can execute: relaunch-app, click-left, tap, enter-text (a tap on
    the send button sends the entered text), expect-text, expect-present, expect-absent,
    expect-count, expect-backend-call, wait-sync, net-cut, net-restore, send-as-b,
    backend-emit, exit-app. Any other action fails (never passes
    silently). tap on an element runs the transition registered for its id
    in `on_tap` (if any); the element must exist, otherwise the tap fails.
    """

    def __init__(self, elements, placeholder="No messages yet", on_tap=None,
                 stub_message="body number 0"):
        self.el = dict(elements)
        self.stub_message = stub_message  # newest message an opened room shows
        self.senders = []  # names shown with received messages
        self.placeholder = placeholder
        self.on_tap = dict(on_tap or {})
        self.dialog = None  # text of the open confirm dialog, if any
        self.log = []
        self.calls = []  # backend calls the modelled app made (exit-app: dispose)
        self.exited = False  # the app ended; a second exit request is a no-op
        self.offline = False  # net-cut in force: peer texts are held, own sends queue as bubbles
        self.held = []  # peer texts that arrived while cut, delivered at net-restore

    def do(self, action, sid, row=None):
        row = row or {}
        self.log.append((action, sid))
        if action in ("relaunch-app", "wait-sync"):
            # the model's server answers at once: no sync is ever outstanding
            return True
        if action == "expect-count":
            el = self.el.get(sid)
            n = 0 if el is None else len(el.get("texts", (None,)))
            return str(n) == row.get("value")
        if action == "exit-app":
            # the app ends: its backend is torn down once, then nothing is left
            # on screen (a second request tears nothing down again)
            if not self.exited:
                self.exited = True
                self.calls.append("dispose")
            self.el.clear()
            return True
        if action == "expect-backend-call":
            want = row.get("value") or ""
            if want.startswith("count:"):
                i = want.rfind("=")
                prefix, n = want[6:i], int(want[i + 1:])
                return sum(1 for c in self.calls if c.startswith(prefix)) == n
            return want in self.calls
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
        if action == "net-cut":
            self.offline = True
            return True
        if action == "net-restore":
            self.offline = False
            if MESSAGE_BUBBLE in self.el:
                for text in self.held:
                    self._receive(text)
            self.held = []
            return True
        if action in ("send-as-b", "backend-emit"):
            # a plain peer text; while cut it is held until net-restore, the
            # model's copy of a sync answer A cannot receive offline
            text = row.get("value") or ""
            if "|" in text:
                return False
            if self.offline:
                self.held.append(text)
                return True
            if MESSAGE_BUBBLE not in self.el:
                return False
            self._receive(text)
            return True
        if action == "expect-absent":
            el = self.el.get(sid) or {}
            key = row.get("l10n-key")
            want = row.get("value") if key is None else self.l10n(key)
            if want is None:
                return sid not in self.el
            if sid is None:  # nowhere on the screen
                return want != self.dialog and want not in self.senders
            return want not in el.get("texts", ()) and el.get("text") != want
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
            if sid is None and want in self.senders:
                return True
            return shown is not None and shown == want
        return False

    def _receive(self, text):
        bubble = self.el[MESSAGE_BUBBLE]
        bubble.setdefault("texts", []).append(text)
        bubble["text"] = text
        self.senders.append(PEER_NAME)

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
    # opening a room replaces the chat list (and its hub row) with the chat screen
    for sid in [k for k in drv.el if k.startswith("chatlist.") or k == HUB_ENTRY]:
        del drv.el[sid]
    drv.el[MESSAGE_LIST] = {"rect": (0, 0, 400, 600)}
    drv.el[MESSAGE_BUBBLE] = {"text": drv.stub_message, "texts": [drv.stub_message, *STUB_OLDER],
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
    drv.calls.append("send:" + field["text"])
    field["text"] = ""


def _login_elements():
    lg = _IDS["login"]
    return {lg[k]: {"text": ""} for k in ("homeserver", "username", "password", "sign-in",
                                          "forgot-password", "logo", "sign-in-focus-ring",
                                          "connection-note")}


def default_model(screen="chats"):
    el = {}
    if screen == "login":
        el.update(_login_elements())
    elif screen == "chatlist":
        el.update({
            ROOM_PREVIEW: {"text": "hello"},
            _IDS["chatlist"]["room-row"]: {"text": "Room"},
            _IDS["chatlist"]["room-name"]: {},
            _IDS["chatlist"]["popup-room-options"]: {},
            HUB_ENTRY: {},
        })
    else:
        el.update({
            ROOM_PREVIEW: {"text": "hello"},
            MESSAGE_BUBBLE: {"rect": (0, 0, 100, 20)},
            MESSAGE_LIST: {"rect": (0, 0, 400, 600)},
            _IDS["chatlist"]["room-name"]: {},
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
    """Model whose starting screen is the one the scenario's first step uses (a step that
    expects an element to be absent names another screen)."""
    first = next((r["semantics-id"] for r in rows
                  if r.get("semantics-id") and r.get("action") != "expect-absent"), "") or ""
    if first.startswith("login."):
        return default_model("login")
    return default_model("chatlist" if first in (_IDS["chatlist"]["room-row"], HUB_ENTRY) else "chats")


# Verbs the console driver may run. `register` is deliberately absent: a run
# never creates an account, and _call refuses any verb outside this set.
CONSOLE_VERBS = frozenset(("login", "rooms", "open-room", "send", "send-as-b", "timeline", "sync",
                           "react", "redact", "create-room", "invite", "join", "send-file",
                           "fetch-media", "ignore", "unignore", "leave", "forget", "room-info",
                           "edit", "thread", "hub-view", "hub-local", "offline-send",
                           "saved-file-sha", "burst", "chat-list"))
CONSOLE_TIMEOUT = 180  # same bound as tool/android_scenario/peer.py
OFFLINE_FEED_BUDGET = 60  # seconds an offline-send may take to show up in the room feed
OFFLINE_SEND_WAIT = 30  # seconds the console offline-send waits for its own confirmation
FEED_BUDGET = 30  # seconds a feed check waits for its condition (one read can be stale)
FEED_POLL = 1  # seconds between two feed reads of one check
OPEN_LIMIT = "20"
SEED_BODY = "body number 0"  # the stub message the open-room scenario expects
UNREAD_PROBE = "unread probe"  # text side B sends in the unread-before-restart twin


# The pickable document fixture, byte for byte the same file the widget-side
# fixtures hand the picker (test/barechat/support/media_scenario_fixtures.dart,
# `reportBytes`): a PDF header, Cyrillic text, 4 x all byte values, EOF marker.
# The expected size/sha256 in send-file.headless.g.tsv were computed from it.
REPORT_BYTES = ("%PDF-1.4\n% Отчёт за 2026 год\n".encode()
                + b"".join(bytes(range(256)) for _ in range(4))
                + b"%%EOF\n")

# The other media fixtures of the console media steps, byte for byte the files
# the widget-side fixtures hand the fake pickers (test/barechat/support/
# media_scenario_fixtures.dart): one name is one file in both worlds, so one
# table runs on both drivers. The fixtures without a literal (archive, nonlatin,
# voice, large) are built by the same fixed byte pattern on both sides.
_PHOTO1_B64 = (
    "/9j/4AAQSkZJRgABAQAAAQABAAD/4QA8RXhpZgAATU0AKgAAAAgAAgEPAAIAAAANAAAAJgES"
    "AAMAAAABAAYAAAAAAABCYXJlQ2hhdENhbUEAAP/bAEMABgQFBgUEBgYFBgcHBggKEAoKCQkK"
    "FA4PDBAXFBgYFxQWFhodJR8aGyMcFhYgLCAjJicpKikZHy0wLSgwJSgpKP/bAEMBBwcHCggK"
    "EwoKEygaFhooKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgo"
    "KCgoKP/AABEIAAwAEAMBIgACEQEDEQH/xAAfAAABBQEBAQEBAQAAAAAAAAAAAQIDBAUGBwgJ"
    "Cgv/xAC1EAACAQMDAgQDBQUEBAAAAX0BAgMABBEFEiExQQYTUWEHInEUMoGRoQgjQrHBFVLR"
    "8CQzYnKCCQoWFxgZGiUmJygpKjQ1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2"
    "d3h5eoOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX"
    "2Nna4eLj5OXm5+jp6vHy8/T19vf4+fr/xAAfAQADAQEBAQEBAQEBAAAAAAAAAQIDBAUGBwgJ"
    "Cgv/xAC1EQACAQIEBAMEBwUEBAABAncAAQIDEQQFITEGEkFRB2FxEyIygQgUQpGhscEJIzNS"
    "8BVictEKFiQ04SXxFxgZGiYnKCkqNTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1"
    "dnd4eXqCg4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV"
    "1tfY2dri4+Tl5ufo6ery8/T19vf4+fr/2gAMAwEAAhEDEQA/AOAooor54/YT/9k=")
_PHOTO2_B64 = (
    "/9j/4AAQSkZJRgABAQAAAQABAAD/4QA8RXhpZgAATU0AKgAAAAgAAgEPAAIAAAANAAAAJgES"
    "AAMAAAABAAMAAAAAAABCYXJlQ2hhdENhbUIAAP/bAEMABgQFBgUEBgYFBgcHBggKEAoKCQkK"
    "FA4PDBAXFBgYFxQWFhodJR8aGyMcFhYgLCAjJicpKikZHy0wLSgwJSgpKP/bAEMBBwcHCggK"
    "EwoKEygaFhooKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgo"
    "KCgoKP/AABEIAAwAEAMBIgACEQEDEQH/xAAfAAABBQEBAQEBAQAAAAAAAAAAAQIDBAUGBwgJ"
    "Cgv/xAC1EAACAQMDAgQDBQUEBAAAAX0BAgMABBEFEiExQQYTUWEHInEUMoGRoQgjQrHBFVLR"
    "8CQzYnKCCQoWFxgZGiUmJygpKjQ1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2"
    "d3h5eoOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX"
    "2Nna4eLj5OXm5+jp6vHy8/T19vf4+fr/xAAfAQADAQEBAQEBAQEBAAAAAAAAAQIDBAUGBwgJ"
    "Cgv/xAC1EQACAQIEBAMEBwUEBAABAncAAQIDEQQFITEGEkFRB2FxEyIygQgUQpGhscEJIzNS"
    "8BVictEKFiQ04SXxFxgZGiYnKCkqNTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1"
    "dnd4eXqCg4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV"
    "1tfY2dri4+Tl5ufo6ery8/T19vf4+fr/2gAMAwEAAhEDEQA/APFqKKK/YTzz/9k=")
_STICKER_B64 = (
    "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAFklEQVR4nGNkWMDwnwEPYMIn"
    "OXwUAACwEwGv7UnKNAAAAABJRU5ErkJggg==")


def _pattern(n, unit=251):
    """n bytes of the repeating 0..unit-1 range: the same file in Dart, where it is
    Uint8List.fromList(List.generate(n, (i) => i % unit))."""
    return (bytes(range(unit)) * (n // unit + 1))[:n]


def _media_fixtures():
    photo1 = base64.b64decode(_PHOTO1_B64)
    photo2 = base64.b64decode(_PHOTO2_B64)
    sticker = base64.b64decode(_STICKER_B64)
    video_note = (b"\x00\x00\x00\x18ftypisom\x00\x00\x02\x00isomiso2"
                  + bytes(range(256)) * 8)
    archive = b"PK\x03\x04media fixture archive\n" + bytes(range(256)) * 4 + b"PK\x05\x06"
    nonlatin = "файл отчёт\n".encode() + bytes(range(256)) * 2
    return {
        # name: (bytes, mime, send-file kind)
        "отчёт 2026.pdf": (REPORT_BYTES, "application/pdf", "file"),
        "photo1.jpg": (photo1, "image/jpeg", "image"),
        "photo2.jpg": (photo2, "image/jpeg", "image"),
        "smile.png": (sticker, "image/png", "sticker"),
        "clip.mp4": (video_note, "video/mp4", "video"),
        "note.mp4": (video_note, "video/mp4", "video-note"),
        "voice.ogg": (_pattern(2048), "audio/ogg", "voice"),
        "archive.zip": (archive, "application/zip", "file"),
        "файл отчёт.txt": (nonlatin, "text/plain", "file"),
        "large.bin": (_pattern(4 * 1024 * 1024), "application/octet-stream", "file"),
    }


FIXTURES = _media_fixtures()

# The msgtype a send-file kind becomes in the room, for a backend-emit row: the
# table says which event it expects, the fixture decides what is really sent,
# and the two must agree or the step fails.
KIND_MSGTYPE = {"file": "m.file", "image": "m.image", "video": "m.video",
                "video-note": "m.video", "voice": "m.audio", "sticker": "m.sticker"}

# login errors the wrong-password family maps to (see _login_error_key below):
# the core classifies "invalid password"/"Invalid username or password" as
# bad_credentials, "Wrong password" as wrong_password — the login screen shows
# loginErrorWrongPassword or loginErrorBadCredentials for either, per lib/barechat/ui/utils.dart loginErrorText.
WRONG_PASSWORD_KEYS = ("loginErrorWrongPassword", "loginErrorBadCredentials")


class ConsoleDriver(Driver):
    """Runs the steps against the real core through the bc_console binary.

    Same step interface as ModelDriver (do/read/l10n). Mapping:
      enter-text login.password     remembered; a sign-in uses it (login's "wrong") instead
                                    of the stand account password; its failure is kept as the
                                    login error the login.error step reads
      tap login.sign-in             `login`
      seed (runner, before the tsv) A `create-room`s a plain room, invites B, B `join`s and
                                    sends the stub message; the room-row tap opens it
      chat-burst                    B makes the rooms of the step value, A joins them, B
                                    `burst`s; A's `chat-list` shows each room, its last
                                    message, newest first (burst_core.py)
      invite-join-membership        B `create-room`s, invites A, A `join`s; core rows and the
                                    server's joined members must then agree (invite_join_core)
      tap chatlist.room-row         `rooms`, then `open-room` on the seeded room
      send-as-b <text>              `send` into the common room as B (a real peer message)
      tap member-list.ignore-user   `ignore` B's full matrix id on the account
      tap member-list.unignore-user `unignore` B's full matrix id on the account
      enter-text chat composer      remembered; tap chat send button -> `send`
      arm-picker files:<name>[,<name>]
                                    the shared media fixture bytes (FIXTURES, the same
                                    files as media_scenario_fixtures.dart) written to
                                    temp files; tap-text steps of the picker sheet are
                                    UI-only, no-ops while armed
      tap chat send button (armed)  `send-file` of every armed file with its kind and
                                    mime through the app's media path
      backend-emit <msgtype>|<name>|<mime>|<size>[|k=v]
                                    B sends that fixture into the room with its kind,
                                    then A syncs (the receive steps read it back)
      expect-media <kind>[|<sha256>]
                                    the event B sent is fetched back with fetch-media:
                                    its sha256, size, msgtype and voice/video-note
                                    flags must equal what was sent (and the sha, when
                                    the step names one); the saved path and the
                                    sent sha256 are kept for saved-file-sha
      offline-send <fixture>        `offline-send` of the fixture: ok even when only
                                    queued, but the event it queued must then reach
                                    the room feed (bounded wait, never just ok);
                                    the file it reports feeds the sendMedia checks
      saved-file-sha                `saved-file-sha` of the file the last expect-media
                                    saved: its sha256 on disk must equal the sha256
                                    the sender sent (a fetch that wrote other bytes
                                    than it reported is caught here)
      expect-text (no id) <name>    the staged/sent file's name
      expect-backend-call sendMedia:<name>|<size>|<sha256>
                                    the sent file must be in the `timeline` with name and size
                                    (sha256 against what send-file reported)
      expect-backend-call count:sendMedia:=<n>
                                    exactly n send-file calls ran this run
      read chat.message-bubble/list `timeline` of the open room (ignored senders hidden by core)
      read chatlist.room-preview    `rooms`, the preview body of each room (ignored hidden by core)
      wait-sync                     `sync` (one sync round of the console client);
                                    while cut it is a no-op (A cannot sync)
      net-cut                       A's calls point at a dead loopback port (the
                                    runner cuts A's link to the homeserver, never
                                    a network adapter) and a probe A `sync` must
                                    fail; B's calls keep the real server. The
                                    A timeline at the cut is snapshotted
      net-restore                   the real homeserver is A's again and an A
                                    `sync` must succeed
      expect-absent (while cut)     the text was not in A's timeline at the cut
                                    and, when B sent it during the cut, B's own
                                    timeline holds it on the server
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
        # The hub catalog view is offline: BARECHAT_HS and the stand accounts are only
        # needed by the steps that talk to a Matrix server, so they are resolved lazily.
        self.hs = e.get("BARECHAT_HS")
        self.suffix = e.get("WL_USER_A")
        self.b_suffix = e.get("WL_USER_B", "")
        self.b_user_id = None  # B's full matrix id, learned from seed() or a login
        self.hub_rows = []  # (semantics id, value) the client read during this run
        self.hub_project = None  # fleet-hub selection state the scenarios tap through
        self.hub_role = None
        self.hub_card = None  # stored task id of the selected card
        self.hub_thread = []  # thread lines of the selected card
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
        self._last_timeline = None  # the last timeline envelope (fromCache, end, ...)
        self._sends = self._reacts = 0
        self._files = []  # (name, size, sha256) of every send-file this run did
        self._fetched = None  # {"path", "sha256"} of the last expect-media fetch
        self.armed = []  # [(name, path)] picked and waiting for send
        self.emitted = []  # (name, msgtype, sha256, size) of every media B sent this run
        self._login_pw = None  # the scenario's enter-text password, when it typed one
        self._login_error = None  # the raw error of the last failed login
        self._accounts = {}  # suffix -> (user, password)
        self._cut = False  # net-cut in force: A's calls go to a dead loopback port
        self._dead_hs = None  # the dead homeserver URL while cut
        self._cut_snapshot = None  # A's timeline texts at the moment of the cut
        self._b_texts = []  # texts B sent this run (send-as-b), for the cut checks
        self._tmpdir = None
        atexit.register(self._cleanup)
        self._env = {k: v for k, v in e.items() if k.lower() not in (
            "http_proxy", "https_proxy", "all_proxy")}
        if self.hs:
            self._env["BARECHAT_HS"] = self.hs
            self._env["STAND_HOMESERVER"] = self.hs
        self._env["STAND_ACCOUNTS_FILE"] = self.accounts_file

    def _cleanup(self):
        if self._tmpdir and os.path.isdir(self._tmpdir):
            shutil.rmtree(self._tmpdir, ignore_errors=True)
        self._tmpdir = None

    def _fixture_path(self, name):
        """Write the fixture bytes of `name` into the run's temp dir once; return the path."""
        if not self._tmpdir:
            self._tmpdir = tempfile.mkdtemp(prefix="bc-driver-files-")
        path = os.path.join(self._tmpdir, name)
        if not os.path.exists(path):
            with open(path, "wb") as fh:
                fh.write(FIXTURES[name][0])
        return path

    def _media_dir(self):
        """The out dir fetch-media writes into (one per run, under the temp dir)."""
        if not self._tmpdir:
            self._tmpdir = tempfile.mkdtemp(prefix="bc-driver-files-")
        path = os.path.join(self._tmpdir, "fetched")
        os.makedirs(path, exist_ok=True)
        return path

    def _scrub(self, text, pws=()):
        text = text or ""
        for pw in pws:
            if pw:
                text = text.replace(pw, "***")
        return text

    # purpose: measure delivery apart from showing: from the send until a /sync long poll that was
    #   already waiting hands the reaction over. `send` is the console verb; its answer is returned.
    #   A measurement only: a stand that cannot be polled prints nothing and the step goes on.
    #   (Showing before the answer is the headless `reaction` run, which holds the answer.)
    def _delivered(self, send):
        import threading
        base = self._env.get("BARECHAT_HS") or ""
        call = lambda m, rel, token=None, body=None: _pc.client_json(base, m, rel, token, body, timeout=15)
        poll, seen, token = None, {}, None
        try:
            token = _pc.mx_login(call, *self._account())["access_token"]
            since = call("GET", _pc.path("sync", "{}"), token)["next_batch"]

            def wait():
                try:
                    nxt = since
                    while "at" not in seen:
                        got = call("GET", "/sync?timeout=10000&since=" + _pc._q(nxt), token)
                        nxt = got["next_batch"]
                        room = (got.get("rooms", {}).get("join", {})).get(self.room_id, {})
                        if any((e.get("content") or {}).get("m.relates_to", {}).get("event_id") == self.target
                               for e in room.get("timeline", {}).get("events", [])):
                            seen["at"] = time.monotonic()
                except (OSError, ValueError, KeyError):
                    pass

            poll = threading.Thread(target=wait, daemon=True)
            poll.start()
        except (OSError, ValueError, KeyError, RuntimeError):
            pass
        t0 = time.monotonic()
        answer = send()
        print("TIME reaction server-answer ms=%d" % ((time.monotonic() - t0) * 1000))
        if poll:
            poll.join(30)
            if "at" in seen:
                print("TIME reaction delivered-to-waiting-sync ms=%d" % ((seen["at"] - t0) * 1000))
        if token:
            try:
                _pc.mx_logout(call, token)
            except (OSError, ValueError):
                pass
        return answer

    def _account(self, suffix=None):
        """Resolve user name and password once per suffix (the password is never printed)."""
        suffix = suffix or self.suffix
        if not suffix:
            raise RuntimeError("no stand account: WL_USER_A is not set")
        if suffix not in self._accounts:
            got = []
            for extra in ([], ["--password"]):
                r = self.run([self.accounts_cmd, "get", suffix] + extra, env=self._env,
                             capture_output=True, text=True, timeout=120)
                if r.returncode != 0:
                    raise RuntimeError("accounts script failed (exit %s)" % r.returncode)
                got.append(r.stdout.strip())
            if not got[0] or not got[1]:
                raise RuntimeError("accounts script returned an empty user or password")
            self._accounts[suffix] = got
        return self._accounts[suffix]

    def _token(self, suffix=None):
        """Access token for server-side checks (never printed)."""
        if not self.hs:
            raise RuntimeError("no BARECHAT_HS: server check not possible")
        user, pw = self._account(suffix)
        status, answer = _pc.mx_login(
            lambda m, p, t=None, body=None, timeout=30: _pc.http_call(self.hs, m, _pc.API + p, t, body, timeout), user, pw)
        tok = answer.get("access_token") if status == 200 and isinstance(answer, dict) else None
        if not tok:
            raise RuntimeError("login for server check failed")
        return tok

    def _call(self, verb, *args, user=None, pw=None):
        """One bc_console call as one user; returns the parsed JSON dict or raises RuntimeError(reason)."""
        if verb not in CONSOLE_VERBS:
            raise RuntimeError("verb %r is not allowed (no register, no unmapped verb)" % verb)
        # net-cut: only A's calls lose the homeserver (a dead loopback port
        # nothing listens on); B's calls, made with user=b_suffix, keep it.
        env = self._env
        if getattr(self, "_cut", False) and (user is None or user == self.suffix):
            env = dict(self._env, BARECHAT_HS=self._dead_hs, STAND_HOMESERVER=self._dead_hs)
        if verb in ("hub-view", "hub-local"):
            # The hub inside the app: no account, no password, no server.
            acc_pw = ""
            argv = [self.bin, verb] + list(args)
            self.log.append(argv)
            r = self.run(argv, input="", env=self._env, capture_output=True,
                         text=True, timeout=CONSOLE_TIMEOUT)
        else:
            if user is None:
                user, acc_pw = self._account()
            else:
                user, acc_pw = self._account(user)
            if pw is not None:
                acc_pw = pw  # a wrong-password scenario types its own password
            self._user = user
            self._pw = acc_pw
            argv = [self.bin, verb, user, "-"] + list(args)  # "-" = password on stdin
            self.log.append(argv)
            r = self.run(argv, input=acc_pw + "\n", env=env, capture_output=True,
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
            detail = ": " + self._scrub(str(err), (acc_pw,)) if err else ""
            # keep the raw console output for send-file so the cause (queued / refused) is
            # readable in the step log instead of only the parsed error field
            if verb in ("send-file", "offline-send"):
                raw = self._scrub((r.stdout or "").strip(), (acc_pw,))[:500]
                raw_err = self._scrub((r.stderr or "").strip(), (acc_pw,))[:500]
                if raw:
                    detail += " | stdout: " + raw
                if raw_err:
                    detail += " | stderr: " + raw_err
                if isinstance(v, dict) and v.get("js.error"):
                    detail += " | js.error: " + self._scrub(str(v.get("js.error")), (acc_pw,))
            raise RuntimeError("%s exit %s%s" % (verb, r.returncode, detail))
        if not isinstance(v, dict):
            raise RuntimeError("%s: no JSON in output" % verb)
        if v.get("ok") is False:
            reason = self._scrub(str(v.get("error", "ok=false")), (acc_pw,))
            # instrument send-file failures the same way as the rc != 0 path
            if verb in ("send-file", "offline-send"):
                raw = self._scrub((r.stdout or "").strip(), (acc_pw,))[:500]
                raw_err = self._scrub((r.stderr or "").strip(), (acc_pw,))[:500]
                if raw:
                    reason += " | stdout: " + raw
                if raw_err:
                    reason += " | stderr: " + raw_err
                if v.get("js.error"):
                    reason += " | js.error: " + self._scrub(str(v.get("js.error")), (acc_pw,))
            raise RuntimeError("%s: %s" % (verb, reason))
        return v

    def seed(self, label, encrypt=False):
        """Seed one scene before a tsv runs: A creates a room, invites B, B joins
        and (in a plain room) sends the stub message. A scenario that checks
        encryption gets an encrypted room and no stub send: a plain room is the
        default on purpose, because every verb is a fresh process with no shared
        store, so the E2EE key exchange of run_scenarios.sh S9 is not
        reproducible here. The room is remembered, so the scenario's room-row
        tap opens it."""
        self._account()
        _, bpw = self._account(self.b_suffix)
        v = self._call("create-room", "scenario " + label, *(["--encrypt"] if encrypt else []))
        room = v.get("room_id")
        if not room:
            raise RuntimeError("create-room: no room_id in the answer")
        b = self._call("login", user=self.b_suffix)
        b_id = (b.get("session") or {}).get("user_id")
        if not b_id:
            raise RuntimeError("login B: no user_id in the session")
        self._call("invite", room, b_id)
        self._call("join", room, user=self.b_suffix)
        if not encrypt:
            self._call("send", room, SEED_BODY, user=self.b_suffix)
        self.b_user_id = b_id
        self.room_id = room
        return room

    def _b_user_id(self):
        """B's full matrix id for an ignore/unignore step, never a bare login name."""
        if not self.b_user_id:
            b = self._call("login", user=self.b_suffix)
            self.b_user_id = (b.get("session") or {}).get("user_id")
            if not self.b_user_id:
                raise RuntimeError("login B: no user_id for member-list ignore/unignore")
        return self.b_user_id

    @staticmethod
    def _login_error_key(text):
        """The l10n key the login screen shows for a core login error, by the
        same rules as auth_error_kind (native/barechat_core/src/error_kinds.rs)
        and loginErrorText (lib/barechat/ui/utils.dart). None = not classified."""
        t = (text or "").lower()
        if "m_forbidden" in t:
            if any(w in t for w in ("wrong password", "invalid password",
                                    "invalid username or password", "invalid credentials")):
                # the core splits this family into wrong_password / bad_credentials,
                # but both render as a wrong-password message on the login screen
                return WRONG_PASSWORD_KEYS
            return ("loginErrorUnknown",)
        if "m_unknown_token" in t:
            return ("loginErrorSessionExpired",)
        return None

    def _events(self, user=None):
        self._last_timeline = None  # facts of an earlier read never describe this one
        v = self._call("timeline", self.room_id, "50", user=user)
        evs = v.get("events")
        if not isinstance(evs, list):
            raise RuntimeError("timeline: events missing")
        self._last_timeline = v
        return [e for e in evs if isinstance(e, dict)]

    def _live(self):
        """The last feed read came from the server. A cached page holds only what
        that process synced, so it can never prove that something is absent."""
        return not (self._last_timeline or {}).get("fromCache")

    def _await_feed(self, found, budget=None, user=None):
        """Reads the room feed until found(events) is truthy or the budget ends;
        returns (found's result, the last events). A read or a lookup that
        raises means "not yet"; still raising at the end of the budget, it is
        raised with what that last read handed back."""
        deadline = time.monotonic() + (FEED_BUDGET if budget is None else budget)
        while True:
            evs, got, error = [], None, None
            try:
                evs = self._events(user=user)
                got = found(evs)
            except RuntimeError as ex:
                error = ex
            if got:
                return got, evs
            if time.monotonic() >= deadline:
                if error is not None:
                    raise RuntimeError("%s; %s" % (error, self._feed_facts(evs)))
                return got, evs
            time.sleep(FEED_POLL)

    def _feed_facts(self, evs):
        """The tail of every "not in the feed" why: where the page came from,
        why it is not live, and what it actually held."""
        v = self._last_timeline or {}
        return "fromCache=%s liveError=%r events=[%s]" % (
            bool(v.get("fromCache")), v.get("liveError"), self._seen_events(evs))

    def _seen_events(self, evs):
        """What the timeline actually handed back, one entry per event: type,
        name/size when it is media, the body otherwise, utd_reason when it could
        not be decrypted. A why that says an event is missing must carry this,
        so a cached or undecryptable read is told apart from an absent event."""
        parts = []
        for e in evs:
            bits = [str(e.get("type") or e.get("event_type") or "?")]
            if e.get("name") is not None:
                bits.append("name=%r" % e.get("name"))
            elif e.get("body"):
                bits.append("body=%r" % str(e.get("body"))[:40])
            if e.get("size") is not None:
                bits.append("size=%s" % e.get("size"))
            utd = (e.get("encrypted") or {}).get("utd_reason")
            if utd:
                bits.append("utd_reason=%s" % utd)
            if e.get("redacted"):
                bits.append("redacted")
            parts.append(" ".join(bits))
        return "; ".join(parts) or "none"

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
            self.why = "%s: %s" % (type(ex).__name__, self._scrub(str(ex), (getattr(self, "_pw", None),)))
        return False

    def _do(self, action, sid, row):
        lg = _IDS["login"]
        if sid and sid.startswith(HUB_PREFIX):
            return self._do_hub(action, sid, row)
        if action == "connect":
            # The topology owns the transition: a fixture that attaches the server
            # form mid-run declares its hook in HUB_CONNECT_CMD (k4.sh does), and
            # the runner knows no configuration by name.
            cmd = os.environ.get("HUB_CONNECT_CMD")
            if cmd:
                subprocess.run(cmd, shell=True, check=False)
            return True
        if action == "relaunch-app":
            return True  # every verb is a fresh process; TODO restart on the same store dir
        if action == "net-cut":
            # Cut A's link to the homeserver inside the runner: from here A's
            # calls go to a dead loopback port (connection refused) while B
            # keeps the real server. The cut is only in force once a probe A
            # sync actually fails; a sync that answers means nothing was cut.
            if self._cut:
                return True
            if self.room_id is None:
                raise RuntimeError("net-cut: no room is open")
            self._cut_snapshot = set(self._timeline())
            sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            try:
                sock.bind(("127.0.0.1", 0))
                dead_port = sock.getsockname()[1]
            finally:
                sock.close()
            self._dead_hs = "http://127.0.0.1:%d" % dead_port
            self._cut = True
            try:
                self._call("sync")
            except RuntimeError:
                return True
            self._cut = False
            self._dead_hs = None
            raise RuntimeError("net-cut: A sync succeeded while the connection is cut")
        if action == "net-restore":
            # The real homeserver is A's again; the restore holds only once an
            # A sync really answers through it.
            self._cut = False
            self._dead_hs = None
            self._call("sync")
            return True
        if action == "send-as-b":
            # The peer really sends into the common room: the marker reaches A's feed and
            # preview through the server, never through a scripted backend emit.
            if self.room_id is None:
                raise RuntimeError("send-as-b: no room is open")
            self._b_texts.append(row.get("value") or "")
            v = self._call("send", self.room_id, row.get("value") or "", user=self.b_suffix)
            if v.get("event_id"):
                self.refs["$b%d" % (len(self.refs) + 1)] = v["event_id"]
            return True
        if action == "enter-text":
            if sid == COMPOSER_FIELD:
                self.composer = row.get("value") or ""
                return True
            if sid == lg["password"]:
                # the stand and account come from the env, but a password the
                # scenario types itself (login's "wrong") is what sign-in uses
                self._login_pw = row.get("value") or None
                return True
            if sid in (lg["homeserver"], lg["username"]):
                return True  # the stand and account come from the env, not from schema values
        elif action == "arm-picker":
            # the fake pickers of the widget side, done for real: write the
            # fixture bytes (the same files as media_scenario_fixtures.dart)
            # into temp files; tap send hands each to bc_console send-file
            spec = row.get("value") or ""
            picker, _, names = spec.partition(":")
            if picker not in ("files", "media", "camera") or not names:
                raise RuntimeError("arm-picker: unknown picker in %r" % spec)
            self.armed = []
            for name in names.split(","):
                if name not in FIXTURES:
                    raise RuntimeError("arm-picker: no fixture bytes for %r" % name)
                self.armed.append((name, self._fixture_path(name)))
            return True
        elif action == "tap-text":
            if self.armed:
                return True  # the pick is armed: the picker sheet steps are UI-only
            raise RuntimeError("tap-text without an armed pick has no console action")
        elif action == "tap":
            if sid == lg["sign-in"]:
                if self._login_pw is not None:
                    # the scenario typed its own (wrong) password: the console
                    # login answers ok=false with the server's error; remember
                    # it for the login.error step instead of failing the tap
                    try:
                        self._call("login", pw=self._login_pw)
                    except RuntimeError as ex:
                        self._login_error = ex.args[0] if ex.args else str(ex)
                        self.why = ""
                    return True
                self._call("login")
                return True
            if sid == _IDS["chatlist"]["room-row"]:
                if self.room_id is None:  # no seeded scene: take the first room of the list
                    rooms = self._call("rooms").get("rooms")
                    if not isinstance(rooms, list) or not rooms or "room_id" not in rooms[0]:
                        raise RuntimeError("rooms: no room to open")
                    self.room_id = rooms[0]["room_id"]
                self._call("open-room", OPEN_LIMIT, self.room_id)
                return True
            if sid == IGNORE_USER:
                self._call("ignore", self._b_user_id())
                return True
            if sid == UNIGNORE_USER:
                self._call("unignore", self._b_user_id())
                return True
            if sid == ATTACH_FILE:
                if not self.armed:
                    raise RuntimeError("attach: no file is armed (no arm-picker step ran)")
                return True  # the pick is armed: the attach button is UI-only
            if sid == SEND_BUTTON:
                if self.room_id is None:
                    raise RuntimeError("send: no room is open")
                if self.composer:
                    v = self._call("send", self.room_id, self.composer)
                    self._sends += 1
                    if v.get("event_id"):
                        self.refs["$sent%d" % self._sends] = v["event_id"]
                    self.composer = ""
                elif self.armed:
                    # every armed pick goes out through the app's media path
                    for name, path in self.armed:
                        _, mime, kind = FIXTURES[name]
                        v = self._call("send-file", self.room_id, path, "--kind", kind,
                                       "--mime", mime)
                        self._sends += 1
                        self._files.append((name, v.get("size"), v.get("sha256")))
                        if v.get("event_id"):
                            self.refs["$sent%d" % self._sends] = v["event_id"]
                    self.armed = []
                return True
            if sid == QUICK_REACTION:
                key = row.get("value")
                if self.room_id is None or not self.target or not key:
                    raise RuntimeError("react: needs an open room, a long-pressed event and a key")
                v = self._delivered(lambda: self._call("react", self.room_id, self.target, key))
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
                key = row.get("value") or self._last_key
                if not key:
                    raise RuntimeError("un-react: the step has no key and nothing was reacted")
                last = {}

                def own_reactions(evs):
                    target = last["target"] = self._resolve("$e0", evs)
                    return [e for e in evs if e.get("type") == "m.reaction" and not e.get("redacted")
                            and e.get("event_id")
                            and (e.get("relates_to") or {}).get("event_id") == target
                            and (e.get("relates_to") or {}).get("key") == key and self._own(e)]

                own, evs = self._await_feed(own_reactions)
                if not own:
                    raise RuntimeError("un-react: no own reaction %r on event %s; %s"
                                       % (key, last.get("target"), self._feed_facts(evs)))
                self._call("redact", self.room_id, self._newest(own)["event_id"])
                return True
        elif action == "long-press":
            if sid == MESSAGE_BUBBLE:
                if self.room_id is None:
                    raise RuntimeError("long-press: no room is open")
                value = row.get("value")

                def wanted(evs):
                    return [e for e in self._message_events(evs) if not value or e.get("body") == value]

                want, evs = self._await_feed(wanted)
                m = self._newest(want or self._message_events(evs))
                if m is None or not m.get("event_id"):
                    raise RuntimeError("long-press: no message event in the room; " + self._feed_facts(evs))
                self.target = m["event_id"]
                return True
        elif action == "wait-sync":
            if self._cut:
                return True  # A cannot sync while cut; held answers stay held
            self._call("sync")
            return True
        elif action == "offline-send":
            name = row.get("value") or ""
            if not name:
                raise RuntimeError("offline-send: no fixture name specified")
            if self.room_id is None:
                raise RuntimeError("offline-send: no room is open")
            if name not in FIXTURES:
                # allow raw path for non-fixture use
                path = name
                kind = row.get("kind") or "file"
            else:
                _, _, kind = FIXTURES[name]
                path = self._fixture_path(name)
            # a bounded wait, so the verb itself may see its event confirmed;
            # the default of the verb stays zero, and a send still queued is
            # checked below by its event in the room feed, never by ok alone
            v = self._call("offline-send", self.room_id, path, "--kind", kind,
                           "--wait", str(OFFLINE_SEND_WAIT))
            if not v.get("ok"):
                self.why = "offline-send: " + str(v.get("error") or v)
                return False
            # ok is only "handed to the queue": the file it reports goes into the
            # sent-files record, and the event itself must reach the room feed
            # (a timeline call resumes the durable queue) before this can pass.
            d = v.get("detail") or {}
            sent = (d.get("name") or name, d.get("size"), d.get("sha256"))
            self._files.append(sent)
            self.refs["$offline%d" % (len([k for k in self.refs if k.startswith("$offline")]) + 1)] = d.get("event_id") or ""
            in_feed, seen = self._await_feed(
                lambda evs: any(not e.get("redacted") and e.get("name") == sent[0]
                                and str(e.get("size")) == str(sent[1]) for e in evs),
                budget=OFFLINE_FEED_BUDGET)
            if in_feed:
                return True
            a_facts = self._feed_facts(seen)
            b_rows = []
            try:
                bv = self._call("timeline", self.room_id, "50", user=self.b_suffix)
                b_rows = [(e.get("type"), e.get("name"), e.get("size"))
                          for e in bv.get("events") or [] if isinstance(e, dict)]
            except RuntimeError as ex:
                b_rows = [("timeline failed", str(ex), None)]
            self.why = ("offline-send: %r (size %s, event_id %r, queued=%r) never reached the room "
                        "feed in %ds; A %s; B rows %r") % (
                sent[0], sent[1], d.get("event_id"), d.get("queued"), OFFLINE_FEED_BUDGET,
                a_facts, b_rows)
            return False
        elif action == "saved-file-sha":
            # The file fetch-media saved is hashed again on disk; the hash must
            # equal the sha256 of what the sender sent, not just be non-empty.
            if not self._fetched or not self._fetched.get("path"):
                raise RuntimeError("saved-file-sha: no fetch-media before it (nothing saved to check)")
            v = self._call("saved-file-sha", self._fetched["path"])
            detail = v.get("detail") or {}
            if not v.get("ok") or not detail.get("sha256"):
                self.why = "saved-file-sha: " + str(v.get("error") or v)
                return False
            if detail["sha256"] != self._fetched["sha256"]:
                self.why = "saved file sha256 %s, the sender sent %s" % (detail["sha256"], self._fetched["sha256"])
                return False
            self.refs["$sha256"] = detail["sha256"]
            return True
        elif action == "backend-emit":
            # B really sends the media into the common room and A syncs; the receive
            # steps read it back through A's timeline and fetch-media. Nothing is
            # scripted: the event and its attachment are the core's own.
            spec = row.get("value") or ""
            parts = spec.split("|")
            if len(parts) < 4:
                raise RuntimeError("backend-emit: media spec needs 4 fields: %r" % spec)
            mtype, name, mime, size_s = parts[:4]
            extra = {}
            for kv in parts[4:]:
                k, _, v = kv.partition("=")
                extra[k] = v
            if name not in FIXTURES:
                raise RuntimeError("backend-emit: no fixture bytes for %r" % name)
            data, fx_mime, kind = FIXTURES[name]
            if size_s and int(size_s) != len(data):
                raise RuntimeError("backend-emit: fixture %r is %d bytes, the step says %s"
                                   % (name, len(data), size_s))
            if KIND_MSGTYPE.get(kind) != mtype:
                raise RuntimeError("backend-emit: fixture %r is sent as %s, the step says %s"
                                   % (name, KIND_MSGTYPE.get(kind), mtype))
            if self.room_id is None:
                raise RuntimeError("backend-emit: no room is open")
            if not self.b_suffix:
                raise RuntimeError("backend-emit: no WL_USER_B: the peer leg has no sender")
            path = self._fixture_path(name)
            args = [self.room_id, path, "--kind", kind, "--mime", mime or fx_mime]
            if extra.get("w") and extra.get("h"):
                args += ["--dims", "%sx%s" % (extra["w"], extra["h"])]
            if extra.get("duration"):
                args += ["--duration-ms", extra["duration"]]
            self._call("send-file", *args, user=self.b_suffix)
            self.emitted.append((name, mtype, hashlib.sha256(data).hexdigest(), len(data), kind))
            self._call("sync")
            return True
        elif action == "expect-media":
            # The event B sent is read back by A: by name from the emit record, then
            # fetch-media decrypts the attachment and its sha256/size/msgtype/flags
            # must equal what was sent (and the step's sha, when it names one).
            if self.room_id is None:
                raise RuntimeError("expect-media: no room is open")
            parts = (row.get("value") or "").split("|")
            want_sha = parts[1] if len(parts) > 1 else None
            if not self.emitted:
                raise RuntimeError("expect-media: no backend-emit before it on the console driver")
            name, mtype, sha, size, kind = self.emitted[-1]
            ev, evs = self._await_feed(lambda evs: next(  # newest first, the core's order
                (e for e in evs if not e.get("redacted") and e.get("name") == name
                 and e.get("event_id")), None))
            if ev is None:
                self.why = "event of %r is not in the room timeline: %s" % (name, self._feed_facts(evs))
                return False
            got = self._call("fetch-media", self.room_id, ev["event_id"], self._media_dir())
            if want_sha and got.get("sha256") != want_sha:
                self.why = "media sha256 %s, the step expects %s" % (got.get("sha256"), want_sha)
                return False
            if got.get("sha256") != sha:
                self.why = "received sha256 %s, B sent %s" % (got.get("sha256"), sha)
                return False
            if got.get("size") != size:
                self.why = "received %s bytes, B sent %d" % (got.get("size"), size)
                return False
            if mtype and got.get("msgtype") != mtype:
                self.why = "received msgtype %s, B sent %s" % (got.get("msgtype"), mtype)
                return False
            if kind == "video-note" and got.get("video_note") is not True:
                self.why = "the received event is not a video note"
                return False
            if kind == "voice" and got.get("voice") is not True:
                self.why = "the received event is not a voice message"
                return False
            self._fetched = {"path": got.get("path") or "", "sha256": sha}
            return True
        elif action == "room-cleanup":
            if self.room_id is None:
                raise RuntimeError("room-cleanup: no room is open")
            self._call("leave", self.room_id)
            self._call("forget", self.room_id)
            return True
        elif action == "join-encryption-state":
            if self.room_id is None:
                raise RuntimeError("join-encryption-state: no room is open")
            # first-case path: core rows must not claim not-encrypted while the server
            # holds the room encrypted (tool/scenario/join_state_core.py).
            def _read_rows():
                v = self._call("rooms")
                rows = v.get("rooms")
                out = []
                for r in rows if isinstance(rows, list) else []:
                    if not isinstance(r, dict):
                        continue
                    # normalise to the shape join_state_core expects
                    row = {"id": r.get("room_id") or r.get("id")}
                    if "is_encrypted" in r:
                        row["is_encrypted"] = r["is_encrypted"]
                    out.append(row)
                # room-info gives the authoritative per-room flag when rooms lacks it;
                # set it on that room's row (a second row for the same id would be
                # shadowed: join_state_core reads the first row of the room)
                info = self._call("room-info", self.room_id)
                if isinstance(info, dict):
                    rid = info.get("room_id") or self.room_id
                    flag = info.get("encrypted")
                    if flag is not None:
                        for row in out:
                            if row.get("id") == rid:
                                row["is_encrypted"] = flag
                                break
                        else:
                            out.append({"id": rid, "is_encrypted": flag})
                return out
            def _read_server_state():
                tok = self._token()
                if not tok:
                    return []
                st, js = _pc.mx_room_state(lambda m, p, t=None, body=None, timeout=30: _pc.http_call(self.hs, m, _pc.API + p, t, body, timeout), tok, self.room_id)
                return js if st == 200 and isinstance(js, list) else []
            J.check_join_encryption(_read_rows, _read_server_state, self.room_id)
            return True
        elif action == "invite-join-membership":
            # Console twin of the GUI invite/accept/join steps (linux join_a, android accept_invite,
            # windows b_join): B creates a room and invites A, A accepts through `join`, then
            # invite_join_core checks the server's joined members and A's own room rows agree.
            # A GUI-only failure (a room row absent from the frame) cannot hide here.
            if not self.b_suffix:
                raise RuntimeError("invite-join-membership: no WL_USER_B: the invite leg has no sender")
            a = self._call("login")
            a_id = (a.get("session") or {}).get("user_id")
            if not a_id:
                raise RuntimeError("invite-join-membership: login A: no user_id in the session")
            created = self._call("create-room", "invite join console", user=self.b_suffix)
            room = created.get("room_id")
            if not room:
                raise RuntimeError("invite-join-membership: create-room: no room_id in the answer")
            self._call("invite", room, a_id, user=self.b_suffix)
            self._call("join", room, user=self.suffix)
            self.room_id = room
            tok = self._token()

            def _read_joined(rid):
                st, js = _pc.http_call(self.hs, "GET", _pc.API + _pc.path("joined_members", rid), tok)
                return list((js or {}).get("joined", {})) if st == 200 else []

            def _read_rows():
                v = self._call("rooms")
                rows = v.get("rooms")
                return rows if isinstance(rows, list) else []

            IJ.check_join_membership(_read_joined, _read_rows, a_id, room)
            return True
        elif action == "chat-burst":
            # B makes the rooms and invites A, then sends the stream from one signed-in session;
            # the list A's core gives afterwards must hold every room, its last message, newest first.
            if not self.b_suffix:
                raise RuntimeError("chat-burst: no WL_USER_B: the stream has no sender")
            plan = BU.parse_plan(row.get("value"))
            a_id = (self._call("login").get("session") or {}).get("user_id")
            if not a_id:
                raise RuntimeError("chat-burst: login A: no user_id in the session")
            rooms = []
            for n in range(plan["rooms"]):
                room = self._call("create-room", "burst room %02d" % (n + 1), user=self.b_suffix).get("room_id")
                if not room:
                    raise RuntimeError("chat-burst: create-room: no room_id in the answer")
                self._call("invite", room, a_id, user=self.b_suffix)
                self._call("join", room, user=self.suffix)
                rooms.append(room)
            sent = self._call("burst", str(plan["per_minute"]), str(plan["seconds"]), *rooms, user=self.b_suffix)
            last, stamps = sent.get("last") or {}, sent.get("stamps") or {}
            if len(last) != len(rooms) or not all(last.values()):
                raise RuntimeError("chat-burst: the stream did not reach every room: %s" % sent.get("rooms"))

            def _problems():
                return BU.check_list(self._call("chat-list").get("state"), last, stamps)

            deadline = time.monotonic() + FEED_BUDGET
            found = _problems()
            while found and time.monotonic() < deadline:
                time.sleep(FEED_POLL)
                found = _problems()
            if found:
                self.why = "; ".join(found[:4])
                return False
            return True
        elif action == "unread-before-restart":
            # Console twin of the GUI unread_before_restart -> restart -> e2ee_preview_after_restart
            # (windows): B's probe must show as unread on A's room row and survive a restart. A
            # GUI-only failure (the row or its badge not drawn) cannot hide here.
            if self.room_id is None:
                raise RuntimeError("unread-before-restart: no room is open")
            if not self.b_suffix:
                raise RuntimeError("unread-before-restart: no WL_USER_B: the probe has no sender")

            def _read_rows():
                v = self._call("rooms")
                rows = v.get("rooms")
                return rows if isinstance(rows, list) else []

            def _send_probe():
                self._call("send", self.room_id, UNREAD_PROBE, user=self.b_suffix)

            UR.check_unread_survives_restart(
                _read_rows, _send_probe, lambda: self.do("relaunch-app", None, {}), self.room_id)
            return True
        elif action == "expect-backend-call":
            kind, _, arg = (row.get("value") or "").partition(":")
            if kind == "send" and arg:
                if self.room_id is None:
                    raise RuntimeError("send: no room is open")
                found, evs = self._await_feed(lambda evs: any(
                    e.get("body") == arg and not e.get("redacted") for e in evs))
                if found:
                    return True
                self.why = "message %r not in the room: %s" % (arg, self._feed_facts(evs))
                return False
            if kind == "sendMedia" and arg:
                # the file sendMedia:<name>|<size>|<sha256>: the file this run
                # sent via send-file must be in the timeline with its name and
                # size (the timeline's own facts, add_media_fields in core)
                if not self._files:
                    self.skip = ("driver-only, skipped for console: backend call %r has no "
                                 "console observation" % (row.get("value"),))
                    return True
                name, _, tail = arg.partition("|")
                size_s, _, sha = tail.partition("|")
                got = [f for f in self._files if f[0] == name]
                if not got:
                    self.why = "no send-file of %r ran in this scenario" % name
                    return False
                if sha and got[0][2] != sha:
                    self.why = "sent %s has sha256 %s, the step expects %s" % (name, got[0][2], sha)
                    return False
                found, evs = self._await_feed(lambda evs: any(
                    e.get("name") == name and not e.get("redacted")
                    and (not size_s or str(e.get("size")) == size_s) for e in evs))
                if found:
                    return True
                self.why = ("file %r (size %s) not in the room timeline: %s"
                            % (name, size_s, self._feed_facts(evs)))
                return False
            if kind == "count" and arg.startswith("sendMedia:="):
                # exactly one upload of this run, as the count step demands
                want = int(arg.rpartition("=")[2])
                if len(self._files) == want:
                    return True
                self.why = "this run sent %d file(s), the step expects %d" % (len(self._files), want)
                return False
            if kind in ("redact", "react") and arg:
                if self.room_id is None:
                    raise RuntimeError("%s: no room is open" % kind)
                ref, _, key = arg.partition(" ")
                if kind == "react" and not key:
                    raise RuntimeError("react: the step has no key")
                last = {}

                def settled(evs):
                    ev = last["ev"] = self._event(evs, self._resolve(ref, evs))
                    if kind == "redact":
                        return ev.get("redacted") is True
                    if "reactions" not in ev:
                        raise RuntimeError("timeline carries no reactions field")
                    return sum(r.get("count", 0) for r in ev["reactions"] if r.get("key") == key) >= 1

                done, evs = self._await_feed(settled)
                if done:
                    return True
                ev = last["ev"]
                if kind == "redact":
                    self.why = "event %s is not redacted: %s" % (ev.get("event_id"), self._feed_facts(evs))
                    return False
                self.why = "event %s has no reaction %r (reactions: %s): %s" % (
                    ev.get("event_id"), key, json.dumps(ev["reactions"], ensure_ascii=False),
                    self._feed_facts(evs))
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
                if self._cut:
                    # A is offline and cannot be read: the check is over what
                    # A held at the cut, plus, for a text B sent during the
                    # cut, B's own timeline on the real server must hold it
                    # (sent there, not seen by A).
                    if val in (self._cut_snapshot or set()):
                        self.why = "message %r was already in A's timeline at the cut" % val
                        return False
                    if val in self._b_texts:
                        found, evs = self._await_feed(
                            lambda evs: any(e.get("body") == val for e in evs), user=self.b_suffix)
                        if not found:
                            self.why = "B's text %r is not in B's timeline on the server: %s" % (
                                val, self._feed_facts(evs))
                            return False
                    return True
                gone, evs = self._await_feed(lambda evs: self._live() and not any(
                    e.get("body") == val and not e.get("redacted") for e in evs))
                if gone:
                    return True
                self.why = "message %r is still in the room (or no live read): %s" % (
                    val, self._feed_facts(evs))
                return False
            if sid == ROOM_PREVIEW and val:
                el = self.read(ROOM_PREVIEW)
                shown = (el or {}).get("texts", ())
                if val not in shown:
                    return True
                self.why = "text %r is still in the chat-list preview" % val
                return False
            if sid == REACTION_CHIP:
                last = {}

                def cleared(evs):
                    ev = last["ev"] = self._selected(evs)
                    if "reactions" not in ev:
                        raise RuntimeError("timeline carries no reactions field")
                    last["left"] = self._reaction_matches(ev, val)
                    return self._live() and not last["left"]

                gone, evs = self._await_feed(cleared)
                if gone:
                    return True
                self.why = "event %s still shows reaction %s (or no live read): %s" % (
                    last["ev"].get("event_id"), json.dumps(last["left"], ensure_ascii=False),
                    self._feed_facts(evs))
                return False
            raise RuntimeError("expect-absent has no console check for %s (value %r)" % (sid, val))
        elif action in ("expect-present", "expect-text") and sid == REACTION_CHIP:
            if self.room_id is None:
                raise RuntimeError("%s: no room is open" % action)
            val = row.get("value")
            last = {}

            def shown(evs):
                ev = last["ev"] = self._selected(evs)
                if "reactions" not in ev:
                    raise RuntimeError("timeline carries no reactions field")
                return self._reaction_matches(ev, val)

            found, evs = self._await_feed(shown)
            if found:
                return True
            ev = last["ev"]
            self.why = "event %s shows no reaction %r (reactions: %s): %s" % (
                ev.get("event_id"), val, json.dumps(ev["reactions"], ensure_ascii=False),
                self._feed_facts(evs))
            return False
        elif (action == "expect-text" and sid == MESSAGE_BUBBLE
              and row.get("l10n-key") == REMOVED_LABEL_KEY):
            if self.room_id is None:
                raise RuntimeError("expect-text: no room is open")
            last = {}

            def removed(evs):
                ev = last["ev"] = self._selected(evs)
                return ev.get("redacted") is True

            done, evs = self._await_feed(removed)
            if done:
                return True
            self.why = "event %s is not redacted, no removed label: %s" % (
                last["ev"].get("event_id"), self._feed_facts(evs))
            return False
        elif (action == "expect-text" and sid in (MESSAGE_BUBBLE, MESSAGE_LIST)
              and row.get("l10n-key") is None and row.get("value")):
            if self.room_id is None:
                raise RuntimeError("expect-text: no room is open")
            want = row.get("value")
            found, evs = self._await_feed(lambda evs: any(
                e.get("body") == want and not e.get("redacted") for e in evs))
            if found:
                return True
            self.why = "text %r not shown: %s" % (want, self._feed_facts(evs))
            return False
        elif action == "expect-present":
            return self.read(sid) is not None
        elif action == "expect-text" and sid == lg["error"]:
            # the login.error text: what the last login reported, classified by
            # the same rules the login screen classifies a core error with
            if self._login_error is None:
                self.why = "no login error was reported (login did not fail)"
                return False
            got = self._login_error_key(self._login_error)
            want = row.get("l10n-key")
            if got and want in got:
                return True
            self.why = "login error %r is not shown as %s (classified: %s)" % (
                self._login_error, want, got)
            return False
        elif action == "expect-text" and sid is None and (self.armed or self._files):
            val = row.get("value")
            names = [n for n, _ in self.armed] + [f[0] for f in self._files]
            if val in names:
                return True
            self.why = "staged file name %r does not match what was picked/sent (%s)" % (
                val, names)
            return False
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

    # START_CONSOLE_HUB_STEPS
    # contract:
    #   input: a fleet-hub step (action, semantics id, row) of a generated g.tsv.
    #   output: the step's verdict; every value the client read is kept in hub_rows, which
    #     tree-<K>.txt is written from. tap opens the space, expect-present/expect-text read
    #     one element, expect-absent checks it is gone (dup:slug = no duplicate room).
    # sideEffects: calls the hub catalog verb (read-only) and records what it read.
    def _hub_rows(self):
        """Every row of the client's catalog view, as one hub-view call prints it."""
        v = self._call("hub-view")
        rows = v.get("rows")
        if not isinstance(rows, list):
            raise RuntimeError("hub-view: rows missing")
        return [(str(r[0]), str(r[1])) for r in rows
                if isinstance(r, (list, tuple)) and len(r) == 2]

    def record_all(self):
        """Record the whole final catalog view, so the tree artefact is the view's full state."""
        self.hub_rows = self._hub_rows()

    def _hub_values(self, sid):
        """Values the client shows for one semantics id, recorded as artefact rows."""
        values = [value for row_sid, value in self._hub_rows() if row_sid == sid]
        for value in values:
            if (sid, value) not in self.hub_rows:
                self.hub_rows.append((sid, value))
        return values

    def _hub_task_id(self, text):
        """The stored task id behind a card text ('<id> <text>' rows of hub-view)."""
        for shown in self._hub_values(HUB_TASK_CARD):
            tid, _, rest = shown.partition(" ")
            if rest == text:
                return tid
        return None

    def _hub_act(self, tool, **args):
        """One hub action of the core the app runs (bc_console hub-local call)."""
        fields = {k: v for k, v in args.items() if v is not None}
        v = self._call("hub-local", "call", tool, json.dumps(fields, ensure_ascii=False))
        return v.get("result") or {}

    def _hub_task_project(self, task_id):
        """The project of a stored task, asked from the hub itself (never guessed)."""
        rooms = self._call("hub-local", "rooms").get("result") or []
        for room in rooms:
            listed = self._call("hub-local", "call", "task_list",
                                json.dumps({"project": room.get("slug")}))
            items = (listed.get("result") or {}).get("items") or []
            if any(str(t.get("id")) == task_id for t in items):
                return room.get("slug") or ""
        return ""

    def _hub_queue_append(self, role, text):
        """A message to a role: the hub has no action for it, so the queue file is
        appended in the hub's usual format, inside the fixture's own hub."""
        hub_dir = self._env.get("BC_HUB_DIR")
        if not hub_dir or os.path.basename(role) != role:
            raise RuntimeError("owner message: no fixture hub for role %r" % (role,))
        # A queue file has one writer, named in it: this hub's own node name
        # (`<hub dir>.node`, what the core writes its records under).
        try:
            with open(hub_dir.rstrip(os.sep) + ".node", encoding="utf-8") as fh:
                node = fh.read().strip()
        except OSError:
            node = ""
        if not node:
            raise RuntimeError("owner message: the fixture hub has no node name")
        queues = os.path.join(hub_dir, "queues")
        os.makedirs(queues, exist_ok=True)
        stamp = time.strftime("%Y-%m-%d %H:%M", time.gmtime())
        with open(os.path.join(queues, "%s.%s.queue.md" % (role, node)), "a", encoding="utf-8") as fh:
            fh.write("## %s from owner\n%s\n" % (stamp, text))

    def _hub_shown(self, sid):
        values = self._hub_values(sid)
        return "\n".join(values) if values else None

    def _do_hub(self, action, sid, row):
        value = row.get("value")
        if action == "tap":
            if sid == HUB_SPACE:
                self.hub_project = self.hub_role = self.hub_card = None
                self.hub_thread = []
            elif sid == HUB_PROJECT_ROOM:
                if value not in self._hub_values(sid):
                    self.why = "no project room %r" % (value,)
                    return False
                self.hub_project = value
                return True
            elif sid == HUB_AGENT_CONTACT:
                if value not in self._hub_values(sid):
                    self.why = "no agent contact %r" % (value,)
                    return False
                self.hub_role = value
                return True
            elif sid == HUB_TASK_CARD:
                tid = self._hub_task_id(value)
                if tid is None:
                    self.why = "no task card %r" % (value,)
                    return False
                self.hub_card = tid
                return True
            elif sid == HUB_TASK_THREAD:
                if not self.hub_card:
                    self.why = "thread: no card is selected"
                    return False
                self.hub_thread = [v for v in self._hub_values(sid)
                                   if v.startswith(self.hub_card + " ")]
                if not self.hub_thread:
                    self.why = "thread: the card %s has no thread line" % self.hub_card
                    return False
                return True
            elif sid == HUB_TASK_STATUS:
                if not self.hub_card:
                    self.why = "status: no card is selected"
                    return False
                if value in ("high", "med", "normal"):
                    self._hub_act("task_set", id=self.hub_card, priority=value)
                    return True
                if value in ("✅", "❌"):
                    project = self.hub_project or self._hub_task_project(self.hub_card)
                    if not project:
                        self.why = "decision: the card has no project"
                        return False
                    verdict = "approved" if value == "✅" else "rejected"
                    self._hub_act("report", kind="decision", project=project, agent="fixture-role",
                                  text=verdict + ": hub scenario reaction on the task card")
                    return True
                self.why = "status: unknown edit value %r" % (value,)
                return False
            elif sid == HUB_TASK_BUTTON:
                if not self.hub_project:
                    self.why = "task button: no project room is selected"
                    return False
                self._hub_act("task_add", title=value or "agent task", project=self.hub_project)
                return True
            if self._hub_shown(sid) is None:
                self.why = "%s is absent" % sid
                return False
            return True
        if action == "enter-text" and sid == HUB_BOARD:
            if not self.hub_role:
                self.why = "owner message: no agent contact is selected"
                return False
            text = value or ""
            if self.hub_card:
                text += " #" + self.hub_card
            self._hub_queue_append(self.hub_role, text)
            return True
        if action == "wait-sync":
            # K3 is the standalone offline hub: one re-read of the catalog is the sync round.
            self._hub_values(HUB_SPACE)
            return True
        if action in ("expect-present", "expect-text"):
            shown = self._hub_shown(sid)
            if shown is None:
                self.why = "%s is absent" % sid
                return False
            if action == "expect-text" and value is not None:
                # one scenario for all K: "a|b" is the honest set, the exact value
                # per configuration is the verdict's business (verify_kconfig).
                if any(alt == shown or any(alt in line for line in shown.splitlines())
                       for alt in value.split("|")):
                    return True
                self.why = "%r not shown by %s (%r)" % (value, sid, shown)
                return False
            return True
        if action == "expect-absent":
            values = self._hub_values(sid)
            if sid == HUB_PROJECT_ROOM and (value or "").startswith("dup:"):
                if len(values) == len(set(values)):
                    return True
                self.why = "duplicate project room in %r" % (values,)
                return False
            if not values:
                return True
            self.why = "%s is present (%r)" % (sid, values)
            return False
        self.why = "hub-view has no verb for %s on %s" % (action, sid)
        return False
    # END_CONSOLE_HUB_STEPS

    def read(self, sid):
        self.why = ""
        if sid and sid.startswith(HUB_PREFIX):
            try:
                shown = self._hub_shown(sid)
            except RuntimeError as ex:
                self.why = str(ex)
                return None
            if shown is None:
                self.why = "%s is absent" % sid
                return None
            return {"text": shown, "texts": shown.splitlines()}
        if sid == ROOM_PREVIEW:
            try:
                rooms = self._call("rooms").get("rooms")
            except RuntimeError as ex:
                self.why = str(ex)
                return None
            texts = []
            for r in rooms if isinstance(rooms, list) else []:
                if not isinstance(r, dict):
                    continue
                preview = r.get("preview")
                if isinstance(preview, dict) and preview.get("body"):
                    texts.append(str(preview["body"]))
            return {"text": texts[-1] if texts else "", "texts": texts}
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
                self.why = "%s: %s" % (type(ex).__name__, self._scrub(str(ex), (getattr(self, "_pw", None),)))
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
        # The hub catalog steps are offline (bc_console hub-view over BC_HUB_DIR);
        # anything else needs the stand, its accounts and the console binary.
        # A step without a semantics id (wait-sync, a bare expect-text) is not a
        # stand step: only an id outside the fleet-hub screen needs the Matrix stand.
        needs_stand = any((r.get("semantics-id") or "")
                          and not (r.get("semantics-id") or "").startswith(HUB_PREFIX)
                          for r in rows) if rows else True
        wanted = ("BARECHAT_HS", "WL_USER_A", "WL_USER_B", "BC_CONSOLE_BIN") if needs_stand \
            else ("BC_CONSOLE_BIN",)
        for v in wanted:
            if not os.environ.get(v):
                sys.exit("console driver needs env " + v)
        return ConsoleDriver()
    sys.exit("unknown driver " + name)


def write_tree(config, rows, out_dir=None):
    """Write tree-<K>.txt (semantics id|value) from the rows the client read.

    This is the tree producer of the K verdict: it holds only what the client
    observed during the scene, never a store export. The artefacts directory is
    its own (BC_TREE_OUT_DIR, or --out-dir), never BC_HUB_DIR: nothing of a run is
    written into the hub. Returns the path, or None when there is no configuration or no artefacts directory.
    """
    out_dir = out_dir or os.environ.get("BC_TREE_OUT_DIR")
    if not config or not out_dir:
        return None
    path = os.path.join(out_dir, "tree-%s.txt" % config)
    with open(path, "w", encoding="utf-8") as fh:
        for key, value in sorted(rows):
            fh.write("%s|%s\n" % (key, value))
    return path


def main(argv):
    allow = "--allow-unwired" in argv
    name = "model"
    if "--driver" in argv:
        name = argv[argv.index("--driver") + 1]
    config = os.environ.get("BC_HUB_CONFIG")
    if "--config" in argv:
        config = argv[argv.index("--config") + 1]
    out_dir = None
    if "--out-dir" in argv:
        out_dir = argv[argv.index("--out-dir") + 1]
    files = [a for a in argv if a.endswith(".tsv")]
    if "--modelled" in argv:
        rest = [f for f in files if not is_modelled(f)]
        files = [f for f in files if is_modelled(f)]
        print("not modelled: %d table(s), run by the widget and console drivers" % len(rest))
    bad = skipped = 0
    hub_rows = []
    saw_hub = False
    last_hub_driver = None
    # The K matrix's N/A scenarios are the verdict's own list (verify_kconfig.py),
    # never a second copy here: a scenario that does not apply to this
    # configuration is one explicit line with its reason, and is not run.
    from verify_kconfig import N_A_BY_CONFIG
    na = dict(N_A_BY_CONFIG.get(config, [])) if config else {}
    for f in files:
        base = os.path.basename(f)
        scenario = base[: -len(".hub.g.tsv")] if base.endswith(".hub.g.tsv") else ""
        if scenario in na:
            print("N/A %s %s: %s" % (config, scenario, na[scenario]))
            skipped += 1
            continue
        rows = load(f)
        drv = make_driver(name, rows)
        if name == "console" and any(r["action"] == "tap" and r["semantics-id"] == _IDS["chatlist"]["room-row"]
                                     for r in rows):
            # the scenario opens a room row: seed a scene for it first, encrypted
            # when the scenario checks the room's encryption state
            try:
                drv.seed(os.path.basename(f), encrypt=any(r["action"] == "join-encryption-state" for r in rows))
            except (RuntimeError, OSError, subprocess.SubprocessError) as ex:
                print("%s\tseed\tfail\t%s" % (os.path.basename(f), drv._scrub(str(ex), (getattr(drv, "_pw", None),))))
                bad += 1
                continue
        saw_hub = saw_hub or any((r.get("semantics-id") or "").startswith(HUB_PREFIX)
                                 for r in rows)
        for step, res, why in run_scenario(drv, rows):
            print("%s\t%s\t%s\t%s" % (os.path.basename(f), step, "SKIP" if res == SKIP else res, why))
            skipped += res == SKIP
            if res == FAIL or (res == UNWIRED and not allow):
                bad += 1
        if hasattr(drv, "record_all"):
            last_hub_driver = drv
    if saw_hub and last_hub_driver is not None:
        # The tree artefact is the catalog's FINAL state, not the history of what the
        # scenarios read on the way: the store export it is compared with is the
        # final state too, and a value the client saw before a write would otherwise
        # be in the tree only (the write scenario's own edit proved it red).
        last_hub_driver.record_all()
        hub_rows = last_hub_driver.hub_rows
    if saw_hub:
        path = write_tree(config, hub_rows, out_dir)
        print("tree: %s (%d row(s))" % (path or "not written (no config or BC_TREE_OUT_DIR)",
                                        len(hub_rows)))
    print("summary: %d problem(s), %d skipped" % (bad, skipped))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
