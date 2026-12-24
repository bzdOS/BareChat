#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MANY_ROOMS_STARTUP
# purpose: Reproducible headless measurement of core startup on an account with
#   N rooms (default 200), against a PRIVATE throwaway homeserver on loopback.
#   Local evidence for: "on an account with 200 rooms the chat list is ready
#   less than 5 s after the /sync response, and per-room requests go in
#   parallel batches, not one after another".
# input: env N (rooms, default 200), KEEP=1 (keep run dir), MRS_BASE (default
#   /var/tmp/barechat-test), TESTHS_BIN (default the autobuild matrix-hs, run
#   read-only), BC_CORE_SO (core library the driver loads; default the first of
#   native/barechat_core/target/{release,debug}/libbarechat_core.so that exists).
#   MRS_MARKERS (default 5): rooms created with an im.barechat.space_room state event
#   (half in createRoom initial_state, half by a later state PUT); half of all rooms are encrypted.
#   PROXY_DELAY_MS (default 0): the proxy sleeps that long before forwarding each request
#   (one thread per connection, so delays overlap) to simulate a network round trip.
#   `--proxy-test MS` runs 4 concurrent requests through the proxy against a stub upstream.
#   Test seams: MRS_HS_START, MRS_HS_STOP, MRS_SETUP_CMD, MRS_MEASURE_CMD.
#   `many_rooms_startup.sh --analyze LOG` prints the request analysis of a proxy log.
# output: one line
#   MANY_ROOMS: N=<n> sync_to_list_ms=<..> probes_done_ms=<..> per_room_requests=<..> max_parallel=<..> verdict=PASS|FAIL
#   and a second line MANY_ROOMS_TRUTH: marker_expected=K marker_seen=K enc_expected=E enc_seen=E
#   (what the core's get_rooms reports after the cold start, vs what the server was given).
#   PASS = sync_to_list_ms < 5000 and (per_room_requests == 0 or max_parallel > 1) and the truth line matches. A TSV of every number goes
#   to $MRS_BASE/many-rooms-282-<run>.tsv (outside the run dir, which is removed).
# sideEffects: starts and (trap) stops its own matrix-hs on 127.0.0.1:18500-18599;
#   registers two accounts ON THAT SERVER ONLY (password from openssl rand, in a
#   0600 file, never printed). Never talks to any other host.
# context: What is measured is the CORE path, not the SDK: the driver (python
#   ctypes) calls barechat_init / barechat_login / barechat_sync_start /
#   barechat_get_rooms / barechat_startup_progress from libbarechat_core.so, the
#   calls the app makes. bc_console cannot do this: its `first-sync`, `rooms`
#   and `open-room` verbs run their own sequential SDK loops and never start the
#   core sync loop, so the core's room probes (ROOM_PROBE_CONCURRENCY) and
#   barechat_startup_progress are not reachable from it. matrix-hs logs no
#   requests, so a small logging pass-through proxy on loopback sits between the
#   core and the server; it writes start/end of every request (hs.log of the
#   server is kept for reference). Timings include the proxy hop (loopback).
#   Stages: login_ms = barechat_login to auth ok; first /sync response = end of
#   the first 200 /sync at the proxy; list ready = first barechat_get_rooms that
#   returns all N rooms with a name; probes done = startup stage "ready" after
#   the probes were scheduled.
# END_MANY_ROOMS_STARTUP
set -u
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"
unset ALL_PROXY all_proxy HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy
mask() { sed -E 's/sy[td]_[A-Za-z0-9_]+/<T>/g; s/mxt_[A-Za-z0-9_.-]+/<T>/g'; }
niceN=(nice -n19 ionice -c3)

