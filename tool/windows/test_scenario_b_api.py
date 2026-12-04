# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""Side B's API helper of the Windows stand scenario against a mock homeserver.

The scenario object is real; the homeserver is an http.server in a thread and
the credentials are fake. The requests the mock received are counted.
"""
import json
import os
import re
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}
ROOM = "scen-b-api"


class Mock:
    def __init__(self, rooms):
        self.rooms = rooms            # room id -> name (None: no name event)
        self.log = []                 # (method, path)
        self.tokens = 0
        self.valid = set()
        self.stall_messages = 0       # first N /messages calls sleep
        self.stall_login = 0          # first N /login calls sleep
        self.stall_s = 0.0
        outer = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def _send(self, code, obj):
                data = json.dumps(obj).encode()
                self.send_response(code)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def _handle(self, method):
                n = int(self.headers.get("Content-Length") or 0)
                if n:
                    self.rfile.read(n)
                path = unquote(self.path.split("/_matrix/client/v3", 1)[1])
                outer.log.append((method, path))
                tok = (self.headers.get("Authorization") or "")[7:]
                if path == "/login":
                    if outer.stall_login > 0:
                        outer.stall_login -= 1
                        time.sleep(outer.stall_s)
                    outer.tokens += 1
                    t = f"tok{outer.tokens}"
                    outer.valid.add(t)
                    return self._send(200, {"access_token": t,
                                            "user_id": "@wbp1:example.org"})
                if tok not in outer.valid:
                    return self._send(401, {"errcode": "M_UNKNOWN_TOKEN"})
                if path == "/logout":
                    outer.valid.discard(tok)
                    return self._send(200, {})
                if path == "/account/whoami":
                    return self._send(200, {"user_id": "@wbp1:example.org"})
                if path == "/joined_rooms":
                    return self._send(200, {"joined_rooms": list(outer.rooms)})
                m = re.fullmatch(r"/rooms/([^/]+)/state/m.room.name/", path)
                if m:
                    name = outer.rooms.get(m.group(1))
                    if name is None:
                        return self._send(404, {"errcode": "M_NOT_FOUND"})
                    return self._send(200, {"name": name})
                if re.fullmatch(r"/rooms/[^/]+/state", path):
                    name = outer.rooms.get(path.split("/")[2])
                    return self._send(200, [] if name is None else [
                        {"type": "m.room.name", "content": {"name": name}}])
                if re.match(r"/rooms/[^/]+/messages", path):
                    if outer.stall_messages > 0:
                        outer.stall_messages -= 1
                        time.sleep(outer.stall_s)
                    return self._send(200, {"chunk": [{"event_id": "$e1"}]})
                return self._send(404, {"errcode": "M_NOT_FOUND"})

            def do_GET(self):
                self._handle("GET")

            def do_POST(self):
                self._handle("POST")

        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = f"http://127.0.0.1:{self.srv.server_address[1]}"
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def count(self, method, pred):
        return sum(1 for m, p in self.log if m == method and pred(p))


@pytest.fixture
def stand(tmp_path):
    made = []

    def make(rooms):
        mock = Mock(rooms)
        made.append(mock)
        sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"),
                         "STAND_HOMESERVER": mock.url, "sync_wait": 1})
        sc.room = ROOM
        sc.secret = lambda suffix: "fake-password"
        return sc, mock

    yield make
    for m in made:
        m.srv.shutdown()
        m.srv.server_close()


def test_one_login_for_many_calls_and_one_logout_at_teardown(stand):
    sc, mock = stand({"!r1:x": "other", "!r2:x": ROOM})
    for _ in range(3):
        assert [e["event_id"] for e in sc.b_messages()] == ["$e1"]
    assert mock.count("POST", lambda p: p == "/login") == 1
    assert mock.count("POST", lambda p: p == "/logout") == 0
    sc.b_api_logout()
    assert mock.count("POST", lambda p: p == "/logout") == 1
    assert mock.valid == set()


def test_room_id_resolved_once(stand):
    sc, mock = stand({"!r1:x": "other", "!r2:x": ROOM})
    sc.b_messages()
    lookups = lambda p: p.startswith("/rooms/") and "/state" in p
    first = mock.count("GET", lookups)
    assert first == 2
    sc.b_messages()
    assert mock.count("GET", lookups) == first


def test_room_left_or_renamed_is_looked_up_again(stand):
    sc, mock = stand({"!r1:x": ROOM})
    sc.b_messages()
    del mock.rooms["!r1:x"]
    mock.rooms["!r9:x"] = ROOM
    sc.b_messages()
    assert mock.count("GET", lambda p: p.startswith("/rooms/!r9:x/messages")) == 1


def test_twenty_rooms_never_read_the_full_state(stand):
    rooms = {f"!n{i}:x": f"room {i}" for i in range(19)}
    rooms["!n19:x"] = ROOM
    sc, mock = stand(rooms)
    sc.b_messages()
    assert mock.count("GET", lambda p: p.endswith("/state")) == 0
    assert mock.count("GET", lambda p: p.endswith("/state/m.room.name/")) == 20


def test_unknown_token_logs_in_once_more_and_succeeds(stand):
    sc, mock = stand({"!r1:x": ROOM})
    sc.b_messages()
    mock.valid.clear()   # the server forgot the token
    assert [e["event_id"] for e in sc.b_messages()] == ["$e1"]
    assert mock.count("POST", lambda p: p == "/login") == 2


def test_stalled_request_is_retried_once(stand):
    sc, mock = stand({"!r1:x": ROOM})
    sc.api_timeout = 0.5
    sc.b_messages()   # login, room id: nothing stalls yet
    mock.stall_messages, mock.stall_s = 1, 1.5
    said = []
    sc.say = said.append
    assert [e["event_id"] for e in sc.b_messages()] == ["$e1"]
    assert mock.count("GET", lambda p: "/messages" in p) == 3
    assert any("retrying once" in t for t in said)


def test_two_stalls_in_a_row_propagate(stand):
    sc, mock = stand({"!r1:x": ROOM})
    sc.api_timeout = 0.3
    sc.b_messages()
    mock.stall_messages, mock.stall_s = 2, 1.0
    with pytest.raises((TimeoutError, OSError)):
        sc.b_messages()


def test_default_timeout_stays_30(stand):
    sc, _ = stand({})
    assert sc.api_timeout == 30


def test_server_domain_uses_the_kept_session_not_another_login(stand):
    sc, mock = stand({"!r2:x": ROOM})
    sc.b_messages()
    assert sc.server_domain() == "example.org"
    assert sc.server_domain() == "example.org"
    assert mock.count("POST", lambda p: p == "/login") == 1
    assert mock.count("POST", lambda p: p == "/logout") == 0
    assert mock.count("GET", lambda p: p == "/account/whoami") == 0


def test_a_stalled_login_is_retried_once(stand):
    sc, mock = stand({"!r2:x": ROOM})
    sc.api_timeout = 0.5
    mock.stall_login, mock.stall_s = 1, 1.5
    said = []
    sc.say = said.append
    assert sc.server_domain() == "example.org"
    assert any("retrying once" in m for m in said)
