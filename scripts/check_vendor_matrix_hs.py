#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_CHECK_VENDOR_MATRIX_HS
# purpose: Keep the vendored matrix-hs (mrgd:// git-remote helper) source
#   byte-identical to the pinned upstream commit.
# intent: The helper runs inside the client core/build; a silent drift from the
#   pinned mrgd source would change the transport without review. The pin
#   records commit id + one sha256 per file and this gate compares the vendor
#   tree to it.
# context: usage is check_vendor_matrix_hs.py [--root DIR] [--upstream DIR];
#   exit 0 when every hashed file matches the pin, 1 on any difference, 2 on a
#   usage error. --upstream additionally proves the pin describes that checkout.
# END_CHECK_VENDOR_MATRIX_HS

"""Gate: the vendored matrix-hs source equals the pinned upstream source."""
import argparse
import hashlib
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CRATE = "matrix-hs"
PIN = os.path.join("native", "barechat_core", "vendor", CRATE + ".sha256")
VENDOR = os.path.join("native", "barechat_core", "vendor", CRATE)


def read_pin(path):
    scalars, files = {}, {}
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            if parts[0] == "file" and len(parts) == 3:
                files[parts[2]] = parts[1]
            elif parts[0] in ("crate", "source", "commit", "tree"):
                scalars[parts[0]] = " ".join(parts[1:])
            else:
                raise ValueError(f"{path}:{n}: unrecognised line {line!r}")
    for key in ("crate", "source", "commit"):
        if key not in scalars:
            raise ValueError(f"{path}: missing `{key}` field")
    if not files:
        raise ValueError(f"{path}: no `file` lines")
    return scalars, files


def hash_tree(base):
    out = {}
    for dirpath, _dirnames, filenames in os.walk(base):
        for name in filenames:
            full = os.path.join(dirpath, name)
            if not os.path.isfile(full) or os.path.islink(full):
                continue
            rel = os.path.relpath(full, base).replace(os.sep, "/")
            with open(full, "rb") as fh:
                out[rel] = hashlib.sha256(fh.read()).hexdigest()
    return out


def compare(expected, actual, label):
    problems = []
    for path in sorted(set(expected) - set(actual)):
        problems.append(f"{label}: missing {path} (pinned, not present)")
    for path in sorted(set(actual) - set(expected)):
        problems.append(f"{label}: unexpected {path} (present, not pinned)")
    for path in sorted(set(expected) & set(actual)):
        if expected[path] != actual[path]:
            problems.append(
                f"{label}: {path} differs from the pin "
                f"(pin {expected[path][:16]}, found {actual[path][:16]})")
    return problems


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=ROOT)
    ap.add_argument("--upstream", default=os.environ.get("MATRIX_HS_UPSTREAM"))
    args = ap.parse_args(argv[1:])

    pin_path = os.path.join(args.root, PIN)
    vendor = os.path.join(args.root, VENDOR)
    try:
        scalars, pinned = read_pin(pin_path)
    except (OSError, ValueError) as err:
        print(f"check_vendor_matrix_hs: cannot read the pin: {err}")
        return 2
    if scalars["crate"].split()[0] != CRATE:
        print(f"check_vendor_matrix_hs: pin names {scalars['crate']!r} but expected {CRATE}")
        return 1

    problems = compare(pinned, hash_tree(vendor), "vendor")
    if args.upstream:
        source = os.path.join(args.upstream, scalars["source"])
        if not os.path.isdir(source):
            print(f"check_vendor_matrix_hs: --upstream {args.upstream} has no {scalars['source']}")
            return 2
        problems += compare(pinned, hash_tree(source), "upstream")
    elif os.environ.get("MATRIX_HS_UPSTREAM_REQUIRED"):
        problems.append("upstream: required by MATRIX_HS_UPSTREAM_REQUIRED but no --upstream/MATRIX_HS_UPSTREAM was given")

    if problems:
        print("check_vendor_matrix_hs: vendored matrix-hs is not the pinned source.")
        for p in problems:
            print(f"  {p}")
        print("  Regenerate the pin with tools/pin_vendor_matrix_hs.py only after an upstream change, never to silence this.")
        return 1

    where = f", upstream verified at {args.upstream}" if args.upstream else ""
    print(f"check_vendor_matrix_hs: OK -- {len(pinned)} files of {scalars['crate']} match the pin (commit {scalars['commit'][:12]}{where}).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
