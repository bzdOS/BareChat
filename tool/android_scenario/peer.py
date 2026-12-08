#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_SCENARIO_PEER
# purpose: Second-party chat participant for the device scenario, run as its
#   own host process (the console client of the core) logged in as a second
#   sandbox user: sets up the shared rooms, waits for and decrypts the
#   phone's messages, and replies. A third sandbox user (SCENARIO_THIRD) is
#   the second new participant of the creator-writes-first room.
# input: env STAND_HOMESERVER (stand base URL), STAND_ACCOUNTS_FILE (credentials
#   file, mode 600), BC_CONSOLE_BIN (console client binary), SCENARIO_DIR (run
#   directory), SCENARIO_PEER, SCENARIO_PHONE, SCENARIO_THIRD (user suffixes
#   already registered through the stand account script);
#   argv: setup | newroom | member ROOM_KEY | wait ROOM_KEY SENDER_SHORT TEXT [SECONDS]
#   | wait3 ROOM_KEY SENDER_SHORT TEXT [SECONDS] | reply ROOM_KEY TEXT
#   | raw ROOM_KEY SENDER_SHORT | rawlist ROOM_KEY | rawevent ROOM_KEY EVENT_ID | fetchapp ROOM_KEY KIND OUTDIR [SECONDS] | react ROOM_KEY SENDER_SHORT [SECONDS]
#   (raw reads the room's /messages as the server returns it, through its own
#   short-lived login; react waits for a decrypted reaction from the sender)
#   (wait3 reads the room as the third user). One command from the driver:
#   scenario.py starts this file itself; run it by hand only to debug.
# output: one summary line per call, e.g. `peer wait ok room=enc got=1`, and
#   when the reader could not decrypt an event its id too,
#   `... undecryptable=1 utd_events=$id`; redacted encrypted events are not
#   undecryptable and show as ` redacted_encrypted=<n>` instead;
#   rc 0 ok, 1 not ok, 2 usage.
# sideEffects: runs the console client (HTTP to the homeserver, per-user
#   store under SCENARIO_DIR/peer-store); setup prunes the bc_and rooms of
#   past runs (its own short-lived login: kicks the phone and third users
#   out, then leaves) before creating one encrypted room, newroom another
#   (both invite the phone user); writes
#   SCENARIO_DIR/rooms.json (room ids only, no secrets).
# END_SCENARIO_PEER

import hashlib
import base64
import json
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402

# Pause between two timeline reads while waiting for an event (the wait bound itself is unchanged).
PEER_POLL_S = 0.5


# Bounded budget for confirming a queued reply (same as the react wait).
REPLY_FLUSH_SECS = 60


def env(name):
    v = os.environ.get(name, "")
    if not v:
        print("peer: env %s is not set" % name, file=sys.stderr)
        sys.exit(2)
    return v


# purpose: One console-tool call as `user`; returns the parsed JSON dict.
def console(user, pw, args, store_name, timeout=180):
    d = os.path.join(env("SCENARIO_DIR"), "peer-store", store_name)
    os.makedirs(d, exist_ok=True)
    key = base64.b64encode(hashlib.sha256(("bc_and-store-" + store_name).encode()).digest()).decode()
    e = dict(os.environ, BARECHAT_DB_PATH=d, BARECHAT_STORE_KEY=key, BARECHAT_HS=env("STAND_HOMESERVER"))
    for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"):
        e.pop(k, None)
    # The password slot is "-": the console tool reads one line from stdin, so
    # the password never appears in the child's argv (visible in the process
    # list). recover-backup reads a second secret from the same stdin, so it
    # cannot be used through this helper.
    if args[0] == "recover-backup":
        raise ValueError("console(): recover-backup also reads stdin; not supported here")
    r = subprocess.run([env("BC_CONSOLE_BIN"), args[0], user, "-"] + args[1:], env=e,
                       input=pw + "\n", capture_output=True, text=True, timeout=timeout)
    # Keep the tool's own words for a failed call, for the step's failure evidence
    # (the runner stores this process's stderr); the password is cut out of them.
    if r.returncode != 0 or not (r.stdout or "").strip():
        note = "console %s rc=%s\n--- stdout\n%s\n--- stderr\n%s\n" % (args[0], r.returncode, r.stdout, r.stderr)
        print(note.replace(pw, "<password>") if pw else note, file=sys.stderr)
    return lib.parse_console(r.stdout)


