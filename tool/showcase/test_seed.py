# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
import json, os, re, sys, tempfile, threading, unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import seed


class Fake:
    def __init__(self):
        self.profile, self.rooms, self.events, self.joined, self.log = {}, {}, {}, {}, []
        self.members = {}
        self.profile_forbidden = False
        self.enc = set()
        self.console_calls = []
        self.k = 0

    def nid(self, p):
        self.k += 1
        return '%s%d' % (p, self.k)


def make_handler(st):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass

        def who(self):
            return self.headers.get('Authorization', '')[7:]

        def reply(self, obj, code=200):
            b = json.dumps(obj).encode()
            self.send_response(code); self.send_header('Content-Length', str(len(b))); self.end_headers()
            self.wfile.write(b)

        def handle_any(self, method):
            n = int(self.headers.get('Content-Length') or 0)
            body = json.loads(self.rfile.read(n) or b'{}')
            path = self.path.split('?')[0].replace('/_matrix/client/v3', '')
            from urllib.parse import unquote
            path = unquote(path)
            st.log.append((method, path))
            me = self.who()
            if path == '/register':
                return self.reply({'access_token': 'reg', 'user_id': '@reg:x'})
            if path == '/login':
                u = body['identifier']['user']
                return self.reply({'access_token': u, 'user_id': '@%s:x' % u})
            if path.startswith('/profile/'):
                if st.profile_forbidden:
                    return self.reply({'errcode': 'M_UNKNOWN'}, 405)
                st.profile[path.split('/')[2]] = body['displayname']; return self.reply({})
            if path == '/joined_rooms':
                return self.reply({'joined_rooms': [r for r, m in st.joined.items() if me in m]})
            m = re.match(r'/rooms/([^/]+)/state/m.room.encryption', path)
            if m:
                return self.reply({'algorithm': 'm.megolm.v1.aes-sha2'} if m.group(1) in st.enc
                                  else {'errcode': 'M_NOT_FOUND'}, 200 if m.group(1) in st.enc else 404)
            m = re.match(r'/rooms/([^/]+)/(leave|forget)', path)
            if m:
                if m.group(2) == 'leave': st.joined[m.group(1)].discard(me)
                return self.reply({})
            m = re.match(r'/rooms/([^/]+)/state/m.room.name', path)
            if m: return self.reply({'name': st.rooms[m.group(1)]})
            m = re.match(r'/rooms/([^/]+)/state/m.room.member/([^/]+)', path)
            if m:
                if method == 'PUT':
                    st.members[(m.group(1), m.group(2))] = dict(body)
                    return self.reply({'event_id': st.nid('$m')})
                return self.reply(st.members.get((m.group(1), m.group(2)), {'membership': 'join'}))
            if path == '/createRoom':
                rid = st.nid('!r'); st.rooms[rid] = body['name']; st.events[rid] = []
                st.joined[rid] = {me}
                if any(e['type'] == 'm.room.encryption' for e in body.get('initial_state', [])):
                    st.enc.add(rid)
                return self.reply({'room_id': rid})
            m = re.match(r'/join/([^/]+)', path)
            if m: st.joined[m.group(1)].add(me); return self.reply({})
            m = re.match(r'/rooms/([^/]+)/messages', path)
            if m: return self.reply({'chunk': list(reversed(st.events[m.group(1)]))})
            m = re.match(r'/rooms/([^/]+)/send/([^/]+)/', path)
            if m:
                eid = st.nid('$e'); st.events[m.group(1)].append(
                    {'type': m.group(2), 'event_id': eid, 'content': body, 'sender': me})
                return self.reply({'event_id': eid})
            m = re.match(r'/rooms/([^/]+)/redact/([^/]+)/', path)
            if m: return self.reply({'event_id': st.nid('$x')})
            self.reply({'errcode': 'M_UNKNOWN'}, 404)

        def do_GET(self): self.handle_any('GET')
        def do_POST(self): self.handle_any('POST')
        def do_PUT(self): self.handle_any('PUT')
    return H


