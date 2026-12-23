#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# module: tool/scenario/one_store_scan.py
# purpose: Say where on the device a hub marker and a room marker lie: every file
#   of the app's data directory, git objects unpacked, and whether either one
#   crossed into the other's store.
# intent: the hub and the rooms keep their data once. The hub's store is its
#   folder (working files and git history), everything else in the app's data is
#   not the hub's; a room's text belongs there and never in the hub's folder.
# invariant: a marker that is not found where it belongs is red too: a scan that
#   sees nothing proves nothing.
# END_AI_HEADER
"""usage: one_store_scan.py <app-dir> <hub-dir> <hub-marker> <room-marker>"""
import os
import subprocess
import sys
import zlib


# START_SCAN_PACKED
# purpose: the content of every object of every pack of one git directory.
def packed_objects(gitdir):
    pack = os.path.join(gitdir, "objects", "pack")
    if not os.path.isdir(pack):
        return
    for name in sorted(os.listdir(pack)):
        if not name.endswith(".idx"):
            continue
        with open(os.path.join(pack, name), "rb") as fh:
            listed = subprocess.run(["git", "show-index"], stdin=fh, capture_output=True, check=True).stdout
        oids = b"".join(line.split()[1] + b"\n" for line in listed.splitlines())
        out = subprocess.run(["git", "--git-dir", gitdir, "cat-file", "--batch"],
                             input=oids, capture_output=True, check=True).stdout
        at = 0
        while at < len(out):
            end = out.index(b"\n", at)
            _oid, kind, size = out[at:end].split()
            yield kind.decode(), out[end + 1:end + 1 + int(size)]
            at = end + 2 + int(size)
# END_SCAN_PACKED


# START_SCAN_APP
# purpose: rows (marker name, where, kind, occurrences) for every place under
#   `app` that holds a marker. `where` is relative to `app`; kind is "file",
#   "git-loose <type>" or "git-packed <type>".
def scan(app, markers):
    found = {}

    def count(where, kind, data):
        for name, marker in markers.items():
            n = data.count(marker.encode())
            if n:
                found[name, where, kind] = found.get((name, where, kind), 0) + n

    for top, dirs, files in os.walk(app):
        rel = os.path.relpath(top, app)
        if os.path.basename(top) == "objects" and os.path.isfile(os.path.join(top, "..", "HEAD")):
            gitdir = os.path.dirname(top)
            for kind, data in packed_objects(gitdir):
                count(rel, "git-packed " + kind, data)
            for sub in dirs:
                if len(sub) != 2:
                    continue
                for name in os.listdir(os.path.join(top, sub)):
                    with open(os.path.join(top, sub, name), "rb") as fh:
                        head, _, body = zlib.decompress(fh.read()).partition(b"\0")
                    count(rel, "git-loose " + head.split()[0].decode(), body)
            dirs[:] = []
            continue
        for name in files:
            path = os.path.join(top, name)
            if os.path.isfile(path) and not os.path.islink(path):
                where = os.path.normpath(os.path.join(rel, name))
                with open(path, "rb") as fh:
                    count(where, "file", fh.read())
        # a name is data too
        for name in files + dirs:
            count(os.path.normpath(os.path.join(rel, name)), "name", name.encode())
    return sorted((m, w, k, n) for (m, w, k), n in found.items())
# END_SCAN_APP


# START_SCAN_VERDICT
# purpose: the reasons the scan is red, empty when each marker lies only in its
#   own store and is there at all.
def violations(rows, hub_rel):
    def in_hub(where):
        return where == hub_rel or where.startswith(hub_rel + os.sep)

    bad = []
    for marker, where, kind, n in rows:
        if marker == "hub" and not in_hub(where):
            bad.append("the hub's text lies outside the hub folder: %s (%s, %d)" % (where, kind, n))
        if marker == "room" and in_hub(where):
            bad.append("a room's text lies in the hub folder: %s (%s, %d)" % (where, kind, n))
    if not any(m == "hub" and in_hub(w) and k != "name" for m, w, k, _n in rows):
        bad.append("the hub marker is not in the hub folder: nothing was measured")
    if not any(m == "room" and not in_hub(w) and k != "name" for m, w, k, _n in rows):
        bad.append("the room marker is not in the app's data: nothing was measured")
    return bad
# END_SCAN_VERDICT


def main(argv):
    app, hub, hub_marker, room_marker = argv
    rows = scan(app, {"hub": hub_marker, "room": room_marker})
    for row in rows:
        print("\t".join(str(part) for part in row))
    bad = violations(rows, os.path.relpath(hub, app))
    for line in bad:
        print("red: %s" % line)
    print("one_store: %s" % ("FAIL" if bad else "OK"))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
