# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: peer_core, the one console plumbing of the second account, against a FAKE bc_console binary that records
#   argv and stdin: the password is on stdin and in no argv for every verb (and for the CLI), the argv of each verb
#   is the console's own, a failed call keeps the tool's words without the password, the wait / confirmed-send loops
#   obey their bounds, and the Android peer and the Windows helper script reach the console only through peer_core.
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(TOOL, "android_scenario"))
sys.path.insert(0, os.path.join(TOOL, "windows"))
import peer_core  # noqa: E402

PW = "pw-Sekret-q7x2"
BODY = r'''#!/bin/sh
{ printf 'ARGV'; for a in "$@"; do printf '\t%s' "$a"; done; printf '\n'; } >> "$FAKE_LOG"
IFS= read -r line; printf 'STDIN\t%s\n' "$line" >> "$FAKE_LOG"
case "$1" in
  login) echo '{"ok":true,"session":{"user_id":"@bob:srv"}}';;
  create-room) echo '{"ok":true,"room_id":"!r:srv"}';;
  timeline) echo "$FAKE_TIMELINE";;
  *) echo '{"ok":true}';;
esac
'''


class Fake(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = self.tmp.name
        self.bin = os.path.join(t, "bc_console")
        with open(self.bin, "w") as f:
            f.write(BODY)
        os.chmod(self.bin, 0o755)
        self.log = os.path.join(t, "calls.log")
        self.acc = os.path.join(t, "accounts.env")
        with open(self.acc, "w") as f:
            f.write("bob=old\nbob=%s\n" % PW)
        self.env = {"SCENARIO_DIR": t, "BC_CONSOLE_BIN": self.bin, "STAND_HOMESERVER": "http://hs.invalid",
                    "FAKE_LOG": self.log, "STAND_ACCOUNTS_FILE": self.acc,
                    "FAKE_TIMELINE": '{"ok":true,"events":[]}'}
        p = mock.patch.dict(os.environ, self.env)
        p.start()
        self.addCleanup(p.stop)
        self.addCleanup(self.tmp.cleanup)

    def calls(self):
        out, cur = [], None
        for ln in open(self.log).read().splitlines():
            kind, *rest = ln.split("\t")
            if kind == "ARGV":
                cur = {"argv": rest}
                out.append(cur)
            else:
                cur["stdin"] = rest[0] if rest else ""
        return out


class Verbs(Fake):
    def test_every_verb_puts_the_password_on_stdin_and_never_in_argv(self):
        peer_core.login("bob", PW, "bob")
        peer_core.sync("bob", PW, "bob")
        peer_core.create_room("bob", PW, "bob", "room name")
        peer_core.invite("bob", PW, "bob", "!r:srv", "@alice:srv")
        peer_core.join("bob", PW, "bob", "!r:srv")
        peer_core.leave("bob", PW, "bob", "!r:srv")
        peer_core.send_text("bob", PW, "bob", "!r:srv", "hi")
        peer_core.send_file("bob", PW, "bob", "!r:srv", "/f.bin", "file", "text/plain")
        peer_core.timeline("bob", PW, "bob", "!r:srv", 7)
        calls = self.calls()
        self.assertEqual(9, len(calls))
        for c in calls:
            self.assertFalse(any(PW in a for a in c["argv"]), c)
            self.assertEqual(PW, c["stdin"])
            self.assertEqual("-", c["argv"][2])  # the password slot
            self.assertEqual("bob", c["argv"][1])

    def test_argv_of_each_verb_is_the_consoles_own(self):
        peer_core.create_room("bob", PW, "bob", "n")
        peer_core.create_room("bob", PW, "bob", "n", encrypt=False)
        peer_core.invite("bob", PW, "bob", "!r", "@a:s")
        peer_core.send_file("bob", PW, "bob", "!r", "/f", "image")
        peer_core.send_file("bob", PW, "bob", "!r", "/f", "file", "x/y")
        peer_core.timeline("bob", PW, "bob", "!r", 50)
        got = [c["argv"][:1] + c["argv"][3:] for c in self.calls()]
        self.assertEqual([["create-room", "n", "--encrypt"], ["create-room", "n"], ["invite", "!r", "@a:s"],
                          ["send-file", "!r", "/f", "--kind", "image"],
                          ["send-file", "!r", "/f", "--kind", "file", "--mime", "x/y"],
                          ["timeline", "!r", "50"]], got)

    def test_one_store_per_name_and_proxies_removed(self):
        with mock.patch.dict(os.environ, {"http_proxy": "http://p", "HTTPS_PROXY": "http://p"}):
            seen = {}
            real = subprocess.run

            def spy(cmd, **kw):
                seen.update(kw["env"])
                return real(cmd, **kw)
            with mock.patch.object(peer_core.subprocess, "run", spy):
                peer_core.sync("bob", PW, "storeX")
        self.assertTrue(seen["BARECHAT_DB_PATH"].endswith(os.path.join("peer-store", "storeX")))
        self.assertTrue(os.path.isdir(seen["BARECHAT_DB_PATH"]))
        self.assertNotIn("http_proxy", seen)
        self.assertNotIn("HTTPS_PROXY", seen)
        self.assertNotIn(PW, "".join(seen.values()))

    def test_recover_backup_is_refused(self):
        with self.assertRaises(ValueError):
            peer_core.console("bob", PW, ["recover-backup", "-"], "bob")

    def test_failed_call_keeps_the_tools_words_without_the_password(self):
        def run(cmd, **kw):
            return subprocess.CompletedProcess(cmd, 1, stdout="", stderr="login failed for %s\n" % PW)
        err = io.StringIO()
        with mock.patch.object(peer_core.subprocess, "run", run), mock.patch("sys.stderr", err):
            r = peer_core.send_text("bob", PW, "bob", "!r", "hi")
        self.assertFalse(r["ok"])
        self.assertIn("rc=1", err.getvalue())
        self.assertIn("login failed", err.getvalue())
        self.assertNotIn(PW, err.getvalue())

    def test_missing_env_exits_2(self):
        with mock.patch.dict(os.environ, {"BC_CONSOLE_BIN": ""}), mock.patch("sys.stderr", io.StringIO()):
            with self.assertRaises(SystemExit) as e:
                peer_core.sync("bob", PW, "bob")
        self.assertEqual(2, e.exception.code)

    def test_parse_console(self):
        self.assertTrue(peer_core.parse_console('log noise\n{"ok": true, "x": 1}\n')["ok"])
        self.assertFalse(peer_core.parse_console("panic: boom")["ok"])
        self.assertFalse(peer_core.parse_console('{"error": "e"}')["ok"])


class Loops(unittest.TestCase):
    def clock(self, ticks):
        it = iter(ticks)
        return lambda: next(it)

    def test_wait_text_finds_the_message_of_the_sender(self):
        ev = [{"type": "m.room.message", "sender": "@alice:srv", "body": "say hello now"}]
        calls = []

        def fn(user, pw, args, store):
            calls.append((user, args))
            return {"ok": True, "events": ev}
        found, events = peer_core.wait_text("bob", PW, "bob", "!r", "alice", "hello", 5, fn=fn, now=lambda: 0)
        self.assertTrue(found)
        self.assertEqual([("bob", ["timeline", "!r", "30"])], calls)

    def test_wait_text_ignores_an_undecryptable_event_and_stops_at_the_bound(self):
        ev = [{"type": "m.room.encrypted", "sender": "@alice:srv", "body": ""}]
        n = []

        def fn(user, pw, args, store):
            n.append(1)
            return {"ok": True, "events": ev}
        found, events = peer_core.wait_text("bob", PW, "bob", "!r", "alice", "hello", 10, fn=fn,
                                            now=self.clock([0, 5, 11]))
        self.assertFalse(found)
        self.assertEqual(2, len(n))

    def test_confirmed_send_waits_for_the_real_event_id(self):
        mine = {"sender": "@bob:srv", "body": "hi", "event_id": "$e1"}
        tls = [{"ok": True, "events": [dict(mine, event_id="")]}, {"ok": True, "events": [mine]}]

        def fn(user, pw, args, store):
            return {"ok": True, "queued": True} if args[0] == "send" else tls.pop(0)
        r, info = peer_core.send_text_confirmed("bob", PW, "bob", "!r", "hi", fn=fn, now=self.clock([0, 1, 2, 9]))
        self.assertEqual("$e1", info["hit"]["event_id"])
        self.assertEqual((2, 9), (info["flushes"], info["elapsed"]))

    def test_confirmed_send_is_bounded_and_unqueued_send_needs_no_flush(self):
        def fn(user, pw, args, store):
            return {"ok": True, "queued": True} if args[0] == "send" else {"ok": True, "events": []}
        r, info = peer_core.send_text_confirmed("bob", PW, "bob", "!r", "hi", flush_secs=5, fn=fn,
                                                now=self.clock([0, 1, 2, 8, 9]))
        self.assertIsNone(info["hit"])
        calls = []
        r, info = peer_core.send_text_confirmed("bob", PW, "bob", "!r", "hi",
                                                fn=lambda u, p, a, s: calls.append(a[0]) or {"ok": True})
        self.assertIsNone(info)
        self.assertEqual(["send"], calls)


class Cli(Fake):
    def run_cli(self, *argv):
        out = io.StringIO()
        with mock.patch("sys.stdout", out):
            rc = peer_core.cli(list(argv))
        return rc, out.getvalue()

    def test_cli_reads_the_password_from_the_accounts_file_and_prints_one_json_line(self):
        rc, out = self.run_cli("create-room", "bob", "bob", "my room")
        self.assertEqual(0, rc)
        self.assertEqual({"ok": True, "room_id": "!r:srv"}, json.loads(out))
        (c,) = self.calls()
        self.assertEqual(PW, c["stdin"])  # the last line of the file wins
        self.assertFalse(any(PW in a for a in c["argv"]))
        self.assertEqual(["create-room", "bob", "-", "my room", "--encrypt"], c["argv"])
        self.assertNotIn(PW, out)

    def test_cli_verbs(self):
        self.run_cli("invite", "bob", "bob", "!r:srv", "@a:srv")
        self.run_cli("join", "bob", "bob", "!r:srv")
        self.run_cli("leave", "bob", "bob", "!r:srv")
        self.run_cli("send", "bob", "bob", "!r:srv", "hello")
        self.run_cli("send-file", "bob", "bob", "!r:srv", "/f", "file")
        self.assertEqual(["invite", "join", "leave", "send", "send-file"], [c["argv"][0] for c in self.calls()])

    def test_cli_wait(self):
        os.environ["FAKE_TIMELINE"] = json.dumps({"ok": True, "events": [
            {"type": "m.room.message", "sender": "@alice:srv", "body": "hello"}]})
        rc, out = self.run_cli("wait", "bob", "bob", "!r:srv", "alice", "hello", "5")
        self.assertEqual((0, {"ok": True, "found": True, "events": 1}), (rc, json.loads(out)))
        os.environ["FAKE_TIMELINE"] = '{"ok":true,"events":[]}'
        rc, out = self.run_cli("wait", "bob", "bob", "!r:srv", "alice", "hello", "0")
        self.assertEqual((1, False), (rc, json.loads(out)["found"]))

    def test_cli_without_a_password_or_with_bad_arguments(self):
        rc, out = self.run_cli("send", "nobody", "nobody", "!r", "x")
        self.assertEqual(1, rc)
        self.assertFalse(json.loads(out)["ok"])
        self.assertFalse(os.path.exists(self.log))  # the console was never started
        with mock.patch("sys.stderr", io.StringIO()):
            self.assertEqual(2, self.run_cli("send", "bob", "bob")[0])
            self.assertEqual(2, self.run_cli("frobnicate", "bob", "bob", "x")[0])

    def test_cli_runs_as_a_script(self):
        r = subprocess.run([sys.executable, os.path.join(HERE, "peer_core.py"), "join", "bob", "bob", "!r:srv"],
                           capture_output=True, text=True, env=dict(os.environ))
        self.assertEqual((0, {"ok": True}), (r.returncode, json.loads(r.stdout)))
        self.assertEqual(PW, self.calls()[0]["stdin"])
        self.assertNotIn(PW, r.stdout + r.stderr)


class Routing(Fake):
    """The platforms reach the console only through peer_core: the real console call of each is peer_core's."""

    def test_android_peer_uses_the_shared_plumbing(self):
        import peer
        import scenario_lib as lib
        self.assertIs(peer.console, peer_core.console)
        self.assertIs(peer.env, peer_core.need_env)
        self.assertIs(peer.raw_messages, peer_core.raw_messages)
        self.assertIs(lib.parse_console, peer_core.parse_console)
        self.assertIs(lib.message_received, peer_core.message_received)

    def test_android_peer_setup_reaches_the_console_binary_through_the_core(self):
        import peer
        import scenario_lib as lib
        bob = lib.full_name("peer")
        with open(os.path.join(self.tmp.name, "rooms.json"), "w") as f:
            f.write("{}")
        with mock.patch.object(peer, "accounts", lambda: {bob: PW, lib.full_name("phone"): "x"}), \
                mock.patch.object(peer, "prune_created_rooms", mock.Mock(return_value=(0, 0))), \
                mock.patch("sys.stdout", io.StringIO()) as out:
            rc = peer.main(["setup"])
        self.assertEqual(0, rc, out.getvalue())
        verbs = [c["argv"][0] for c in self.calls()]
        self.assertEqual(["login", "sync", "create-room", "invite"], verbs)
        for c in self.calls():
            self.assertEqual(PW, c["stdin"])
            self.assertFalse(any(PW in a for a in c["argv"]))

    def test_windows_reaction_wire_reaches_the_console_binary_through_the_core(self):
        import guest_agent as G
        import reaction_wire as RW

        class Stop(Exception):
            pass
        env = {"STAND_HOMESERVER": "http://hs.invalid", "BC_GUEST_DOMAIN": "x", "WINR_DLL": "d",
               "WINR_OUT": os.path.join(self.tmp.name, "out"), "WINR_PAIR": "t1"}
        with mock.patch.dict(os.environ, env), \
                mock.patch.object(RW, "secret", lambda e, u: PW), \
                mock.patch.object(G, "guest_mkdirs", mock.Mock(side_effect=Stop)), \
                mock.patch("sys.stdout", io.StringIO()):
            with self.assertRaises(Stop):
                RW.main()
        self.assertEqual(["login", "create-room", "invite"], [c["argv"][0] for c in self.calls()])
        self.assertEqual(["--encrypt"], self.calls()[1]["argv"][4:])
        for c in self.calls():
            self.assertEqual(PW, c["stdin"])
            self.assertFalse(any(PW in a for a in c["argv"]))


# ---- the http transport set, driven through the wl_peer CLI against a fake Matrix server on 127.0.0.1 ---------------
import http.server  # noqa: E402
import threading  # noqa: E402

WL_PEER = os.path.join(TOOL, "linux", "wl_peer.py")
TOKEN = "syt_tok_Q9zz81"


class Hs:
    """Fake homeserver: routes maps 'METHOD /path-prefix' -> (status, json); every request is recorded."""

    def __init__(self, routes):
        self.routes, self.seen = routes, []
        hs = self

        class H(http.server.BaseHTTPRequestHandler):
            def _do(self):
                n = int(self.headers.get("Content-Length") or 0)
                body = self.rfile.read(n).decode() if n else ""
                hs.seen.append({"m": self.command, "p": self.path, "auth": self.headers.get("Authorization"),
                                "body": body})
                st, js = 404, {}
                for key, val in hs.routes.items():
                    m, p = key.split(" ", 1)
                    if m == self.command and self.path.startswith(p):
                        st, js = val
                        break
                data = json.dumps(js).encode()
                self.send_response(st)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            do_GET = do_POST = do_PUT = _do

            def log_message(self, *a):
                pass

        self.srv = http.server.HTTPServer(("127.0.0.1", 0), H)
        self.url = "http://127.0.0.1:%d" % self.srv.server_address[1]
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def close(self):
        self.srv.shutdown()
        self.srv.server_close()


A, B = "@bc_lin_a1:x", "@bc_lin_b1:x"


class HttpCli(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.tok = os.path.join(self.tmp, "tok")
        with open(self.tok, "w") as f:
            f.write(TOKEN + "\n")
        os.chmod(self.tok, 0o600)
        self.hs = None

    def tearDown(self):
        if self.hs:
            self.hs.close()

    def run_cli(self, routes, *args, stdin="", url=None):
        if self.hs:
            self.hs.close()
        self.hs = Hs(routes)
        env = dict(os.environ, WL_HS_URL=url or self.hs.url)
        for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"):
            env.pop(k, None)
        env["NO_PROXY"] = env["no_proxy"] = "*"
        r = subprocess.run([sys.executable, WL_PEER] + list(args), input=stdin, capture_output=True, text=True,
                           env=env, timeout=60)
        self.assertNotIn(TOKEN, r.stdout + r.stderr, "token printed")
        self.assertFalse(any(TOKEN in a for a in args), "token in argv")
        return r

    def test_login_writes_600_token_file_and_prints_only_logged_in(self):
        out = os.path.join(self.tmp, "newtok")
        r = self.run_cli({"POST /_matrix/client/v3/login": (200, {"access_token": TOKEN})},
                         "login", "bc_lin_a1", out, stdin="pw-xyz\n")
        self.assertEqual((0, "logged in\n"), (r.returncode, r.stdout))
        self.assertEqual(TOKEN, open(out).read())
        self.assertEqual(0o600, os.stat(out).st_mode & 0o777)
        self.assertEqual("pw-xyz", json.loads(self.hs.seen[0]["body"])["password"])
        self.assertNotIn("pw-xyz", r.stdout + r.stderr)

    def test_login_failure_text(self):
        r = self.run_cli({"POST /_matrix/client/v3/login": (403, {})}, "login", "u", os.path.join(self.tmp, "t2"),
                         stdin="pw\n")
        self.assertEqual((1, "login failed http=403\n"), (r.returncode, r.stdout))
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "t2")))

    def test_unreachable_server_is_http_0(self):
        r = self.run_cli({}, "send", self.tok, "!r:x", "hi", url="http://127.0.0.1:1")
        self.assertEqual((1, "send failed http=0\n"), (r.returncode, r.stdout))

    def test_send_uses_token_from_file_as_bearer(self):
        r = self.run_cli({"PUT /_matrix/client/v3/rooms/": (200, {"event_id": "$e"})}, "send", self.tok, "!r:x", "hi")
        self.assertEqual((0, "sent\n"), (r.returncode, r.stdout))
        self.assertEqual("Bearer " + TOKEN, self.hs.seen[0]["auth"])
        self.assertIn("/rooms/%21r%3Ax/send/m.room.message/", self.hs.seen[0]["p"])
        r = self.run_cli({"PUT /_matrix/client/v3/rooms/": (500, {})}, "send", self.tok, "!r:x", "hi")
        self.assertEqual((1, "send failed http=500\n"), (r.returncode, r.stdout))

    def test_create_logout_leave_enc(self):
        r = self.run_cli({"POST /_matrix/client/v3/createRoom": (200, {"room_id": "!new:x"})},
                         "create", self.tok, "scn-1", B, "enc")
        self.assertEqual((0, "!new:x\n"), (r.returncode, r.stdout))
        body = json.loads(self.hs.seen[0]["body"])
        self.assertEqual([B], body["invite"])
        self.assertEqual("m.room.encryption", body["initial_state"][0]["type"])
        r = self.run_cli({"POST /_matrix/client/v3/createRoom": (400, {})}, "create", self.tok, "n")
        self.assertEqual((1, "create failed http=400\n"), (r.returncode, r.stdout))
        r = self.run_cli({"POST /_matrix/client/v3/logout": (200, {})}, "logout", self.tok)
        self.assertEqual((0, "logged out\n"), (r.returncode, r.stdout))
        r = self.run_cli({}, "logout", os.path.join(self.tmp, "none"))
        self.assertEqual((0, "no token\n"), (r.returncode, r.stdout))
        r = self.run_cli({"POST /_matrix/client/v3/rooms/": (200, {})}, "leave", self.tok, "!r:x")
        self.assertEqual((0, "left and forgot\n"), (r.returncode, r.stdout))
        self.assertEqual(["/leave", "/forget"], [s["p"][s["p"].rindex("/"):] for s in self.hs.seen])
        r = self.run_cli({"POST /_matrix/client/v3/rooms/": (403, {})}, "leave", self.tok, "!r:x")
        self.assertEqual((1, "leave failed http=403\n"), (r.returncode, r.stdout))
        self.assertEqual(1, len(self.hs.seen), "a failed leave must not be followed by a forget")
        r = self.run_cli({"GET /_matrix/client/v3/rooms/": (200, {"algorithm": "m.megolm.v1.aes-sha2"})}, "enc",
                         self.tok, "!r:x")
        self.assertEqual("encrypted m.megolm.v1.aes-sha2\n", r.stdout)
        r = self.run_cli({}, "enc", self.tok, "!r:x")
        self.assertEqual((0, "plain\n"), (r.returncode, r.stdout))
        r = self.run_cli({"GET /_matrix/client/v3/rooms/": (500, {})}, "enc", self.tok, "!r:x")
        self.assertEqual((1, "unknown http=500\n"), (r.returncode, r.stdout))

    def chunk(self, *evs):
        return {"GET /_matrix/client/v3/rooms/": (200, {"chunk": list(evs)})}

    def test_raw_counts_line_is_exact(self):
        r = self.run_cli(self.chunk(
            {"type": "m.reaction", "sender": A}, {"type": "m.room.encrypted", "sender": A},
            {"type": "m.room.encrypted", "sender": B}, {"type": "m.room.redaction", "sender": A},
            {"type": "m.room.message", "sender": A}), "raw", self.tok, "!r:x", "bc_lin_a1")
        self.assertEqual("raw ok plain_reactions=1 encrypted_from_sender=1 redactions_from_sender=1 "
                         "plain_messages_from_sender=1\n", r.stdout)
        self.assertIn("dir=b&limit=200", self.hs.seen[0]["p"])
        r = self.run_cli({"GET /_matrix/client/v3/rooms/": (502, {})}, "raw", self.tok, "!r:x", "a")
        self.assertEqual((1, "raw failed http=502\n"), (r.returncode, r.stdout))

    def test_wait_found_and_not_found(self):
        ev = {"type": "m.room.message", "sender": A, "content": {"body": "hello there"}}
        r = self.run_cli(self.chunk(ev), "wait", self.tok, "!r:x", "hello", "5", "bc_lin_a1")
        self.assertEqual((0, "found sender=%s\n" % A), (r.returncode, r.stdout))
        r = self.run_cli(self.chunk(ev), "wait", self.tok, "!r:x", "hello", "0", "bc_lin_b1")
        self.assertEqual((1, "not found (last http=200)\n"), (r.returncode, r.stdout))

    def test_ids_newmsg_and_edit(self):
        evs = [{"type": "m.room.message", "sender": A, "event_id": "$1", "content": {"body": "x one"}},
               {"type": "m.room.message", "sender": B, "event_id": "$2", "content": {"body": "x two"}}]
        r = self.run_cli(self.chunk(*evs), "ids", self.tok, "!r:x", "bc_lin_a1")
        self.assertEqual("ids=$1\n", r.stdout)
        r = self.run_cli(self.chunk(*evs), "newmsg", self.tok, "!r:x", "x", "0", "bc_lin_a1")
        self.assertEqual((0, "new event=$1\n"), (r.returncode, r.stdout))
        r = self.run_cli(self.chunk(*evs), "newmsg", self.tok, "!r:x", "x", "0", "bc_lin_a1", "$1")
        self.assertEqual((1, "not found (last http=200)\n"), (r.returncode, r.stdout))
        edit = dict(evs[0], content={"body": "x one", "m.relates_to": {"rel_type": "m.replace"}})
        r = self.run_cli(self.chunk(edit), "newmsg", self.tok, "!r:x", "x", "0", "bc_lin_a1")
        self.assertEqual((1, "replaces an earlier message (edit event, no event of its own)\n"),
                         (r.returncode, r.stdout))

    def test_redact_joined_uploadlimit(self):
        routes = {"GET /_matrix/client/v3/rooms/": (200, {"chunk": [
            {"type": "m.room.encrypted", "sender": A, "event_id": "$gone", "unsigned": {"redacted_because": {}}},
            {"type": "m.room.encrypted", "sender": A, "event_id": "$live"}]}),
            "PUT /_matrix/client/v3/rooms/": (200, {})}
        r = self.run_cli(routes, "redact", self.tok, "!r:x", "bc_lin_a1")
        self.assertEqual((0, "redacted $live\n"), (r.returncode, r.stdout))
        r = self.run_cli({"GET /_matrix/client/v3/rooms/": (200, {"joined": {B: {}}})}, "joined", self.tok, "!r:x", B, "0")
        self.assertEqual("joined\n", r.stdout)
        r = self.run_cli({"GET /_matrix/client/v3/rooms/": (200, {"joined": {}})}, "joined", self.tok, "!r:x", B, "0")
        self.assertEqual((1, "not joined\n"), (r.returncode, r.stdout))
        for js, want in (({"m.upload.size": 1048576}, "1048576\n"), ({}, "none\n"), ({"m.upload.size": True}, "none\n")):
            r = self.run_cli({"GET /_matrix/media/v3/config": (200, js)}, "uploadlimit", self.tok)
            self.assertEqual(want, r.stdout)
        r = self.run_cli({}, "uploadlimit", self.tok)
        self.assertEqual((1, "unknown http=404\n"), (r.returncode, r.stdout))

    def test_list_stale_lines(self):
        nm = lambda n: (200, [{"type": "m.room.name", "content": {"name": n}}])  # noqa: E731
        routes = {"GET /_matrix/client/v3/joined_rooms": (200, {"joined_rooms": ["!a:x", "!b:x"]}),
                  "GET /_matrix/client/v3/rooms/%21a%3Ax/state": nm("scn-7"),
                  "GET /_matrix/client/v3/rooms/%21b%3Ax/state": nm("keep"),
                  "GET /_matrix/client/v3/rooms/%21a%3Ax/messages": (200, {"chunk": [{"origin_server_ts": 86400000}]})}
        r = self.run_cli(routes, "list-stale", self.tok, "A")
        self.assertEqual("A scn-7 last_event=1970-01-02T00:00:00Z\nA rooms=1\n", r.stdout)
        self.assertEqual({"GET"}, {s["m"] for s in self.hs.seen}, "list-stale must be read only")

    def test_decline_old_leaves_only_stale_and_confirms(self):
        def ev(n):
            return {"invite_state": {"events": [{"type": "m.room.name", "content": {"name": n}}]}}
        inv = {"rooms": {"invite": {"!o:x": ev("scn-9"), "!k:x": ev("scn-10")}}}
        r = self.run_cli({"GET /_matrix/client/v3/sync": (200, {"rooms": {}})}, "decline-old", self.tok, "scn-10")
        self.assertEqual((0, "declined 0, remaining 0\n"), (r.returncode, r.stdout))
        r = self.run_cli({"GET /_matrix/client/v3/sync": (200, inv), "POST /_matrix/client/v3/rooms/": (200, {})},
                         "decline-old", self.tok, "scn-10")
        self.assertEqual(1, r.returncode)
        self.assertIn("still pending: scn-9", r.stdout)
        self.assertIn("declined invite to scn-9", r.stderr)

    def test_usage_and_bad_command(self):
        r = self.run_cli({}, "send", self.tok, url="http://127.0.0.1:1")
        self.assertEqual((2, "bad command\n"), (r.returncode, r.stdout))
        env = {k: v for k, v in os.environ.items() if k != "WL_HS_URL"}
        r = subprocess.run([sys.executable, WL_PEER, "send"], capture_output=True, text=True, env=env)
        self.assertEqual(2, r.returncode)
        self.assertTrue(r.stdout.startswith("usage: WL_HS_URL="))

    def test_one_fetch_and_one_sender_match_layer(self):
        """raw_messages (Android / Windows helpers) and the wl_peer verbs share fetch_chunk and from_sender."""
        calls = []

        def fake(base, m, p, tok=None, body=None, timeout=20):
            calls.append((m, p))
            return 200, {"access_token": "t", "chunk": [{"sender": A}]}
        with mock.patch.object(peer_core, "http_call", fake), \
                mock.patch.dict(os.environ, {"STAND_HOMESERVER": "http://hs"}):
            self.assertEqual([{"sender": A}], peer_core.raw_messages("u", "p", "!r:x"))
        self.assertEqual(["POST", "GET", "POST"], [c[0] for c in calls])
        self.assertTrue(peer_core.from_sender({"sender": A}, "bc_lin_a1"))
        self.assertFalse(peer_core.from_sender({"sender": B}, "bc_lin_a1"))


