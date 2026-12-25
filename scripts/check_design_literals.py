#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_CHECK_DESIGN_LITERALS
# purpose: Gate hand-written radii, font sizes, colours, field outlines and
#   font icons in Dart: the look comes from schema/design_tokens.xml and
#   schema/design_icons.xml.
# intent: A frozen baseline counts the old literals per file and kind. It may
#   only shrink: more than recorded is red (a new literal), fewer is red until
#   the baseline is lowered in the same change, and --write-baseline refuses to
#   raise a count.
# input: --root DIR (default: this repo), --baseline FILE (default
#   tool/design_literal_baseline.json under the root), --write-baseline.
# output: rc 0 and one summary line; rc 1 with one line per file and kind that
#   differs, then the summary.
# sideEffects: --write-baseline rewrites the baseline file.
# END_CHECK_DESIGN_LITERALS

import argparse
import json
import os
import re
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# generated code and translations are not hand-written styling
SKIP_DIRS = ("lib/barechat/generated", "lib/l10n", "lib/generated")

PATTERNS = {
    "radius": re.compile(
        r"(?<![A-Za-z])(?:BorderRadius(?:Directional)?|Radius)\.circular\(\s*[0-9]"
    ),
    "fontSize": re.compile(r"\bfontSize:\s*[0-9]"),
    "color": re.compile(
        r"(?<![A-Za-z_])Color\(\s*0x|\bColor\.from(?:ARGB|RGBO)\(\s*[0-9]"
        r"|(?<![A-Za-z_])Colors\.(?!transparent\b)[A-Za-z]"
    ),
    # a field that draws its own outline does not take the theme's corner
    "inputBorder": re.compile(
        r"(?<![A-Za-z_])(?:OutlineInputBorder|UnderlineInputBorder)\("
    ),
    # a font icon beside the design's own set (BCIcon)
    "materialIcon": re.compile(r"(?<![A-Za-z_])Icons\.[a-zA-Z]"),
}
# the screens that must end up with one set of icons
ICON_DIR = "lib/barechat/ui/"
# the theme is where the outline of a field is defined
THEME = "lib/config/themes.dart"
COMMENT = re.compile(r"^\s*//.*$", re.M)
NOTE = (
    "Old hand-written radii, font sizes, colours and icons of lib/**. May only "
    "shrink. Lower it with: python3 scripts/check_design_literals.py "
    "--write-baseline"
)


def count(root):
    """{file: {kind: n}} of the literals under root/lib."""
    found = {}
    for base, dirs, files in os.walk(os.path.join(root, "lib")):
        rel_base = os.path.relpath(base, root).replace(os.sep, "/")
        dirs[:] = [d for d in dirs if "%s/%s" % (rel_base, d) not in SKIP_DIRS]
        for name in files:
            if not name.endswith(".dart") or name.endswith(".g.dart"):
                continue
            with open(os.path.join(base, name), encoding="utf-8") as fh:
                text = COMMENT.sub("", fh.read())
            kinds = {
                k: len(p.findall(text))
                for k, p in PATTERNS.items()
                if p.search(text)
                and not (k == "inputBorder" and "%s/%s" % (rel_base, name) == THEME)
                and not (k == "materialIcon" and not (rel_base + "/").startswith(ICON_DIR))
            }
            if kinds:
                found["%s/%s" % (rel_base, name)] = kinds
    return found


def differences(found, baseline):
    """[(file, kind, now, recorded)] where the two disagree."""
    out = []
    for path in sorted(set(found) | set(baseline)):
        for kind in PATTERNS:
            now = found.get(path, {}).get(kind, 0)
            was = baseline.get(path, {}).get(kind, 0)
            if now != was:
                out.append((path, kind, now, was))
    return out


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=REPO)
    ap.add_argument("--baseline")
    ap.add_argument("--write-baseline", action="store_true")
    args = ap.parse_args(argv[1:])
    path = args.baseline or os.path.join(args.root, "tool", "design_literal_baseline.json")
    found = count(args.root)
    baseline = None
    if os.path.exists(path):
        with open(path, encoding="utf-8") as fh:
            baseline = json.load(fh)["files"]
    total = sum(n for kinds in found.values() for n in kinds.values())

    if args.write_baseline:
        if baseline is not None:
            grown = [d for d in differences(found, baseline) if d[2] > d[3]]
            if grown:
                for f, kind, now, was in grown:
                    print("%s: %s %d, recorded %d" % (f, kind, now, was))
                print("check_design_literals: refused, the baseline may only shrink")
                return 1
        with open(path, "w", encoding="utf-8") as fh:
            json.dump({"note": NOTE, "files": found}, fh, indent=1, sort_keys=True)
            fh.write("\n")
        print("check_design_literals: wrote %d literals" % total)
        return 0

    if baseline is None:
        print("check_design_literals: no baseline at " + path)
        return 1
    diff = differences(found, baseline)
    for f, kind, now, was in diff:
        hint = (
            "new literal, take it from the design tokens"
            if now > was
            else "lower the baseline (--write-baseline)"
        )
        print("%s: %s %d, recorded %d: %s" % (f, kind, now, was, hint))
    print("check_design_literals: %d literals, %d differences" % (total, len(diff)))
    return 1 if diff else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
