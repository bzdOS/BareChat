#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_RETENTION_MODULE
# MODULE: guest_retention.py
# purpose: Keep only the latest build material on the guest: list, and with
#   --apply delete, the other top-level C:\bc-* directories, the
#   Temp\bc-guest\input* leftovers, and old per-source-id cores under
#   C:\bc-store\core\<target> (the newest STORE_KEEP per target stay;
#   C:\bc-store itself is never deleted), and old build-hash directories under
#   E:\bc-gb\.dart_tool\flutter_build (the newest FLUTTER_BUILD_KEEP stay;
#   E:\bc-gb, E:\bc-gb\.dart_tool and the flutter_build root are never
#   deleted, nothing else on E: is touched). The build tree lives on E: (disk
#   "build", 40 GB); C:\bc-gb is a junction to E:\bc-gb and stays protected
#   too (deleting through the junction would wipe E:\bc-gb).
# intent: Dry run by default. Deletion goes by exact paths taken from the same
#   list, never by a mask, and every path is checked against the allowed
#   roots and the keep list right before it is deleted. The only path class
#   ever deleted inside the protected C:\bc-store is exactly
#   C:\bc-store\core\<target>\<id> (two segments under the store root); the
#   only one inside the protected E:\bc-gb is exactly
#   E:\bc-gb\.dart_tool\flutter_build\<name> (one segment under that root);
#   C:\bc-gb\... paths are never deletable.
# input:
#   [--candidate NAME ...]  directory names under C:\ kept as the current candidate
#   [--keep NAME ...]       directory names kept because latest refers to them
#   [--apply]               delete; without it nothing is changed
#   [--state FILE]          JSON file with consecutive-lock tick counts per path
#                           (push_build passes one under its own state dir)
#   BC_GUEST_DOMAIN: env, required
# output:
#   dry run: one line per candidate `<bytes> <path>`, then
#     `DRY guest_retention: n=<N> bytes=<B>`
#   apply: `OK guest_retention: removed=<N> freed=<B>` or
#     `FAIL guest_retention: <path> left`; exit 0/1; or, when every leftover is
#     a sharing violation locked for at most MAX_LOCK_TICKS consecutive runs,
#     `SKIPPED guest_retention: <path> locked (<reason>) tick=<n>; ...`, exit 2
# sideEffects:
#   - with --apply: removes the listed directories and files in the guest,
#     including old hash directories under E:\bc-gb\.dart_tool\flutter_build
# usedBy: [operators, build runners]
# END_GUEST_RETENTION_MODULE
"""Guest retention: only latest, the candidate and the permanent dirs stay."""
import argparse
import base64
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

NAME = "guest_retention"

# Never deleted, whatever the arguments. Kept apart from the candidate list.
PROTECTED = ("C:\\bc-gb", "E:\\bc-gb", "C:\\bc-store", "C:\\bc-04", "C:\\tree",
             "C:\\store")
# A sharing violation (e.g. a Defender scan holding a handle) is SKIPPED, not
# FAIL, until the same path has been locked for more than this many
# consecutive runs.
MAX_LOCK_TICKS = 3
SKIPPED_EXIT = 2
SHARING_HRESULT = "hresult=0x80070020"
# Text markers are only a fallback: the message is localized (ru-RU guest).
SHARING_MARKERS = ("being used by another process", "sharing violation",
                   "0x80070020", "используется другим процессом")
POWERSHELL = "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"
# Windows CreateProcess command line limit is 32767 characters; keep margin
# for the fixed arguments.
MAX_ENCODED = 30000
BUILD_ROOT = "C:\\"
BUILD_PREFIX = "bc-"
TEMP_ROOT = "C:\\Windows\\Temp\\bc-guest"
TEMP_PREFIX = "input"
STORE_ROOT = "C:\\bc-store\\core"
# Old per-source-id cores are the only thing ever deleted inside C:\bc-store:
# every run pushes its own core fresh, so the newest STORE_KEEP per target is
# generous headroom and the store stops growing without bound.
STORE_KEEP = 3
# Every build of a new commit makes a new hash directory (~114 MB) here and
# nothing else removes them; the guest disk filled up. Newest FLUTTER_BUILD_KEEP
# by LastWriteTime stay. Only direct children of this root are ever deleted.
FLUTTER_BUILD_ROOT = "E:\\bc-gb\\.dart_tool\\flutter_build"
FLUTTER_BUILD_KEEP = 3

