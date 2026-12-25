#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Keep the widget files readable: a Dart file under lib/barechat/ui is at most 60 KB, and a file that is
#   already bigger has its own recorded ceiling in scripts/ui_file_size.json that may only come down.
# input: --root DIR (default: this repo), --baseline FILE (default scripts/ui_file_size.json), --write-baseline.
# output: rc 0 and a one-line summary as the last line; rc 1 with one line per offending file then the summary;
#   rc 2 when the baseline cannot be read.
# intent: generated files (*.g.dart) are skipped. --write-baseline only lowers or drops entries: it never raises a
#   ceiling and never adds a file, so growth cannot be recorded away with the tool.
# sideEffects: --write-baseline rewrites the baseline file.
import argparse
import json
import os
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UI = os.path.join("lib", "barechat", "ui")
LIMIT = 60 * 1024
NOTE = ("Ceilings in bytes of the lib/barechat/ui files bigger than 60 KB. Recorded as the trunk size plus 6 KB while "
        "branches that grow these files are on the way; lower to the actual size once they are merged: "
        "python3 scripts/check_ui_file_size.py --write-baseline")


def sizes(root):
    out = {}
    for d, _, names in os.walk(os.path.join(root, UI)):
        for name in names:
            if name.endswith(".dart") and not name.endswith(".g.dart"):
                path = os.path.join(d, name)
                out[os.path.relpath(path, root).replace(os.sep, "/")] = os.path.getsize(path)
    return out


def check(found, ceilings):
    red = []
    for path, size in sorted(found.items()):
        top = ceilings.get(path)
        if top is None and size > LIMIT:
            red.append("%s: %d bytes, a file under %s is at most %d -- split it" % (path, size, UI, LIMIT))
        elif top is not None and size > top:
            red.append("%s: %d bytes, grew past its ceiling %d -- put the new code in its own file"
                       % (path, size, top))
    for path in sorted(ceilings):
        if found.get(path, 0) <= LIMIT:
            red.append("%s: no longer above %d bytes -- drop its entry with --write-baseline" % (path, LIMIT))
    return red


def lowered(found, ceilings):
    return {p: min(top, found[p]) for p, top in ceilings.items() if found.get(p, 0) > LIMIT}


def main(argv=None):
    ap = argparse.ArgumentParser(description="Size ceilings of the files under lib/barechat/ui.")
    ap.add_argument("--root", default=REPO)
    ap.add_argument("--baseline", default=os.path.join(REPO, "scripts", "ui_file_size.json"))
    ap.add_argument("--write-baseline", action="store_true")
    a = ap.parse_args(argv)
    try:
        with open(a.baseline, encoding="utf-8") as fh:
            ceilings = dict(json.load(fh)["ceilings"])
    except (OSError, ValueError, KeyError, TypeError) as e:
        print("check_ui_file_size: cannot read the baseline %s: %s" % (a.baseline, e))
        return 2
    found = sizes(os.path.abspath(a.root))
    if not found:
        print("check_ui_file_size: no Dart file under %s/%s" % (a.root, UI))
        return 2
    if a.write_baseline:
        ceilings = lowered(found, ceilings)
        with open(a.baseline, "w", encoding="utf-8") as fh:
            json.dump({"note": NOTE, "ceilings": ceilings}, fh, indent=1, sort_keys=True)
            fh.write("\n")
    red = check(found, ceilings)
    for line in red:
        print(line)
    print("ui file size: %s, %d files, %d above %d bytes with a ceiling"
          % ("RED, %d offending" % len(red) if red else "OK", len(found), len(ceilings), LIMIT))
    return 1 if red else 0


if __name__ == "__main__":
    sys.exit(main())
