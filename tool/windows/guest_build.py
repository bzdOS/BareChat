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
#   --guest-dir: guest checkout directory, forward slashes; one permanent
#     directory by default (E:/bc-gb), so build caches survive between runs
#   --clean: empty build\\ and the flutter cache first (cold build, strict
#     freshness); without it the build is incremental
#   --verify-only: no push/build, only check the existing bundle against --rev
#   --core-store/--guest-store [--target]: prebuilt core to push; its id is
#     worked out from the sources of --rev (native/core_source_id.cmake) and
#     must be in the store; --core-id overrides it and is used as given
#   --webrtc-zip: guest path of libwebrtc-win-x64-release.zip (not in git);
#     copied into the tree when absent, verified by sha256, FAIL if neither
#     the tree nor this path has it
#   BC_GUEST_DOMAIN: env, required (see guest_agent.py)
# output:
#   last line `OK guest_build: sha=<12> exe=<path> sha256=<hex> zip=<path>
#   zip_sha256=<hex>` or
#   `FAIL guest_build: <reason>`; exit code 0/1
# sideEffects:
#   - pushes the tree and the core (see guest_push.py)
#   - with --clean only: deletes build\\ and .dart_tool\\flutter_build under --guest-dir
#   - runs tool/windows/build.ps1 -AllowUpToDate, then tool/windows/package.ps1
#     (zip written into --guest-dir)
#   - prints one `stage <name> started_at=<utc> seconds=<n>` line per stage,
#     and the `step <name> started_at=<utc> seconds=<n>` lines build.ps1
#     printed for the sub-steps of the build stage (plus flutter's own
#     `flutter phase: Building Windows application... NNs` line)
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
import hashlib
import io
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
from datetime import datetime, timezone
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
DEFAULT_CORE_STORE = "/opt/barechat-core/store"
DEFAULT_GUEST_STORE = "E:/bc-store"
DEFAULT_WEBRTC_ZIP = DEFAULT_GUEST_STORE + "/libwebrtc-win-x64-release.zip"
# where the zip lay before the store moved to E:; read as a fallback source only
LEGACY_WEBRTC_ZIP = "C:\\bc-store\\libwebrtc-win-x64-release.zip"


# CONTRACT: fn -> fn() ; a guest agent that says "not available for now" is
# asked again (up to 5 tries, 10 s apart) because that answer comes while the
# guest is only busy; every call it wraps is safe to repeat
def retry_busy(fn):
    for attempt in range(5):
        try:
            return fn()
        except G.GuestError as e:
            if "not available for now" not in str(e) or attempt == 4:
                raise
            time.sleep(10)


# CONTRACT: script -> (rc, text) with the build output tail kept
def ps(script, timeout=1800):
    return retry_busy(lambda: G.guest_ps(script, timeout))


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
        f"$old = {G.ps_quote(LEGACY_WEBRTC_ZIP)}\n"
        "if (Test-Path -LiteralPath $t) { Write-Output 'WEBRTC|present'; exit 0 }\n"
        # the store moved off C: (only read there, never written)
        "if ($s -and -not (Test-Path -LiteralPath $s) -and (Test-Path -LiteralPath $old)) { $s = $old }\n"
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
def parse_verify(text, run_start, sha12, allow_reuse=False):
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
    reused = False
    if (not ok and allow_reuse and mt.get(F.EXE) is not None and not fresh):
        # Incremental run over unchanged inputs: nothing was written. The
        # witness is then the revision inside app.so (checked below), which
        # an old exe of another revision cannot have.
        ok, reused = True, True
    if not ok:
        return False, why, ""
    # After a clean the directory was empty: both files must be new.
    for name in () if (allow_reuse) else (F.EXE, "data/app.so"):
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
    return True, ("ok, reused (inputs unchanged)" if reused else "ok"), sha
# END_PARSE_VERIFY


