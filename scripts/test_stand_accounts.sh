#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_STAND_ACCOUNTS
# purpose: Check stand_accounts.sh against local fake servers.
# intent: Both registration flows are exercised; the two-step one must fail on a script that only sends an empty first request.
# context: Fake servers listen on loopback only and are killed by pid.
# END_TEST_STAND_ACCOUNTS
# Test for stand_accounts.sh against a fake homeserver on loopback.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'kill $spid 2>/dev/null; rm -rf "$tmp"' EXIT
cat > "$tmp/fake.py" <<'PY'
import http.server, json, sys
mode = sys.argv[1]  # single: dummy auth in one request; uia: 401 + session first
class H(http.server.BaseHTTPRequestHandler):
    def reply(self, code, body):
        self.send_response(code); self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        b = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        good = self.path == '/_matrix/client/v3/register' and len(b.get('password', '')) >= 16 and b.get('username')
        a = b.get('auth')
        if mode == 'single':
            ok = good and a and a.get('type') == 'm.login.dummy'
            if not a: return self.reply(401, b'{"flows":[],"session":"S1"}')
        else:
            if not a and not b.get('username'):
                return self.reply(400, b'{"errcode":"M_MISSING_PARAM"}')
            if not a:
                return self.reply(401, b'{"flows":[{"stages":["m.login.dummy"]}],"params":{},"session":"uia_0"}')
            ok = good and a.get('type') == 'm.login.dummy' and a.get('session') == 'uia_0'
        self.reply(200 if ok else 400, b'{"user_id":"x"}' if ok else b'{"errcode":"M_BAD"}')
    def log_message(self, *a): pass
s = http.server.HTTPServer(('127.0.0.1', 0), H)
print(s.server_port, flush=True); s.serve_forever()
PY
start() { python3 "$tmp/fake.py" "$1" > "$tmp/port" & spid=$!
  for _ in $(seq 20); do [ -s "$tmp/port" ] && break; sleep 0.2; done
  export STAND_HOMESERVER="http://127.0.0.1:$(cat "$tmp/port")"; }
export STAND_ACCOUNTS_FILE="$tmp/acc.env"; spid=
start single
fail=0; chk() { if ! "$@"; then echo "FAIL: $*"; fail=1; fi; }
out="$("$here/stand_accounts.sh" register t1 2>&1)"
chk [ "$out" = "registered bc_lin_t1" ]
chk [ "$(stat -c %a "$tmp/acc.env")" = 600 ]
pw="$("$here/stand_accounts.sh" get t1 --password)"
chk [ "${#pw}" -ge 16 ]
case "$out" in *"$pw"*) echo "FAIL: password printed"; fail=1;; esac
chk [ "$("$here/stand_accounts.sh" get t1)" = bc_lin_t1 ]
"$here/stand_accounts.sh" register t1 >/dev/null 2>&1 && { echo "FAIL: duplicate accepted"; fail=1; }
STAND_HOMESERVER="http://127.0.0.1:1" "$here/stand_accounts.sh" register t2 >/dev/null 2>&1 && { echo "FAIL: dead server accepted"; fail=1; }
grep -q '^bc_lin_t2=' "$tmp/acc.env" && { echo "FAIL: t2 recorded"; fail=1; }
kill $spid 2>/dev/null; : > "$tmp/port"
start uia
out="$("$here/stand_accounts.sh" register u1 2>&1)"
chk [ "$out" = "registered bc_lin_u1" ]
chk grep -q '^bc_lin_u1=' "$tmp/acc.env"
# --- passwd: fake server with a password table, in-memory
kill $spid 2>/dev/null
cat > "$tmp/fake_pw.py" <<'PY'
import http.server, json, sys
pw = {'bc_win_wa1': 'oldpassword1AAAAAAAA', 'bc_win_a': 'oldpassword2BBBBBBBB'}
reject = sys.argv[1] == 'reject'
class H(http.server.BaseHTTPRequestHandler):
    def reply(self, code, body):
        self.send_response(code); self.end_headers(); self.wfile.write(json.dumps(body).encode())
    def do_POST(self):
        b = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if self.path.endswith('/login'):
            u = b['identifier']['user']
            if pw.get(u) == b['password']: return self.reply(200, {'access_token': 'tok_' + u})
            return self.reply(403, {'errcode': 'M_FORBIDDEN'})
        if self.path.endswith('/account/password'):
            u = self.headers.get('Authorization', '')[len('Bearer tok_'):]
            a = b.get('auth', {})
            if reject: return self.reply(400, {'errcode': 'M_WEAK_PASSWORD'})
            if u in pw and pw[u] == a.get('password') and len(b['new_password']) >= 16:
                pw[u] = b['new_password']; return self.reply(200, {})
            return self.reply(401, {'errcode': 'M_FORBIDDEN'})
        self.reply(404, {})
    def log_message(self, *a): pass
