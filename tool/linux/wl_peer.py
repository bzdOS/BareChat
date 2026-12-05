#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_PEER
# purpose: Console Matrix client for the second side of the wayland scenario: sign in,
#   create a room, send, wait for a message, read the room's encryption state.
# intent: Passwords come on stdin only; the access token is written to a 600 file, never
#   printed. Every command prints one short line and exits 0 on success, 1 otherwise.
# context: Env WL_HS_URL (homeserver base URL). Used by wl_scenario.sh.
# END_WL_PEER
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = os.environ.get("WL_HS_URL", "").rstrip("/")
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def call(method, path, token=None, body=None, timeout=20):
    """One request; returns (status, parsed json or {})."""
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(BASE + path, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("Authorization", "Bearer " + token)
    try:
        with OPENER.open(req, timeout=timeout) as r:
            raw = r.read()
            return r.status, json.loads(raw or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, OSError):
        return 0, {}


def token_of(path):
    with open(path) as f:
        return f.read().strip()


def q(s):
    return urllib.parse.quote(s, safe="")


def cmd_login(user, tokfile):
    pw = sys.stdin.read().strip()
    st, js = call("POST", "/_matrix/client/v3/login", body={
        "type": "m.login.password", "identifier": {"type": "m.id.user", "user": user},
        "password": pw, "initial_device_display_name": "scenario peer"})
    if st != 200 or "access_token" not in js:
        print("login failed http=%s" % st)
        return 1
    fd = os.open(tokfile, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(js["access_token"])
    print("logged in")
    return 0


def cmd_logout(tokfile):
    if not os.path.isfile(tokfile):
        print("no token")
        return 0
    st, _ = call("POST", "/_matrix/client/v3/logout", token_of(tokfile), {})
    if st != 200:
        print("logout failed http=%s" % st)
        return 1
    print("logged out")
    return 0


def cmd_leave(tokfile, room):
    """Leave, then forget, exactly the one room id given. A failed leave is not
    followed by a forget."""
    if not os.path.isfile(tokfile):
        print("no token")
        return 1
    tok = token_of(tokfile)
    st, _ = call("POST", "/_matrix/client/v3/rooms/%s/leave" % q(room), tok, {})
    if st != 200:
        print("leave failed http=%s" % st)
        return 1
    st, _ = call("POST", "/_matrix/client/v3/rooms/%s/forget" % q(room), tok, {})
    if st != 200:
        print("forget failed http=%s" % st)
        return 1
    print("left and forgot")
    return 0


LIST_NAME = re.compile(r"^(scen|scn)-")


def cmd_list_stale(tokfile, label="?"):
    """Read only: one line per joined room whose name starts scen- or scn-:
    '<label> <name> last_event=<UTC time>'. Only GET requests are made."""
    tok = token_of(tokfile)
    st, js = call("GET", "/_matrix/client/v3/joined_rooms", tok)
    if st != 200:
        print("list failed http=%s" % st)
        return 1
    n = 0
    for rid in js.get("joined_rooms", []):
        st, state = call("GET", "/_matrix/client/v3/rooms/%s/state" % q(rid), tok)
        name = next((e.get("content", {}).get("name") for e in (state if st == 200 and isinstance(state, list) else [])
                     if e.get("type") == "m.room.name"), None)
        if not LIST_NAME.match(name or ""):
            continue
        st, msgs = call("GET", "/_matrix/client/v3/rooms/%s/messages?dir=b&limit=1" % q(rid), tok)
        chunk = msgs.get("chunk", []) if st == 200 else []
        ts = chunk[0].get("origin_server_ts") if chunk else None
        when = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ts / 1000)) if ts else "unknown"
        print("%s %s last_event=%s" % (label, name, when))
        n += 1
    print("%s rooms=%d" % (label, n))
    return 0