# CONTRACT: (dir) -> script running package.ps1 over the Release bundle
def package_script(gdir):
    return (
        "$ErrorActionPreference='Stop'\n"
        f"& {G.ps_quote(gdir + chr(92) + 'tool' + chr(92) + 'windows' + chr(92) + 'package.ps1')} "
        f"-ReleaseDir {G.ps_quote(gdir + chr(92) + REL)} -OutDir {G.ps_quote(gdir)}\n"
        "exit $LASTEXITCODE\n")


# CONTRACT: package.ps1 output -> (zip path with forward slashes, sha256) or None
def parse_package(text):
    zp = sh = ""
    for line in text.lstrip("\ufeff").splitlines():
        line = line.strip()
        if line.startswith("Archive: "):
            zp = line[len("Archive: "):].replace("\\", "/")
        elif line.startswith("SHA256: "):
            sh = line[len("SHA256: "):].strip()
    return (zp, sh) if zp and re.fullmatch(r"[0-9a-f]{64}", sh) else None


# START_PUBLISH_LATEST
# purpose: Put the zip of the newest build into ONE host directory, replacing
#   whatever was there, with a file saying where it came from.
# input: dest dir (a symlink is replaced by a real directory), zip bytes,
#   zip name, sha12 of the revision, build time (aware UTC)
# output: path of the origin file; the directory holds exactly the zip and it
# postconditions: the zip on disk is read back and its sha256 compared; the
#   old content is removed only after the new directory is complete
# sideEffects: [writes and removes under the parent of dest]
# tags: [io]
def publish_latest(dest, blob, zip_name, sha12, built):
    dest = dest.rstrip("/")
    tmp = dest + ".new"
    shutil.rmtree(tmp, ignore_errors=True)
    os.makedirs(tmp)
    digest = hashlib.sha256(blob).hexdigest()
    with open(os.path.join(tmp, zip_name), "wb") as f:
        f.write(blob)
    with open(os.path.join(tmp, zip_name), "rb") as f:
        if hashlib.sha256(f.read()).hexdigest() != digest:
            raise G.GuestError("zip differs after writing on the host")
    origin = os.path.join(tmp, "ORIGIN.txt")
    with open(origin, "w") as f:
        f.write(f"sha={sha12}\nbuilt_utc={built.strftime('%Y-%m-%dT%H:%M:%SZ')}\n"
                f"zip={zip_name}\nzip_sha256={digest}\n")
    if os.path.islink(dest):
        os.unlink(dest)
    elif os.path.isdir(dest):
        old = dest + ".old"
        shutil.rmtree(old, ignore_errors=True)
        os.rename(dest, old)
        shutil.rmtree(old)
    os.rename(tmp, dest)
    return os.path.join(dest, "ORIGIN.txt")
# END_PUBLISH_LATEST


# CONTRACT: (name, started_at, seconds) -> the one journal line of a stage
def stage_line(name, started_at, seconds):
    return (f"stage {name} started_at="
            f"{started_at.strftime('%Y-%m-%dT%H:%M:%SZ')} seconds={seconds:.1f}")


# CONTRACT: guest output of build.ps1 (text) -> the sub-step lines to journal
#   `step <snake_name> started_at=<UTC Z> seconds=<d.d>` lines are returned as
#   they are; flutter's `flutter phase: Building Windows application... 83.2s`
#   line comes back without the guest clock prefix. Anything else is dropped.
STEP_LINE_RE = re.compile(
    r"^step [a-z][a-z0-9_]* started_at=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ "
    r"seconds=\d+\.\d$")
PHASE_LINE_RE = re.compile(r"flutter phase: (Building Windows application\.\.\.\s+[\d.,]+\s*m?s)")


def parse_step_lines(text):
    out = []
    for raw in (text or "").splitlines():
        line = raw.strip()
        if STEP_LINE_RE.match(line):
            out.append(line)
            continue
        m = PHASE_LINE_RE.search(line)
        if m:
            out.append("flutter phase: " + m.group(1))
    return out


