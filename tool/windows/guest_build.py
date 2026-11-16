#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_BUILD_MODULE
# MODULE: guest_build.py
# purpose: Build a Release bundle of one git revision in the Windows guest and
#   prove the exe that came out is that revision's and was made by this run.
# intent: A guest build used to be several hand steps (push, clean, build.ps1,
#   look at the log). The log is not evidence: this command checks what is in
#   the files, namely the revision's short sha inside the Dart snapshot and
#   file times after the run started, and prints one verdict line.
# input:
#   --rev/--repo: git revision (sha or ref) and git dir, tree read from objects
#   --guest-dir: guest checkout directory, forward slashes
#   --core-store/--core-id/--guest-store [--target]: prebuilt core to push
#   --webrtc-zip: guest path of libwebrtc-win-x64-release.zip (not in git);
#     copied into the tree when absent, verified by sha256, FAIL if neither
#     the tree nor this path has it
#   BC_GUEST_DOMAIN: env, required (see guest_agent.py)
# output:
#   last line `OK guest_build: sha=<12> exe=<path> sha256=<hex>` or
#   `FAIL guest_build: <reason>`; exit code 0/1
# sideEffects:
#   - pushes the tree and the core (see guest_push.py)
#   - deletes build\\ and .dart_tool\\flutter_build under --guest-dir in the guest
#   - runs tool/windows/build.ps1 in the guest (long: tens of minutes)
# usedBy: [operators, build runners]
# END_GUEST_BUILD_MODULE
"""Build a Release bundle of one revision in the guest and verify it.

  guest_build.py --rev <sha|ref> --guest-dir C:/tree \\
      --core-store STORE --core-id ID --guest-store C:/store \\
      --webrtc-zip C:/store/libwebrtc-win-x64-release.zip

Steps: push tree and core (guest_push), read the guest clock, delete the
Release output directory, run tool/windows/build.ps1 -Configuration Release
with --dart-define=BARECHAT_BUILD_ID=<sha12>, then check in the files: barechat.exe
and data\\app.so written after the start, barechat_core.dll present (the
directory was emptied, so it is this run's), and <sha12> found inside app.so
(kBuildId is a compile-time constant, so it lives in the snapshot, not in a
log). Guest paths on the command line use forward slashes.
"""
import argparse
import os
import re
import subprocess
import sys
from types import SimpleNamespace

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_push as P  # noqa: E402
import build_freshness as F  # noqa: E402

NAME = "guest_build"
WEBRTC_ZIP = ("third_party\\flutter_webrtc\\third_party\\downloads\\"
              "libwebrtc-win-x64-release.zip")
REL = "build\\windows\\x64\\runner\\Release"
HERE = os.path.dirname(os.path.abspath(__file__))


# CONTRACT: script -> (rc, text) with the build output tail kept
def ps(script, timeout=1800):
    return G.guest_ps(script, timeout)


# CONTRACT: guest -> its UTC clock as aware datetime
def guest_now():
    rc, text = ps("[Console]::Out.Write([DateTime]::UtcNow.ToString('o'))\n", 120)
    m = re.search(r"\d{4}-\d\d-\d\dT[\d:.]+(?:Z|[+-]\d\d:\d\d)*", text)
    if rc != 0 or not m:
        raise G.GuestError("cannot read guest clock: " + text.strip()[-200:])
    return F.parse_utc(m.group(0))


# CONTRACT: (dir, sha12) -> script printing M|name|iso, SHA|hex, DLL|0/1, MARK|0/1
def verify_script(gdir, sha12):
    rel = f"{gdir}\\{REL}"
    return (
        "$ErrorActionPreference='Stop'\n"
        f"$r = {G.ps_quote(rel)}\n"
        "foreach ($n in 'barechat.exe','data\\app.so',"
        "'data\\flutter_assets\\kernel_blob.bin') {\n"
        "  $f = Join-Path $r $n\n"
        "  if (Test-Path -LiteralPath $f) { Write-Output ('M|' + $n.Replace('\\','/')"
        " + '|' + (Get-Item -LiteralPath $f).LastWriteTimeUtc.ToString('o')) }\n"
        "  else { Write-Output ('M|' + $n.Replace('\\','/') + '|ABSENT') }\n"
        "}\n"
        "$exe = Join-Path $r 'barechat.exe'\n"
        "if (Test-Path -LiteralPath $exe) { Write-Output ('SHA|' + "
        "(Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLower()) }\n"
        "Write-Output ('DLL|' + [int](Test-Path -LiteralPath "
        "(Join-Path $r 'barechat_core.dll')))\n"
        "$so = Join-Path $r 'data\\app.so'\n"
        "$mark = 0\n"
        "if (Test-Path -LiteralPath $so) {\n"
        "  $b = [IO.File]::ReadAllBytes($so)\n"
        "  $t = [Text.Encoding]::GetEncoding(28591).GetString($b)\n"
        f"  if ($t.IndexOf({G.ps_quote(sha12)}, [StringComparison]::Ordinal) -ge 0)"
        " { $mark = 1 }\n"
        "}\n"
        "Write-Output ('MARK|' + $mark)\n")