class Accounts:
    # Lazy name -> password map backed by the shared stand script.
    def __contains__(self, user):
        try:
            lib.password(user)
            return True
        except RuntimeError:
            return False

    def __getitem__(self, user):
        return lib.password(user)


def accounts():
    env("STAND_ACCOUNTS_FILE")
    return Accounts()


# purpose: One word for a revoke-check answer. The server refusing the old token after the
#   logout (refused_unknown_token) is what removes the device, so it counts as ok even when the
#   console did not see the core's session-ended event in its short window (ok=false).
def logout_status(r):
    if r.get("ok"):
        return "ok"
    if r.get("refused_unknown_token"):
        return "ok (token refused)"
    return r.get("error") or "not confirmed"


# purpose: End the console sessions of this run (peer and third) so the run leaves no devices
#   behind: the console verb revoke-check restores the saved session of the store and logs it
#   out for real. A store with no saved session is skipped (console() would log in anew and
#   create the very device we mean to remove). One line per session, `peer logout <name>: ok|<error>`.
#   Never raises and never decides a verdict; returns the lines.
def logout_sessions(a, names, console_fn=None, store_exists=None):
    console_fn = console_fn or console
    if store_exists is None:
        def store_exists(n):
            return os.path.isdir(os.path.join(os.environ.get("SCENARIO_DIR", ""), "peer-store", n))
    lines = []
    for name in names:
        try:
            if not store_exists(name):
                lines.append("peer logout %s: ok (no session)" % name)
                continue
            r = console_fn(name, a[name], ["revoke-check"], name)
            lines.append("peer logout %s: %s" % (name, logout_status(r)))
        except Exception as ex:  # hygiene must never change the run
            lines.append("peer logout %s: %s" % (name, type(ex).__name__))
    return lines


# purpose: Raw /messages chunk of a room as the peer's server connection returns
#   it (no decryption), through a short-lived login of its own that is logged
#   out again. output: list of events; raises RuntimeError without secrets.
def raw_messages(user, pw, room_id):
    import urllib.parse
    import urllib.request
    base = env("STAND_HOMESERVER").rstrip("/") + "/_matrix/client/v3"
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def call(method, path, body=None, token=None):
        h = {"Content-Type": "application/json"}
        if token:
            h["Authorization"] = "Bearer " + token
        rq = urllib.request.Request(base + path, data=json.dumps(body).encode() if body is not None else None,
                                    headers=h, method=method)
        with op.open(rq, timeout=60) as r:
            return json.loads(r.read().decode() or "{}")

    try:
        tok = call("POST", "/login", {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user},
                                       "password": pw, "initial_device_display_name": "scenario-raw"})["access_token"]
    except Exception as ex:
        raise RuntimeError("raw login failed: %s" % type(ex).__name__)
    try:
        r = call("GET", "/rooms/%s/messages?dir=b&limit=200" % urllib.parse.quote(room_id, safe=""), token=tok)
        return r.get("chunk", [])
    except Exception as ex:
        raise RuntimeError("raw messages failed: %s" % type(ex).__name__)
    finally:
        try:
            call("POST", "/logout", {}, token=tok)
        except Exception:
            pass


