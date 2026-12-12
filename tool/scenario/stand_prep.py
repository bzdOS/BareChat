#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MODULE_STAND_PREP
# MODULE: stand_prep.py
# purpose: Shared preparation of the stand accounts for every scenario (Android, Windows, Linux): delete the
#   devices and rooms earlier runs left on each account through `bc_console prune-devices` and `prune-rooms`. Every
#   account is pruned down to the ONE device its own prune login created: the console never deletes the running
#   session, so the device age passed is 0 by default and all other devices go, whatever their age. This is
#   per-account by construction: account A only ever lists and deletes A's devices, never B's. Rooms inactive for
#   STAND_ROOM_STALE_HOURS (default 2) are pruned too: a run lasts 30-40 minutes, so the rooms of the current and
#   the previous parallel run stay; the console's own device is signed out again. Dead devices have no one-time
#   keys left and put an encrypted send into the key-claim back-off.
# input: CLI `stand_prep.py prune <user>...` (full user names). Env: STAND_ACCOUNTS_FILE (lines user=password, the
#   password is read here and goes to the console on stdin only, never argv or output), STAND_HOMESERVER, the console
#   binary from BC_CONSOLE_BIN, STAND_CONSOLE_BIN, PB_CONSOLE_BIN or WL_CONSOLE_BIN, optional
#   STAND_DEVICE_STALE_HOURS (only an OVERRIDE: unset means 0, every device but the current login; a positive value
#   keeps devices seen that recently), optional STAND_ROOM_STALE_HOURS (invalid, empty or non-positive values fall
#   back to the defaults).
# also: `stand_prep.py ensure-backup <user>...`: bc_console ensure-backup per account (so the app's first login finds a backup and
#   shows no blocking recovery-key dialog); line `ensure-backup <label>: ok|failed rc=.. <reason>`; exit 1 if any failed.
# also: the CLI `prune` ends with the same ensure-backup for the same accounts (12.12): a fresh account without a key backup
#   makes the app's first login show the blocking recovery-key dialog, which covers the chat list and reddens the login
#   step of the Linux lane. One shared place instead of a dismiss in every platform scenario; STAND_ENSURE_BACKUP=0 turns
#   it off. A failed ensure-backup is a note in the output, never a verdict (the prune exit code stays 0).
# output: per account `peer prune <label>: deleted N of M listed|<reason>` (devices), then
#   `peer prune-rooms <label>: left N of M joined, K invites, F failed|<reason>` (rooms the account or its peers created,
#   bc_console prune-rooms --peer <the run's other accounts>). Exit code is always 0: a failed
#   prune is a note, never a verdict.
# sideEffects: runs bc_console against the homeserver with a throw-away store dir.
# END_MODULE_STAND_PREP
import base64
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile

CONSOLE_VARS = ("BC_CONSOLE_BIN", "STAND_CONSOLE_BIN", "PB_CONSOLE_BIN", "WL_CONSOLE_BIN")


def console_binary(environ):
    for name in CONSOLE_VARS:
        p = environ.get(name, "")
        if p:
            return p if os.path.isfile(p) and os.access(p, os.X_OK) else ""
    return ""


def password_of(user, path):
    """Last `user=password` line of the accounts file, or ''."""
    pw = ""
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                if line.startswith(user + "="):
                    pw = line[len(user) + 1:].rstrip("\n")
    except OSError:
        return ""
    return pw


# ---- server-side account state (SKIP register_accounts class fix) ---------------------------------------
# The android scenario step used to record SKIP unconditionally from the LOCAL accounts file, even when the
# stand server had lost the accounts (a stand/DB restart can wipe server accounts while the local file
# stays). Probe the server instead: an account is SKIP-able only when the homeserver actually knows it; a
# missing one is registered from the same file. Passwords live in the POST body only, never in lines/logs.
LOGIN_PATH = "/_matrix/client/r0/login"
REGISTER_PATH = "/_matrix/client/r0/register"
DUMMY_AUTH = {"type": "m.login.dummy"}
# The stand's login probe (measured on the stand): an existing account with a wrong password answers
# M_FORBIDDEN "invalid password"; an unknown user answers M_FORBIDDEN "unknown user".
UNKNOWN_USER_MARKERS = ("unknown user", "user not found")
USER_IN_USE_MARKERS = ("user id taken", "already taken", "in use", "exists")