def timed(name, fn):
    started = datetime.now(timezone.utc)
    t0 = time.monotonic()
    try:
        return fn()
    finally:
        print(stage_line(name, started, time.monotonic() - t0), flush=True)


def default_publish_dir(repo):
    """.bundles/windows-release-latest in the parent of the shared git dir."""
    out = subprocess.run(["git", "-C", repo, "rev-parse", "--path-format=absolute",
                          "--git-common-dir"], capture_output=True, text=True,
                         check=True).stdout.strip()
    return os.path.join(os.path.dirname(out.rstrip("/")), ".bundles",
                        "windows-release-latest")


# START_CORE_ID
# purpose: Work out the Rust core's source id of one revision with the very
#   rule the build uses (native/core_source_id.cmake), and require that the
#   store holds a core with that id.
# rationale: the rule is run, not copied: the revision's own cmake script runs
#   over the revision's own sources, so the two cannot drift apart.
# input: repo (git dir), commit (full sha), core_store, target
# output: core_source_id -> 64 hex; require_core -> the id directory in the
#   store or GuestError naming the command that builds the missing core
# sideEffects: [core_source_id makes a temporary directory and removes it]
# tags: [io]
# usedBy: [run_build]
CORE_SOURCE_DIRS = ("native/barechat_core", "native/ffi-core", "native/vendor")
CORE_ID_SCRIPT = "native/core_source_id.cmake"


# CONTRACT: (repo, commit) -> the directories `set(_dirs ...)` of the commit's own core_source_id.cmake; GuestError if absent
def core_source_dirs(repo, commit):
    """Single source of truth for which tree directories the core id hashes."""
    try:
        text = P.git(repo, "show", f"{commit}:{CORE_ID_SCRIPT}").decode()
    except subprocess.CalledProcessError:
        raise G.GuestError(f"{CORE_ID_SCRIPT} not found at {commit[:8]}")
    m = re.search(r"^\s*set\(\s*_dirs\s+([^)]*)\)", text, re.M)
    dirs = m.group(1).split() if m else []
    if not dirs:
        raise G.GuestError(f"no set(_dirs ...) in {CORE_ID_SCRIPT} at "
                           f"{commit[:8]}")
    return dirs


def core_source_id(repo, commit):
    blob = P.git(repo, "archive", "--format=tar", commit, CORE_ID_SCRIPT,
                 *CORE_SOURCE_DIRS)
    with tempfile.TemporaryDirectory(prefix="core-id-") as tmp:
        with tarfile.open(fileobj=io.BytesIO(blob), mode="r:") as tf:
            if hasattr(tarfile, "data_filter"):
                tf.extractall(tmp, filter="data")
            else:
                tf.extractall(tmp)
        try:
            out = subprocess.run(
                ["cmake", f"-DROOT={tmp}", "-P",
                 os.path.join(tmp, CORE_ID_SCRIPT)],
                capture_output=True, text=True)
        except FileNotFoundError:
            raise G.GuestError("cmake is needed to work out the core id; "
                               "install it or pass --core-id")
    m = re.search(r"^core-source-id ([0-9a-f]{64})$", out.stdout, re.M)
    if out.returncode != 0 or not m:
        raise G.GuestError("cannot work out the core id of the revision: "
                           + (out.stderr or out.stdout).strip()[-300:])
    return m.group(1)


def require_core(core_store, target, core_id):
    path = os.path.join(core_store, "core", target, core_id)
    if not os.path.isdir(path):
        raise G.GuestError(
            f"no core with id {core_id} for {target} in {core_store}; build it "
            f"from a checkout of the revision with: scripts/build-core.sh "
            f"{target} --candidate")
    return path
# END_CORE_ID


# CONTRACT: (core summary, tree summary) of the two pushes -> True when the
# guest already held every input: no core file and no tree file was pushed
def inputs_unchanged(core, tree):
    return bool(re.search(r"\(0 pushed,", core or "")
                and re.search(r" 0 changed/", tree or "")
                and not re.search(r", [1-9]\d* stale removed", tree or ""))


