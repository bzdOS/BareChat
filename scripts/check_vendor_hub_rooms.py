#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_CHECK_VENDOR_HUB_ROOMS
# purpose: Keep the vendored hub-rooms crate byte-identical to the upstream
#   crate it was copied from, by comparing it against a checked-in pin.
# intent: Hub-room rules must exist once. A second, drifting copy of them in
#   this client is the exact defect this guards; a hand-maintained "it matches"
#   note is not a guard, so the comparison is a gate that runs on every commit.
# context: usage is check_vendor_hub_rooms.py [--root DIR] [--upstream DIR];
#   exit 0 when every hashed file matches the pin, 1 on any difference, 2 on a
#   usage error. --upstream is for a machine that has the upstream checkout:
#   it additionally proves the pin itself still describes upstream.
# END_CHECK_VENDOR_HUB_ROOMS

"""Gate: the vendored hub-rooms copy equals the pinned upstream source.

The crate is pure policy (room identity, canonical alias, dressing, join-rule
seed) with no I/O, shared between this client and the replication server so a
hub room is recognised the same way through either path. The sharing is only
real while the two copies are the same bytes, and nothing checked that: the
copy was vendored once and would have gone on being "the same crate" after
upstream changed.

The pin (native/vendor/hub-rooms-0.1.0.sha256) records the upstream version,
the upstream path and one sha256 per file. Two comparisons are possible:

  * default -- the vendor directory against the pin. Needs nothing but this
    repository, so it runs in CI and on every build host.
  * --upstream DIR -- additionally the pin against the upstream checkout at
    DIR. CI has no upstream tree, so that half runs where the checkout exists
    and is what proves the pin is not merely self-consistent.

A file present on one side and not the other is a finding too: a stray file in
the vendor directory means the copy is no longer exactly upstream, and a
missing one means it no longer builds the pinned source.
"""
import argparse
import hashlib
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CRATE = "hub-rooms-0.1.0"
PIN = os.path.join("native", "vendor", CRATE + ".sha256")
VENDOR = os.path.join("native", "vendor", CRATE)


# purpose: Read the pin file into its scalar fields and per-file hashes.
# input: path: str.
# output: (dict of scalar key -> value, dict of file path -> sha256).
# sideEffects: reads the file; raises ValueError on a malformed line.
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
            elif parts[0] == "crate" and len(parts) == 3:
                scalars["crate"], scalars["version"] = parts[1], parts[2]
            elif parts[0] in ("source", "tree") and len(parts) == 2:
                scalars[parts[0]] = parts[1]
            else:
                raise ValueError(f"{path}:{n}: unrecognised line {line!r}")
    for key in ("crate", "version", "source", "tree"):
        if key not in scalars:
            raise ValueError(f"{path}: missing `{key}` field")
    if not files:
        raise ValueError(f"{path}: no `file` lines")
    return scalars, files


# purpose: Hash every regular file under a directory.
# input: base: str -- directory to walk.
# output: dict of path relative to base (forward slashes) -> sha256 hex.
# sideEffects: reads every file below base.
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


# purpose: Compare an expected file->sha256 map with an actual tree.
# input: expected: dict; actual: dict; label: str -- which side actual is.
# output: list[str] problems, one per missing, extra or changed file.
# sideEffects: none.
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


# purpose: Run the gate and print one summary line.
# input: argv: list[str] -- see the module docstring.
# output: int exit code -- 0 match, 1 finding, 2 usage error.
# sideEffects: reads the pin, the vendor tree and optionally an upstream tree.
def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=ROOT,
                    help="repository root (default: the one this script is in)")
    ap.add_argument("--upstream", default=os.environ.get("HUB_ROOMS_UPSTREAM"),
                    help="upstream checkout to prove the pin against, if present")
    args = ap.parse_args(argv[1:])

    pin_path = os.path.join(args.root, PIN)
    vendor = os.path.join(args.root, VENDOR)
    try:
        scalars, pinned = read_pin(pin_path)
    except (OSError, ValueError) as err:
        print(f"check_vendor_hub_rooms: cannot read the pin: {err}")
        return 2
    if scalars["crate"] + "-" + scalars["version"] != CRATE:
        print(f"check_vendor_hub_rooms: pin names {scalars['crate']} "
              f"{scalars['version']} but the vendored directory is {CRATE}")
        return 1

    problems = compare(pinned, hash_tree(vendor), "vendor")
    if args.upstream:
        source = os.path.join(args.upstream, scalars["source"])
        if not os.path.isdir(source):
            print(f"check_vendor_hub_rooms: --upstream {args.upstream} has no "
                  f"{scalars['source']}")
            return 2
        problems += compare(pinned, hash_tree(source), "upstream")
    elif os.environ.get("HUB_ROOMS_UPSTREAM_REQUIRED"):
        problems.append("upstream: required by HUB_ROOMS_UPSTREAM_REQUIRED but "
                        "no --upstream/HUB_ROOMS_UPSTREAM was given")

    if problems:
        print("check_vendor_hub_rooms: the vendored hub-rooms copy is not the "
              "pinned upstream source.")
        for p in problems:
            print(f"  {p}")
        print(f"  Regenerate the pin with tools/pin_vendor_hub_rooms.sh only "
              f"after an upstream change, never to silence this.")
        return 1

    where = f", upstream verified at {args.upstream}" if args.upstream else ""
    print(f"check_vendor_hub_rooms: OK -- {len(pinned)} files of "
          f"{scalars['crate']} {scalars['version']} match the pin "
          f"(tree {scalars['tree'][:12]}{where}).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