# START_CLEAN_SCRIPT
# purpose: Script that empties the build output and the Flutter build cache of
#   one guest tree, and nothing outside it.
# rationale: with only the Release directory emptied, flutter's cache under
#   build\\ and .dart_tool\\flutter_build is still valid and data\\app.so is
#   copied from it with its old mtime, so a rebuild with no Dart change looks
#   like no build at all.
# tags: [computation]
# usedBy: [main]
CLEAN_DIRS = ("build", ".dart_tool\\flutter_build")


def clean_script(gdir):
    lines = ["$ErrorActionPreference='Stop'\n",
             f"$root = [IO.Path]::GetFullPath({G.ps_quote(gdir)}).TrimEnd('\\')\n"]
    for rel in CLEAN_DIRS:
        lines.append(
            f"$d = [IO.Path]::GetFullPath((Join-Path $root {G.ps_quote(rel)}))\n"
            "if (-not $d.StartsWith($root + '\\', "
            "[StringComparison]::OrdinalIgnoreCase)) { exit 2 }\n"
            "if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d "
            "-Recurse -Force }\n"
            "if (Test-Path -LiteralPath $d) { exit 3 }\n")
    return "".join(lines)
# END_CLEAN_SCRIPT


# START_WEBRTC_STAGE
# purpose: Make sure the vendored libwebrtc zip (not in git) is in the guest
#   tree, copying it from a guest path and proving the copy by sha256.
# input: gdir (guest tree), src (guest path of the zip or "")
# output: script printing WEBRTC|present, WEBRTC|copied|<sha256> or
#   WEBRTC|missing; and parse_webrtc turning that into (ok, text)
# tags: [computation]
# usedBy: [main]
def webrtc_script(gdir, src):
    target = f"{gdir}\\{WEBRTC_ZIP}"
    return (
        "$ErrorActionPreference='Stop'\n"
        f"$t = {G.ps_quote(target)}\n"
        f"$s = {G.ps_quote(src)}\n"
        "if (Test-Path -LiteralPath $t) { Write-Output 'WEBRTC|present'; exit 0 }\n"
        "if (-not $s -or -not (Test-Path -LiteralPath $s)) "
        "{ Write-Output 'WEBRTC|missing'; exit 0 }\n"
        "$null = New-Item -ItemType Directory -Force -Path (Split-Path $t)\n"
        "Copy-Item -LiteralPath $s -Destination $t -Force\n"
        "$a = (Get-FileHash -LiteralPath $s -Algorithm SHA256).Hash.ToLower()\n"
        "$b = (Get-FileHash -LiteralPath $t -Algorithm SHA256).Hash.ToLower()\n"
        "if ($a -ne $b) { Write-Output ('WEBRTC|mismatch|' + $a + '|' + $b); exit 0 }\n"
        "Write-Output ('WEBRTC|copied|' + $b)\n")


def parse_webrtc(text, src):
    for line in text.lstrip("\ufeff").splitlines():
        parts = line.strip().split("|")
        if parts[0] != "WEBRTC":
            continue
        if parts[1:2] == ["present"]:
            return True, "libwebrtc zip already in the tree"
        if parts[1:2] == ["copied"] and len(parts) == 3:
            return True, f"libwebrtc zip copied, sha256={parts[2]}"
        if parts[1:2] == ["mismatch"]:
            return False, "libwebrtc zip copy differs from its source (sha256)"
        if parts[1:2] == ["missing"]:
            what = f"source {src} not found" if src else "no --webrtc-zip given"
            return False, (
                f"libwebrtc zip is not in the tree ({WEBRTC_ZIP.replace(chr(92), '/')}) "
                f"and {what}; it is not in git, so build.ps1 would fail. Pass "
                "--webrtc-zip <guest path of libwebrtc-win-x64-release.zip>")
    return False, "libwebrtc check gave no verdict: " + text.strip()[-200:]
# END_WEBRTC_STAGE