# START_GUEST_BUILD_MAIN
# purpose: push, clean, build in the guest, verify the output files.
# output: never returns; one verdict line, exit 0/1
# sideEffects: [see module header]
# tags: [io]
# usedBy: [operators]
def make_parser():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--repo", default=os.path.join(HERE, "..", ".."))
    ap.add_argument("--rev", required=True)
    ap.add_argument("--guest-dir", default="E:/bc-gb",
                    help="permanent guest build directory on disk E: "
                         "(default E:/bc-gb; C: has too little space)")
    ap.add_argument("--publish-dir", "--host-dest", dest="publish_dir",
                    default=None,
                    help="host directory that receives the zip, replacing "
                         "the previous one ('' = do not copy to the host); default: "
                         ".bundles/windows-release-latest next to the shared "
                         "git directory of --repo, never inside a worktree")
    ap.add_argument("--clean", action="store_true",
                    help="cold build: empty build\\ and the flutter cache first")
    ap.add_argument("--verify-only", action="store_true",
                    help="only check the existing bundle against --rev")
    ap.add_argument("--core-store", default=DEFAULT_CORE_STORE)
    ap.add_argument("--core-id", default=None,
                    help="override: core id to push; default is worked out "
                         "from the sources of --rev")
    ap.add_argument("--guest-store", default=DEFAULT_GUEST_STORE)
    ap.add_argument("--webrtc-zip", default=DEFAULT_WEBRTC_ZIP,
                    help="guest path of libwebrtc-win-x64-release.zip, copied "
                         "into the tree when absent (it is not in git)")
    ap.add_argument("--target", default="x86_64-pc-windows-gnu")
    ap.add_argument("--timeout", type=int, default=5400)
    return ap


def build_failure(rc, text):
    """Dump the last 60 non-empty build.ps1 lines to stdout (host build.log)
    and return the GuestError message: up to 3 "FAIL:" lines plus the last
    line, capped at 400 chars; without a FAIL: line the last 3 lines.
    rc == 0: print nothing, return None."""
    if rc == 0:
        return None
    lines = [l.rstrip() for l in (text or "").splitlines() if l.strip()]
    for l in lines[-60:]:
        print("build.ps1| " + l, flush=True)
    fails = [l.strip() for l in lines if "FAIL:" in l][:3]
    if fails:
        tail = " | ".join(fails + [lines[-1].strip()])
        return f"build.ps1 exit {rc}: {tail[:400]}"
    tail = " | ".join((text or "").strip().splitlines()[-3:])
    return f"build.ps1 exit {rc}: {tail[-300:]}"


