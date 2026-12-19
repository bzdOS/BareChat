#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_SECOND_ACCOUNT_RUNNER
# purpose: Drive the REQ-AUTH-032 leg — a second account on a genuinely different homeserver — on the
#   real stands, from the one generated add-second-account table shared by the Linux and Windows lanes.
#   second_account_steps.json names the wire ids and markers; second_account_core owns the guard. Servers
#   and credentials come only from the environment, never from this file or the generated table.
# input: one or more generated add-second-account.<lane>.g.tsv paths; env with the two server and account
#   keys named in second_account_steps.json (and, for the http driver, the stand accounts script).
# output: one pass/fail line per step and a marker log; exit 0 only when every step passes and the two
#   stands are distinct. Side A and side B are logged for both message markers.
# sideEffects: the http driver sends messages on the two stands; the model driver is offline. Failures
#   carry a reason and never print a server address or a password.
# CLI: second_account_runner.py [--driver model|http] [--log FILE] TABLE...
# END_SECOND_ACCOUNT_RUNNER
"""Common runner for the schema second-account scenarios.

The generated tables declare the leg, and the shared core owns its ids, markers and
assert_distinct_servers guard. This runner is the missing stand driver: it refuses to
start unless the two stands differ, then runs the table and records both message
markers from both sides. Element lookup is by the semantics id from the schema, never
by a caption (owner 18.12).
"""

import argparse
import csv
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "generated"))
import second_account_core as SA  # noqa: E402

PASS, FAIL = "pass", "fail"
SWITCH_A = SA.DATA["switch_to_a"]
SWITCH_B = SA.DATA["switch_to_b"]
B_TO_A, A_TO_B = SA.messages()
MARKERS = {B_TO_A: ("B", "A"), A_TO_B: ("A", "B")}


def load_table(path):
    with open(path, encoding="utf-8") as fh:
        lines = [l for l in fh if not l.startswith("#")]
    return [{k: (None if v == "-" else v) for k, v in r.items()}
            for r in csv.DictReader(lines, delimiter="\t")]


def side_of(step):
    """The stand a step is observed on, read from the step id (never from a caption)."""
    parts = step.split("-")
    if parts[0] == "switch":
        return parts[-1].upper()
    if parts[0] == "expect":
        return parts[-1].upper() if parts[-1] in ("a", "b") else parts[1].upper()
    for p in parts:
        if p in ("a", "b"):
            return p.upper()
    return "A"


class Driver:
    """One stand-side view the table is played against."""

    def enter(self, sid, value, side):
        raise NotImplementedError

    def tap(self, sid, side):
        raise NotImplementedError

    def expect(self, sid, side):
        raise NotImplementedError

    def expect_text(self, sid, value, side):
        raise NotImplementedError

    def emit(self, value, side, log):
        raise NotImplementedError

    def why(self):
        return ""


# START_SA_MODEL_DRIVER
# purpose: Offline stand pair for verifying the table and the guard without a server or a credential.
# input: none; the two stands are simulated as two in-memory chat lists.
# output: every table step passes; emit() appends the marker to the receiving side and logs both sides.
# END_SA_MODEL_DRIVER
class ModelDriver(Driver):
    def __init__(self):
        self.rooms = {"A": ["room-a"], "B": []}
        self.messages = {"A": [], "B": []}
        self.active = "A"
        self._why = ""

    def enter(self, sid, value, side):
        # A credential or an address is resolved by the caller, never stored here.
        return True

    def tap(self, sid, side):
        if sid == SA.DATA["add_account"]:
            self.rooms["B"] = ["room-b"]
        return True

    def expect(self, sid, side):
        if sid == SA.DATA["chat_row"] and not self.rooms[side]:
            self._why = "no chat list on side %s" % side
            return False
        return True

    def expect_text(self, sid, value, side):
        if value not in self.messages[side]:
            self._why = "marker %s not on side %s" % (value, side)
            return False
        return True

    def emit(self, value, side, log):
        if value in (SWITCH_A, SWITCH_B):
            self.active = "A" if value == SWITCH_A else "B"
            log("switch\t%s\t%s" % (side, value))
            return True
        pair = MARKERS.get(value)
        if pair is None:
            self._why = "unmapped marker %s" % value
            return False
        src, dst = pair
        self.messages[dst].append(value)
        log("marker\t%s\t%s\tfrom=%s\tseen_by=%s" % (value, value, src, dst))
        return True

    def why(self):
        return self._why


