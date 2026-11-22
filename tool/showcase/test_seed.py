# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
import json, os, re, sys, tempfile, threading, unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import seed


class Fake:
    def __init__(self):
        self.profile, self.rooms, self.events, self.joined, self.log = {}, {}, {}, {}, []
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
            if path == '/login':
                u = body['identifier']['user']
                return self.reply({'access_token': u, 'user_id': '@%s:x' % u})
            if path.startswith('/profile/'):
                st.profile[path.split('/')[2]] = body['displayname']; return self.reply({})
            if path == '/joined_rooms':
                return self.reply({'joined_rooms': [r for r, m in st.joined.items() if me in m]})
            m = re.match(r'/rooms/([^/]+)/state/m.room.name', path)
            if m: return self.reply({'name': st.rooms[m.group(1)]})
            if path == '/createRoom':
                rid = st.nid('!r'); st.rooms[rid] = body['name']; st.events[rid] = []
                st.joined[rid] = {me}; return self.reply({'room_id': rid})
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


class SeedTest(unittest.TestCase):
    def setUp(self):
        self.st = Fake()
        self.srv = HTTPServer(('127.0.0.1', 0), make_handler(self.st))
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.url = 'http://127.0.0.1:%d' % self.srv.server_port
        self.acc = tempfile.NamedTemporaryFile('w', suffix='.txt', delete=False)
        for k in ('anna', 'ilya', 'marina', 'timur'):
            self.acc.write('bc_t_%s=pw\n' % k)
        self.acc.close()

    def tearDown(self):
        self.srv.shutdown(); self.srv.server_close(); os.unlink(self.acc.name)

    def run_seed(self):
        return seed.main(['--server', self.url, '--accounts', self.acc.name, '--prefix', 'bc_t_'])

    def test_seed_and_idempotent(self):
        self.assertEqual(self.run_seed(), 0)
        self.assertEqual(self.st.profile['@bc_t_anna:x'], 'Анна Соколова')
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
                            '--prefix', 'bc_t_', '--dry-run'])
        self.assertEqual(rc, 0)
        self.assertEqual(self.st.log, [])
        text = out.getvalue()
        self.assertIn('bc_t_anna displayname Анна Соколова', text)
        self.assertIn('room Книжный клуб', text)

    def test_missing_account_fails(self):
        with open(self.acc.name, 'w') as f:
            f.write('bc_t_anna=pw\n')
        with self.assertRaises(RuntimeError):
            self.run_seed()


if __name__ == '__main__':
    unittest.main()