def read_accounts(path):
    """All (user, password) lines of the accounts file, last line per user wins (like password_of).

    Returns (accounts, error). A missing/empty/unreadable file yields ([], safe_reason) instead of
    raising, so the caller never mistakes a local file problem for 'all accounts present' and records a
    false SKIP. Passwords are returned to the prep flow only; reasons and logs never carry them.
    """
    if not path:
        return [], "accounts file not configured"
    accounts, order, seen = {}, [], set()
    try:
        with open(path, encoding="utf-8") as fh:
            for raw in fh:
                line = raw.rstrip("\r\n")
                stripped = line.strip()
                if not stripped or stripped.startswith("#") or "=" not in line:
                    continue
                user, pw = line.split("=", 1)
                user = user.strip()
                if not user:
                    continue
                if user not in seen:
                    seen.add(user)
                    order.append(user)
                accounts[user] = pw  # last line wins, matching password_of
    except OSError:
        return [], "accounts file unreadable"
    out = [(u, accounts[u]) for u in order if accounts.get(u)]
    if not out:
        return [], "no user=password lines in accounts file"
    return out, ""


def http_post_json(base, path, payload, timeout=20):
    """Production JSON POST to the stand -> (status, body dict). Never raises: a transport/HTTP error
    becomes (0, {}) or (http_status, error_body). The password stays inside `payload`, never in a log."""
    import urllib.error
    import urllib.request
    req = urllib.request.Request(
        base.rstrip("/") + path,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8", "replace")
            return resp.status, (json.loads(body) if body.strip() else {})
    except urllib.error.HTTPError as ex:
        try:
            body = ex.read().decode("utf-8", "replace")
            return ex.code, (json.loads(body) if body.strip() else {})
        except (ValueError, OSError):
            return ex.code, {}
    except Exception:  # noqa: BLE001 - a probe must never break the prep run
        return 0, {}


def _err_text(body):
    return str(body.get("error", "") or "").lower(), str(body.get("errcode", "") or "").upper()


def classify_login(status, body):
    """-> 'present' | 'absent' | 'error'.

    200 = login ok (present). On this stand a 403 M_FORBIDDEN distinguishes an existing user with a wrong
    password ('invalid password') from an unknown one ('unknown user'); any other status (network down,
    5xx, rate limit, unexpected 4xx) is 'error' so the caller does not register blindly on an outage.
    """
    if status == 200:
        return "present"
    if status == 403:
        msg, ec = _err_text(body)
        if ec == "M_USER_NOT_FOUND" or any(m in msg for m in UNKNOWN_USER_MARKERS):
            return "absent"
        # 403 that is not 'unknown user' means the account exists (bad/missing password, flows, ...).
        return "present"
    return "error"


def login_probe(base, user, password, transport=http_post_json):
    """One password login probe; returns classify_login(...). The password goes to the server only."""
    status, body = transport(base, LOGIN_PATH,
                            {"type": "m.login.password", "user": user, "password": password})
    return classify_login(status, body)


def register_account(base, user, password, transport=http_post_json):
    """Register a missing account through the one-shot m.login.dummy UIA flow the stand allows.

    -> 'registered' | 'present' (already exists / in use) | 'error'. Never puts the password in a reason.
    """
    status, body = transport(base, REGISTER_PATH,
                             {"username": user, "password": password, "auth": dict(DUMMY_AUTH)})
    if status in (200, 201) and (body.get("user_id") or body.get("access_token")):
        return "registered"
    msg, ec = _err_text(body)
    if ec == "M_USER_IN_USE" or any(m in msg for m in USER_IN_USE_MARKERS):
        return "present"
    return "error"


def ensure_accounts(base, accounts, transport=http_post_json):
    """Probe every (user, password); register the ones the server reports absent.

    result: statuses {user: present|registered|error}, registered/present/errors lists, all_present (no
    error and every account server-available afterwards) and skip_registration (everyone was already
    present, so the old unconditional SKIP is the valid outcome). Probe/register errors never trigger a
    register and never look like a clean SKIP: the caller records a prep failure, not 'nothing to do'.
    """
    statuses, registered, present, errors = {}, [], [], []
    for user, password in accounts:
        state = login_probe(base, user, password, transport)
        if state == "absent":
            reg = register_account(base, user, password, transport)
            if reg == "registered":
                statuses[user] = "registered"
                registered.append(user)
            elif reg == "present":
                statuses[user] = "present"
                present.append(user)
            else:
                statuses[user] = "error"
                errors.append("%s: registration failed" % user)
        elif state == "present":
            statuses[user] = "present"
            present.append(user)
        else:
            statuses[user] = "error"
            errors.append("%s: server probe failed" % user)
    all_present = not errors and all(s in ("present", "registered") for s in statuses.values())
    return {
        "statuses": statuses,
        "registered": registered,
        "present": present,
        "errors": errors,
        "all_present": all_present,
        "skip_registration": all_present and not registered,
    }


def ensure_accounts_file(base, path, transport=http_post_json):
    """Load STAND_ACCOUNTS_FILE then ensure server state (shared entry for the deferred scenario glue).

    A missing/invalid accounts file is a prep error with no probe/register calls: the old unconditional
    SKIP must not fire on an empty stand. ok is True only when every account is present or just registered.
    """
    accounts, load_error = read_accounts(path)
    if load_error:
        return {"ok": False, "load_error": load_error, "statuses": {}, "registered": [], "present": [],
                "errors": [load_error], "all_present": False, "skip_registration": False}
    result = ensure_accounts(base, accounts, transport)
    result["ok"] = result["all_present"]
    result["load_error"] = ""
    return result


def console_call(verb, user, extra, label, binpath, hs, accounts_file, run=subprocess.run):
    """One bc_console call as `user` with the password on stdin -> (note, answer dict or None); never raises."""
    pw = ""
    d = tempfile.mkdtemp(prefix="stand-prep-")
    try:
        pw = password_of(user, accounts_file)
        if not pw:
            return "peer %s %s: no password in the accounts file" % (verb, label), None
        key = base64.b64encode(hashlib.sha256(("stand-prep-" + user).encode()).digest()).decode()
        env = {k: v for k, v in os.environ.items() if k not in
               ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")}
        env.update(BARECHAT_DB_PATH=d, BARECHAT_STORE_KEY=key, BARECHAT_HS=hs)
        r = run([binpath, verb, user, "-"] + extra + ["--logout-self"],
                input=pw + "\n", capture_output=True, text=True, env=env, timeout=300)
        last = (r.stdout or "").strip().splitlines()
        try:
            ans = json.loads(last[-1]) if last else {}
        except ValueError:
            ans = {}
        if r.returncode == 0 and ans.get("ok"):
            return "", ans
        why = ans.get("error") or ((r.stderr or "").strip().splitlines() or ["no answer"])[-1]
        return ("peer %s %s: failed rc=%s %s" % (verb, label, r.returncode, str(why)[:200])).replace(pw, "<pw>"), None
    except Exception as ex:  # noqa: BLE001 - hygiene must never change a run
        return "peer %s %s: %s" % (verb, label, type(ex).__name__), None
    finally:
        shutil.rmtree(d, ignore_errors=True)


def _hours(environ, name, default):
    try:
        v = int(str(environ.get(name, "")).strip())
    except ValueError:
        return default
    return v if v > 0 else default


# purpose: The device age passed to prune-devices: 0 unless STAND_DEVICE_STALE_HOURS overrides it.
#   The console never deletes the session running it, so 0 means every other device of THIS account,
#   whatever its age; a positive override keeps devices seen that recently.
# input: environ: mapping of environment variables.
# output: int hours, >= 0.
# sideEffects: none.
def prune_device_hours(environ):
    raw = str(environ.get("STAND_DEVICE_STALE_HOURS", "")).strip()
    try:
        v = int(raw)
    except ValueError:
        return 0
    return v if v > 0 else 0


# purpose: The device age of the ensure-backup cleanup, which runs after a backup login of the same
#   account: a recent device of the second party must stay, so this keeps the old 24 h default.
# input: environ: mapping of environment variables.
# output: int hours, > 0.
# sideEffects: none.
def device_stale_hours(environ):
    return _hours(environ, "STAND_DEVICE_STALE_HOURS", 24)


def room_stale_hours(environ):
    return _hours(environ, "STAND_ROOM_STALE_HOURS", 2)


def prune_one(user, label, binpath, hs, accounts_file, hours, room_hours, run=subprocess.run, peers=()):
    """-> note lines (devices, then rooms); never raises, never contains the password.
    `peers`: the run's other accounts; rooms they created count as this account's own."""
    note, ans = console_call("prune-devices", user, ["--older-than-hours", str(hours)], label, binpath, hs, accounts_file, run)
    lines = ["peer prune %s: deleted %s of %s listed" % (label, ans.get("deleted"), ans.get("listed"))] if ans else [note.replace("peer prune-devices", "peer prune")]
    extra = ["--older-than-hours", str(room_hours)]
    for p in peers:
        extra += ["--peer", p]
    note, ans = console_call("prune-rooms", user, extra, label, binpath, hs, accounts_file, run)
    lines.append("peer prune-rooms %s: left %s of %s joined, %s invites, %s failed" % (
        label, ans.get("left"), ans.get("joined"), ans.get("invited"), ans.get("failed")) if ans else note)
    return lines


def prune_accounts(users, labels=None, environ=None, run=subprocess.run):
    """-> note lines, one per account; never raises. labels default to the user names."""
    environ = os.environ if environ is None else environ
    labels = labels or users
    try:
        binpath = console_binary(environ)
        if not binpath:
            return ["peer prune: skipped, no executable console in %s" % "/".join(CONSOLE_VARS)]
        hs = environ.get("STAND_HOMESERVER", "").rstrip("/")
        path = environ.get("STAND_ACCOUNTS_FILE", "")
        hours, room_hours = prune_device_hours(environ), room_stale_hours(environ)
        lines = []
        for u, lab in zip(users, labels):
            lines += prune_one(u, lab, binpath, hs, path, hours, room_hours, run, [x for x in users if x != u])
        return lines
    except Exception as ex:  # noqa: BLE001
        return ["peer prune: %s" % type(ex).__name__]


def ensure_backup_one(user, label, binpath, hs, accounts_file, run=subprocess.run):
    """`bc_console ensure-backup <user> - <key file>` (password on stdin; the key goes to a 0600 file in a throw-away
    dir that is always removed, never printed) -> (ok, line `ensure-backup <label>: ok|failed rc=.. <reason>`);
    never raises. An account that has a backup already is ok too (the console reports `enabled`)."""
    d = tempfile.mkdtemp(prefix="stand-prep-bk-")
    pw = ""
    try:
        os.chmod(d, 0o700)
        pw = password_of(user, accounts_file)
        if not pw:
            return False, "ensure-backup %s: failed rc=- no password in the accounts file" % label
        keyfile = os.path.join(d, "recovery.key")
        key = base64.b64encode(hashlib.sha256(("stand-prep-" + user).encode()).digest()).decode()
        env = {k: v for k, v in os.environ.items() if k not in
               ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")}
        env.update(BARECHAT_DB_PATH=d, BARECHAT_STORE_KEY=key, BARECHAT_HS=hs)
        r = run([binpath, "ensure-backup", user, "-", keyfile],
                input=pw + "\n", capture_output=True, text=True, env=env, timeout=300)
        last = (r.stdout or "").strip().splitlines()
        try:
            ans = json.loads(last[-1]) if last else {}
        except ValueError:
            ans = {}
        if r.returncode == 0 and ans.get("ok"):
            return True, "ensure-backup %s: ok" % label
        why = ans.get("error") or ans.get("state") or ((r.stderr or "").strip().splitlines() or ["no answer"])[-1]
        return False, ("ensure-backup %s: failed rc=%s %s" % (label, r.returncode, str(why)[:200])).replace(pw, "<pw>")
    except Exception as ex:  # noqa: BLE001
        return False, "ensure-backup %s: failed rc=- %s" % (label, type(ex).__name__)
    finally:
        shutil.rmtree(d, ignore_errors=True)  # the key file goes with the dir


def ensure_backup_accounts(users, labels=None, environ=None, run=subprocess.run):
    """-> (all ok, lines). After each account the console's own device is signed out through prune-devices
    --logout-self with the usual stale age (other, recent devices stay)."""
    environ = os.environ if environ is None else environ
    labels = labels or users
    binpath = console_binary(environ)
    if not binpath:
        return False, ["ensure-backup: failed rc=- no executable console in %s" % "/".join(CONSOLE_VARS)]
    hs = environ.get("STAND_HOMESERVER", "").rstrip("/")
    path = environ.get("STAND_ACCOUNTS_FILE", "")
    lines, good = [], True
    for u, lab in zip(users, labels):
        ok, line = ensure_backup_one(u, lab, binpath, hs, path, run)
        good = good and ok
        lines.append(line)
        note, _ = console_call("prune-devices", u, ["--older-than-hours", str(device_stale_hours(environ))], lab, binpath, hs, path, run)
        if note:
            lines.append(note.replace("peer prune-devices", "ensure-backup cleanup"))
    return good, lines


# purpose: Name the console's `needs_recovery_key` answer for what it is: the account already has a backup whose key
#   this throw-away console does not hold, which is the state the app's login wants (no dialog), not a failure.
# input: line: one note of ensure_backup_accounts. output: the line, or its honest wording for that answer.
def backup_note(line):
    tail = "failed rc=0 needs_recovery_key"
    return line[:-len(tail)] + "ok, a backup exists and the console holds no key" if line.endswith(tail) else line


# purpose: The lines of the CLI `prune`: the prune notes, then (unless STAND_ENSURE_BACKUP=0 or there is no console) the
#   ensure-backup notes for the same accounts, so the app's first login finds a backup and shows no blocking dialog.
# input: users: full user names; environ: variables (default os.environ); run: subprocess.run stand-in.
# output: list of note lines; never raises, never contains a password.
# sideEffects: bc_console calls through prune_accounts and ensure_backup_accounts.
def prune_cli_lines(users, environ=None, run=subprocess.run):
    environ = os.environ if environ is None else environ
    # the log of a published run names no login: the CLI labels by position
    labels = ["account%d" % (i + 1) for i in range(len(users))]
    lines = prune_accounts(users, labels, environ, run)
    if environ.get("STAND_ENSURE_BACKUP", "1") != "0" and console_binary(environ):
        try:
            lines += [backup_note(x) for x in ensure_backup_accounts(users, labels, environ, run)[1]]
        except Exception as ex:  # noqa: BLE001
            lines.append("ensure-backup: failed rc=- %s" % type(ex).__name__)
    return lines


def main(argv):
    if len(argv) >= 3 and argv[1] == "ensure-backup":
        users = argv[2:]
        good, lines = ensure_backup_accounts(users, ["account%d" % (i + 1) for i in range(len(users))])
        for line in lines:
            print(line)
        return 0 if good else 1
    if len(argv) < 3 or argv[1] != "prune":
        print("usage: stand_prep.py prune|ensure-backup <user>...")
        return 0
    for line in prune_cli_lines(argv[2:]):
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