class FakeConsole:
    """Stands in for the encrypting console: records each call, stores events like the server."""

    def __init__(self, st):
        self.st = st

    def run(self, user, password, args):
        st = self.st
        st.console_calls.append((user, args[0]))
        verb, rid = args[0], args[1]
        if verb == 'timeline':
            return {'ok': True, 'events': [
                {'type': e['type'], 'sender': e['sender'], 'event_id': e['event_id'],
                 'body': e['content'].get('body', '')} for e in reversed(st.events[rid])]}
        eid = st.nid('$c')
        if verb == 'send':
            content = {'msgtype': 'm.text', 'body': args[2]}; typ = 'm.room.message'
        elif verb == 'send-reply':
            content = {'msgtype': 'm.text', 'body': args[3],
                       'm.relates_to': {'m.in_reply_to': {'event_id': args[2]}}}; typ = 'm.room.message'
        elif verb == 'react':
            content = {'m.relates_to': {'rel_type': 'm.annotation', 'event_id': args[2], 'key': args[3]}}
            typ = 'm.reaction'
        else:
            raise AssertionError('unexpected console verb ' + verb)
        st.events[rid].append({'type': typ, 'event_id': eid, 'content': content, 'sender': user})
        return {'ok': True, 'event_id': eid}


class SeedTest(unittest.TestCase):
    def setUp(self):
        self.st = Fake()
        self.srv = HTTPServer(('127.0.0.1', 0), make_handler(self.st))
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.url = 'http://127.0.0.1:%d' % self.srv.server_port
        self.acc = tempfile.NamedTemporaryFile('w', suffix='.txt', delete=False)
        for k in ('anna', 'ilya', 'marina', 'timur'):
            self.acc.write('sc_t_%s=pw\n' % k)
        self.acc.close()

    def tearDown(self):
        self.srv.shutdown(); self.srv.server_close(); os.unlink(self.acc.name)

    def run_seed(self):
        orig = seed.make_console
        seed.make_console = lambda server: FakeConsole(self.st)
        try:
            return seed.main(['--server', self.url, '--accounts', self.acc.name, '--prefix', 'sc_t_', '--apply'])
        finally:
            seed.make_console = orig

    def http_event_sends(self):
        return [(m, p) for m, p in self.st.log
                if m == 'PUT' and re.search(r'/rooms/[^/]+/send/', p)]

    def seed_old_room(self, name, encrypted):
        rid = self.st.nid('!old')
        self.st.rooms[rid] = name; self.st.events[rid] = []
        self.st.joined[rid] = {'sc_t_anna', 'sc_t_ilya', 'sc_t_marina', 'sc_t_timur'}
        if encrypted: self.st.enc.add(rid)
        return rid

    def test_plaintext_room_is_recreated_encrypted(self):
        old = self.seed_old_room('Книжный клуб', False)
        self.run_seed()
        new = [r for r, n in self.st.rooms.items() if n == 'Книжный клуб' and r != old]
        self.assertEqual(len(new), 1)
        self.assertIn(new[0], self.st.enc)
        self.assertEqual(self.st.joined[old], {'sc_t_ilya'})  # the room's own people left; a non-member persona is not touched
        self.assertEqual(self.st.events[old], [])             # nothing was sent into it
        self.assertTrue(self.st.events[new[0]])

    def test_encrypted_room_is_reused(self):
        old = self.seed_old_room('Книжный клуб', True)
        self.run_seed()
        self.assertEqual([r for r, n in self.st.rooms.items() if n == 'Книжный клуб'], [old])
        self.assertTrue(self.st.events[old])

    def test_unrelated_room_untouched(self):
        other = self.seed_old_room('Чужая комната', False)
        self.run_seed()
        self.assertEqual(self.st.joined[other], {'sc_t_anna', 'sc_t_ilya', 'sc_t_marina', 'sc_t_timur'})

    def test_content_goes_through_console_not_http(self):
        self.run_seed()
        self.assertEqual(self.http_event_sends(), [])
        verbs = [v for _, v in self.st.console_calls]
        self.assertEqual(verbs.count('send') + verbs.count('send-reply'), 9)
        self.assertEqual(verbs.count('send-reply'), 3)
        self.assertEqual(verbs.count('react'), 2)

    def test_rerun_on_seeded_encrypted_rooms_sends_nothing(self):
        self.run_seed()
        calls, log = len(self.st.console_calls), len(self.http_event_sends())
        self.st.console_calls.clear()
        self.run_seed()
        self.assertEqual([v for _, v in self.st.console_calls if v != 'timeline'], [])
        self.assertEqual(len(self.http_event_sends()), log)
        self.assertEqual(log, 0)
        self.assertGreater(calls, 0)

    def test_seed_and_idempotent(self):
        self.assertEqual(self.run_seed(), 0)
        self.assertEqual(self.st.profile['@sc_t_anna:x'], 'Анна Соколова')
        self.assertEqual(sorted(self.st.rooms.values()),
                         ['Дача: планы на выходные', 'Книжный клуб', 'Работа: релиз'])
        msgs = [e for ev in self.st.events.values() for e in ev if e['type'] == 'm.room.message']
        self.assertEqual(len(msgs), 9)
        self.assertEqual(sum('m.relates_to' in e['content'] for e in msgs), 3)
        reacts = [e for ev in self.st.events.values() for e in ev if e['type'] == 'm.reaction']
        self.assertEqual(len(reacts), 2)
        self.assertTrue(any(m == 'PUT' and '/redact/' in p for m, p in self.st.log))
        before = (len(self.st.rooms), len(msgs), len(reacts))
        self.assertEqual(self.run_seed(), 0)
        msgs2 = [e for ev in self.st.events.values() for e in ev if e['type'] == 'm.room.message']
        reacts2 = [e for ev in self.st.events.values() for e in ev if e['type'] == 'm.reaction']
        self.assertEqual((len(self.st.rooms), len(msgs2), len(reacts2)), before)

    def test_dry_run_sends_nothing(self):
        import io, contextlib
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = seed.main(['--server', self.url, '--accounts', self.acc.name,
                            '--prefix', 'sc_t_', '--dry-run'])
        self.assertEqual(rc, 0)
        self.assertEqual(self.st.log, [])
        text = out.getvalue()
        self.assertIn('sc_t_anna displayname Анна Соколова', text)
        self.assertIn('room Книжный клуб', text)
        self.assertIn('plan: reuse an existing room of this name only if it has m.room.encryption', text)

    def test_dry_run_inspect_reports_reuse_or_recreate(self):
        import io, contextlib
        self.seed_old_room('Книжный клуб', False)
        self.seed_old_room('Работа: релиз', True)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            seed.main(['--server', self.url, '--accounts', self.acc.name, '--prefix', 'sc_t_',
                       '--dry-run', '--inspect'])
        t = out.getvalue()
        self.assertIn('room Книжный клуб: recreated (plaintext room present)', t)
        self.assertIn('room Работа: релиз: reused', t)
        self.assertIn('room Дача: планы на выходные: created (absent)', t)
        self.assertFalse([1 for m, p in self.st.log if m != 'GET' and p != '/login'])

    def test_dry_run_rooms_are_encrypted(self):
        import io, contextlib
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            seed.main(['--prefix', 'sc_t_', '--dry-run'])
        bodies = [json.loads(l.split(' ', 1)[1]) for l in out.getvalue().splitlines()
                  if l.startswith('createRoom ')]
        self.assertEqual(len(bodies), 3)
        for b in bodies:
            enc = [e for e in b['initial_state'] if e['type'] == 'm.room.encryption']
            self.assertEqual([e['content']['algorithm'] for e in enc], ['m.megolm.v1.aes-sha2'])

    def test_live_createroom_carries_encryption(self):
        sent = []
        orig = seed.Client.call
        def spy(c, method, path, body=None, auth=True):
            if path == '/createRoom':
                sent.append(body)
            return orig(c, method, path, body, auth)
        seed.Client.call = spy
        try:
            self.run_seed()
        finally:
            seed.Client.call = orig
        self.assertEqual(len(sent), 3)
        self.assertTrue(all(b['initial_state'][0]['type'] == 'm.room.encryption' for b in sent))

    def test_profile_write_refused_still_names_members(self):
        self.st.profile_forbidden = True
        self.assertEqual(self.run_seed(), 0)
        named = [v.get('displayname') for v in self.st.members.values()]
        self.assertEqual(len([n for n in named if n]), 9)

    def run_main(self, *args):
        import io, contextlib
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = seed.main(list(args))
        return rc, out.getvalue(), err.getvalue()

    def test_default_is_dry_run_no_writes(self):
        rc, out, _ = self.run_main('--server', self.url, '--accounts', self.acc.name, '--prefix', 'sc_t_')
        self.assertEqual(rc, 0)
        self.assertEqual([m for m, p in self.st.log if m in ('POST', 'PUT')], [])
        self.assertEqual(self.st.log, [])
        self.assertIn('sc_t_anna displayname Анна Соколова', out)
        self.assertIn('room Книжный клуб', out)
        self.assertNotIn('pw', out)  # password value never printed
        self.assertEqual(self.st.rooms, {})

    def test_excluded_account_refused_before_any_request(self):
        for prefix, keys in (('', ['bc_and_phone']), ('BC_WIN_', ['x']), ('bc_win_', ['x'])):
            data = {'personas': {k: 'N' for k in keys}, 'rooms': [],
                    'excluded_accounts': ['bc_and_phone'], 'excluded_prefixes': ['BC_WIN_', 'bc_win_']}
            f = tempfile.NamedTemporaryFile('w', suffix='.json', delete=False, encoding='utf-8')
            json.dump(data, f); f.close()
            try:
                for extra in ([], ['--apply']):
                    rc, out, err = self.run_main('--server', self.url, '--accounts', self.acc.name,
                                                 '--prefix', prefix, '--data', f.name, *extra)
                    self.assertNotEqual(rc, 0, (prefix, extra))
                    self.assertIn('exclusion list', err)
            finally:
                os.unlink(f.name)
        self.assertEqual(self.st.log, [])

    def test_shipped_data_excludes_live_accounts(self):
        data = json.load(open(os.path.join(seed.HERE, 'showcase.json'), encoding='utf-8'))
        for k in ('bc_and_phone', 'bc_and_peer', 'bc_lin_a1', 'bc_lin_b1', 'bc_lin_snap1'):
            self.assertEqual(seed.excluded_personas('', {**data, 'personas': {k: 'x'}}), [k])
        self.assertEqual(seed.excluded_personas('BC_WIN_', data), ['BC_WIN_' + k for k in data['personas']])
        self.assertEqual(seed.excluded_personas('sc_t_', data), [])

    def test_apply_never_calls_register(self):
        # The mock answers /register too, so any call would be logged.
        self.assertEqual(self.run_seed(), 0)
        self.assertGreater(len(self.st.log), 10)
        self.assertEqual([p for m, p in self.st.log if 'register' in p], [])

    def test_register_probe_is_detected(self):
        """Falsification of the register check: a client that registers is caught by the same assertion."""
        orig = seed.Client.__init__
        def bad(c, server, user, password):
            orig(c, server, user, password)
            try:
                c.call('POST', '/register', {})
            except RuntimeError:
                pass
        seed.Client.__init__ = bad
        try:
            self.run_seed()
        finally:
            seed.Client.__init__ = orig
        self.assertTrue([p for m, p in self.st.log if 'register' in p])

    def test_non_showcase_room_never_left_or_forgotten(self):
        other = self.seed_old_room('Чужая комната', False)
        other_enc = self.seed_old_room('Семья', True)
        self.run_seed()
        self.assertEqual([(m, p) for m, p in self.st.log
                          if re.search(r'/rooms/(%s|%s)/(leave|forget)' % (re.escape(other), re.escape(other_enc)), p)], [])
        self.assertEqual(len(self.st.joined[other]), 4)
        self.assertEqual(len(self.st.joined[other_enc]), 4)

    def test_missing_account_fails(self):
        with open(self.acc.name, 'w') as f:
            f.write('sc_t_anna=pw\n')
        with self.assertRaises(RuntimeError):
            self.run_seed()


if __name__ == '__main__':
    unittest.main()