# purpose: Membership of `target` (localpart) in a room as the server reports it to the peer's own
#   short-lived login (read-only GET of the member state, logged out again). output: invite, join,
#   leave, ban, knock or none (404). Never returns or prints a login or token; raises RuntimeError.
def member_state(user, pw, room_id, target):
    import urllib.error
    import urllib.parse
    import urllib.request
    base = env("STAND_HOMESERVER").rstrip("/") + "/_matrix/client/v3"
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def call(method, path, body=None, token=None):
        h = {"Content-Type": "application/json"}
        if token:
            h["Authorization"] = "Bearer " + token
        rq = urllib.request.Request(base + path, data=json.dumps(body).encode() if body is not None else None,
                                    headers=h, method=method)
        with op.open(rq, timeout=60) as r:
            return json.loads(r.read().decode() or "{}")

    try:
        lg = call("POST", "/login", {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user},
                                      "password": pw, "initial_device_display_name": "scenario-member"})
        tok, domain = lg["access_token"], lg["user_id"].split(":", 1)[1]
    except Exception as ex:
        raise RuntimeError("member login failed: %s" % type(ex).__name__)
    try:
        mxid = urllib.parse.quote("@%s:%s" % (target, domain), safe="")
        path = "/rooms/%s/state/m.room.member/%s" % (urllib.parse.quote(room_id, safe=""), mxid)
        try:
            return lib.membership_value(200, call("GET", path, token=tok))
        except urllib.error.HTTPError as ex:
            return lib.membership_value(ex.code, {})
    except Exception as ex:
        raise RuntimeError("member read failed: %s" % type(ex).__name__)
    finally:
        try:
            call("POST", "/logout", {}, token=tok)
        except Exception:
            pass


# purpose: The upload limit the stand states: m.upload.size of GET /_matrix/media/v3/config, read with
#   the peer's own short-lived login (logged out again). Returns {"ok": True, "limit": <bytes or None
#   when the server states none>} or {"ok": False, "error": ...}. Never returns or prints a token.
#   `call(method, path, body, token) -> (status, json)` is injectable for tests.
def upload_limit(user, pw, call=None):
    if call is None:
        import urllib.error
        import urllib.request
        base = env("STAND_HOMESERVER").rstrip("/")
        op = urllib.request.build_opener(urllib.request.ProxyHandler({}))

        def call(method, path, body=None, token=None):
            h = {"Content-Type": "application/json"}
            if token:
                h["Authorization"] = "Bearer " + token
            rq = urllib.request.Request(base + path, data=json.dumps(body).encode() if body is not None else None,
                                        headers=h, method=method)
            try:
                with op.open(rq, timeout=60) as r:
                    return r.status, json.loads(r.read().decode() or "{}")
            except urllib.error.HTTPError as ex:
                return ex.code, {}
    try:
        st, lg = call("POST", "/_matrix/client/v3/login", {"type": "m.login.password",
                      "identifier": {"type": "m.id.user", "user": user}, "password": pw,
                      "initial_device_display_name": "scenario-limit"}, None)
        tok = lg["access_token"] if st == 200 else None
    except Exception as ex:
        return {"ok": False, "error": "login failed: %s" % type(ex).__name__}
    if not tok:
        return {"ok": False, "error": "login failed: http %s" % st}
    try:
        st, js = call("GET", "/_matrix/media/v3/config", None, tok)
        if st != 200:
            return {"ok": False, "error": "media config http %s" % st}
        size = js.get("m.upload.size") if isinstance(js, dict) else None
        ok_size = isinstance(size, int) and not isinstance(size, bool) and size > 0
        return {"ok": True, "limit": size if ok_size else None}
    except Exception as ex:
        return {"ok": False, "error": "media config failed: %s" % type(ex).__name__}
    finally:
        try:
            call("POST", "/_matrix/client/v3/logout", {}, tok)
        except Exception:
            pass


def rooms_path():
    return os.path.join(env("SCENARIO_DIR"), "rooms.json")


