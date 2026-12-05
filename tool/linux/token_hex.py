#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TOKEN_HEX
# purpose: Print one colour of the design theme as #RRGGBB, read from schema/design_tokens.xml (the app's
#   only source of its look), so that the Linux scenario pixel checks follow a theme change.
# input: argv[1] colour id (sur2, acc, red ...), argv[2] light (default) or dark. The XML is
#   <repo>/schema/design_tokens.xml relative to this file; env DESIGN_TOKENS_XML overrides it (tests).
# output: the hex on stdout, rc 0. Unknown id, a value that is not #RRGGBB (e.g. rgba), a missing or
#   unreadable file: nothing on stdout, a message naming the id on stderr, rc 1. Never a default.
# END_TOKEN_HEX
import os
import re
import sys
import xml.etree.ElementTree as ET


def main(argv):
    if len(argv) < 2 or len(argv) > 3 or (len(argv) == 3 and argv[2] not in ("light", "dark")):
        print("usage: token_hex.py <colour id> [light|dark]", file=sys.stderr)
        return 2
    cid = argv[1]
    mode = argv[2] if len(argv) == 3 else "light"
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.environ.get("DESIGN_TOKENS_XML") or os.path.join(here, "..", "..", "schema", "design_tokens.xml")
    try:
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError) as e:
        print("token_hex: cannot read %s for colour '%s': %s" % (path, cid, e), file=sys.stderr)
        return 1
    for c in root.iter("color"):
        if c.get("id") == cid:
            v = (c.get(mode) or "").strip()
            if not re.fullmatch(r"#[0-9A-Fa-f]{6}", v):
                print("token_hex: colour '%s' (%s) is '%s', not #RRGGBB" % (cid, mode, v), file=sys.stderr)
                return 1
            print(v.upper())
            return 0
    print("token_hex: unknown colour id '%s' in %s" % (cid, path), file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