# ---- python helper (written to the run dir; stdlib + ctypes only) -------------
write_py() { cat >"$1" <<'PY'
import sys, os, re, json, urllib.parse, time, threading, ctypes, http.client, http.server, socketserver, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor

def scrub(s): return re.sub(r'(sy[td]|mxt)_[A-Za-z0-9_.-]+', '<T>', str(s))[:300]

def analyze(path):
    """per-room requests = path contains /rooms/; max_parallel = max overlap of their intervals."""
    reqs = []
    for line in open(path):
        f = line.rstrip('\n').split(' ', 4)
        if len(f) < 5: continue
        try: reqs.append((float(f[0]), float(f[1]), f[2], f[3], f[4]))
        except ValueError: continue
    room = [r for r in reqs if '/rooms/' in r[4]]
    ev = sorted([(r[0], 1) for r in room] + [(r[1], -1) for r in room], key=lambda e: (e[0], e[1]))
    cur = mx = 0
    for _, d in ev:
        cur += d; mx = max(mx, cur)
    sync_end = next((r[1] for r in reqs if '/sync' in r[4] and r[3] == '200'), None)
    kinds = {}
    for r in room:
        m = re.search(r'/rooms/[^/]+/([a-z_]+)', r[4]); k = m.group(1) if m else 'other'
        kinds[k] = kinds.get(k, 0) + 1
    return dict(total_requests=len(reqs), per_room_requests=len(room), max_parallel=mx,
                first_sync_end_ms=sync_end, kinds=kinds)

def http_json(base, method, path, body=None, token=None):
    req = urllib.request.Request(base + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                 headers={'Content-Type': 'application/json'})
    if token: req.add_header('Authorization', 'Bearer ' + token)
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with op.open(req, timeout=60) as r: return r.status, json.load(r)
    except urllib.error.HTTPError as e:
        try: return e.code, json.load(e)
        except Exception: return e.code, {}

def register(base, user, pw):
    st, j = http_json(base, 'POST', '/_matrix/client/v3/register', {'username': user, 'password': pw})
    st, j = http_json(base, 'POST', '/_matrix/client/v3/register',
                      {'username': user, 'password': pw, 'auth': {'type': 'm.login.dummy', 'session': j.get('session', '')}})
    if st != 200 or 'access_token' not in j: raise SystemExit('register failed: %s %s' % (st, scrub(j)))
    return j['access_token']

def setup(base, a, b, pwfile, n, out, k=5):
    pw = open(pwfile).read().strip()
    t0 = time.time()
    tok = register(base, a, pw); register(base, b, pw)
    ndm, ntopic, nunnamed = round(.15 * n), round(.10 * n), round(.25 * n)
    def mk(i):
        enc = [{'type': 'm.room.encryption', 'state_key': '', 'content': {'algorithm': 'm.megolm.v1.aes-sha2'}}] if i % 2 else []
        if i < ndm: body = {'is_direct': True, 'invite': ['@%s:localhost' % b], 'preset': 'trusted_private_chat'}
        elif i < ndm + ntopic: body = {'name': 'room %d' % i, 'topic': 'topic of room %d' % i}
        elif i < ndm + ntopic + nunnamed: body = {}
        else: body = {'name': 'room %d' % i}
        marked = i >= n - k
        if marked and (i - (n - k)) % 2 == 0:
            enc = enc + [{'type': 'im.barechat.space_room', 'state_key': '', 'content': {'marked': True}}]
        if enc: body['initial_state'] = enc
        st, j = http_json(base, 'POST', '/_matrix/client/v3/createRoom', body, tok)
        if st != 200: raise SystemExit('createRoom %d failed: %s %s' % (i, st, scrub(j)))
        if marked and (i - (n - k)) % 2 == 1:
            st2, j2 = http_json(base, 'PUT', '/_matrix/client/v3/rooms/%s/state/im.barechat.space_room/' % urllib.parse.quote(j['room_id']), {'marked': True}, tok)
            if st2 != 200: raise SystemExit('marker PUT %d failed: %s %s' % (i, st2, scrub(j2)))
    with ThreadPoolExecutor(8) as ex: list(ex.map(mk, range(n)))
    json.dump({'setup_ms': round((time.time() - t0) * 1000), 'dm': ndm, 'encrypted': n // 2, 'with_topic': ntopic, 'markers': k, 'unnamed': nunnamed}, open(out, 'w'))

class Proxy(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass
    def do_any(self):
        t0 = time.time() * 1000
        n = int(self.headers.get('Content-Length') or 0); body = self.rfile.read(n) if n else None
        if self.headers.get('Transfer-Encoding', '').lower() == 'chunked':
            body = b''
            while True:
                size = int(self.rfile.readline().split(b';')[0], 16)
                if size == 0: self.rfile.readline(); break
                body += self.rfile.read(size); self.rfile.readline()
        if self.server.delay_ms: time.sleep(self.server.delay_ms / 1000.0)  # simulated RTT; per handler thread, so others are not held
        hdr = {k: v for k, v in self.headers.items() if k.lower() not in ('host', 'connection', 'transfer-encoding', 'content-length', 'accept-encoding')}
        c = http.client.HTTPConnection(self.server.upstream, timeout=120)
        try:
            c.request(self.command, self.path, body=body, headers=hdr); r = c.getresponse(); data = r.read(); st = r.status
            rh = [(k, v) for k, v in r.getheaders() if k.lower() not in ('transfer-encoding', 'connection', 'content-length')]
        except Exception:
            st, data, rh = 502, b'', []
        if self.path.split('?')[0].endswith('/login') and st == 200:
            # The server answers a login with a well_known that names its own address; the SDK then
            # follows it and bypasses this proxy. Drop it so every later request stays measured.
            try:
                j = json.loads(data); j.pop('well_known', None); data = json.dumps(j).encode()
            except Exception: pass
        t1 = time.time() * 1000
        self.server.log.write('%.3f %.3f %s %d %s\n' % (t0, t1, self.command, st, re.sub(r'(access_token=)[^&]*', r'\1<T>', self.path))); self.server.log.flush()
        self.send_response(st)
        for k, v in rh: self.send_header(k, v)
        self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)
    do_GET = do_POST = do_PUT = do_DELETE = do_OPTIONS = do_any

class PS(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True

def measure(proxy_port, upstream, user, pwfile, n, store, logpath, out, so):
    pw = open(pwfile).read().strip()
    srv = PS(('127.0.0.1', proxy_port), Proxy); srv.upstream = upstream; srv.delay_ms = int(os.environ.get('PROXY_DELAY_MS') or 0); srv.log = open(logpath, 'w')
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    L = ctypes.CDLL(so)
    for f in ('barechat_init', 'barechat_auth_poll', 'barechat_startup_progress', 'barechat_get_rooms', 'barechat_sync_poll', 'barechat_sync_state'):
        getattr(L, f).restype = ctypes.c_void_p
    L.barechat_init.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
    L.barechat_login.argtypes = [ctypes.c_void_p] + [ctypes.c_char_p] * 3
    L.barechat_sync_start.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    for f in ('barechat_auth_poll', 'barechat_startup_progress', 'barechat_get_rooms', 'barechat_sync_poll', 'barechat_sync_state'):
        getattr(L, f).argtypes = [ctypes.c_void_p]
    L.barechat_free_string.argtypes = [ctypes.c_void_p]
    def s(p):
        if not p: return ''
        v = ctypes.string_at(p).decode('utf-8', 'replace'); L.barechat_free_string(p); return v
    def J(p):
        try: return json.loads(s(p))
        except Exception: return {}
    now = lambda: time.time() * 1000
    h = L.barechat_init(store.encode(), None)
    if not h: raise SystemExit('barechat_init returned NULL')
    res = {'n': n}
    t_login0 = now()
    if L.barechat_login(h, ('http://127.0.0.1:%d' % proxy_port).encode(), user.encode(), pw.encode()) != 0: raise SystemExit('barechat_login rc != 0')
    while True:
        a = J(L.barechat_auth_poll(h))
        if a:
            if not a.get('ok'): raise SystemExit('login failed: ' + scrub(a))
            break
        if now() - t_login0 > 60000: raise SystemExit('login timeout')
        time.sleep(0.05)
    res['login_ms'] = round(now() - t_login0)
    if L.barechat_sync_start(h, None) != 0: raise SystemExit('barechat_sync_start failed')
    deadline = now() + 180000
    while J(L.barechat_startup_progress(h)).get('stage') in ('login', 'first_sync'):
        L.barechat_sync_poll(h) and None
        if now() > deadline: raise SystemExit('first sync never finished: ' + scrub(J(L.barechat_sync_state(h))))
        time.sleep(0.02)
    res['t_first_sync_flag'] = now()
    calls = 0; t_list = None
    while now() < deadline:
        t = now(); rooms = J(L.barechat_get_rooms(h)); calls += 1
        if isinstance(rooms, list) and len(rooms) == n and all(r.get('name') for r in rooms):
            t_list = now(); res['get_rooms_first_complete_ms'] = round(t_list - t); break
        res['get_rooms_last_count'] = len(rooms) if isinstance(rooms, list) else -1
        time.sleep(0.05)
    if t_list is None: raise SystemExit('room list never complete: %s' % res.get('get_rooms_last_count'))
    res['get_rooms_calls'] = calls
    t_grace = now(); t_probes = None
    while now() < deadline:
        p = J(L.barechat_startup_progress(h))
        if p.get('stage') == 'ready' and (p.get('rooms_total', 0) > 0 or now() - t_grace > 3000):
            t_probes = now(); res['rooms_total'] = p.get('rooms_total'); res['rooms_done'] = p.get('rooms_done'); break
        time.sleep(0.02)
    if t_probes is None: raise SystemExit('probes never finished: ' + scrub(p))
    final = J(L.barechat_get_rooms(h))
    final = final if isinstance(final, list) else []
    res['marker_expected'] = int(os.environ.get('MRS_MARKERS') or 5); res['enc_expected'] = n // 2
    res['marker_seen'] = sum(1 for r in final if r.get('is_space') is True)
    res['enc_seen'] = sum(1 for r in final if r.get('is_encrypted') is True)
    L.barechat_destroy.argtypes = [ctypes.c_void_p]; L.barechat_destroy(h)
    srv.shutdown(); srv.log.close()
    an = analyze(logpath)
    if an['first_sync_end_ms'] is None: raise SystemExit('no 200 /sync seen at the proxy')
    fs = an['first_sync_end_ms']
    res.update(sync_to_list_ms=max(0, round(t_list - fs)), probes_done_ms=max(0, round(t_probes - fs)),
               first_sync_to_flag_ms=round(res['t_first_sync_flag'] - fs), per_room_requests=an['per_room_requests'],
               max_parallel=an['max_parallel'], total_requests=an['total_requests'], request_kinds=json.dumps(an['kinds']))
    for k in ('t_first_sync_flag',): res.pop(k)
    with open(out, 'w') as f:
        for k, v in res.items(): f.write('%s=%s\n' % (k, v))

def proxytest(delay_ms, nreq=4):
    """Stub upstream answering at once + the proxy with a delay; nreq concurrent client requests."""
    class Up(http.server.BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'
        def log_message(self, *a): pass
        def do_GET(self):
            b = b'{}'; self.send_response(200); self.send_header('Content-Length', '2'); self.end_headers(); self.wfile.write(b)
    up = PS(('127.0.0.1', 0), Up); threading.Thread(target=up.serve_forever, daemon=True).start()
    import tempfile
    lf = tempfile.NamedTemporaryFile('w', delete=False); srv = PS(('127.0.0.1', 0), Proxy)
    srv.upstream = '127.0.0.1:%d' % up.server_address[1]; srv.delay_ms = delay_ms; srv.log = lf
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    base = 'http://127.0.0.1:%d' % srv.server_address[1]
    t = time.time()
    with ThreadPoolExecutor(nreq) as ex:
        list(ex.map(lambda i: http_json(base, 'GET', '/_matrix/client/v3/rooms/!r%d:s/state/m.room.encryption/' % i), range(nreq)))
    total = round((time.time() - t) * 1000); lf.flush()
    r = analyze(lf.name); os.unlink(lf.name)
    print('total_ms=%d max_parallel=%d per_room_requests=%d' % (total, r['max_parallel'], r['per_room_requests']))

if __name__ == '__main__':
    c = sys.argv[1]; a = sys.argv[2:]
    if c == 'analyze':
        r = analyze(a[0]); print('per_room_requests=%d max_parallel=%d total_requests=%d kinds=%s' % (r['per_room_requests'], r['max_parallel'], r['total_requests'], json.dumps(r['kinds'])))
    elif c == 'proxytest': proxytest(int(a[0]))
    elif c == 'setup': setup(a[0], a[1], a[2], a[3], int(a[4]), a[5], int(a[6]))
    elif c == 'measure': measure(int(a[0]), a[1], a[2], a[3], int(a[4]), a[5], a[6], a[7], a[8])
PY
}

if [ "${1:-}" = "--proxy-test" ]; then
  t="$(mktemp)"; write_py "$t"; python3 -I "$t" proxytest "${2:-100}"; rc=$?; rm -f "$t"; exit $rc
fi
if [ "${1:-}" = "--analyze" ]; then
  t="$(mktemp)"; write_py "$t"; python3 -I "$t" analyze "${2:?log file}"; rc=$?; rm -f "$t"; exit $rc
fi

# ---- run dir, ports, server ---------------------------------------------------
N="${N:-200}"; MRS_K="${MRS_MARKERS:-5}"; export MRS_MARKERS="$MRS_K"; BASE="${MRS_BASE:-/var/tmp/barechat-test}"
run="$(date +%Y%m%d-%H%M%S)-$$"; RUN="$BASE/hs-282-$run"; TSV="${MRS_TSV:-$BASE/many-rooms-282-$run.tsv}"
HS_START="${MRS_HS_START:-$root/tool/linux/tesths/start.sh}"; HS_STOP="${MRS_HS_STOP:-$root/tool/linux/tesths/stop.sh}"
export TESTHS_BIN="${TESTHS_BIN:-/var/lib/barechat-autobuild/bin/matrix-hs}" TESTHS_NAME=localhost
export TESTHS_DATA="$RUN/hs"
started=0
cleanup() {
  [ "$started" = 1 ] && "$HS_STOP" >/dev/null 2>&1
  if [ "${KEEP:-0}" = 1 ]; then echo "kept: $RUN" >&2; else rm -rf "$RUN"; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM
mkdir -p "$RUN" && chmod 700 "$RUN" || exit 2
free_port() { local p; for p in $(seq "${1:-18500}" 18599); do
  case " ${used:-} " in *" $p "*) continue;; esac
  ss -ltn "sport = :$p" 2>/dev/null | grep -q LISTEN || { used="${used:-} $p"; echo "$p"; return 0; }; done; return 1; }
HSP="$(free_port)"; PXP="$(free_port $((HSP + 1)))" || { echo "no free port in 18500-18599" >&2; exit 2; }
export TESTHS_ADDR="127.0.0.1:$HSP"
PW="$RUN/pw"; ( umask 077; openssl rand -hex 16 >"$PW" ) || exit 2; chmod 600 "$PW"
write_py "$RUN/mrs.py"
UA="a$$"; UB="b$$"
export RUN N HSP PXP PW UA UB HS_DIRECT="http://127.0.0.1:$HSP" HS_PROXY="http://127.0.0.1:$PXP"
step_ms() { echo $(( ($(date +%s%N) - $1) / 1000000 )); }

t=$(date +%s%N)
MATRIX_HS_REGISTRATION=open "${niceN[@]}" "$HS_START" >"$RUN/start.out" 2>&1 || { echo "FAIL: server start: $(mask <"$RUN/start.out")" >&2; exit 2; }
started=1; ms_start=$(step_ms "$t")

t=$(date +%s%N)
if [ -n "${MRS_SETUP_CMD:-}" ]; then "${niceN[@]}" bash -c "$MRS_SETUP_CMD" >"$RUN/setup.out" 2>&1
else "${niceN[@]}" python3 -I "$RUN/mrs.py" setup "$HS_DIRECT" "$UA" "$UB" "$PW" "$N" "$RUN/setup.json" "$MRS_K" >"$RUN/setup.out" 2>&1; fi
rc=$?; ms_setup=$(step_ms "$t")
[ $rc -eq 0 ] || { echo "FAIL: setup (accounts and $N rooms): $(mask <"$RUN/setup.out" | tail -3)" >&2; exit 2; }

so="${BC_CORE_SO:-}"
if [ -z "$so" ]; then for c in release debug; do f="$root/native/barechat_core/target/$c/libbarechat_core.so"; [ -f "$f" ] && { so="$f"; break; }; done; fi
export BC_CORE_SO="$so"
mkdir -p "$RUN/store"
t=$(date +%s%N)
if [ -n "${MRS_MEASURE_CMD:-}" ]; then "${niceN[@]}" bash -c "$MRS_MEASURE_CMD" >"$RUN/measure.out" 2>&1
else "${niceN[@]}" python3 -I "$RUN/mrs.py" measure "$PXP" "127.0.0.1:$HSP" "$UA" "$PW" "$N" "$RUN/store" "$RUN/proxy.log" "$RUN/measure.kv" "$so" >"$RUN/measure.out" 2>&1; fi
rc=$?; ms_measure=$(step_ms "$t")
[ $rc -eq 0 ] && [ -s "$RUN/measure.kv" ] || { echo "FAIL: measure (core $so): $(mask <"$RUN/measure.out" | tail -3)" >&2; exit 2; }

kv() { sed -n "s/^$1=//p" "$RUN/measure.kv" | head -1; }
s2l="$(kv sync_to_list_ms)"; pd="$(kv probes_done_ms)"; prr="$(kv per_room_requests)"; mp="$(kv max_parallel)"
for v in "$s2l" "$pd" "$prr" "$mp"; do case "$v" in ''|*[!0-9]*) echo "FAIL: measure produced a non-numeric value" >&2; exit 2;; esac; done
me="$(kv marker_expected)"; ms="$(kv marker_seen)"; ee="$(kv enc_expected)"; es="$(kv enc_seen)"
for v in "$me" "$ms" "$ee" "$es"; do case "$v" in ''|*[!0-9]*) echo "FAIL: measure produced no truth values" >&2; exit 2;; esac; done
truth=FAIL; [ "$me" = "$ms" ] && [ "$ee" = "$es" ] && truth=OK
verdict=FAIL; [ "$s2l" -lt 5000 ] && { [ "$prr" -eq 0 ] || [ "$mp" -gt 1 ]; } && [ "$truth" = OK ] && verdict=PASS
{ printf 'key\tvalue\n'
  printf 'N\t%s\nsync_to_list_ms\t%s\nprobes_done_ms\t%s\nper_room_requests\t%s\nmax_parallel\t%s\nverdict\t%s\n' "$N" "$s2l" "$pd" "$prr" "$mp" "$verdict"
  sed -n 's/^\([a-z_]*\)=\(.*\)$/\1\t\2/p' "$RUN/measure.kv" | grep -vE '^(sync_to_list_ms|probes_done_ms|per_room_requests|max_parallel)\b'
  [ -f "$RUN/setup.json" ] && python3 -I -c 'import json,sys;[print("setup_%s\t%s"%kv) for kv in json.load(open(sys.argv[1])).items()]' "$RUN/setup.json"
  printf 'step_server_start_ms\t%s\nstep_setup_ms\t%s\nstep_measure_ms\t%s\ncore_so\t%s\n' "$ms_start" "$ms_setup" "$ms_measure" "$so"
} >"$TSV"
echo "MANY_ROOMS: N=$N sync_to_list_ms=$s2l probes_done_ms=$pd per_room_requests=$prr max_parallel=$mp verdict=$verdict"
echo "MANY_ROOMS_TRUTH: marker_expected=$me marker_seen=$ms enc_expected=$ee enc_seen=$es"
echo "tsv: $TSV" >&2
[ "$verdict" = PASS ]
