#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: A screen or widget acts only through the handle bound to the account it was opened under
#   (BareChatBackend.screen()). Reaching the facade itself would run the action as whoever is signed in when
#   the code gets there: after a file picker, a dialog or a timer that may be another account.
# input: lib/barechat/ui and lib/barechat/agent/ui; optionally a root directory as argv[1].
# output: one line per place that calls the facade or keeps it, or uses a handle it has just taken; rc 1 when there is one.
# END_AI_HEADER
"""Refuse a screen that calls or stores the unbound facade. Reading a getter through it stays allowed."""
import pathlib
import re
import sys

SCREENS = ("lib/barechat/ui", "lib/barechat/agent/ui")
# These change the account themselves: the sign-in screen replaces the core it is using.
CHANGES_THE_ACCOUNT = {"lib/barechat/ui/login.dart"}
FACADE = r"(?:BareChatBackend\(\)|(?:AppState\(\)|appState)\s*\.\s*backend)"
# A facade not followed by a member read: called, stored, cast or passed on.
ACTS = re.compile(FACADE + r"(?!\s*\.\s*[A-Za-z_]\w*(?![\w(<]))")
# A handle taken on the spot is bound to whoever is signed in by then: after an await that is no
# better than the facade. It is taken once, when the screen is opened, and kept.
FRESH = re.compile(r"BareChatBackend\.screen\(\)\s*(?:\.|as\b)")


def offences(root):
    for directory in SCREENS:
        for path in sorted((root / directory).rglob("*.dart")):
            name = path.relative_to(root).as_posix()
            if name in CHANGES_THE_ACCOUNT or name.endswith(".g.dart"):
                continue
            code = "\n".join(
                "" if line.lstrip().startswith("//") else line for line in path.read_text().splitlines()
            )
            for found in sorted([*ACTS.finditer(code), *FRESH.finditer(code)], key=lambda m: m.start()):
                yield "%s:%d" % (name, code.count("\n", 0, found.start()) + 1)


def main():
    root = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parents[1]
    bad = list(offences(root))
    for place in bad:
        print("%s: a screen reaches the facade unbound; use the handle from BareChatBackend.screen()" % place)
    print("check_screen_session: %d offending" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
