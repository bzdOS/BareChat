#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_PIN_VENDOR_MATRIX_HS
# purpose: Regenerate native/barechat_core/vendor/matrix-hs.sha256, and on request
#   the vendored copy itself, from one commit of an upstream mrgd checkout.
# intent: files are read from the commit's objects, never from the working tree:
#   uncommitted edits in the upstream checkout cannot reach the copy or the pin.
# input: UPSTREAM -- path to upstream mrgd checkout (required); COMMIT -- the
#   commit to pin (default HEAD); DEST -- directory to rewrite with the pinned
#   files (optional).
# output: pin file to stdout; caller writes it.
# sideEffects: reads upstream objects; with DEST replaces that directory.
# END_PIN_VENDOR_MATRIX_HS
import hashlib, os, shutil, subprocess, sys

upstream = os.environ.get("UPSTREAM")
if not upstream:
    print("pin_vendor_matrix_hs: set UPSTREAM to the upstream mrgd checkout", file=sys.stderr)
    sys.exit(2)


def git(*args):
    return subprocess.check_output(["git", "-c", "safe.directory=*", "-C", upstream, *args])


commit = git("rev-parse", "--verify", os.environ.get("COMMIT", "HEAD") + "^{commit}").decode().strip()
# keep only the vendored unit: the helper's workspace and the hub the app carries
keep_prefixes = (
    "src/", "vendor/", "plugins/hub/",
    "crates/bus/", "crates/hub-contract/", "crates/mrgd-core/",
    "crates/mrgd-repl/", "crates/mrgd-server/", "crates/runtime/",
)
keep_exact = {
    "Cargo.toml", "Cargo.lock", ".env.example", "LICENSE", "VENDOR-PATCH.md",
    # read by crates/hub-contract/build.rs
    "docs/cards-matrix.schema.json", "scripts/gen-cards-matrix.py",
}
# Cargo.lock is a build artifact (cargo resolves from scratch and reaches for
# the network without it); .gitignore keeps *.lock out of the vendor tree with
# a single exception for native/barechat_core/Cargo.lock itself. Lock files are
# therefore not part of the pinned vendored unit.
files = []
for entry in git("ls-tree", "-r", "-z", commit).split(b"\0"):
    if not entry:
        continue
    meta, path = entry.split(b"\t", 1)
    mode, _, blob = meta.decode().split()
    rel = path.decode()
    # no manifest names it (zenoh-util is patched from git), so it is not part of the unit
    if rel.startswith("vendor/zenoh-util-freebsd/"):
        continue
    if mode == "120000" or rel.endswith("Cargo.lock"):
        continue
    if rel in keep_exact or rel.startswith(keep_prefixes):
        files.append((rel, mode, blob))
files.sort()

dest = os.environ.get("DEST")
if dest:
    shutil.rmtree(dest, ignore_errors=True)
print("# Pin of vendored matrix-hs source against upstream mrgd.")
print("# Checked by scripts/check_vendor_matrix_hs.py. Regenerate with tools/pin_vendor_matrix_hs.py.")
print("#")
print("# The vendored unit is the matrix-hs source needed to build the mrgd:// git")
print("# remote helper (src/git_remote_mrgd.rs, entry by argv[0] basename) and the")
print("# hub the app carries (crates/runtime, plugins/hub) at the pinned upstream")
print("# commit. The copy must stay byte-identical to that commit.")
print("#")
print("crate matrix-hs mrgd")
print("source .")
print(f"commit {commit}")
for rel, mode, blob in files:
    data = git("cat-file", "blob", blob)
    if dest:
        target = os.path.join(dest, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "wb") as fh:
            fh.write(data)
        if mode == "100755":
            os.chmod(target, 0o755)
    print(f"file {hashlib.sha256(data).hexdigest()}  {rel}")
