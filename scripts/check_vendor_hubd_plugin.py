#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_CHECK_VENDOR_HUBD_PLUGIN
# purpose: Keep the vendored hub plugin byte-identical to the pinned hubd commit.
# context: usage is check_vendor_hubd_plugin.py [--root DIR]; exit 0 when the
#   files match the pin, 1 on any difference, 2 on an unreadable pin.
# END_CHECK_VENDOR_HUBD_PLUGIN

"""Gate: the vendored hub plugin equals the pinned upstream files."""
import argparse
import os
import sys

from check_vendor_matrix_hs import ROOT, compare, hash_tree, read_pin

PIN = os.path.join("native", "barechat_core", "vendor", "hubd-plugin.sha256")
VENDOR = os.path.join("native", "barechat_core", "vendor", "hubd-plugin")


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=ROOT)
    args = ap.parse_args(argv[1:])
    try:
        scalars, pinned = read_pin(os.path.join(args.root, PIN))
    except (OSError, ValueError) as err:
        print(f"check_vendor_hubd_plugin: cannot read the pin: {err}")
        return 2
    problems = compare(pinned, hash_tree(os.path.join(args.root, VENDOR)), "vendor")
    if problems:
        print("check_vendor_hubd_plugin: the vendored plugin is not the pinned source.")
        for p in problems:
            print(f"  {p}")
        return 1
    print(f"check_vendor_hubd_plugin: OK -- {len(pinned)} files match hubd {scalars['commit'][:12]}.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