s = http.server.HTTPServer(('127.0.0.1', 0), H)
print(s.server_port, flush=True); s.serve_forever()
PY
startpw() { : > "$tmp/port"; python3 "$tmp/fake_pw.py" "$1" > "$tmp/port" & spid=$!
  for _ in $(seq 20); do [ -s "$tmp/port" ] && break; sleep 0.2; done
  export STAND_HOMESERVER="http://127.0.0.1:$(cat "$tmp/port")"; }
mkfile() { printf '%s\n' 'bc_win_wa1=oldpassword1AAAAAAAA' 'BC_WIN_A_USER=bc_win_a' 'BC_WIN_A_PASS=oldpassword2BBBBBBBB' 'OTHER=keep' > "$tmp/acc2.env"; chmod 600 "$tmp/acc2.env"; }
export STAND_ACCOUNTS_FILE="$tmp/acc2.env"
S="$here/stand_accounts.sh"
mkfile; startpw ok
out="$("$S" passwd bc_win_wa1 bc_win_a 2>&1)"
chk [ "$out" = "$(printf 'WOULD_CHANGE bc_win_wa1\nWOULD_CHANGE bc_win_a')" ]
chk grep -q '^bc_win_wa1=oldpassword1AAAAAAAA$' "$tmp/acc2.env"
out="$("$S" passwd --check bc_win_wa1 bc_win_a 2>&1)"
chk [ "$out" = "$(printf 'LOGIN_OK bc_win_wa1\nLOGIN_OK bc_win_a')" ]
out="$("$S" passwd alice 2>&1)" && { echo "FAIL: non-bc accepted"; fail=1; }
out="$("$S" passwd --prefix bc_win_ 2>&1)"
chk [ "$out" = "$(printf 'WOULD_CHANGE bc_win_a\nWOULD_CHANGE bc_win_wa1')" ]
out="$("$S" passwd --apply --prefix bc_win_ 2>&1)"; rc=$?
chk [ $rc = 0 ]
chk [ "$out" = "$(printf 'CHANGED bc_win_a\nCHANGED bc_win_wa1')" ]
case "$out" in *oldpassword*) echo "FAIL: old password printed"; fail=1;; esac
new1="$(grep '^bc_win_wa1=' "$tmp/acc2.env" | cut -d= -f2-)"; new2="$(grep '^BC_WIN_A_PASS=' "$tmp/acc2.env" | cut -d= -f2-)"
chk [ "${#new1}" -ge 16 ]; chk [ "${#new2}" -ge 16 ]
chk [ "$new1" != oldpassword1AAAAAAAA ]
case "$out" in *"$new1"*|*"$new2"*) echo "FAIL: new password printed"; fail=1;; esac
chk grep -q '^OTHER=keep$' "$tmp/acc2.env"; chk grep -q '^BC_WIN_A_USER=bc_win_a$' "$tmp/acc2.env"
chk [ "$(stat -c %a "$tmp/acc2.env")" = 600 ]
out="$("$S" passwd --check bc_win_wa1 bc_win_a 2>&1)"
chk [ "$out" = "$(printf 'LOGIN_OK bc_win_wa1\nLOGIN_OK bc_win_a')" ]
sed -i 's/^bc_win_wa1=.*/bc_win_wa1=wrongwrongwrong1234/' "$tmp/acc2.env"
out="$("$S" passwd --check bc_win_wa1 2>&1)" && { echo "FAIL: wrong password passed the check"; fail=1; }
chk [ "$out" = "LOGIN_FAIL bc_win_wa1" ]
kill $spid 2>/dev/null
mkfile; startpw reject
out="$("$S" passwd --apply bc_win_wa1 2>&1)" && { echo "FAIL: rejected change reported ok"; fail=1; }
case "$out" in FAIL\ bc_win_wa1*) ;; *) echo "FAIL: no FAIL line: $out"; fail=1;; esac
case "$out" in *oldpassword*) echo "FAIL: password in failure output"; fail=1;; esac
chk grep -q '^bc_win_wa1=oldpassword1AAAAAAAA$' "$tmp/acc2.env"
[ $fail = 0 ] && echo "test_stand_accounts: OK"; exit $fail
