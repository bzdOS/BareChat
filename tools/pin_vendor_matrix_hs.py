#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_PIN_VENDOR_MATRIX_HS
# purpose: Regenerate native/barechat_core/vendor/matrix-hs.sha256 from an
#   upstream mrgd checkout at the pinned commit.
# input: UPSTREAM -- path to upstream mrgd checkout (required).
# output: pin file to stdout; caller writes it.
# sideEffects: reads upstream tree only.
# END_PIN_VENDOR_MATRIX_HS
import os, sys, hashlib, subprocess

upstream = os.environ.get("UPSTREAM")
if not upstream:
    print("pin_vendor_matrix_hs: set UPSTREAM to the upstream mrgd checkout", file=sys.stderr)
    sys.exit(2)
source = os.environ.get("CRATE_PATH", ".")
base = os.path.join(upstream, source) if source != "." else upstream
if not os.path.isdir(base):
    print(f"pin_vendor_matrix_hs: no {base}", file=sys.stderr)
    sys.exit(2)
commit = subprocess.check_output(["git", "-C", upstream, "rev-parse", "HEAD"], text=True).strip()
files = []
for dp, _, fns in os.walk(base):
    for fn in fns:
        p = os.path.join(dp, fn)
        if os.path.islink(p) or not os.path.isfile(p):
            continue
        rel = os.path.relpath(p, base).replace(os.sep, "/")
        files.append(rel)
# keep only the vendored unit
keep_prefixes = ("src/", "crates/bus/", "crates/hub-rooms/", "crates/runtime/", "vendor/")
keep_exact = {"Cargo.toml", "Cargo.lock", ".env.example", "LICENSE", "VENDOR-PATCH.md"}
# Cargo.lock is a build artifact (cargo resolves from scratch and reaches for
# the network without it); .gitignore keeps *.lock out of the vendor tree with
# a single exception for native/barechat_core/Cargo.lock itself. Lock files are
# therefore not part of the pinned vendored unit.
files = [f for f in files if not f.endswith("Cargo.lock") and (f in keep_exact or any(f.startswith(p) for p in keep_prefixes))]
files.sort()
print("# Pin of vendored matrix-hs (git-remote-mrgd helper) source against upstream mrgd.")
print("# Checked by scripts/check_vendor_matrix_hs.py. Regenerate with tools/pin_vendor_matrix_hs.py.")
print("#")
print("# The vendored unit is the matrix-hs source needed to build the mrgd:// git")
print("# remote helper (src/git_remote_mrgd.rs, entry by argv[0] basename) at the")
print("# pinned upstream commit. The copy must stay byte-identical to that commit.")
print("#")
print("crate matrix-hs mrgd")
print("source .")
print(f"commit {commit}")
for rel in files:
    h = hashlib.sha256(open(os.path.join(base, rel), "rb").read()).hexdigest()
    print(f"file {h}  {rel}")
