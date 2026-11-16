#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Create the two rooms the Linux UI snapshots show, as the capture account.

  snapshot_rooms.py <homeserver> <user> <state-file>   (password on stdin)

lnx-empty is an unencrypted room with no message; lnx-long holds 42 short text
messages. Only rooms this account creates are touched, and nothing is listed
from the server's directory. When <state-file> already names both rooms the
script does nothing, so a second capture reuses them. The password is read from
stdin and is never printed.
"""
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

hs, user, state = sys.argv[1].rstrip('/'), sys.argv[2], sys.argv[3]
pw = sys.stdin.read().strip()
op = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def call(method, path, body=None, token=None):
    req = urllib.request.Request(hs + path, method=method,
                                 data=None if body is None else json.dumps(body).encode())
    req.add_header('Content-Type', 'application/json')
    if token:
        req.add_header('Authorization', 'Bearer ' + token)
    with op.open(req, timeout=30) as r:
        return json.loads(r.read() or b'{}')


if os.path.exists(state):
    have = json.load(open(state))
    if have.get('hs') == hs and have.get('user') == user:
        print('rooms: reusing recorded rooms')
        sys.exit(0)
tok = call('POST', '/_matrix/client/v3/login',
           {'type': 'm.login.password', 'identifier': {'type': 'm.id.user', 'user': user},
            'password': pw})['access_token']
rooms = {}
for name in ('lnx-empty', 'lnx-long'):
    rooms[name] = call('POST', '/_matrix/client/v3/createRoom',
                       {'name': name, 'preset': 'private_chat'}, tok)['room_id']
rid = urllib.parse.quote(rooms['lnx-long'])
stamp = int(time.time())
for i in range(1, 43):
    call('PUT', f'/_matrix/client/v3/rooms/{rid}/send/m.room.message/snap{stamp}x{i}',
         {'msgtype': 'm.text', 'body': f'Сообщение {i}'}, tok)
call('POST', '/_matrix/client/v3/logout', {}, tok)
old = os.umask(0o077)
with open(state, 'w') as f:
    json.dump({'hs': hs, 'user': user, 'rooms': rooms}, f)
os.umask(old)
print('rooms: created lnx-empty and lnx-long (42 messages)')