# START_PARSE_VERIFY
# purpose: Turn the guest verify output into a verdict, with no I/O.
# input: text (guest output), run_start (aware UTC), sha12
# output: (ok, reason, exe_sha256)
# postconditions:
#   - ok only if build_freshness.judge says the exe and app.so were written
#     after run_start, the core dll exists and sha12 is inside app.so
# tags: [computation]
# usedBy: [main]
def parse_verify(text, run_start, sha12):
    mt, sha, dll, mark = {}, "", "0", "0"
    for line in text.lstrip("\ufeff").splitlines():
        parts = line.strip().split("|")
        if parts[0] == "M" and len(parts) == 3:
            mt[parts[1]] = None if parts[2] == "ABSENT" else F.parse_utc(parts[2])
        elif parts[0] == "SHA" and len(parts) == 2:
            sha = parts[1]
        elif parts[0] == "DLL" and len(parts) == 2:
            dll = parts[1]
        elif parts[0] == "MARK" and len(parts) == 2:
            mark = parts[1]
    ok, fresh, why = F.judge(mt, run_start)
    if not ok:
        return False, why, ""
    # The directory was emptied before the build: both files must be new.
    for name in (F.EXE, "data/app.so"):
        if name not in fresh:
            seen = mt.get(name)
            return False, (f"{name} was not written since the run started "
                           f"(mtime {seen.isoformat() if seen else 'absent'}, "
                           f"run start {run_start.isoformat()})"), ""
    if dll != "1":
        return False, "barechat_core.dll is missing from the bundle", ""
    if mark != "1":
        return False, (f"revision {sha12} is not inside data/app.so: the exe "
                       "is not this revision's"), ""
    if not sha:
        return False, "guest did not report the exe sha256", ""
    return True, "ok", sha
# END_PARSE_VERIFY


# START_GUEST_BUILD_MAIN
# purpose: push, clean, build in the guest, verify the output files.
# output: never returns; one verdict line, exit 0/1
# sideEffects: [see module header]
# tags: [io]
# usedBy: [operators]
def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--repo", default=os.path.join(HERE, "..", ".."))
    ap.add_argument("--rev", required=True)
    ap.add_argument("--guest-dir", required=True)
    ap.add_argument("--core-store", required=True)
    ap.add_argument("--core-id", required=True)
    ap.add_argument("--guest-store", required=True)
    ap.add_argument("--webrtc-zip", default="",
                    help="guest path of libwebrtc-win-x64-release.zip, copied "
                         "into the tree when absent (it is not in git)")
    ap.add_argument("--target", default="x86_64-pc-windows-gnu")
    ap.add_argument("--timeout", type=int, default=5400)
    a = ap.parse_args()
    gdir = a.guest_dir.replace("/", "\\").rstrip("\\")
    gstore = a.guest_store.replace("/", "\\").rstrip("\\")

    def go():
        try:
            commit = P.git(a.repo, "rev-parse", "--verify",
                           a.rev + "^{commit}").decode().strip()
        except subprocess.CalledProcessError:
            raise G.GuestError(f"revision {a.rev} not found in {a.repo}")
        sha12 = commit[:12]
        print(P.push_core(SimpleNamespace(
            core_store=a.core_store, core_id=a.core_id, target=a.target,
            guest_store=gstore)))
        print(P.push_tree(SimpleNamespace(
            repo=a.repo, rev=commit, guest_dir=gdir, paths=[])))
        rc, text = ps(webrtc_script(gdir, a.webrtc_zip.replace("/", "\\")), 600)
        ok, why = parse_webrtc(text, a.webrtc_zip)
        if rc != 0 or not ok:
            raise G.GuestError(why if rc == 0 else
                               f"libwebrtc stage failed ({rc}): " + text.strip()[-200:])
        print(why)
        start = guest_now()
        rc, text = ps(clean_script(gdir), 300)
        if rc != 0:
            raise G.GuestError(f"cannot clear build output and flutter cache ({rc}): "
                               + text.strip()[-200:])
        rc, text = ps(
            f"& {G.ps_quote(gdir + chr(92) + 'tool' + chr(92) + 'windows' + chr(92) + 'build.ps1')} "
            f"-WorkDir {G.ps_quote(gdir)} -Configuration Release "
            f"-CoreStore {G.ps_quote(gstore)} "
            f"-ExtraBuildArgs {G.ps_quote('--dart-define=BARECHAT_BUILD_ID=' + sha12)}\n"
            "exit $LASTEXITCODE\n", a.timeout)
        if rc != 0:
            tail = " | ".join(text.strip().splitlines()[-3:])
            raise G.GuestError(f"build.ps1 exit {rc}: {tail[-300:]}")
        rc, text = ps(verify_script(gdir, sha12), 600)
        if rc != 0:
            raise G.GuestError(f"verify script failed ({rc}): "
                               + text.strip()[-200:])
        ok, why, sha = parse_verify(text, start, sha12)
        if not ok:
            raise G.GuestError(why)
        exe = (gdir + "\\" + REL + "\\barechat.exe").replace("\\", "/")
        return True, f"sha={sha12} exe={exe} sha256={sha}"

    G.run(NAME, go)
# END_GUEST_BUILD_MAIN


if __name__ == "__main__":
    main()