# purpose: Kick-and-leave every previous bc_and room the peer is still joined
#   to, so the phone's room list does not grow run over run (a long list ends
#   up clipping the enc row below the screen and preview_after_restart never
#   sees it). The phone itself never logs in from the host, so its membership
#   is removed server-side: the peer created the rooms (power 100 vs 0) and
#   kicks the phone and third users, then leaves itself. Rooms are matched by
#   the bc_and name prefix the scenario owns; keep_ids (the current run's
#   rooms) are never touched. `call` is injectable for tests.
# input: peer account user/password, the peer's domain (after its @), room
#   ids to keep, localparts to kick, optional fake call(method, path, body,
#   token=None) returning parsed JSON.
# output: (pruned, failed) room counts; raises RuntimeError without secrets.
def prune_created_rooms(user, pw, domain, keep_ids, target_localparts, call=None):
    import urllib.parse
    import urllib.request
    if call is None:
        base = env("STAND_HOMESERVER").rstrip("/") + "/_matrix/client/v3"
        op = urllib.request.build_opener(urllib.request.ProxyHandler({}))

        def call(method, path, body=None, token=None):
            h = {"Content-Type": "application/json"}
            if token:
                h["Authorization"] = "Bearer " + token
            rq = urllib.request.Request(base + path, data=json.dumps(body).encode() if body is not None else None,
                                        headers=h, method=method)
            with op.open(rq, timeout=60) as r:
                return json.loads(r.read().decode() or "{}")

    try:
        tok = call("POST", "/login", {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user},
                                       "password": pw, "initial_device_display_name": "scenario-prune"})["access_token"]
    except Exception as ex:
        raise RuntimeError("prune login failed: %s" % type(ex).__name__)
    pruned, failed = 0, 0
    try:
        sync = call("GET", "/sync", token=tok)
        join = ((sync.get("rooms") or {}).get("join")) or {}
        targets = ["@%s:%s" % (lp.strip(), domain) for lp in target_localparts if lp and lp.strip()]
        for rid in sorted(join):
            if rid in set(keep_ids):
                continue
            name = ""
            for ev in ((join[rid] or {}).get("state") or {}).get("events") or []:
                if ev.get("type") == "m.room.name":
                    name = (ev.get("content") or {}).get("name") or ""
            if not name.startswith("bc_and "):
                continue
            bad = False
            for mxid in targets:
                try:
                    call("POST", "/rooms/%s/kick" % urllib.parse.quote(rid, safe=""),
                         {"user_id": mxid}, token=tok)
                except Exception:
                    bad = True
            try:
                call("POST", "/rooms/%s/leave" % urllib.parse.quote(rid, safe=""), {}, token=tok)
            except Exception:
                bad = True
            if bad:
                failed += 1
            else:
                pruned += 1
        return pruned, failed
    except Exception as ex:
        raise RuntimeError("prune failed: %s" % type(ex).__name__)
    finally:
        try:
            call("POST", "/logout", {}, token=tok)
        except Exception:
            pass


