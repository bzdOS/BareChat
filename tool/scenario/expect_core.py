#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_EXPECT_CORE
# MODULE: expect_core.py
# purpose: One reader of tool/scenario/message_texts.json: the message texts, waits and verdict wording of the
#   net cut/restore, edit and restart-preview steps. Values stay per platform; a platform without a value for a key
#   raises KeyError (no silent default).
# API: text(key, platform, **fmt) -> str; texts_list(key, platform) -> list; wait(key, platform, sync_wait=None)
#   -> seconds (a {"sync_wait": N} entry needs the harness's sync_wait); verdict(key, platform, **fmt) -> str.
# CLI: python3 expect_core.py dump <platform> [run=ID stamp=S]  -> NAME='value' lines for eval in bash:
#   EXP_TEXT_<KEY> for texts (placeholders filled from the key=value arguments), EXP_WAIT_<KEY> for plain waits.
# usedBy: tool/windows/stand_scenario.py, tool/android_scenario/scenario.py, tool/linux/wl_scenario.sh
# END_EXPECT_CORE
import json
import os
import shlex
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def data():
    with open(os.path.join(HERE, "message_texts.json"), encoding="utf-8") as fh:
        return json.load(fh)


def _pick(section, key, platform):
    return data()[section][key][platform]


def text(key, platform, **fmt):
    return _pick("texts", key, platform).format(**fmt)


def texts_list(key, platform):
    return list(_pick("lists", key, platform))


def wait(key, platform, sync_wait=None):
    v = _pick("waits", key, platform)
    if isinstance(v, dict):
        if sync_wait is None:
            raise ValueError("wait %s on %s is a multiple of the sync wait: pass sync_wait" % (key, platform))
        return v["sync_wait"] * sync_wait
    return v


def verdict(key, platform, **fmt):
    return _pick("verdicts", key, platform).format(**fmt)


def main(argv):
    if len(argv) == 4 and argv[1] == "wait":
        print(wait(argv[3], argv[2]))
        return 0
    if len(argv) < 3 or argv[1] != "dump":
        sys.stderr.write("usage: expect_core.py dump <platform> [key=value ...]\n")
        return 2
    platform = argv[2]
    fmt = dict(a.split("=", 1) for a in argv[3:])
    d = data()
    for key, per in d["texts"].items():
        if platform in per:
            print("EXP_TEXT_%s=%s" % (key.upper(), shlex.quote(per[platform].format(**fmt))))
    for key, per in d["waits"].items():
        if platform in per and not isinstance(per[platform], dict):
            print("EXP_WAIT_%s=%s" % (key.upper(), shlex.quote(str(per[platform]))))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
