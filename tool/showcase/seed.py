#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fill a test stand with clean showcase data through the Matrix client API.

Usage: seed.py --server URL --accounts FILE [--prefix bc_xxx_] [--data showcase.json]
Environment fallbacks: STAND_HOMESERVER, STAND_ACCOUNTS_FILE, STAND_USER_PREFIX.

The accounts file has one `<user>=<password>` line per account, as written by
the stand-accounts script. Persona key K maps to user `<prefix>K`. Display names
and room names come from the data file. Re-running creates nothing twice: an
existing room name and an already present message body are skipped.
"""
import argparse, json, os, sys, urllib.parse, urllib.request, urllib.error

OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))
HERE = os.path.dirname(os.path.abspath(__file__))


class Client:
    def __init__(self, server, user, password):
        self.base = server.rstrip('/') + '/_matrix/client/v3'
        self.user = user
        r = self.call('POST', '/login', {
            'type': 'm.login.password',
            'identifier': {'type': 'm.id.user', 'user': user},
            'password': password}, auth=False)
        self.token = r['access_token']
        self.mxid = r['user_id']
        self.n = 0

    def call(self, method, path, body=None, auth=True):
        req = urllib.request.Request(self.base + path, method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={'Content-Type': 'application/json'})
        if auth:
            req.add_header('Authorization', 'Bearer ' + self.token)
        try:
            with OPENER.open(req, timeout=30) as f:
                return json.load(f)
        except urllib.error.HTTPError as e:
            raise RuntimeError('%s %s: HTTP %s' % (method, path, e.code))

    def q(self, s):
        return urllib.parse.quote(s, safe='')

    def txn(self):
        self.n += 1
        return 'sc%d' % self.n

    def room_names(self):
        out = {}
        for rid in self.call('GET', '/joined_rooms')['joined_rooms']:
            try:
                out[self.call('GET', '/rooms/%s/state/m.room.name' % self.q(rid))['name']] = rid
            except RuntimeError:
                pass
        return out

    def history(self, rid):
        r = self.call('GET', '/rooms/%s/messages?dir=b&limit=100' % self.q(rid))
        return r.get('chunk', [])


def load_accounts(path):
    acc = {}
    with open(path, encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if line and '=' in line:
                u, p = line.split('=', 1)
                acc[u] = p
    return acc


def seed(server, accounts, prefix, data):
    clients = {}
    for key, display in data['personas'].items():
        user = prefix + key
        if user not in accounts:
            raise RuntimeError('no account for ' + user)
        c = Client(server, user, accounts[user])
        c.call('PUT', '/profile/%s/displayname' % c.q(c.mxid), {'displayname': display})
        clients[key] = c
    for room in data['rooms']:
        owner = clients[room['creator']]
        rid = owner.room_names().get(room['name'])
        if rid is None:
            rid = owner.call('POST', '/createRoom', {
                'name': room['name'], 'preset': 'private_chat',
                'invite': [clients[m].mxid for m in room['members']]})['room_id']
            print('created room', room['name'])
        for m in room['members']:
            if room['name'] not in clients[m].room_names():
                clients[m].call('POST', '/join/%s' % clients[m].q(rid), {})
        sent = {}
        present = {e['content'].get('body'): e['event_id'] for e in owner.history(rid)
                   if e.get('type') == 'm.room.message'}
        for msg in room['messages']:
            who = clients[msg['from']]
            if msg['text'] in present:
                sent[msg['id']] = present[msg['text']]
                continue
            content = {'msgtype': 'm.text', 'body': msg['text']}
            if 'reply_to' in msg:
                content['m.relates_to'] = {'m.in_reply_to': {'event_id': sent[msg['reply_to']]}}
            eid = who.call('PUT', '/rooms/%s/send/m.room.message/%s' % (who.q(rid), who.txn()),
                           content)['event_id']
            sent[msg['id']] = eid
            print('sent', msg['id'])
            react = msg.get('react')
            if react:
                rc = clients[react['by']]
                rev = rc.call('PUT', '/rooms/%s/send/m.reaction/%s' % (rc.q(rid), rc.txn()), {
                    'm.relates_to': {'rel_type': 'm.annotation', 'event_id': eid,
                                     'key': react['key']}})['event_id']
                if react.get('remove'):
                    rc.call('PUT', '/rooms/%s/redact/%s/%s' % (rc.q(rid), rc.q(rev), rc.txn()), {})


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--server', default=os.environ.get('STAND_HOMESERVER'))
    ap.add_argument('--accounts', default=os.environ.get('STAND_ACCOUNTS_FILE'))
    ap.add_argument('--prefix', default=os.environ.get('STAND_USER_PREFIX'))
    ap.add_argument('--dry-run', action='store_true',
                    help='print what would be created and make no network request')
    ap.add_argument('--data', default=os.path.join(HERE, 'showcase.json'))
    a = ap.parse_args(argv)
    with open(a.data, encoding='utf-8') as f:
        data = json.load(f)
    if a.dry_run:
        if not a.prefix:
            ap.error('prefix is required (flag or environment)')
        for key, display in data['personas'].items():
            print('account %s%s displayname %s' % (a.prefix, key, display))
        for room in data['rooms']:
            print('room %s creator %s%s members %s' % (
                room['name'], a.prefix, room['creator'], ', '.join(a.prefix + m for m in room['members'])))
        print('dry run: nothing sent')
        return 0
    if not (a.server and a.accounts and a.prefix):
        ap.error('server, accounts file and prefix are required (flags or environment)')
    seed(a.server, load_accounts(a.accounts), a.prefix, data)
    print('seed done')
    return 0


if __name__ == '__main__':
    sys.exit(main())