LIST_SCRIPT = r"""
$ErrorActionPreference = 'Continue'
function Sz($p) {
  $s = (Get-ChildItem -LiteralPath $p -Recurse -Force -File -ErrorAction SilentlyContinue |
        Measure-Object -Property Length -Sum).Sum
  if ($null -eq $s) { 0 } else { [int64]$s }
}
# a junction (C:\bc-gb -> E:\bc-gb) is not listed: sizing it would walk the
# whole build tree on E: every run, and a protected link is never deleted
Get-ChildItem -Path 'C:\bc-*' -Directory -Force -ErrorAction SilentlyContinue |
  Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
  ForEach-Object { 'ITEM|' + $_.FullName + '|' + (Sz $_.FullName) }
Get-ChildItem -Path 'C:\Windows\Temp\bc-guest\input*' -Force -ErrorAction SilentlyContinue |
  ForEach-Object {
    if ($_.PSIsContainer) { $n = Sz $_.FullName } else { $n = [int64]$_.Length }
    'ITEM|' + $_.FullName + '|' + $n
  }
Get-ChildItem -Path 'C:\bc-store\core\*\*' -Directory -Force -ErrorAction SilentlyContinue |
  ForEach-Object { 'STOREITEM|' + $_.FullName + '|' + (Sz $_.FullName) + '|' + $_.LastWriteTime.ToString('s') }
Get-ChildItem -LiteralPath 'E:\bc-gb\.dart_tool\flutter_build' -Directory -Force -ErrorAction SilentlyContinue |
  ForEach-Object { 'FBITEM|' + $_.FullName + '|' + (Sz $_.FullName) + '|' + $_.LastWriteTime.ToString('s') }
"""

DELETE_SCRIPT = r"""
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
foreach ($p in @(@PATHS@)) {
  $why = ""
  for ($try = 1; $try -le 3; $try++) {
    $e = $null
    Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue -ErrorVariable e
    if (-not (Test-Path -LiteralPath $p)) { break }
    if ($e -and $e.Count -gt 0) {
      $ex = $e[0].Exception
      $hr = $ex.HResult
      if ($ex.InnerException) { $hr = $hr, $ex.InnerException.HResult }
      $hrs = ($hr | ForEach-Object { 'hresult=0x{0:X8}' -f $_ }) -join ' '
      $why = (([string]$e[0]) -replace "[\r\n|]+", " ") + ' ' + $hrs
    }
    if ($try -lt 3) { Start-Sleep -Seconds 3 }
  }
  if (Test-Path -LiteralPath $p) { 'LEFT|' + $p + '|' + $why } else { 'GONE|' + $p }
}
"""


def _norm(path):
    return path.replace("/", "\\").rstrip("\\").lower()


def encode_script(script):
    """PowerShell text -> base64 of UTF-16LE for -EncodedCommand."""
    return G.encode_ps(script)


# CONTRACT: PowerShell text -> guest-exec -EncodedCommand (no guest file is
#   written; the disk may be full) -> (exit code, captured stdout text)
def run_ps(script, timeout=600):
    enc = encode_script(script)
    if len(enc) > MAX_ENCODED:
        raise G.GuestError(f"script too long for a command line: {len(enc)}")
    return G.run_encoded_ps(script, POWERSHELL, timeout)


def chunk_paths(paths):
    """Split paths into groups whose delete script fits one command line."""
    groups, cur = [], []
    for p in paths:
        trial = cur + [p]
        script = DELETE_SCRIPT.replace(
            "@PATHS@", ", ".join(G.ps_quote(x) for x in trial))
        if cur and len(encode_script(script)) > MAX_ENCODED:
            groups.append(cur)
            cur = [p]
        else:
            cur = trial
    if cur:
        groups.append(cur)
    return groups


