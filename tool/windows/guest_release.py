#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_RELEASE_MODULE
# MODULE: guest_release.py
# purpose: Build a revision in the Windows guest (guest_build), package it
#   (package.ps1), bring the zip to the host and write ORIGIN.txt and BASE.txt.
# input: the arguments of guest_build plus --out DIR (host, must not exist)
# output: last line `OK guest_release: sha=<12> zip=<path> sha256=<hex>` or
#   `FAIL guest_release: <reason>`; exit 0/1
# sideEffects: [everything guest_build does; creates --out with the zip,
#   ORIGIN.txt (sha, built_utc, zip, zip_sha256, core_id) and BASE.txt (full
#   sha, core_id)]
# usedBy: [operators]
# END_GUEST_RELEASE_MODULE
"""guest_release.py --rev <sha|ref> --core-id ID --out DIR [guest_build args]"""
import hashlib
import os
import shutil
import sys
from datetime import datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_build as B  # noqa: E402

NAME = "guest_release"


# CONTRACT: (args, info) -> out dir written; the zip read from the guest is
# compared with the sha256 the guest computed before anything is written
def fetch_and_write(a, info, built):
    zname = info["zip"].rsplit("/", 1)[1]
    blob = G.guest_read(info["zip"].replace("/", "\\"))
    digest = hashlib.sha256(blob).hexdigest()
    if digest != info["zip_sha256"]:
        raise G.GuestError(f"zip read from the guest has sha256 {digest}, the "
                           f"guest reported {info['zip_sha256']}")
    tmp = a.out.rstrip("/") + ".part"
    shutil.rmtree(tmp, ignore_errors=True)
    os.makedirs(tmp)
    try:
        with open(os.path.join(tmp, zname), "wb") as f:
            f.write(blob)
        with open(os.path.join(tmp, zname), "rb") as f:
            if hashlib.sha256(f.read()).hexdigest() != digest:
                raise G.GuestError("zip differs after writing on the host")
        with open(os.path.join(tmp, "ORIGIN.txt"), "w") as f:
            f.write(f"sha={info['commit'][:12]}\n"
                    f"built_utc={built.strftime('%Y-%m-%dT%H:%M:%SZ')}\n"
                    f"zip={zname}\nzip_sha256={digest}\ncore_id={a.core_id}\n")
        with open(os.path.join(tmp, "BASE.txt"), "w") as f:
            f.write(f"{info['commit']}\ncore_id={a.core_id}\n")
        os.rename(tmp, a.out)
    except BaseException:
        shutil.rmtree(tmp, ignore_errors=True)
        raise
    return zname, digest


def release(a):
    if os.path.lexists(a.out):
        raise G.GuestError(f"--out {a.out} already exists; not overwriting")
    a.publish_dir = ""
    info = {}
    ok, text = B.run_build(a, info)
    if not ok:
        return False, text
    zname, digest = fetch_and_write(a, info, datetime.now(timezone.utc))
    return True, (f"sha={info['commit'][:12]} zip={os.path.join(a.out, zname)} "
                  f"sha256={digest}")


def main():
    ap = B.make_parser()
    ap.add_argument("--out", required=True,
                    help="host directory to create; must not exist")
    a = ap.parse_args()
    G.run(NAME, lambda: release(a))


if __name__ == "__main__":
    main()
