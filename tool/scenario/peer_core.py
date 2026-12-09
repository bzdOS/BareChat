#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MODULE_PEER_CORE
# MODULE: peer_core.py
# purpose: The one place where a scenario drives its second account (side B / the peer) through the bc_console
#   binary: one subprocess call per verb, the password on stdin only (slot "-", never argv), one answer format
#   (the console's own JSON dict, `ok` always present). The Android peer (tool/android_scenario/peer.py) and the
#   Windows helper scripts (reaction_wire.py, preview_exit.py) call this API; the CLI below is the same API for
#   shell drivers.
# input: env SCENARIO_DIR (parent of the per-user stores, peer-store/<store>), BC_CONSOLE_BIN, STAND_HOMESERVER;
#   the CLI also reads the password from STAND_ACCOUNTS_FILE (lines user=password, last wins).
#   CLI: peer_core.py <verb> <user> <store> <args...> with verb one of
#     create-room NAME [encrypt]      invite ROOM USER_ID        join ROOM        leave ROOM
#     send ROOM TEXT                  send-file ROOM PATH KIND [MIME]
#     timeline ROOM [LIMIT]           wait ROOM SENDER_FULL TEXT [SECONDS]
# output: CLI: one JSON line (the console's answer; wait: {"ok":bool,"found":bool,"events":N}); rc 0 iff ok.
#   console() returns the parsed dict; a failed call also prints the tool's own words to stderr, the password cut out.
# sideEffects: runs bc_console (HTTP to the homeserver, a store dir under SCENARIO_DIR/peer-store/<store>).
# END_MODULE_PEER_CORE
import base64
import hashlib
import json
import os
import subprocess
import sys
import time

# Pause between two timeline reads while waiting for an event (the wait bound itself is separate).
POLL_S = 0.5
# Bounded budget for confirming a queued send.
FLUSH_SECS = 60

_PROXY_VARS = ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")


def need_env(name):
    v = os.environ.get(name, "")
    if not v:
        print("peer: env %s is not set" % name, file=sys.stderr)
        sys.exit(2)
    return v


