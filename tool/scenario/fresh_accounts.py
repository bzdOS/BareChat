#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Register throwaway accounts on a test matrix server that closes registration behind a one-time
#   registration token, and write them to a credentials file the scenario tools read.
# intent: A run of the Linux scenario gets a server of its own (node_run.sh) and accounts registered just for it,
#   so nothing one run leaves on the server (devices, keys, rooms) reaches the next one.
# context: The server reads the token from MATRIX_HS_REGISTRATION_TOKEN_FILE at request time and truncates the file
#   after a successful registration, so a fresh token is written before every account. The credentials file has the
#   format of scripts/stand_accounts.sh (one `user=password` line per account, mode 600). Passwords never reach argv,
#   stdout or stderr. stdout: the account suffixes, space separated (user = <prefix><suffix>).
# PUBLIC_API: register(hs, token_file, user, password), main(argv)
# END_AI_HEADER
import argparse
import json
import os
import secrets
import sys
import urllib.error
import urllib.request

_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


# START_POST
# purpose: POST a JSON body. input: url, body dict. output: (HTTP status, decoded JSON body or {}).
# END_POST
def _post(url, body):
    req = urllib.request.Request(url, data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"}, method="POST")
    try:
        with _OPENER.open(req, timeout=30) as r:
            raw = r.read()
            code = r.status
    except urllib.error.HTTPError as e:
        raw = e.read()
        code = e.code
    try:
        return code, json.loads(raw or b"{}")
    except ValueError:
        return code, {}


# START_REGISTER
# purpose: Create one account through the registration-token stage of User-Interactive Auth.
# input: hs (base URL), token_file (the file the server reads the token from), user (local part), password.
# output: None; raises SystemExit naming the user and the HTTP status on failure.
# sideEffects: writes a new token to token_file (mode 600); one account on the server.
# END_REGISTER
def register(hs, token_file, user, password):
    token = secrets.token_hex(16)
    fd = os.open(token_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, token.encode())
    finally:
        os.close(fd)
    url = hs.rstrip("/") + "/_matrix/client/v3/register"
    body = {"username": user, "password": password, "inhibit_login": True}
    code, reply = _post(url, body)
    if code == 200:
        return
    session = reply.get("session")
    if code != 401 or not session:
        raise SystemExit(f"fresh_accounts: register {user}: HTTP {code} {reply.get('errcode', '')}".rstrip())
    body["auth"] = {"type": "m.login.registration_token", "token": token, "session": session}
    code, reply = _post(url, body)
    if code != 200:
        raise SystemExit(f"fresh_accounts: register {user}: HTTP {code} {reply.get('errcode', '')}".rstrip())


# START_MAIN
# purpose: Register --count accounts named <prefix><random suffix> and write the credentials file.
# input: argv. output: rc 0 and the suffixes on stdout. sideEffects: accounts on the server, the credentials file.
# END_MAIN
def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--hs", required=True)
    ap.add_argument("--token-file", required=True)
    ap.add_argument("--accounts", required=True)
    ap.add_argument("--prefix", default="bc_lin_")
    ap.add_argument("--count", type=int, default=2)
    a = ap.parse_args(argv)
    suffixes, lines = [], []
    for _ in range(a.count):
        sfx = secrets.token_hex(4)
        user = a.prefix + sfx
        password = secrets.token_urlsafe(18)
        register(a.hs, a.token_file, user, password)
        suffixes.append(sfx)
        lines.append(f"{user}={password}\n")
    fd = os.open(a.accounts, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.writelines(lines)
    print(" ".join(suffixes))
    return 0


if __name__ == "__main__":
    sys.exit(main())