class RaisingVerbs(unittest.TestCase):
    """The raising verb set (Windows scenario): request shape through a fake transport, endpoint table."""

    def _fake(self, answers=None):
        calls = []

        def call(method, rel, token=None, body=None):
            calls.append((method, rel, token, body))
            return (answers or {}).get(rel, {})
        return call, calls

    def test_login_body_and_answer(self):
        call, calls = self._fake({"/login": {"access_token": "t", "user_id": "@u:x"}})
        self.assertEqual("t", peer_core.mx_login(call, "u", "pw")["access_token"])
        self.assertEqual([("POST", "/login", None, {
            "type": "m.login.password", "password": "pw",
            "identifier": {"type": "m.id.user", "user": "u"}})], calls)

    def test_room_verbs_quote_ids_and_use_the_table(self):
        call, calls = self._fake({"/joined_rooms": {"joined_rooms": ["!a:x"]},
                                  "/rooms/%21a%3Ax/messages?dir=b&limit=30": {"chunk": [1]}})
        self.assertEqual(["!a:x"], peer_core.mx_joined_rooms(call, "t"))
        self.assertEqual([1], peer_core.mx_messages(call, "t", "!a:x"))
        peer_core.mx_room_state(call, "t", "!a:x")
        peer_core.mx_room_name_event(call, "t", "!a:x")
        peer_core.mx_leave(call, "t", "!a:x")
        peer_core.mx_forget(call, "t", "!a:x")
        peer_core.mx_logout(call, "t")
        self.assertEqual([
            ("GET", "/joined_rooms", "t", None),
            ("GET", "/rooms/%21a%3Ax/messages?dir=b&limit=30", "t", None),
            ("GET", "/rooms/%21a%3Ax/state", "t", None),
            ("GET", "/rooms/%21a%3Ax/state/m.room.name/", "t", None),
            ("POST", "/rooms/%21a%3Ax/leave", "t", {}),
            ("POST", "/rooms/%21a%3Ax/forget", "t", {}),
            ("POST", "/logout", "t", {})], calls)

    def test_state_matchers(self):
        st = [{"type": "m.room.name", "content": {"name": "n"}},
              {"type": "m.room.create", "origin_server_ts": 5, "content": {}}]
        self.assertTrue(peer_core.state_has_name(st, "n"))
        self.assertFalse(peer_core.state_has_name(st, "m"))
        self.assertTrue(peer_core.state_created_since(st, 5))
        self.assertFalse(peer_core.state_created_since(st, 6))