def is_protected(path):
    """True for a protected path or anything inside one."""
    p = _norm(path)
    return any(p == _norm(q) or p.startswith(_norm(q) + "\\")
               for q in PROTECTED)


def keep_set(candidates, keeps):
    """Lower-cased full paths that must never be deleted."""
    names = list(candidates) + list(keeps)
    return {_norm(p) for p in PROTECTED} | {
        _norm(BUILD_ROOT + n) for n in names}


def allowed(path):
    """True for a direct child of an allowed root with the allowed prefix."""
    p = _norm(path)
    for root, prefix in ((BUILD_ROOT, BUILD_PREFIX), (TEMP_ROOT, TEMP_PREFIX)):
        r = _norm(root) + "\\"
        if p.startswith(r):
            rest = p[len(r):]
            if rest.startswith(prefix) and "\\" not in rest and \
                    ".." not in rest:
                return True
    return False


def check_deletable(path, keep):
    """Raise unless path may be deleted."""
    if is_store_core(path):
        return  # the only deletion carved out of the protected C:\\bc-store
    if is_flutter_build_dir(path):  # the only one carved out of E:\\bc-gb
        if _norm(path) in keep:
            raise G.GuestError(f"refusing {path}: protected")
        return
    if is_protected(path):
        raise G.GuestError(f"refusing {path}: protected")
    if not allowed(path):
        raise G.GuestError(f"refusing {path}: outside the allowed roots")
    if _norm(path) in keep:
        raise G.GuestError(f"refusing {path}: protected")


def select(items, keep):
    """items: [(path, size)] -> those that are allowed and not kept."""
    return [(p, s) for p, s in items
            if allowed(p) and not is_protected(p) and _norm(p) not in keep]


def parse_listing(text):
    out, store, fb = [], [], []
    for line in text.splitlines():
        if line.startswith("ITEM|"):
            _, path, size = line.strip().split("|", 2)
            out.append((path, int(size)))
        elif line.startswith("STOREITEM|"):
            _, path, size, mtime = line.strip().split("|", 3)
            store.append((path, int(size), mtime))
        elif line.startswith("FBITEM|"):
            _, path, size, mtime = line.strip().split("|", 3)
            fb.append((path, int(size), mtime))
    return out, store, fb


def is_store_core(path):
    """True for exactly C:\\bc-store\\core\\<target>\\<id>: two segments under
    the store root, nothing deeper. Anything else inside C:\\bc-store stays."""
    parts = _norm(path).split("\\")
    return len(parts) == 5 and "\\".join(parts[:3]) == _norm(STORE_ROOT)


def is_flutter_build_dir(path):
    """True for exactly E:\\bc-gb\\.dart_tool\\flutter_build\\<name>: one
    non-empty segment under the root, no '..', no wildcard characters."""
    p = _norm(path)
    root = _norm(FLUTTER_BUILD_ROOT) + "\\"
    if not p.startswith(root):
        return False
    name = p[len(root):]
    return bool(name) and "\\" not in name and ".." not in name and \
        not any(c in name for c in "*?[]")


def select_flutter_build(fb, keep=FLUTTER_BUILD_KEEP):
    """fb: [(path, size, mtime)] -> (todo [(path, size)] oldest first,
    kept: set of lower-cased paths of the newest `keep`)."""
    fb = [x for x in fb if is_flutter_build_dir(x[0])]
    fb.sort(key=lambda x: (x[2], x[0].lower()), reverse=True)
    return ([(p, s) for p, s, _ in reversed(fb[keep:])],
            {_norm(p) for p, _, _ in fb[:keep]})


def select_store(store, keep=STORE_KEEP):
    """store: [(path, size, mtime)] -> [(path, size)] old per-target source-id
    dirs, oldest first; the newest `keep` per target stay."""
    by_target = {}
    for path, size, mtime in store:
        parts = path.rstrip("\\").split("\\")
        by_target.setdefault(parts[-2].lower(), []).append(
            (mtime, parts[-1].lower(), path, size))
    todo = []
    for lst in by_target.values():
        lst.sort(reverse=True)
        todo.extend((path, size) for _, _, path, size in lst[keep:])
    return todo


