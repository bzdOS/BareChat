#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_PUB_SEED_MODULE
# MODULE: guest_pub_seed.py
# purpose: Put into the Windows guest's pub cache every hosted package the
#   tree's pubspec.lock names and the guest does not have yet, copied from the
#   host's pub cache, before the guest build runs `flutter pub get --offline`.
# rationale: the guest has no network and builds with `pub get --offline`
#   (tool/windows/build.ps1). Nothing else brings a new dependency to it: 14.12
#   rfw 2.0.0, material_ui 1.2.0 and cupertino_ui 1.0.2 entered the trunk and
#   every Windows build failed in 3 s with "could not find package rfw in
#   cache" (exit 69) while Linux and Android, which resolve online on the host,
#   were green. The host lanes resolve the same lock first, so the host cache
#   holds exactly the versions the guest needs.
# input:
#   --lock PATH: pubspec.lock of the tree under test (default pubspec.lock)
#   --host-cache DIR: host pub cache (default $PUB_CACHE, else ~/.pub-cache)
#   BC_GUEST_DOMAIN: env, required (guest_agent.py)
# output:
#   stdout: one line `OK guest_pub_seed: ...` or `FAIL guest_pub_seed: <reason>`;
#   exit 0 / 1
# sideEffects:
#   - guest: missing package directories and their hosted-hashes files are
#     added under GUEST_CACHE; nothing already there is changed or removed
#   - guest: one zip in the guest temp directory, removed after unpacking
# preconditions:
#   - the caller holds the windows-guest lane
# tags: [io]
# usedBy: [tool/push_build/push_build.sh windows_step]
# END_GUEST_PUB_SEED_MODULE
import argparse
import io
import os
import sys
import time
import zipfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                "..", "windows"))
import guest_agent as G  # noqa: E402
import guest_answer as A  # noqa: E402

POWERSHELL = "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"
# the cache build.ps1 points PUB_CACHE at
GUEST_CACHE = "E:\\bc-pubcache"
HOSTED = "hosted/pub.dev"
HASHES = "hosted-hashes/pub.dev"
LIST_PS = "(Get-ChildItem '%s\\hosted\\pub.dev' -Directory).Name" % GUEST_CACHE


# START_LOCK_HOSTED
# CONTRACT: pubspec.lock text -> sorted ["name-version"] of the packages whose
#   source is hosted on pub.dev (the directory names pub uses in its cache)
def lock_hosted(text):
    out, cur = [], None
    for line in text.splitlines():
        if line.startswith("  ") and not line.startswith("   ") \
                and line.rstrip().endswith(":"):
            cur = {"name": line.strip()[:-1]}
            out.append(cur)
        elif cur is not None and line.startswith("    source:"):
            cur["source"] = line.split(":", 1)[1].strip()
        elif cur is not None and line.startswith("    version:"):
            cur["version"] = line.split(":", 1)[1].strip().strip('"')
        elif cur is not None and line.strip().startswith("url:"):
            cur["url"] = line.split(":", 1)[1].strip().strip('"')
    return sorted("%s-%s" % (c["name"], c["version"]) for c in out
                  if c.get("source") == "hosted" and "version" in c
                  and c.get("url", "https://pub.dev").rstrip("/") == "https://pub.dev")
# END_LOCK_HOSTED


# START_PACK
# CONTRACT: (host cache dir, ["name-version"]) -> (zip bytes, [names absent on
#   the host]); paths inside the zip are relative to the cache root, so
#   unpacking into GUEST_CACHE puts each file where pub looks for it
def pack(cache, pkgs):
    buf, absent = io.BytesIO(), []
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        for p in pkgs:
            root = os.path.join(cache, HOSTED, p)
            if not os.path.isdir(root):
                absent.append(p)
                continue
            for d, _, files in os.walk(root):
                for f in files:
                    full = os.path.join(d, f)
                    z.write(full, os.path.relpath(full, cache))
            h = os.path.join(cache, HASHES, p + ".sha256")
            if os.path.isfile(h):
                z.write(h, os.path.relpath(h, cache))
    return buf.getvalue(), absent
# END_PACK


# START_SEED
# CONTRACT: (lock text, host cache, run=run_encoded_ps, write=guest_write,
#   tmp=guest tmp dir) -> (ok, text). Lists the guest cache, sends only what
#   is missing; FAIL when the guest gives no complete listing, a missing package
#   is not in the host cache, or a second listing after unpacking does not name
#   every package.
def seed(lock_text, cache, run=None, write=None, tmp=None, sleep=time.sleep):
    run = run or G.run_encoded_ps
    write = write or G.guest_write
    need = lock_hosted(lock_text)

    def cached():
        out = A.ask(LIST_PS, lambda s: run(s, POWERSHELL, 120), "guest pub cache list", sleep=sleep)
        return {x.strip() for x in out.splitlines() if x.strip()}

    try:
        have = cached()
    except A.NoAnswer as e:
        return False, "cannot list the guest pub cache: %s" % e
    missing = [p for p in need if p not in have]
    if not missing:
        return True, "nothing missing (%d hosted packages in the lock)" % len(need)
    blob, absent = pack(cache, missing)
    if absent:
        return False, "not in the host pub cache: %s" % ",".join(absent)
    dst = "%s\\bc-pub-seed-%d.zip" % (tmp or G.guest_tmp(), os.getpid())
    write(dst, blob)
    rc, out = run(
        "$ErrorActionPreference='Stop'\n"
        "Expand-Archive -LiteralPath '%s' -DestinationPath '%s' -Force\n"
        "Remove-Item -LiteralPath '%s'\n" % (dst, GUEST_CACHE, dst), POWERSHELL, 600)
    if rc != 0:
        return False, "unpacking in the guest failed (rc=%s): %s" % (rc, " ".join(out.split())[:120])
    try:
        left = [p for p in missing if p not in cached()]
    except A.NoAnswer as e:
        return False, "cannot check the unpacked packages: %s" % e
    if left:
        return False, "unpacking in the guest failed: still missing %s" % ",".join(left)
    return True, "seeded %d: %s" % (len(missing), ",".join(missing))
# END_SEED


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--lock", default="pubspec.lock")
    ap.add_argument("--host-cache", default=os.environ.get("PUB_CACHE")
                    or os.path.expanduser("~/.pub-cache"))
    a = ap.parse_args()
    try:
        with open(a.lock, encoding="utf-8") as f:
            text = f.read()
        ok, msg = seed(text, a.host_cache)
    except (OSError, G.GuestError) as e:
        ok, msg = False, str(e)
    print("%s guest_pub_seed: %s" % ("OK" if ok else "FAIL", " ".join(msg.split())[:300]))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
