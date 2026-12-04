#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fill a test stand with clean showcase data through the Matrix client API.

Usage: seed.py --server URL --accounts FILE [--prefix <prefix>|''] [--data showcase.json] [--apply]
Without --apply the script is a dry run (the default): it prints the accounts it would use,
the display names it would set and the rooms it would create, and sends nothing
(--inspect additionally logs in and reads state, no writes; --dry-run is a no-op alias).
Passwords are never printed. Accounts listed in the data file keys `excluded_accounts` and
`excluded_prefixes` (live-run accounts) are refused before any request. No register call is ever made.
Environment fallbacks: STAND_HOMESERVER, STAND_ACCOUNTS_FILE, STAND_USER_PREFIX.

The accounts file has one `<user>=<password>` line per account, as written by
the stand-accounts script. Persona key K maps to user `<prefix>K`. Display names
and room names come from the data file. Re-running creates nothing twice: an
existing encrypted room name and an already present message body are skipped.

Rooms are end-to-end encrypted, so every message, reply and reaction is sent
through the encrypting console client (the console tool: send, send-reply, react;
binary path in BC_CONSOLE_BIN). A same-named room without encryption state is
left and forgotten by its showcase members and created again encrypted.
Idempotency reads the room through the console `timeline`, which decrypts.
"""
import argparse, base64, hashlib, json, os, subprocess, sys, tempfile
import urllib.parse, urllib.request, urllib.error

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

    def rooms_named(self, name):
        return [n_rid for n, n_rid in self.named_rooms() if n == name]

    def named_rooms(self):
        out = []
        for rid in self.call('GET', '/joined_rooms')['joined_rooms']:
            try:
                out.append((self.call('GET', '/rooms/%s/state/m.room.name' % self.q(rid))['name'], rid))
            except RuntimeError:
                pass
        return out

    def is_encrypted(self, rid):
        try:
            self.call('GET', '/rooms/%s/state/m.room.encryption' % self.q(rid))
            return True
        except RuntimeError:
            return False

    def leave_and_forget(self, rid):
        self.call('POST', '/rooms/%s/leave' % self.q(rid), {})
        self.call('POST', '/rooms/%s/forget' % self.q(rid), {})


class Console:
    """Encrypting client: one short-lived console child per call, a store per persona."""

    def __init__(self, server, store_root=None, binary=None):
        self.server = server
        self.binary = binary or os.environ.get('BC_CONSOLE_BIN')
        if not self.binary:
            raise RuntimeError('BC_CONSOLE_BIN is not set')
        self.store_root = store_root or os.environ.get('SEED_STORE_DIR') or os.path.join(
            tempfile.gettempdir(), 'showcase-seed-store')

    def run(self, user, password, args):
        d = os.path.join(self.store_root, user)
        os.makedirs(d, exist_ok=True)
        key = base64.b64encode(hashlib.sha256(('showcase-store-' + user).encode()).digest()).decode()
        e = dict(os.environ, BARECHAT_DB_PATH=d, BARECHAT_STORE_KEY=key, BARECHAT_HS=self.server)
        for k in ('http_proxy', 'https_proxy', 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'all_proxy'):
            e.pop(k, None)
        # Password slot "-": console reads one line from stdin, never on argv.
        r = subprocess.run([self.binary, args[0], user, '-'] + list(args[1:]), env=e,
                           input=password + '\n', capture_output=True, text=True, timeout=180)
        res = None
        for line in reversed(r.stdout.strip().splitlines()):
            if line.strip().startswith('{'):
                try:
                    res = json.loads(line)
                    break
                except ValueError:
                    pass
        if not isinstance(res, dict) or not res.get('ok'):
            raise RuntimeError('console %s failed: %s' % (args[0], res or r.stderr[-200:]))
        return res


def make_console(server):
    return Console(server)


def load_accounts(path):
    acc = {}
    with open(path, encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if line and '=' in line:
                u, p = line.split('=', 1)
                acc[u] = p
    return acc


def room_body(room, prefix_or_mxids):
    """createRoom body: private chat, invited members, end-to-end encryption from the start."""
    return {'name': room['name'], 'preset': 'private_chat',
            'invite': list(prefix_or_mxids),
            'initial_state': [{'type': 'm.room.encryption', 'state_key': '',
                               'content': {'algorithm': 'm.megolm.v1.aes-sha2'}}]}


def excluded_personas(prefix, data):
    """Persona users that resolve to an account on the exclusion list (live-run accounts)."""
    names = set(data.get('excluded_accounts', []))
    prefixes = tuple(data.get('excluded_prefixes', []))
    bad = []
    for key in data['personas']:
        user = prefix + key
        if user in names or (prefixes and user.startswith(prefixes)):
            bad.append(user)
    return bad


def seed(server, accounts, prefix, data, console=None):
    console = console or make_console(server)
    clients = {}
    for key, display in data['personas'].items():
        user = prefix + key
        if user not in accounts:
            raise RuntimeError('no account for ' + user)
        c = Client(server, user, accounts[user])
        c.password = accounts[user]
        try:
            c.call('PUT', '/profile/%s/displayname' % c.q(c.mxid), {'displayname': display})
        except RuntimeError as e:
            # The stand may refuse profile writes; the visible name lives in the
            # room member state, so record it and let the member state carry it.
            print('displayname PUT rejected (%s)' % e)
        clients[key] = c
    for room in data['rooms']:
        owner = clients[room['creator']]
        people = [clients[k] for k in dict.fromkeys([room['creator']] + list(room['members']))]
        rid = None
        for old in owner.rooms_named(room['name']):
            if owner.is_encrypted(old):
                rid = old
                break
        if rid is None:
            # Only this showcase room's own people, only rooms of this exact name
            # that carry no encryption state.
            for p in people:
                for old in p.rooms_named(room['name']):
                    if not p.is_encrypted(old):
                        p.leave_and_forget(old)
                        print('left plaintext room', room['name'], old, 'as', p.user)
            rid = owner.call('POST', '/createRoom',
                             room_body(room, [clients[m].mxid for m in room['members']]))['room_id']
            print('created room', room['name'])
        for m in room['members']:
            if rid not in clients[m].call('GET', '/joined_rooms')['joined_rooms']:
                clients[m].call('POST', '/join/%s' % clients[m].q(rid), {})
        # The visible name lives in the room member state (this stand refuses
        # profile writes): each member names themselves from the data file.
        for m in dict.fromkeys([room['creator']] + list(room['members'])):
            who = clients[m]
            if rid not in who.call('GET', '/joined_rooms')['joined_rooms']:
                continue
            st = who.call('GET', '/rooms/%s/state/m.room.member/%s' % (who.q(rid), who.q(who.mxid)))
            if st.get('displayname') != data['personas'][m]:
                st['displayname'] = data['personas'][m]
                who.call('PUT', '/rooms/%s/state/m.room.member/%s' % (who.q(rid), who.q(who.mxid)), st)
                print('named', m, 'in', room['name'])
        # Every member needs an uploaded device before anything is sent: the
        # encrypting client shares the room session with member devices, and
        # a send without any recipient device fails zero_recipient_devices.
        for m in room['members']:
            who = clients[m]
            console.run(who.user, who.password, ['timeline', rid, '1'])
        sent = {}
        tl = console.run(owner.user, owner.password, ['timeline', rid, '100'])
        present = {e.get('body'): e['event_id'] for e in tl.get('events', [])
                   if e.get('type') == 'm.room.message' and e.get('body')}
        for msg in room['messages']:
            who = clients[msg['from']]
            if msg['text'] in present:
                sent[msg['id']] = present[msg['text']]
                continue
            if 'reply_to' in msg:
                res = console.run(who.user, who.password,
                                  ['send-reply', rid, sent[msg['reply_to']], msg['text']])
            else:
                res = console.run(who.user, who.password, ['send', rid, msg['text']])
            eid = res['event_id']
            sent[msg['id']] = eid
            print('sent', msg['id'])
            react = msg.get('react')
            if react:
                rc = clients[react['by']]
                rev = console.run(rc.user, rc.password, ['react', rid, eid, react['key']])['event_id']
                if react.get('remove'):
                    # Redactions are not encrypted by protocol: plain HTTP is right here.
                    rc.call('PUT', '/rooms/%s/redact/%s/%s' % (rc.q(rid), rc.q(rev), rc.txn()), {})


def client_value(data, key):
    """Neutral value the client shows on every platform: the server address on the
    login screen, and the Windows display name (a persona name from the data file)."""
    v = data['client'][key]
    if key == 'windows_display_name':
        v = data['personas'][v]
    return v


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--server', default=os.environ.get('STAND_HOMESERVER'))
    ap.add_argument('--accounts', default=os.environ.get('STAND_ACCOUNTS_FILE'))
    ap.add_argument('--prefix', default=os.environ.get('STAND_USER_PREFIX'))
    ap.add_argument('--apply', action='store_true',
                    help='really log in, set names and create rooms; without it the run is a dry run')
    ap.add_argument('--dry-run', action='store_true',
                    help='no-op alias: dry run is the default')
    ap.add_argument('--inspect', action='store_true',
                    help='without --apply: log in and read room state (no writes) to print reuse or recreate')
    ap.add_argument('--data', default=os.path.join(HERE, 'showcase.json'))
    ap.add_argument('--print-client', metavar='KEY',
                    help='print one value from the data file client section (server_address, '
                         'windows_display_name) and exit; the one source for every platform')
    a = ap.parse_args(argv)
    if a.print_client:
        print(client_value(json.load(open(a.data, encoding='utf-8')), a.print_client))
        return 0
    with open(a.data, encoding='utf-8') as f:
        data = json.load(f)
    if a.prefix is not None:
        bad = excluded_personas(a.prefix, data)
        if bad:
            print('refusing: persona account(s) on the exclusion list: %s' % ', '.join(bad),
                  file=sys.stderr)
            return 2
    if a.apply and a.dry_run:
        ap.error('--apply and --dry-run contradict each other')
    if not a.apply:
        if a.prefix is None:
            ap.error('prefix is required (flag or environment); empty string selects bare persona names')
        for key, display in data['personas'].items():
            print('account %s%s displayname %s' % (a.prefix, key, display))
        for room in data['rooms']:
            print('room %s creator %s%s members %s' % (
                room['name'], a.prefix, room['creator'], ', '.join(a.prefix + m for m in room['members'])))
            print('plan: reuse an existing room of this name only if it has m.room.encryption, '
                  'otherwise leave it and create a new encrypted one')
            print('createRoom %s' % json.dumps(room_body(room, [a.prefix + m for m in room['members']]),
                                               ensure_ascii=False, sort_keys=True))
        if a.inspect:
            if not (a.server and a.accounts):
                ap.error('--inspect needs server and accounts file')
            accounts = load_accounts(a.accounts)
            cl = {}
            for room in data['rooms']:
                c = cl.get(room['creator'])
                if c is None:
                    u = a.prefix + room['creator']
                    c = cl[room['creator']] = Client(a.server, u, accounts[u])
                found = c.rooms_named(room['name'])
                enc = [r for r in found if c.is_encrypted(r)]
                print('room %s: %s' % (room['name'], 'reused' if enc else
                      ('recreated (plaintext room present)' if found else 'created (absent)')))
        print('dry run: nothing sent (pass --apply to do it)')
        return 0
    if a.prefix is None or not (a.server and a.accounts):
        ap.error('server, accounts file and prefix are required (flags or environment); '
                 'empty string prefix selects bare persona names')
    seed(a.server, load_accounts(a.accounts), a.prefix, data)
    print('seed done')
    return 0


if __name__ == '__main__':
    sys.exit(main())
