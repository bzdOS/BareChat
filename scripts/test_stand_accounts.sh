#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# Test for stand_accounts.sh against a fake homeserver on loopback.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'kill $spid 2>/dev/null; rm -rf "$tmp"' EXIT
cat > "$tmp/fake.py" <<'PY'
import http.server, json, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        b = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        ok = b.get('auth',{}).get('session') == 'S1' and self.path == '/_matrix/client/v3/register' and b['auth']['type'] == 'm.login.dummy' and len(b['password']) >= 16
        if not b.get('auth'):
            self.send_response(401); self.end_headers(); self.wfile.write(b'{"flows":[],"session":"S1"}'); return
        self.send_response(200 if ok else 400); self.end_headers()
        self.wfile.write(b'{"user_id":"x"}' if ok else b'{"errcode":"M_BAD"}')
    def log_message(self, *a): pass
s = http.server.HTTPServer(('127.0.0.1', 0), H)
print(s.server_port, flush=True); s.serve_forever()
PY
python3 "$tmp/fake.py" > "$tmp/port" & spid=$!
for _ in $(seq 20); do [ -s "$tmp/port" ] && break; sleep 0.2; done
export STAND_HOMESERVER="http://127.0.0.1:$(cat "$tmp/port")" STAND_ACCOUNTS_FILE="$tmp/acc.env"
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
[ $fail = 0 ] && echo "test_stand_accounts: OK"; exit $fail