def cmd_create(tokfile, name, invitee="", enc=""):
    body = {"name": name, "preset": "private_chat"}
    if invitee:
        body["invite"] = [invitee]
    if enc == "enc":
        body["initial_state"] = [{"type": "m.room.encryption", "state_key": "",
                                  "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]
    st, js = call("POST", "/_matrix/client/v3/createRoom", token_of(tokfile), body)
    if st != 200 or "room_id" not in js:
        print("create failed http=%s" % st)
        return 1
    print(js["room_id"])
    return 0


def cmd_send(tokfile, room, body):
    txn = "t%d" % int(time.time() * 1000)
    st, js = call("PUT", "/_matrix/client/v3/rooms/%s/send/m.room.message/%s" % (q(room), txn),
                  token_of(tokfile), {"msgtype": "m.text", "body": body})
    print("sent" if st == 200 else "send failed http=%s" % st)
    return 0 if st == 200 else 1


def cmd_wait(tokfile, room, needle, secs, sender_part=""):
    end = time.time() + float(secs)
    tok = token_of(tokfile)
    st = 0
    while True:
        st, js = call("GET", "/_matrix/client/v3/rooms/%s/messages?dir=b&limit=30" % q(room), tok)
        for ev in js.get("chunk", []) if st == 200 else []:
            if ev.get("type") == "m.room.message" and needle in ev.get("content", {}).get("body", "") \
                    and sender_part in ev.get("sender", ""):
                print("found sender=%s" % ev["sender"])
                return 0
        if time.time() >= end:
            print("not found (last http=%s)" % st)
            return 1
        time.sleep(2)


def cmd_ids(tokfile, room, sender_part):
    """Event ids of every event of the sender in the room (any type), comma separated."""
    st, js = call("GET", "/_matrix/client/v3/rooms/%s/messages?dir=b&limit=100" % q(room), token_of(tokfile))
    if st != 200:
        print("ids failed http=%s" % st)
        return 1
    ids = [e["event_id"] for e in js.get("chunk", []) if sender_part in str(e.get("sender", "")) and e.get("event_id")]
    print("ids=" + ",".join(ids))
    return 0


def is_edit(ev):
    return ev.get("content", {}).get("m.relates_to", {}).get("rel_type") == "m.replace"


def cmd_newmsg(tokfile, room, needle, secs, sender_part, known=""):
    """Wait for a message of the sender with the needle in its body that is its OWN new event: its id
    is not in the known list and it is not an m.replace edit. A hit that is an edit is a failure
    ('replaces'): the app sent the next message as another edit of an earlier one."""
    skip = set(x for x in known.split(",") if x)
    end = time.time() + float(secs)
    tok = token_of(tokfile)
    st = 0
    while True:
        st, js = call("GET", "/_matrix/client/v3/rooms/%s/messages?dir=b&limit=50" % q(room), tok)
        edit = None
        for ev in js.get("chunk", []) if st == 200 else []:
            if ev.get("type") != "m.room.message" or sender_part not in str(ev.get("sender", "")):
                continue
            if needle not in ev.get("content", {}).get("body", "") or ev.get("event_id") in skip:
                continue
            if is_edit(ev):
                edit = ev
                continue
            print("new event=%s" % ev.get("event_id"))
            return 0
        if time.time() >= end:
            print("replaces an earlier message (edit event, no event of its own)" if edit else "not found (last http=%s)" % st)
            return 1
        time.sleep(2)


def raw_summary(chunk, sender_part):
    """What the server shows for one sender: (plain m.reaction events anywhere, encrypted events
    from the sender, redactions from the sender, cleartext m.room.message from the sender)."""
    mine = [e for e in chunk if sender_part in str(e.get("sender", ""))]
    return (sum(1 for e in chunk if e.get("type") == "m.reaction"),
            sum(1 for e in mine if e.get("type") == "m.room.encrypted"),
            sum(1 for e in mine if e.get("type") == "m.room.redaction"),
            sum(1 for e in mine if e.get("type") == "m.room.message"))


def cmd_raw(tokfile, room, sender_part):
    """Raw /messages of the room as the server returns it (no decryption), counted per kind."""
    st, js = call("GET", "/_matrix/client/v3/rooms/%s/messages?dir=b&limit=200" % q(room), token_of(tokfile))
    if st != 200:
        print("raw failed http=%s" % st)
        return 1
    pr, en, rd, pm = raw_summary(js.get("chunk", []), sender_part)
    print("raw ok plain_reactions=%d encrypted_from_sender=%d redactions_from_sender=%d plain_messages_from_sender=%d"
          % (pr, en, rd, pm))
    return 0


def cmd_redact(tokfile, room, sender_part):
    """Redact the newest not yet redacted message of the sender (an m.room.encrypted or m.room.message
    event; in an encrypted room the body cannot be matched, the newest one is the one just sent)."""
    tok = token_of(tokfile)
    st, js = call("GET", "/_matrix/client/v3/rooms/%s/messages?dir=b&limit=50" % q(room), tok)
    if st != 200:
        print("redact failed: messages http=%s" % st)
        return 1
    for ev in js.get("chunk", []):
        if sender_part in str(ev.get("sender", "")) and ev.get("type") in ("m.room.encrypted", "m.room.message") \
                and "redacted_because" not in ev.get("unsigned", {}):
            txn = "r%d" % int(time.time() * 1000)
            st, _ = call("PUT", "/_matrix/client/v3/rooms/%s/redact/%s/%s" % (q(room), q(ev["event_id"]), txn),
                         tok, {"reason": "scenario delete gate"})
            print("redacted %s" % ev["event_id"] if st == 200 else "redact failed http=%s" % st)
            return 0 if st == 200 else 1
    print("redact failed: no message of the sender")
    return 1


def cmd_enc(tokfile, room):
    st, js = call("GET", "/_matrix/client/v3/rooms/%s/state/m.room.encryption" % q(room), token_of(tokfile))
    if st == 200 and js.get("algorithm"):
        print("encrypted %s" % js["algorithm"])
    elif st == 404:
        print("plain")
    else:
        print("unknown http=%s" % st)
        return 1
    return 0


def cmd_joined(tokfile, room, user, secs):
    """Wait until the user appears among the joined members of the room."""
    end = time.time() + float(secs)
    tok = token_of(tokfile)
    while True:
        st, js = call("GET", "/_matrix/client/v3/rooms/%s/joined_members" % q(room), tok)
        if st == 200 and user in js.get("joined", {}):
            print("joined")
            return 0
        if time.time() >= end:
            print("not joined")
            return 1
        time.sleep(2)


STALE_NAME = re.compile(r"^(scn|lite)-[0-9]+$")


def select_stale(rooms, keep):
    """rooms: (room_id, name, membership) triples. Returns the (room_id, name) pairs to decline:
    pending invites whose name is scn-<digits> or lite-<digits> and is not the room named keep."""
    return [(rid, name) for rid, name, mem in rooms
            if mem == "invite" and name != keep and STALE_NAME.match(name or "")]


def cmd_select_stale(keep):
    """Test hook: tab-separated room_id, name, membership lines on stdin; prints the room ids to decline."""
    rows = [tuple((ln.rstrip("\n").split("\t") + ["", ""])[:3]) for ln in sys.stdin if ln.strip()]
    for rid, _name in select_stale(rows, keep):
        print(rid)
    return 0


def cmd_decline_old(tokfile, keep):
    """Leave every pending invite to a room named scn-* or lite-* except the room named keep."""
    tok = token_of(tokfile)
    flt = json.dumps({"room": {"timeline": {"limit": 0}, "state": {"limit": 0}, "ephemeral": {"types": []}},
                      "presence": {"types": []}, "account_data": {"types": []}})
    def stale():
        st, js = call("GET", "/_matrix/client/v3/sync?timeout=0&filter=" + q(flt), tok, timeout=60)
        if st != 200:
            return None
        rows = []
        for rid, info in (js.get("rooms", {}).get("invite", {}) or {}).items():
            name = ""
            for ev in info.get("invite_state", {}).get("events", []):
                if ev.get("type") == "m.room.name":
                    name = ev.get("content", {}).get("name", "") or ""
            rows.append((rid, name, "invite"))
        return select_stale(rows, keep)
    done = 0
    for _ in range(3):
        found = stale()
        if found is None:
            print("sync failed")
            return 1
        if not found:
            break
        for rid, _name in found:
            st, _ = call("POST", "/_matrix/client/v3/rooms/%s/leave" % q(rid), tok, {})
            if st != 200:
                print("decline failed http=%s" % st)
                return 1
            done += 1
            print("declined invite to %s" % _name, file=sys.stderr)
    # the count is only believed after a fresh sync shows no scn-/lite- invite left
    left = stale()
    if left is None:
        print("sync failed")
        return 1
    if left:
        print("declined %d, still pending: %s" % (done, ", ".join(n for _r, n in left)))
        return 1
    print("declined %d, remaining 0" % done)
    return 0


def cmd_uploadlimit(tokfile):
    """m.upload.size of /_matrix/media/v3/config as a number of bytes, or the word none when the server states none."""
    st, js = call("GET", "/_matrix/media/v3/config", token_of(tokfile))
    if st != 200:
        print("unknown http=%s" % st)
        return 1
    size = js.get("m.upload.size")
    print(size if isinstance(size, int) and not isinstance(size, bool) and size > 0 else "none")
    return 0


def main(argv):
    if len(argv) == 3 and argv[1] == "select-stale":
        return cmd_select_stale(argv[2])
    if not BASE or len(argv) < 2:
        print("usage: WL_HS_URL=<url> wl_peer.py login|create|send|wait|enc|joined|raw|redact|decline-old|leave ...")
        return 2
    c, a = argv[1], argv[2:]
    table = {"login": (cmd_login, 2), "create": (cmd_create, 2), "send": (cmd_send, 3),
             "wait": (cmd_wait, 4), "enc": (cmd_enc, 2), "joined": (cmd_joined, 4),
             "raw": (cmd_raw, 3), "redact": (cmd_redact, 3), "decline-old": (cmd_decline_old, 2),
             "ids": (cmd_ids, 3), "newmsg": (cmd_newmsg, 5), "logout": (cmd_logout, 1), "leave": (cmd_leave, 2), "list-stale": (cmd_list_stale, 1),
             "uploadlimit": (cmd_uploadlimit, 1)}
    if c not in table or len(a) < table[c][1]:
        print("bad command")
        return 2
    return table[c][0](*a)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
