#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_PIN_VENDOR_HUBD_PLUGIN
# purpose: Regenerate native/barechat_core/vendor/hubd-plugin.sha256, and on
#   request the vendored copy itself, from one commit of an upstream hubd checkout.
# intent: files are read from the commit's objects, never from the working tree:
#   uncommitted edits in the upstream checkout cannot reach the copy or the pin.
# input: UPSTREAM -- path to upstream hubd checkout (required); COMMIT -- the
#   commit to pin (default HEAD); DEST -- directory to rewrite with the pinned
#   files (optional).
# output: pin file to stdout; caller writes it.
# sideEffects: reads upstream objects; with DEST replaces that directory.
# END_PIN_VENDOR_HUBD_PLUGIN
import hashlib, os, shutil, subprocess, sys

upstream = os.environ.get("UPSTREAM")
if not upstream:
    print("pin_vendor_hubd_plugin: set UPSTREAM to the upstream hubd checkout", file=sys.stderr)
    sys.exit(2)


def git(*args):
    return subprocess.check_output(["git", "-c", "safe.directory=*", "-C", upstream, *args])


commit = git("rev-parse", "--verify", os.environ.get("COMMIT", "HEAD") + "^{commit}").decode().strip()
files = []
for entry in git("ls-tree", "-r", "-z", commit, "--", "plugin", "LICENSE").split(b"\0"):
    if not entry:
        continue
    meta, path = entry.split(b"\t", 1)
    mode, _, blob = meta.decode().split()
    if mode != "120000":
        files.append((path.decode().removeprefix("plugin/"), blob))
files.sort()

dest = os.environ.get("DEST")
if dest:
    shutil.rmtree(dest, ignore_errors=True)
print("# Pin of the vendored hub plugin against upstream hubd (plugin/ and LICENSE).")
print("# Checked by scripts/check_vendor_hubd_plugin.py. Regenerate with tools/pin_vendor_hubd_plugin.py.")
print("#")
print("crate hubd-plugin hubd")
print("source plugin")
print(f"commit {commit}")
for rel, blob in files:
    data = git("cat-file", "blob", blob)
    if dest:
        target = os.path.join(dest, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "wb") as fh:
            fh.write(data)
    print(f"file {hashlib.sha256(data).hexdigest()}  {rel}")