def is_sharing_violation(why):
    w = why.lower()
    if SHARING_HRESULT in w:
        return True
    return any(m in w for m in SHARING_MARKERS)


def load_ticks(path):
    if not path:
        return {}
    try:
        with open(path) as f:
            d = json.load(f)
        return {str(k): int(v) for k, v in d.items()}
    except (OSError, ValueError, AttributeError):
        return {}


def save_ticks(path, ticks):
    if path:
        with open(path, "w") as f:
            json.dump(ticks, f)


def classify_left(lefts, old_ticks):
    """lefts: [(path, why)] -> (hard, skipped, new_ticks).
    hard: [(path, why)] FAIL; skipped: [(path, why, tick)]; new_ticks keeps
    only the paths locked in this run, so a cleared lock resets its count."""
    hard, skipped, new = [], [], {}
    for p, why in lefts:
        if not is_sharing_violation(why):
            hard.append((p, why))
            continue
        n = old_ticks.get(p, 0) + 1
        new[p] = n
        if n > MAX_LOCK_TICKS:
            hard.append((p, f"{why} (locked {n} consecutive runs)"))
        else:
            skipped.append((p, why, n))
    return hard, skipped, new


def parse_args(argv):
    ap = argparse.ArgumentParser(prog=NAME, description=__doc__)
    ap.add_argument("--candidate", action="append", default=[])
    ap.add_argument("--keep", action="append", default=[])
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--state", default="")
    return ap.parse_args(argv)


def main(argv=None):
    args = parse_args(sys.argv[1:] if argv is None else argv)

    def go():
        keep = keep_set(args.candidate, args.keep)
        rc, text = run_ps(LIST_SCRIPT, timeout=600)
        if rc != 0:
            raise G.GuestError(f"listing failed rc={rc}: {text[-200:]}")
        items, store_items, fb_items = parse_listing(text)
        fb_todo, fb_kept = select_flutter_build(fb_items)
        keep = keep | fb_kept
        todo = select(items, keep) + select_store(store_items) + fb_todo
        total = sum(s for _, s in todo)
        if not args.apply:
            for p, s in todo:
                print(f"{s} {p}")
            return True, f"n={len(todo)} bytes={total}", True
        if not todo:
            save_ticks(args.state, {})
            return True, "removed=0 freed=0", False
        gone, left = set(), {}
        for group in chunk_paths([p for p, _ in todo]):
            for p in group:   # right before this group goes to the guest
                check_deletable(p, keep)
            paths = ", ".join(G.ps_quote(p) for p in group)
            rc, text = run_ps(DELETE_SCRIPT.replace("@PATHS@", paths),
                              timeout=1800)
            gone |= {l[5:].strip() for l in text.splitlines()
                     if l.startswith("GONE|")}
            for l in text.splitlines():
                if l.startswith("LEFT|"):
                    parts = l.rstrip("\r\n").split("|", 2)
                    left[parts[1]] = parts[2] if len(parts) > 2 else ""
        lefts = [(p, left.get(p, "")) for p, _ in todo if p not in gone]
        hard, skipped, ticks = classify_left(lefts, load_ticks(args.state))
        save_ticks(args.state, ticks)
        if hard:
            return False, "; ".join(
                f"{p} left: {w}" if w else f"{p} left" for p, w in hard), False
        if skipped:
            return None, "; ".join(
                f"{p} locked ({w}) tick={n}" for p, w, n in skipped), False
        return True, f"removed={len(todo)} freed={total}", False

    try:
        ok, text, dry = go()
    except G.GuestError as exc:
        G.finish(False, NAME, str(exc))
    if dry:
        print(f"DRY {NAME}: {text}")
        sys.exit(0)
    if ok is None:
        print(f"SKIPPED {NAME}: {text}")
        sys.exit(SKIPPED_EXIT)
    G.finish(ok, NAME, text)


if __name__ == "__main__":
    main()