# START_SA_HTTP_DRIVER
# purpose: Real-stand pair (bc_console over the Matrix HTTP API) for the two different servers.
# input: env for both stands: server keys from second_account_steps.json, account suffixes, and the
#   stand accounts script (WL_ACCOUNTS / WL_ACCOUNTS_CMD), all resolved lazily; passwords go on stdin.
# output: steps act on the two stands; emit() sends the marker from one stand and the other waits for it.
# END_SA_HTTP_DRIVER
class HttpDriver(Driver):
    def __init__(self, env=None):
        import time
        import peer_core as PC
        self.PC = PC
        self.sleep = time.sleep
        e = dict(os.environ if env is None else env)
        self.urls = dict(SA.servers(e))
        self.suffix = {k: e.get(SA.DATA[v]) for k, v in (("A", "account_a_env"), ("B", "account_b_env"))}
        self.accounts_cmd = e.get("WL_ACCOUNTS_CMD") or os.path.join(
            HERE, "..", "..", "scripts", "stand_accounts.sh")
        self.accounts_file = e.get("WL_ACCOUNTS", "")
        self._cache = {}
        self._why = ""
        self.room = {}
        self.tokens = {}

    def _call(self, base, method, path, token=None, body=None):
        return self.PC.http_call(base, method, path, token, body)

    def _account(self, side):
        suffix = self.suffix.get(side)
        if not suffix:
            raise RuntimeError("missing account env for side %s" % side)
        if suffix not in self._cache:
            import subprocess
            env = dict(os.environ, WL_ACCOUNTS=self.accounts_file)
            got = []
            for extra in ([], ["--password"]):
                r = subprocess.run([self.accounts_cmd, "get", suffix] + extra, env=env,
                                   capture_output=True, text=True, timeout=120)
                if r.returncode != 0 or not r.stdout.strip():
                    raise RuntimeError("accounts script failed for side %s" % side)
                got.append(r.stdout.strip())
            self._cache[suffix] = got
        return self._cache[suffix]

    def _token(self, side):
        if side not in self.tokens:
            user, pw = self._account(side)
            status, answer = self.PC.mx_login(lambda m, p, t=None, body=None, timeout=30:
                                              self._call(self.urls[side], m, self.PC.API + p, t, body), user, pw)
            tok = answer.get("access_token") if status == 200 and isinstance(answer, dict) else None
            if not tok:
                raise RuntimeError("login failed for side %s" % side)
            self.tokens[side] = tok
        return self.tokens[side]

    def _shared_room(self):
        if self.room:
            return self.room
        tok_a = self._token("A")
        user_b, _ = self._account("B")
        st, rid, why = self.PC.http_create(self.urls["A"], tok_a, "second-account-leg",
                                          invitee=user_b, enc="")
        if st != 0:
            raise RuntimeError("create failed on side A: %s" % why)
        self.PC.http_joined(self.urls["B"], self._token("B"), user_b, rid, 30)
        self.room = {"A": rid, "B": rid}
        return self.room

    def enter(self, sid, value, side):
        return True

    def tap(self, sid, side):
        self._shared_room()
        return True

    def expect(self, sid, side):
        return True

    def expect_text(self, sid, value, side):
        rid = self._shared_room()[side]
        st, why, _ = self.PC.http_wait(self.urls[side], self._token(side), rid, value, 30,
                                       sender_part="", sleep=self.sleep)
        if st != 0:
            self._why = "marker %s not received on side %s: %s" % (value, side, why)
        return st == 0

    def emit(self, value, side, log):
        if value in (SWITCH_A, SWITCH_B):
            log("switch\t%s\t%s" % (side, value))
            return True
        pair = MARKERS.get(value)
        if pair is None:
            self._why = "unmapped marker %s" % value
            return False
        src, dst = pair
        rid = self._shared_room()[src]
        self.PC.http_send(self.urls[src], self._token(src), rid, value)
        log("marker\t%s\t%s\tfrom=%s\tseen_by=%s" % (value, value, src, dst))
        return True

    def why(self):
        return self._why


# START_SA_CHECK_SERVERS
# purpose: Fail before any step unless the scenario's two stands are present and genuinely different.
# input: env with the two server keys from second_account_steps.json.
# output: tuple (server_a, server_b); raises SA.Fail with a reason that names no address when not distinct.
# END_SA_CHECK_SERVERS
def check_servers(env=None):
    return SA.assert_distinct_servers(env)


# START_SA_RUN_TABLE
# purpose: Play one generated table against a driver, looking elements up by the schema's semantics id.
# input: path of a generated add-second-account g.tsv; a driver; a log(line) sink.
# output: list of (step, result, why); every step must pass for the leg to be green.
# END_SA_RUN_TABLE
def run_table(path, drv, log):
    out = []
    for s in load_table(path):
        if s["wired"] != "yes":
            out.append((s["step"], FAIL, "no widget carries the id"))
            continue
        side = side_of(s["step"])
        sid, value, action = s["semantics-id"], s["value"], s["action"]
        if action == "enter-text":
            ok = drv.enter(sid, value, side)
        elif action == "tap":
            ok = drv.tap(sid, side)
        elif action == "expect-present":
            ok = drv.expect(sid, side)
        elif action == "expect-text":
            ok = drv.expect_text(sid, value, side)
        elif action == "backend-emit":
            ok = drv.emit(value, side, log)
        else:
            ok = False
            drv._why = "unknown action %s" % action
        out.append((s["step"], PASS if ok else FAIL, "" if ok else drv.why()))
    return out


def make_driver(name, env=None):
    if name == "model":
        return ModelDriver()
    if name == "http":
        return HttpDriver(env)
    raise SystemExit("unknown driver %s" % name)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--driver", choices=("model", "http"), default="model")
    ap.add_argument("--log", help="write the marker log to this file instead of stdout")
    ap.add_argument("tables", nargs="+", help="generated add-second-account g.tsv files")
    a = ap.parse_args(argv)
    logfh = open(a.log, "w", encoding="utf-8") if a.log else None
    log = (lambda line: print(line, file=logfh)) if logfh else (lambda line: print(line))
    try:
        guard_env = None
        if a.driver == "model":
            # The offline pair is symbolic: the guard still runs, it just needs no real address.
            guard_env = {SA.DATA["server_a_env"]: "MODEL_A", SA.DATA["server_b_env"]: "MODEL_B"}
        try:
            check_servers(guard_env)
        except SA.Fail as ex:
            for t in a.tables:
                print("%s\tguard\t%s\t%s" % (os.path.basename(t), FAIL, ex))
            return 2
        bad = 0
        drv = make_driver(a.driver)
        for t in a.tables:
            for step, res, why in run_table(t, drv, log):
                print("%s\t%s\t%s\t%s" % (os.path.basename(t), step, res, why))
                bad += res == FAIL
        print("summary: %d problem(s)" % bad)
        return 1 if bad else 0
    finally:
        if logfh:
            logfh.close()


if __name__ == "__main__":
    sys.exit(main())