def main(argv):
    if not argv:
        print("usage: peer.py setup | wait ROOM SENDER TEXT [SECS] | reply ROOM TEXT", file=sys.stderr)
        return 2
    a = accounts()
    peer_u = lib.full_name(os.environ.get("SCENARIO_PEER", "peer"))
    phone_u = lib.full_name(os.environ.get("SCENARIO_PHONE", "phone"))
    if peer_u not in a or phone_u not in a:
        print("peer: accounts missing; run the scenario account step first")
        return 1
    cmd = argv[0]
    if cmd == "logout":
        third_n = lib.full_name(os.environ.get("SCENARIO_THIRD", "third"))
        names = [peer_u] + ([third_n] if third_n in a and third_n != peer_u else [])
        for line in logout_sessions(a, names):
            print(line)
        return 0
    if cmd == "setup":
        # The peer creates the rooms and invites the phone user; the phone accepts in its own
        # UI. The phone user is never logged in from the host, so the device's keys stay
        # the ones the app uploaded itself.
        stamp = time.strftime("%H%M%S")
        rooms = {}
        # The server part of a user id is the homeserver's own name, not the URL's host:port,
        # so take it from the peer's own session (an invite to a wrong name is silently lost).
        me = console(peer_u, a[peer_u], ["login"], peer_u)
        uid = ((me.get("session") or {}).get("user_id")) or ""
        if not me.get("ok") or ":" not in uid:
            print("peer setup failed: login: %s" % me.get("error"))
            return 1
        domain = uid.split(":", 1)[1]
        # A fresh console client uploads its device keys only when it syncs; without this the
        # phone's first encrypted send cannot find a peer device and never shares the room key.
        sy = console(peer_u, a[peer_u], ["sync"], peer_u)
        if not sy.get("ok"):
            print("peer setup failed: sync: %s" % sy.get("error"))
            return 1
        # Rooms of past runs are kicked-and-left before the new room exists, so
        # the phone's list does not grow run over run. Hygiene only: a failed
        # prune is visible, never fatal for the run.
        try:
            pruned, failed = prune_created_rooms(peer_u, a[peer_u], domain, [],
                                                 (phone_u, os.environ.get("SCENARIO_THIRD", "")))
            print("peer setup prune rooms=%d failed=%d" % (pruned, failed))
        except RuntimeError as ex:
            print("peer setup prune failed: %s" % ex)
        for key, enc in (("enc", True),):
            args = ["create-room", "bc_and %s %s" % (key, stamp)] + (["--encrypt"] if enc else [])
            r = console(peer_u, a[peer_u], args, peer_u)
            if not r.get("ok"):
                print("peer setup failed: create %s: %s" % (key, r.get("error")))
                return 1
            rid = r["room_id"]
            inv = console(peer_u, a[peer_u], ["invite", rid, "@%s:%s" % (phone_u, domain)], peer_u)
            if not inv.get("ok"):
                print("peer setup failed: invite %s: %s" % (key, inv.get("error")))
                return 1
            rooms[key] = rid
        rooms["names"] = {"enc": "bc_and enc %s" % stamp}
        with open(rooms_path(), "w") as f:
            json.dump(rooms, f)
        print("peer setup ok rooms=1")
        return 0
    rooms = json.load(open(rooms_path()))
    third_u = lib.full_name(os.environ.get("SCENARIO_THIRD", "third"))
    if cmd == "newroom":
        # A fresh encrypted room: the creator invites the phone and the third user; the third
        # user joins from the host now, the phone joins from its own screen afterwards.
        if third_u not in a:
            print("peer newroom FAIL: third account missing")
            return 1
        me = console(peer_u, a[peer_u], ["login"], peer_u)
        uid = ((me.get("session") or {}).get("user_id")) or ""
        domain = uid.split(":", 1)[1] if ":" in uid else ""
        stamp = time.strftime("%H%M%S")
        name = "bc_and new %s" % stamp
        r = console(peer_u, a[peer_u], ["create-room", name, "--encrypt"], peer_u)
        if not r.get("ok") or not domain:
            print("peer newroom FAIL: create: %s" % r.get("error"))
            return 1
        rid = r["room_id"]
        for who in (phone_u, third_u):
            inv = console(peer_u, a[peer_u], ["invite", rid, "@%s:%s" % (who, domain)], peer_u)
            if not inv.get("ok"):
                print("peer newroom FAIL: invite: %s" % inv.get("error"))
                return 1
        j = console(third_u, a[third_u], ["join", rid], third_u)
        if not j.get("ok"):
            print("peer newroom FAIL: third join: %s" % j.get("error"))
            return 1
        # A fresh console client uploads its device keys only when it syncs; until then the
        # creator cannot share the room key with it and its first read stays undecryptable.
        sy = console(third_u, a[third_u], ["sync"], third_u)
        if not sy.get("ok"):
            print("peer newroom FAIL: third sync: %s" % sy.get("error"))
            return 1
        rooms["new"] = rid
        rooms["names"]["new"] = name
        with open(rooms_path(), "w") as f:
            json.dump(rooms, f)
        print("peer newroom ok")
        return 0
    if cmd in ("wait", "wait3") and len(argv) >= 4:
        key, sender, text = argv[1], lib.full_name(argv[2]), argv[3]
        secs = int(argv[4]) if len(argv) > 4 else 90
        viewer = third_u if cmd == "wait3" else peer_u
        deadline = time.time() + secs
        events = []
        while True:
            r = console(viewer, a[viewer], ["timeline", rooms[key], "30"], viewer)
            events = r.get("events", [])
            uid = [e["sender"] for e in events if e.get("sender", "").startswith("@" + sender + ":")]
            full = uid[0] if uid else ""
            if full and lib.message_received(events, full, text):
                print(lib.peer_summary(cmd, "ok", key, 1, events, phone_u, peer_u))
                return 0
            if time.time() > deadline:
                print(lib.peer_summary(cmd, "FAIL", key, 0, events, phone_u, peer_u))
                return 1
    if cmd == "member" and len(argv) >= 2:
        try:
            print(member_state(peer_u, a[peer_u], rooms[argv[1]], phone_u))
        except Exception as ex:
            print("FAIL %s" % ex)
            return 1
        return 0
    if cmd == "raw" and len(argv) >= 3:
        try:
            chunk = raw_messages(peer_u, a[peer_u], rooms[argv[1]])
        except RuntimeError as ex:
            print("peer raw FAIL room=%s %s" % (argv[1], ex))
            return 1
        plain, enc, other = lib.raw_summary(chunk, lib.full_name(argv[2]))
        print("peer raw ok room=%s plain_reactions=%d encrypted_from_sender=%d plain_messages_from_sender=%d"
              % (argv[1], plain, enc, other))
        return 0
    if cmd == "rawlist" and len(argv) >= 2:
        # Evidence only: type, sender and event_id of the last 200 room events; no bodies.
        try:
            chunk = raw_messages(peer_u, a[peer_u], rooms[argv[1]])
        except RuntimeError as ex:
            print("peer rawlist FAIL room=%s %s" % (argv[1], ex))
            return 1
        print("peer rawlist ok room=%s events=%d" % (argv[1], len(chunk)))
        print(lib.raw_list_text(chunk), end="")
        return 0
    if cmd == "rawevent" and len(argv) >= 3:
        try:
            chunk = raw_messages(peer_u, a[peer_u], rooms[argv[1]])
        except RuntimeError as ex:
            print("peer rawevent FAIL room=%s %s" % (argv[1], ex))
            return 1
        hit = [e for e in chunk if e.get("event_id") == argv[2]]
        print("peer rawevent %s room=%s present=%d type=%s" % ("ok" if hit else "FAIL", argv[1], len(hit),
                                                              hit[0].get("type") if hit else "-"))
        return 0 if hit else 1
    if cmd == "redacted" and len(argv) >= 3:
        try:
            chunk = raw_messages(peer_u, a[peer_u], rooms[argv[1]])
        except RuntimeError as ex:
            print("peer redacted FAIL room=%s %s" % (argv[1], ex))
            return 1
        n = lib.redacted_from(chunk, lib.full_name(argv[2]))
        print("peer redacted ok room=%s redacted_from_sender=%d" % (argv[1], n))
        return 0
    if cmd == "react" and len(argv) >= 3:
        secs = int(argv[3]) if len(argv) > 3 else 60
        deadline = time.time() + secs
        n = 0
        while True:
            r = console(peer_u, a[peer_u], ["timeline", rooms[argv[1]], "50"], peer_u)
            n = lib.reactions_from(r.get("events", []), lib.full_name(argv[2]))
            if n or time.time() > deadline:
                break
            time.sleep(PEER_POLL_S)  # was 5 s; the bound is `deadline`, as before
        print("peer react %s room=%s decrypted_reactions=%d" % ("ok" if n else "FAIL", argv[1], n))
        return 0 if n else 1
    if cmd == "reply" and len(argv) >= 3:
        t_send = time.time()
        r = console(peer_u, a[peer_u], ["send", rooms[argv[1]], argv[2]], peer_u)
        if r.get("ok") and r.get("queued"):
            # Queued sends are only flushed by a later console call (timeline respawns the
            # send tasks, waits a few seconds, syncs and reads). One call is not enough in a
            # fresh encrypted room: the first send also shares the room key and claims
            # one-time keys, which can outlast that call's fixed wait. Keep calling timeline
            # until the real event id (a "$" id of our own message) appears or the bounded
            # budget runs out; report ok only with the real event id.
            # The timing is printed so a slow first send stays visible, never hidden by the wait.
            deadline = time.time() + REPLY_FLUSH_SECS
            flushes = 0
            while True:
                flushes += 1
                tl = console(peer_u, a[peer_u], ["timeline", rooms[argv[1]], "30"], peer_u)
                hit = [e for e in tl.get("events", [])
                       if e.get("sender", "").startswith("@" + peer_u + ":") and e.get("body") == argv[2]
                       and e.get("event_id", "").startswith("$")]
                if hit or time.time() > deadline:
                    break
            elapsed = time.time() - t_send
            if not hit:
                print("peer reply FAIL room=%s event_id=- reason=queued, not confirmed queued=1 waited=%.1fs flushes=%d"
                      % (argv[1], elapsed, flushes))
                return 1
            print("peer reply ok room=%s event_id=%s queued=1 confirmed_after=%.1fs flushes=%d"
                  % (argv[1], hit[0]["event_id"], elapsed, flushes))
            return 0
        print("peer reply %s room=%s event_id=%s" % ("ok" if r.get("ok") else "FAIL", argv[1], r.get("event_id", "-")))
        return 0 if r.get("ok") else 1
    if cmd == "uploadlimit":
        # uploadlimit: one JSON line, {"ok": true, "limit": BYTES|null} or {"ok": false, "error": ...}.
        r = upload_limit(peer_u, a[peer_u])
        print(json.dumps(r))
        return 0 if r.get("ok") else 1
    if cmd == "sendfile" and len(argv) >= 4:
        # sendfile ROOM_LABEL PATH KIND [MIME]: one JSON line of the console's answer.
        args = ["send-file", rooms[argv[1]], argv[2], "--kind", argv[3]]
        if len(argv) > 4:
            args += ["--mime", argv[4]]
        r = console(peer_u, a[peer_u], args, peer_u)
        print(json.dumps(r))
        return 0 if r.get("ok") else 1
    if cmd == "fetchmedia" and len(argv) >= 4:
        # fetchmedia ROOM_LABEL EVENT_ID OUTDIR [WAIT_S]; EVENT_ID "name:<body>" = newest event of
        # the other side with that body (polled for WAIT_S, default 60), for files the app sent.
        # The fetch-media call itself gets max(180, WAIT_S) seconds (a 100 MiB file is slow).
        ev = argv[2]
        wait_s = int(argv[4]) if len(argv) > 4 else 60
        if ev.startswith("name:"):
            deadline = time.time() + wait_s
            ev = ""
            while True:
                tl = console(peer_u, a[peer_u], ["timeline", rooms[argv[1]], "30"], peer_u)
                hit = [e for e in tl.get("events", []) if e.get("body") == argv[2][5:]
                       and not e.get("sender", "").startswith("@" + peer_u + ":")
                       and e.get("event_id", "").startswith("$")]
                if hit:
                    ev = hit[-1]["event_id"]
                    break
                if time.time() > deadline:
                    print(json.dumps({"ok": False, "error": "not_found"}))
                    return 1
                time.sleep(PEER_POLL_S)  # was 5 s; the bound is `deadline`, as before
        r = console(peer_u, a[peer_u], ["fetch-media", rooms[argv[1]], ev, argv[3]], peer_u,
                    timeout=max(180, wait_s))
        print(json.dumps(r))
        return 0 if r.get("ok") else 1
    if cmd == "fetchapp" and len(argv) >= 4:
        # fetchapp ROOM_LABEL KIND OUTDIR [WAIT_S]; KIND voice|video_note|sticker: the newest event the
        # app sent that fetch-media reads as that kind (polled for WAIT_S); one JSON line, as fetchmedia.
        import media_fixtures as mf
        if argv[2] not in mf.APP_MSGTYPE:
            print("peer: fetchapp kind must be one of %s" % ",".join(mf.APP_MSGTYPE), file=sys.stderr)
            return 2
        wait_s = int(argv[4]) if len(argv) > 4 else 60
        r = mf.poll_app_media(
            lambda: console(peer_u, a[peer_u], ["timeline", rooms[argv[1]], "30"], peer_u).get("events", []),
            lambda ev: console(peer_u, a[peer_u], ["fetch-media", rooms[argv[1]], ev, argv[3]], peer_u,
                               timeout=max(180, wait_s)),
            argv[2], wait_s, peer_u)
        print(json.dumps(r))
        return 0 if r.get("ok") else 1
    if cmd == "redactev" and len(argv) >= 3:
        r = console(peer_u, a[peer_u], ["redact", rooms[argv[1]], argv[2]], peer_u)
        print(json.dumps(r))
        return 0 if r.get("ok") else 1
    print("peer: bad arguments", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