def run_build(a, info=None):
    # info, when given, receives commit, zip (guest path), zip_sha256
    info = {} if info is None else info
    if a.publish_dir is None:
        a.publish_dir = default_publish_dir(a.repo)
    gdir = a.guest_dir.replace("/", "\\").rstrip("\\")
    gstore = a.guest_store.replace("/", "\\").rstrip("\\")
    try:
        commit = P.git(a.repo, "rev-parse", "--verify",
                       a.rev + "^{commit}").decode().strip()
    except subprocess.CalledProcessError:
        raise G.GuestError(f"revision {a.rev} not found in {a.repo}")
    sha12 = commit[:12]
    info["commit"] = commit
    pushed = {}
    if not a.verify_only:
        if not a.core_id:
            a.core_id = core_source_id(a.repo, commit)
            require_core(a.core_store, a.target, a.core_id)
        prune = core_source_dirs(a.repo, commit)
        def push():
            pushed["core"] = P.push_core(SimpleNamespace(
                core_store=a.core_store, core_id=a.core_id, target=a.target,
                guest_store=gstore))
            print(pushed["core"])
            pushed["tree"] = P.push_tree(SimpleNamespace(
                repo=a.repo, rev=commit, guest_dir=gdir, paths=[],
                prune=prune))
            print(pushed["tree"])
        timed("deliver", lambda: retry_busy(push))
    if not a.verify_only:
        rc, text = ps(webrtc_script(gdir, a.webrtc_zip.replace("/", "\\")), 600)
        ok, why = parse_webrtc(text, a.webrtc_zip)
        if rc != 0 or not ok:
            raise G.GuestError(why if rc == 0 else
                               f"libwebrtc stage failed ({rc}): " + text.strip()[-200:])
        print(why)
    start = guest_now()
    if a.clean:
        rc, text = timed("clean", lambda: ps(clean_script(gdir), 300))
        if rc != 0:
            raise G.GuestError(f"cannot clear build output and flutter cache ({rc}): "
                               + text.strip()[-200:])

    def build():
        return ps(
        f"& {G.ps_quote(gdir + chr(92) + 'tool' + chr(92) + 'windows' + chr(92) + 'build.ps1')} "
        f"-WorkDir {G.ps_quote(gdir)} -Configuration Release "
        f"-CoreStore {G.ps_quote(gstore)} "
            f"-ExtraBuildArgs {G.ps_quote('--dart-define=BARECHAT_BUILD_ID=' + sha12)}"
            + ("" if a.clean else " -AllowUpToDate") + "\n"
            "exit $LASTEXITCODE\n", a.timeout)
    skip = False
    if not a.verify_only and not a.clean and inputs_unchanged(
            pushed.get("core"), pushed.get("tree")):
        # Nothing was pushed, so the tree is the revision and the core is
        # the stored one. If the bundle already carries this revision
        # (witness inside app.so), flutter has nothing to add: do not run
        # the ~100 s of tool start-up, pub get and msbuild checks for it.
        rc, text = timed("preverify", lambda: ps(verify_script(gdir, sha12), 600))
        if rc == 0:
            skip, _why, _sha = parse_verify(text, start, sha12, allow_reuse=True)
        if skip:
            print("build skipped: no input changed and the bundle already "
                  f"carries revision {sha12}")
    if a.verify_only or skip:
        rc, text = 0, ""
    else:
        rc, text = timed("build", build)
        for line in parse_step_lines(text):
            print(line, flush=True)
    if rc != 0:
        raise G.GuestError(build_failure(rc, text))
    rc, text = timed("verify", lambda: ps(verify_script(gdir, sha12), 600))
    if rc != 0:
        raise G.GuestError(f"verify script failed ({rc}): "
                           + text.strip()[-200:])
    ok, why, sha = parse_verify(text, start, sha12, allow_reuse=not a.clean)
    if not ok:
        raise G.GuestError(why)
    exe = (gdir + "\\" + REL + "\\barechat.exe").replace("\\", "/")
    if a.verify_only:
        return True, f"sha={sha12} exe={exe} sha256={sha} ({why})"
    rc, text = timed("package", lambda: ps(package_script(gdir), 900))
    pk = parse_package(text) if rc == 0 else None
    if not pk:
        raise G.GuestError(f"package.ps1 failed ({rc}): " + text.strip()[-200:])
    info["zip"], info["zip_sha256"] = pk
    where = ""
    if a.publish_dir:
        def fetch():
            blob = G.guest_read(pk[0].replace("/", "\\"))
            if hashlib.sha256(blob).hexdigest() != pk[1]:
                raise G.GuestError("zip read from the guest does not match "
                                   "the sha256 package.ps1 reported")
            return publish_latest(a.publish_dir, blob, pk[0].rsplit("/", 1)[1],
                                  sha12, datetime.now(timezone.utc))
        where = " host=" + os.path.dirname(timed("fetch", fetch))
    return True, (f"sha={sha12} exe={exe} sha256={sha} zip={pk[0]} "
                  f"zip_sha256={pk[1]}{where} ({why})")


def main():
    a = make_parser().parse_args()
    G.run(NAME, lambda: run_build(a))
# END_GUEST_BUILD_MAIN


if __name__ == "__main__":
    main()