def parse_console(out):
    """One console-tool output -> dict with at least "ok" (False for anything unparseable)."""
    for line in reversed(out.strip().splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                v = json.loads(line)
                if isinstance(v, dict):
                    v.setdefault("ok", False)
                    return v
            except ValueError:
                pass
    return {"ok": False, "error": "no JSON in output"}


def message_received(events, sender, needle):
    """A decrypted message from `sender` containing `needle` is in the timeline (an undecryptable event has an
    empty body and never counts)."""
    for ev in events:
        if (ev.get("type") == "m.room.message" and ev.get("sender") == sender
                and needle in (ev.get("body") or "")):
            return True
    return False


def console(user, pw, args, store_name, timeout=180):
    """One console-tool call as `user`; returns the parsed JSON dict."""
    d = os.path.join(need_env("SCENARIO_DIR"), "peer-store", store_name)
    os.makedirs(d, exist_ok=True)
    key = base64.b64encode(hashlib.sha256(("bc_and-store-" + store_name).encode()).digest()).decode()
    e = dict(os.environ, BARECHAT_DB_PATH=d, BARECHAT_STORE_KEY=key, BARECHAT_HS=need_env("STAND_HOMESERVER"))
    for k in _PROXY_VARS:
        e.pop(k, None)
    # The password slot is "-": the console tool reads one line from stdin, so the password never appears in the
    # child's argv (visible in the process list). recover-backup reads a second secret from the same stdin, so it
    # cannot be used through this helper.
    if args[0] == "recover-backup":
        raise ValueError("console(): recover-backup also reads stdin; not supported here")
    r = subprocess.run([need_env("BC_CONSOLE_BIN"), args[0], user, "-"] + args[1:], env=e,
                       input=pw + "\n", capture_output=True, text=True, timeout=timeout)
    # Keep the tool's own words for a failed call, for the step's failure evidence (the runner stores this
    # process's stderr); the password is cut out of them.
    if r.returncode != 0 or not (r.stdout or "").strip():
        note = "console %s rc=%s\n--- stdout\n%s\n--- stderr\n%s\n" % (args[0], r.returncode, r.stdout, r.stderr)
        print(note.replace(pw, "<password>") if pw else note, file=sys.stderr)
    return parse_console(r.stdout)


# ---- the peer verbs: each is one console call as `user` (store = its store name) ----------------------------
# `fn` (default console) is the injectable console call, so a driver can substitute a fake in its own tests.

def _call(fn, user, pw, args, store, timeout=None):
    f = fn or console
    return f(user, pw, args, store) if timeout is None else f(user, pw, args, store, timeout=timeout)


def create_room(user, pw, store, name, encrypt=True, fn=None):
    return _call(fn, user, pw, ["create-room", name] + (["--encrypt"] if encrypt else []), store)


def invite(user, pw, store, room_id, invitee_id, fn=None):
    return _call(fn, user, pw, ["invite", room_id, invitee_id], store)


def join(user, pw, store, room_id, fn=None):
    return _call(fn, user, pw, ["join", room_id], store)


def leave(user, pw, store, room_id, fn=None):
    return _call(fn, user, pw, ["leave", room_id], store)


def sync(user, pw, store, fn=None):
    return _call(fn, user, pw, ["sync"], store)


def login(user, pw, store, fn=None):
    return _call(fn, user, pw, ["login"], store)


def send_text(user, pw, store, room_id, text, fn=None):
    return _call(fn, user, pw, ["send", room_id, text], store)


def send_file(user, pw, store, room_id, path, kind, mime="", fn=None):
    return _call(fn, user, pw, ["send-file", room_id, path, "--kind", kind] + (["--mime", mime] if mime else []), store)


def timeline(user, pw, store, room_id, limit=30, fn=None):
    return _call(fn, user, pw, ["timeline", room_id, str(limit)], store)


def wait_text(user, pw, store, room_id, sender_name, text, secs, limit=30, fn=None, now=None):
    """Poll the timeline until a message of `sender_name` (a user name; the full id is found in the events)
    holds `text`, or `secs` pass. -> (found, last events). `now` is the injectable clock (default time.time)."""
    now = now or time.time
    deadline = now() + secs
    while True:
        events = timeline(user, pw, store, room_id, limit, fn=fn).get("events", [])
        ids = [e["sender"] for e in events if e.get("sender", "").startswith("@" + sender_name + ":")]
        full = ids[0] if ids else ""
        if full and message_received(events, full, text):
            return True, events
        if now() > deadline:
            return False, events


def send_text_confirmed(user, pw, store, room_id, text, flush_secs=None, fn=None, now=None):
    """Send, and when the console answers `queued` keep reading the timeline until the real "$" event id of the
    own message appears or `flush_secs` (default FLUSH_SECS) pass. -> (answer dict, info or None): info is None
    for a send that was not queued; else {"hit": event or None, "elapsed": s, "flushes": n}."""
    now = now or time.time
    flush_secs = FLUSH_SECS if flush_secs is None else flush_secs
    t_send = now()
    r = send_text(user, pw, store, room_id, text, fn=fn)
    if not (r.get("ok") and r.get("queued")):
        return r, None
    deadline = now() + flush_secs
    flushes = 0
    while True:
        flushes += 1
        tl = timeline(user, pw, store, room_id, 30, fn=fn)
        hit = [e for e in tl.get("events", [])
               if e.get("sender", "").startswith("@" + user + ":") and e.get("body") == text
               and e.get("event_id", "").startswith("$")]
        if hit or now() > deadline:
            break
    return r, {"hit": hit[0] if hit else None, "elapsed": now() - t_send, "flushes": flushes}


# ---- the http transport set: the same peer verbs straight over the Matrix client API (no console binary, no
# decryption; used by the Linux wl scenario through tool/linux/wl_peer.py, whose output lines the shell greps).
# Every verb returns (rc, out, err): the text for stdout, the text for stderr, the exit code. The access token is
# passed in, read from a 600 file by the CLI, and is never put into argv or any output.

def http_call(base, method, path, token=None, body=None, timeout=20):
    """One request -> (status, parsed json or {}); status 0 when the server cannot be reached."""
    import urllib.error
    import urllib.request
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("Authorization", "Bearer " + token)
    try:
        with op.open(req, timeout=timeout) as r:
            raw = r.read()
            return r.status, json.loads(raw or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, OSError):
        return 0, {}


def _q(s):
    import urllib.parse
    return urllib.parse.quote(s, safe="")


API = "/_matrix/client/v3"
MEDIA_CONFIG = "/_matrix/media/v3/config"

# The one endpoint table of the peer: every client-server path of every harness (relative to API). {0}.. are
# room / event ids, percent-encoded by path().
PATHS = {
    "login": "/login",
    "logout": "/logout",
    "joined_rooms": "/joined_rooms",
    "create_room": "/createRoom",
    "sync": "/sync?timeout=0&filter={0}",
    "state": "/rooms/{0}/state",
    "name_event": "/rooms/{0}/state/m.room.name/",
    "encryption": "/rooms/{0}/state/m.room.encryption",
    "joined_members": "/rooms/{0}/joined_members",
    "messages": "/rooms/{0}/messages?dir=b&limit={1}",
    "send": "/rooms/{0}/send/m.room.message/{1}",
    "redact": "/rooms/{0}/redact/{1}/{2}",
    "leave": "/rooms/{0}/leave",
    "forget": "/rooms/{0}/forget",
}


def path(name, *args):
    """Relative path of an endpoint of PATHS with its ids percent-encoded."""
    return PATHS[name].format(*[_q(str(a)) for a in args])


def client_json(base, method, rel, token=None, body=None, timeout=30):
    """One raising client-API call (urllib errors propagate: HTTPError, URLError, TimeoutError) -> parsed JSON.
    `rel` is relative to API. No proxy, JSON content type, bearer token when given."""
    import urllib.request
    req = urllib.request.Request(base.rstrip("/") + API + rel, method=method,
                                 data=None if body is None else json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    if token:
        req.add_header("Authorization", "Bearer " + token)
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with op.open(req, timeout=timeout) as resp:
        return json.loads(resp.read() or b"{}")


def login_body(user, pw, device=None):
    body = {"type": "m.login.password", "password": pw, "identifier": {"type": "m.id.user", "user": user}}
    if device:
        body["initial_device_display_name"] = device
    return body


# ---- the raising verbs over an injectable `call(method, rel, token=None, body=None) -> parsed json` (the
# Windows scenario passes its own Scenario.api, a test passes a fake) -----------------------------------------

def mx_login(call, user, pw):
    """Password login -> the whole answer dict (access_token, user_id)."""
    return call("POST", path("login"), body=login_body(user, pw))


def mx_logout(call, tok):
    return call("POST", path("logout"), tok, {})


def mx_joined_rooms(call, tok):
    return call("GET", path("joined_rooms"), tok)["joined_rooms"]


def mx_room_state(call, tok, rid):
    """Full state event list of one room."""
    return call("GET", path("state", rid), tok)


def mx_room_name_event(call, tok, rid):
    """Content of the m.room.name state event (HTTPError 404 for a room without a name)."""
    return call("GET", path("name_event", rid), tok)


def mx_messages(call, tok, rid, limit=30):
    """The raw /messages?dir=b chunk of a room."""
    return call("GET", path("messages", rid, limit), tok)["chunk"]


def mx_leave(call, tok, rid):
    return call("POST", path("leave", rid), tok, {})


def mx_forget(call, tok, rid):
    return call("POST", path("forget", rid), tok, {})


def state_has_name(state, name):
    """A state event list holds an m.room.name event with exactly this name."""
    return any(e.get("type") == "m.room.name" and e["content"].get("name") == name for e in state)


def state_created_since(state, since_ms):
    """A state event list holds an m.room.create event created at or after since_ms."""
    return any(e.get("type") == "m.room.create" and e.get("origin_server_ts", 0) >= since_ms for e in state)


def fetch_chunk(base, token, room_id, limit, timeout=20):
    """GET /messages?dir=b of a room -> (status, chunk list): the one message fetch of every http verb and of
    raw_messages."""
    st, js = http_call(base, "GET", API + path("messages", room_id, limit),
                       token, None, timeout)
    return st, (js.get("chunk", []) if st == 200 else [])


def from_sender(ev, sender_part):
    """The one sender match of the http verbs: the part is a substring of the event's sender id."""
    return sender_part in str(ev.get("sender", ""))


def upload_size(js):
    """m.upload.size of a /media/v3/config answer as a positive int, else None (shared by the Android peer's
    upload_limit and the http uploadlimit verb)."""
    size = js.get("m.upload.size") if isinstance(js, dict) else None
    return size if isinstance(size, int) and not isinstance(size, bool) and size > 0 else None


def http_login(base, user, pw, tokfile):
    st, js = http_call(base, "POST", API + path("login"), None, login_body(user, pw, "scenario peer"))
    if st != 200 or "access_token" not in js:
        return 1, "login failed http=%s" % st, ""
    fd = os.open(tokfile, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(js["access_token"])
    return 0, "logged in", ""


def http_logout(base, tok):
    st, _ = http_call(base, "POST", API + path("logout"), tok, {})
    return (0, "logged out", "") if st == 200 else (1, "logout failed http=%s" % st, "")


def http_leave(base, tok, room):
    """Leave, then forget, exactly the one room id given. A failed leave is not followed by a forget."""
    st, _ = http_call(base, "POST", API + path("leave", room), tok, {})
    if st != 200:
        return 1, "leave failed http=%s" % st, ""
    st, _ = http_call(base, "POST", API + path("forget", room), tok, {})
    if st != 200:
        return 1, "forget failed http=%s" % st, ""
    return 0, "left and forgot", ""


def http_list_stale(base, tok, label, name_re):
    """Read only: one line per joined room whose name matches name_re: '<label> <name> last_event=<UTC time>'."""
    st, js = http_call(base, "GET", API + path("joined_rooms"), tok)
    if st != 200:
        return 1, "list failed http=%s" % st, ""
    lines, n = [], 0
    for rid in js.get("joined_rooms", []):
        st, state = http_call(base, "GET", API + path("state", rid), tok)
        name = next((e.get("content", {}).get("name") for e in (state if st == 200 and isinstance(state, list) else [])
                     if e.get("type") == "m.room.name"), None)
        if not name_re.match(name or ""):
            continue
        st, msgs = http_call(base, "GET", API + path("messages", rid, 1), tok)
        chunk = msgs.get("chunk", []) if st == 200 else []
        ts = chunk[0].get("origin_server_ts") if chunk else None
        when = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts / 1000)) if ts else "unknown"
        lines.append("%s %s last_event=%s" % (label, name, when))
        n += 1
    lines.append("%s rooms=%d" % (label, n))
    return 0, "\n".join(lines), ""


def http_create(base, tok, name, invitee="", enc=""):
    body = {"name": name, "preset": "private_chat"}
    if invitee:
        body["invite"] = [invitee]
    if enc == "enc":
        body["initial_state"] = [{"type": "m.room.encryption", "state_key": "",
                                  "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]
    st, js = http_call(base, "POST", API + path("create_room"), tok, body)
    if st != 200 or "room_id" not in js:
        return 1, "create failed http=%s" % st, ""
    return 0, js["room_id"], ""


def http_send(base, tok, room, body):
    txn = "t%d" % int(time.time() * 1000)
    st, _ = http_call(base, "PUT", API + path("send", room, txn), tok,
                      {"msgtype": "m.text", "body": body})
    return (0, "sent", "") if st == 200 else (1, "send failed http=%s" % st, "")


def http_wait(base, tok, room, needle, secs, sender_part="", sleep=time.sleep, now=time.time):
    end = now() + float(secs)
    while True:
        st, chunk = fetch_chunk(base, tok, room, 30)
        for ev in chunk:
            if ev.get("type") == "m.room.message" and needle in ev.get("content", {}).get("body", "") \
                    and sender_part in ev.get("sender", ""):
                return 0, "found sender=%s" % ev["sender"], ""
        if now() >= end:
            return 1, "not found (last http=%s)" % st, ""
        sleep(2)


def http_ids(base, tok, room, sender_part):
    """Event ids of every event of the sender in the room (any type), comma separated."""
    st, chunk = fetch_chunk(base, tok, room, 100)
    if st != 200:
        return 1, "ids failed http=%s" % st, ""
    return 0, "ids=" + ",".join(e["event_id"] for e in chunk if from_sender(e, sender_part) and e.get("event_id")), ""


def is_edit(ev):
    return ev.get("content", {}).get("m.relates_to", {}).get("rel_type") == "m.replace"


def http_newmsg(base, tok, room, needle, secs, sender_part, known="", sleep=time.sleep, now=time.time):
    """Wait for a message of the sender with the needle in its body that is its OWN new event: its id is not in
    the known list and it is not an m.replace edit. A hit that is an edit is a failure ('replaces')."""
    skip = set(x for x in known.split(",") if x)
    end = now() + float(secs)
    while True:
        st, chunk = fetch_chunk(base, tok, room, 50)
        edit = None
        for ev in chunk:
            if ev.get("type") != "m.room.message" or not from_sender(ev, sender_part):
                continue
            if needle not in ev.get("content", {}).get("body", "") or ev.get("event_id") in skip:
                continue
            if is_edit(ev):
                edit = ev
                continue
            return 0, "new event=%s" % ev.get("event_id"), ""
        if now() >= end:
            return 1, ("replaces an earlier message (edit event, no event of its own)" if edit
                       else "not found (last http=%s)" % st), ""
        sleep(2)


def raw_summary_http(chunk, sender_part):
    """What the server shows for one sender: (plain m.reaction events anywhere, encrypted events from the
    sender, redactions from the sender, cleartext m.room.message from the sender)."""
    mine = [e for e in chunk if from_sender(e, sender_part)]
    return (sum(1 for e in chunk if e.get("type") == "m.reaction"),
            sum(1 for e in mine if e.get("type") == "m.room.encrypted"),
            sum(1 for e in mine if e.get("type") == "m.room.redaction"),
            sum(1 for e in mine if e.get("type") == "m.room.message"))


def http_raw(base, tok, room, sender_part):
    """Raw /messages of the room as the server returns it (no decryption), counted per kind."""
    st, chunk = fetch_chunk(base, tok, room, 200)
    if st != 200:
        return 1, "raw failed http=%s" % st, ""
    pr, en, rd, pm = raw_summary_http(chunk, sender_part)
    return 0, ("raw ok plain_reactions=%d encrypted_from_sender=%d redactions_from_sender=%d "
               "plain_messages_from_sender=%d" % (pr, en, rd, pm)), ""


def http_redact(base, tok, room, sender_part, now=time.time):
    """Redact the newest not yet redacted message of the sender (an m.room.encrypted or m.room.message event; in
    an encrypted room the body cannot be matched, the newest one is the one just sent)."""
    st, chunk = fetch_chunk(base, tok, room, 50)
    if st != 200:
        return 1, "redact failed: messages http=%s" % st, ""
    for ev in chunk:
        if from_sender(ev, sender_part) and ev.get("type") in ("m.room.encrypted", "m.room.message") \
                and "redacted_because" not in ev.get("unsigned", {}):
            txn = "r%d" % int(now() * 1000)
            st, _ = http_call(base, "PUT", API + path("redact", room, ev["event_id"], txn),
                              tok, {"reason": "scenario delete gate"})
            return (0, "redacted %s" % ev["event_id"], "") if st == 200 else (1, "redact failed http=%s" % st, "")
    return 1, "redact failed: no message of the sender", ""


def http_enc(base, tok, room):
    st, js = http_call(base, "GET", API + path("encryption", room), tok)
    if st == 200 and js.get("algorithm"):
        return 0, "encrypted %s" % js["algorithm"], ""
    if st == 404:
        return 0, "plain", ""
    return 1, "unknown http=%s" % st, ""


def http_joined(base, tok, room, user, secs, sleep=time.sleep, now=time.time):
    """Wait until the user appears among the joined members of the room."""
    end = now() + float(secs)
    while True:
        st, js = http_call(base, "GET", API + path("joined_members", room), tok)
        if st == 200 and user in js.get("joined", {}):
            return 0, "joined", ""
        if now() >= end:
            return 1, "not joined", ""
        sleep(2)


def select_stale(rooms, keep, stale_re):
    """rooms: (room_id, name, membership) triples -> the (room_id, name) pairs to decline: pending invites whose
    name matches stale_re and is not the room named keep."""
    return [(rid, name) for rid, name, mem in rooms
            if mem == "invite" and name != keep and stale_re.match(name or "")]


def http_decline_old(base, tok, keep, stale_re):
    """Leave every pending invite whose name matches stale_re except the room named keep."""
    flt = json.dumps({"room": {"timeline": {"limit": 0}, "state": {"limit": 0}, "ephemeral": {"types": []}},
                      "presence": {"types": []}, "account_data": {"types": []}})
    err = []

    def stale():
        st, js = http_call(base, "GET", API + path("sync", flt), tok, None, 60)
        if st != 200:
            return None
        rows = []
        for rid, info in (js.get("rooms", {}).get("invite", {}) or {}).items():
            name = ""
            for ev in info.get("invite_state", {}).get("events", []):
                if ev.get("type") == "m.room.name":
                    name = ev.get("content", {}).get("name", "") or ""
            rows.append((rid, name, "invite"))
        return select_stale(rows, keep, stale_re)
    done = 0
    for _ in range(3):
        found = stale()
        if found is None:
            return 1, "sync failed", "\n".join(err)
        if not found:
            break
        for rid, _name in found:
            st, _ = http_call(base, "POST", API + path("leave", rid), tok, {})
            if st != 200:
                return 1, "decline failed http=%s" % st, "\n".join(err)
            done += 1
            err.append("declined invite to %s" % _name)
    # the count is only believed after a fresh sync shows no stale invite left
    left = stale()
    if left is None:
        return 1, "sync failed", "\n".join(err)
    if left:
        return 1, "declined %d, still pending: %s" % (done, ", ".join(n for _r, n in left)), "\n".join(err)
    return 0, "declined %d, remaining 0" % done, "\n".join(err)


def http_uploadlimit(base, tok):
    """m.upload.size of /_matrix/media/v3/config as a number of bytes, or the word none."""
    st, js = http_call(base, "GET", MEDIA_CONFIG, tok)
    if st != 200:
        return 1, "unknown http=%s" % st, ""
    size = upload_size(js)
    return 0, str(size if size is not None else "none"), ""


def raw_messages(user, pw, room_id):
    """Raw /messages chunk of a room as the peer's server connection returns it (no decryption), through a
    short-lived login of its own that is logged out again. -> list of events; raises RuntimeError without
    secrets."""
    base = need_env("STAND_HOMESERVER").rstrip("/")
    st, lg = http_call(base, "POST", API + path("login"), None, login_body(user, pw, "scenario-raw"), 60)
    tok = lg.get("access_token") if st == 200 else None
    if not tok:
        raise RuntimeError("raw login failed: %s" % ("URLError" if st == 0 else "HTTPError" if st != 200 else "KeyError"))
    try:
        st, chunk = fetch_chunk(base, tok, room_id, 200, 60)
        if st != 200:
            raise RuntimeError("raw messages failed: %s" % ("URLError" if st == 0 else "HTTPError"))
        return chunk
    finally:
        http_call(base, "POST", API + path("logout"), tok, {}, 60)


# ---- CLI --------------------------------------------------------------------------------------------------

def _password(user):
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import stand_prep
    return stand_prep.password_of(user, os.environ.get("STAND_ACCOUNTS_FILE", ""))


def cli(argv):
    if len(argv) < 4:
        print("usage: peer_core.py <create-room|invite|join|leave|send|send-file|timeline|wait> <user> <store> ...",
              file=sys.stderr)
        return 2
    verb, user, store, a = argv[0], argv[1], argv[2], argv[3:]
    pw = _password(user)
    if not pw:
        print(json.dumps({"ok": False, "error": "no password in the accounts file"}))
        return 1
    if verb == "create-room" and a:
        r = create_room(user, pw, store, a[0], len(a) < 2 or a[1] != "plain")
    elif verb == "invite" and len(a) >= 2:
        r = invite(user, pw, store, a[0], a[1])
    elif verb == "join" and a:
        r = join(user, pw, store, a[0])
    elif verb == "leave" and a:
        r = leave(user, pw, store, a[0])
    elif verb == "send" and len(a) >= 2:
        r = send_text(user, pw, store, a[0], a[1])
    elif verb == "send-file" and len(a) >= 3:
        r = send_file(user, pw, store, a[0], a[1], a[2], a[3] if len(a) > 3 else "")
    elif verb == "timeline" and a:
        r = timeline(user, pw, store, a[0], a[1] if len(a) > 1 else 30)
    elif verb == "wait" and len(a) >= 3:
        found, events = wait_text(user, pw, store, a[0], a[1], a[2], int(a[3]) if len(a) > 3 else 90)
        r = {"ok": found, "found": found, "events": len(events)}
    else:
        print("peer_core: bad arguments", file=sys.stderr)
        return 2
    print(json.dumps(r))
    return 0 if r.get("ok") else 1


if __name__ == "__main__":
    sys.exit(cli(sys.argv[1:]))