class ClientJson(unittest.TestCase):
    """client_json against a real local server: headers, body, raising on an HTTP error."""

    def setUp(self):
        import http.server
        import threading
        seen = self.seen = []

        class H(http.server.BaseHTTPRequestHandler):
            def _do(self):
                n = int(self.headers.get("Content-Length") or 0)
                seen.append((self.command, self.path, self.headers.get("Authorization"),
                             self.headers.get("Content-Type"), self.rfile.read(n)))
                code = 401 if self.path.endswith("/bad") else 200
                out = b'{"errcode":"M_UNKNOWN_TOKEN"}' if code == 401 else b'{"ok":1}'
                self.send_response(code)
                self.send_header("Content-Length", str(len(out)))
                self.end_headers()
                self.wfile.write(out)
            do_GET = do_POST = _do

            def log_message(self, *a):
                pass
        self.srv = http.server.HTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.base = "http://127.0.0.1:%d" % self.srv.server_port

    def tearDown(self):
        self.srv.shutdown()
        self.srv.server_close()

    def test_request_shape_and_answer(self):
        with mock.patch.dict(os.environ, {"http_proxy": "http://127.0.0.1:1"}):
            self.assertEqual({"ok": 1}, peer_core.client_json(self.base + "/", "POST", "/logout", "tk", {}))
            peer_core.client_json(self.base, "GET", "/joined_rooms")
        self.assertEqual(("POST", "/_matrix/client/v3/logout", "Bearer tk", "application/json", b"{}"),
                         self.seen[0])
        self.assertEqual(("GET", "/_matrix/client/v3/joined_rooms", None, "application/json", b""),
                         self.seen[1])

    def test_http_error_raises_with_body(self):
        import urllib.error
        with self.assertRaises(urllib.error.HTTPError) as cm:
            peer_core.client_json(self.base, "GET", "/bad", "t")
        self.assertEqual(401, cm.exception.code)
        self.assertIn(b"M_UNKNOWN_TOKEN", cm.exception.read())

    def test_timeout_is_passed_to_the_connection(self):
        with mock.patch("urllib.request.OpenerDirector.open") as op:
            op.return_value.__enter__.return_value.read.return_value = b"{}"
            peer_core.client_json(self.base, "GET", "/x", timeout=7)
        self.assertEqual(7, op.call_args.kwargs["timeout"])


if __name__ == "__main__":
    unittest.main()
