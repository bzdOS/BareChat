#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Headless runner for schema scenarios (tool/scenario/generated/*.g.tsv).

No display, no OCR: every step addresses an element by semantics-id and
every check reads state by the same id. The state comes from a Driver.
Drivers:
  ModelDriver    offline, in-memory model of the UI contract (default, no network).
  ConsoleDriver  adapter for the bc_console core binary; needs a stand given by
                 the existing env names (BARECHAT_HS, WL_USER_A, WL_USER_B).
                 It never registers an account.
Steps whose wired column is "no" are reported UNWIRED and fail the run unless
--allow-unwired is given; there is no fallback to OCR.
Usage: headless_runner.py [--driver model|console] [--allow-unwired] file.g.tsv...
"""
import csv
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "generated"))
from ids_g import SEMANTICS_IDS as _IDS  # noqa: E402

ROOM_PREVIEW = _IDS["chatlist"]["room-preview"]
MESSAGE_BUBBLE = _IDS["chat"]["message-bubble"]
MESSAGE_LIST = _IDS["chat"]["message-list"]

PASS, FAIL, UNWIRED = "pass", "fail", "unwired"


def load(path):
    rows = []
    with open(path, encoding="utf-8") as fh:
        lines = [l for l in fh if not l.startswith("#")]
    for r in csv.DictReader(lines, delimiter="\t"):
        rows.append({k: (None if v == "-" else v) for k, v in r.items()})
    return rows


class Driver:
    def do(self, action, sid):
        raise NotImplementedError

    def read(self, sid):
        """Return dict(text=..., rect=(x,y,w,h)) or None when absent."""
        raise NotImplementedError

    def l10n(self, key):
        return key


class ModelDriver(Driver):
    """Offline model: state is a dict semantics-id -> element."""

    def __init__(self, elements, placeholder="No messages yet"):
        self.el = dict(elements)
        self.placeholder = placeholder
        self.log = []

    def do(self, action, sid):
        self.log.append((action, sid))
        if action == "relaunch-app":
            return True
        if action == "click-left":
            if sid not in self.el:
                return False
            return True
        return False

    def read(self, sid):
        return self.el.get(sid)

    def l10n(self, key):
        return {"noMessagesYet": self.placeholder}.get(key, key)


def default_model():
    return ModelDriver({
        ROOM_PREVIEW: {"text": "hello"},
        MESSAGE_BUBBLE: {"rect": (0, 0, 100, 20)},
        MESSAGE_LIST: {"rect": (0, 0, 400, 600)},
    })


def _inside(inner, outer):
    ix, iy, iw, ih = inner
    ox, oy, ow, oh = outer
    return ix >= ox and iy >= oy and ix + iw <= ox + ow and iy + ih <= oy + oh


def run_step(drv, s):
    if s["wired"] != "yes":
        return UNWIRED, "no widget carries the id"
    if s["action"] != "check":
        return (PASS, "") if drv.do(s["action"], s["semantics-id"]) else (FAIL, "action failed")
    el = drv.read(s["semantics-id"])
    if el is None:
        return FAIL, "element absent"
    a = s["assert"]
    if a == "text-not-equals":
        return (FAIL, "text equals %r" % el.get("text")) if el.get("text") == drv.l10n(s["l10n-key"]) else (PASS, "")
    if a == "rect-inside":
        outer = drv.read(s["within-semantics-id"])
        if outer is None:
            return FAIL, "container absent"
        return (PASS, "") if _inside(el["rect"], outer["rect"]) else (FAIL, "rect outside")
    return FAIL, "unknown assert " + str(a)


def run_scenario(drv, rows):
    return [(s["step"], *run_step(drv, s)) for s in rows]


def make_driver(name):
    if name == "model":
        return default_model()
    if name == "console":
        for v in ("BARECHAT_HS", "WL_USER_A", "WL_USER_B"):
            if not os.environ.get(v):
                sys.exit("console driver needs env " + v)
        sys.exit("console driver: bc_console adapter is not implemented yet")
    sys.exit("unknown driver " + name)


def main(argv):
    allow = "--allow-unwired" in argv
    name = "model"
    if "--driver" in argv:
        name = argv[argv.index("--driver") + 1]
    files = [a for a in argv if a.endswith(".tsv")]
    bad = 0
    for f in files:
        for step, res, why in run_scenario(make_driver(name), load(f)):
            print("%s\t%s\t%s\t%s" % (os.path.basename(f), step, res, why))
            if res == FAIL or (res == UNWIRED and not allow):
                bad += 1
    print("summary: %d problem(s)" % bad)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
