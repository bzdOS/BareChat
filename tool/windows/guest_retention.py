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
#   Profile volume (C:\ProfileDisk\Users\<user>): every run measures it
#   (`PROFILE` lines); --apply deletes entries directly inside
#   AppData\Local\Temp and AppData\Local\CrashDumps\*.dmp older than
#   PROFILE_MAX_AGE_HOURS. The Temp/CrashDumps dirs themselves are never
#   deleted, reparse points are skipped, locked entries are counted only.
#   Roaming volume (D:\Users\<user>, the Documents known-folder redirection
#   the core store lives in): every run lists it (`DUSER` lines); --apply
#   deletes a whole per-user dir only when its LastWriteTime is older than
#   ROAM_MAX_AGE_HOURS AND the name is not a live profile of the same
#   listing. A per-dir listing failure is counted (SKIPPROFILE), never
#   fatal; the listing still ends with its END| line.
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
#   every run: `PROFILE guest_retention: <user> free=<B> total=<B> temp=<B>
#     top=[<name>=<B>,...]` per profile dir; `WARN guest_retention: <user>
#     profile volume free=<B> < 1GiB` after cleanup (exit code unchanged)
#   apply: `OK guest_retention: removed=<N> freed=<B> temp_removed=<N>
#     temp_freed=<B> temp_locked=<N> temp_skipped=<N>` (the removed/freed
#     totals include the profile entries) or
#     `FAIL guest_retention: <path> left`; exit 0/1; or, when every leftover is
#     a sharing violation locked for at most MAX_LOCK_TICKS consecutive runs,
#     `SKIPPED guest_retention: <path> locked (<reason>) tick=<n>; ...`, exit 2
#   apply, a delete refused as "used by another process": once per run
#     G.reclaim_stale_handles() (agent handles leaked by a dead host process),
#     `RECLAIM guest_retention: closed N stale agent handles`, and one retry
#     of those paths; what is still locked ends as before
# sideEffects:
#   - with --apply: removes the listed directories and files in the guest,
#     including old hash directories under E:\bc-gb\.dart_tool\flutter_build
# usedBy: [operators, build runners]
# END_GUEST_RETENTION_MODULE
"""Guest retention: only latest, the candidate and the permanent dirs stay."""
import argparse
import base64
import datetime
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

NAME = "guest_retention"

# Never deleted, whatever the arguments. Kept apart from the candidate list.
PROTECTED = ("C:\\bc-gb", "E:\\bc-gb", "C:\\bc-store", "C:\\bc-04", "C:\\tree",
             "C:\\store", "E:\\bc-store", "E:\\bc-guest")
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
# Build material moved off C: (owner order 05.12): agent scratch and cores now
# live on E:. The old C: locations stay cleaned so C: gets freed.
TEMP_ROOT_E = "E:\\bc-guest\\tmp"
USERTEMP_E = "E:\\bc-guest\\usertemp"
TEMP_PREFIX = "input"
STORE_ROOT = "C:\\bc-store\\core"
STORE_ROOT_E = "E:\\bc-store\\core"
# Old per-source-id cores are the only thing ever deleted inside C:\bc-store:
# every run pushes its own core fresh, so the newest STORE_KEEP per target is
# generous headroom and the store stops growing without bound.
STORE_KEEP = 3
# Every build of a new commit makes a new hash directory (~114 MB) here and
# nothing else removes them; the guest disk filled up. Newest FLUTTER_BUILD_KEEP
# by LastWriteTime stay. Only direct children of this root are ever deleted.
FLUTTER_BUILD_ROOT = "E:\\bc-gb\\.dart_tool\\flutter_build"
FLUTTER_BUILD_KEEP = 3

PROFILE_USERS = "C:\\ProfileDisk\\Users"
PROFILE_MAX_AGE_HOURS = 6
PROFILE_TOP_MIN = 100 * 1024 * 1024
PROFILE_MIN_FREE = 1024 ** 3
# The scenario profiles' Documents known folder is redirected to a dedicated
# small volume (label "Roaming"): D:\Users\<user> holds the per-user Documents
# and the core store (barechat.db) lives there. Stale profile dirs of that
# volume are the only thing ever deleted under D:\Users: a dir whose
# LastWriteTime is older than ROAM_MAX_AGE_HOURS and whose name is not a live
# profile (seen under C:\ProfileDisk\Users in the same listing). The volume is
# small (2 GB) and 05.12's run filled it: an October profile sat at 2.2 GB and
# every sync round died on "crypto store database or disk is full".
ROAM_USERS_ROOT = "D:\\Users"
ROAM_MAX_AGE_HOURS = 336
_ROAM_ENTRY = re.compile(r"^d:\\users\\([^\\]+)$")
# C:\ProfileDisk\Users\<user>\AppData\Local\(Temp|CrashDumps)\<one name>
_PROFILE_ENTRY = re.compile(
    r"^c:\\profiledisk\\users\\([^\\]+)\\appdata\\local\\"
    r"(temp|crashdumps)\\([^\\]+)$")
_USERTEMP_ENTRY = re.compile(r"^e:\\bc-guest\\usertemp\\([^\\]+)$")

# Measures every profile dir (free/total of the volume holding it, Temp size,
# big top-level AppData dirs) and lists the direct children of Temp and the
# *.dmp files of CrashDumps with mtime and a reparse flag. @QUICK@ = $true
# only measures free/total (used again after the cleanup).
# The last statement prints END|: completeness of the output is decided by that
# line, never by the exit code (powershell -EncodedCommand exits 1 when the
# last statement before it hit an error, e.g. a missing CrashDumps dir).
PROFILE_SCRIPT = r"""
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
$quick = @QUICK@
function Sz($p) {
  $s = (Get-ChildItem -LiteralPath $p -Recurse -Force -File -ErrorAction SilentlyContinue |
        Measure-Object -Property Length -Sum).Sum
  if ($null -eq $s) { 0 } else { [int64]$s }
}
function IsLink($i) { [bool]($i.Attributes -band [IO.FileAttributes]::ReparsePoint) }
'NOW|' + (Get-Date).ToString('s')
if (-not $quick) {
  foreach ($i in @(Get-ChildItem -LiteralPath 'E:\bc-guest\usertemp' -Force -ErrorAction SilentlyContinue)) {
    $lnk = IsLink $i
    if ($lnk) { $n = 0 } elseif ($i.PSIsContainer) { $n = Sz $i.FullName } else { $n = [int64]$i.Length }
    'TEMPITEM|' + $i.FullName + '|' + $n + '|' + $i.LastWriteTime.ToString('s') + '|' + $(if ($lnk) { 'R' } else { '-' })
  }
}
$vols = @(Get-CimInstance Win32_Volume -ErrorAction SilentlyContinue | Where-Object { $_.Name })
foreach ($u in @(Get-ChildItem -LiteralPath 'C:\ProfileDisk\Users' -Directory -Force -ErrorAction SilentlyContinue)) {
  if (IsLink $u) { continue }
  try {
  $up = $u.FullName
  $vol = $vols | Where-Object { $up.StartsWith($_.Name, [StringComparison]::OrdinalIgnoreCase) } |
         Sort-Object { $_.Name.Length } -Descending | Select-Object -First 1
  if ($vol) { $free = [int64]$vol.FreeSpace; $total = [int64]$vol.Capacity }
  else { $d = Get-PSDrive C; $free = [int64]$d.Free; $total = [int64]($d.Used + $d.Free) }
  $temp = $up + '\AppData\Local\Temp'
  $dumps = $up + '\AppData\Local\CrashDumps'
  if ($quick) { 'PROFILE|' + $u.Name + '|' + $free + '|' + $total + '|0|'; continue }
  $tsz = 0
  if (Test-Path -LiteralPath $temp) { $tsz = Sz $temp }
  $top = @()
  # Walking all of AppData is slow; only worth it when the volume is short.
  if ($free -lt 1GB) { foreach ($sub in 'Local', 'Roaming') {
    foreach ($c in @(Get-ChildItem -LiteralPath ($up + '\AppData\' + $sub) -Directory -Force -ErrorAction SilentlyContinue)) {
      if (IsLink $c) { continue }
      $n = Sz $c.FullName
      if ($n -ge @MINTOP@ -or $c.FullName -eq $dumps) { $top += ($sub + '\' + $c.Name + '=' + $n) }
    }
  } }
  'PROFILE|' + $u.Name + '|' + $free + '|' + $total + '|' + $tsz + '|' + ($top -join ';')
  foreach ($i in @(Get-ChildItem -LiteralPath $temp -Force -ErrorAction SilentlyContinue)) {
    $lnk = IsLink $i
    if ($lnk) { $n = 0 } elseif ($i.PSIsContainer) { $n = Sz $i.FullName } else { $n = [int64]$i.Length }
    'TEMPITEM|' + $i.FullName + '|' + $n + '|' + $i.LastWriteTime.ToString('s') + '|' + $(if ($lnk) { 'R' } else { '-' })
  }
  foreach ($i in @(Get-ChildItem -LiteralPath $dumps -Filter '*.dmp' -File -Force -ErrorAction SilentlyContinue)) {
    $lnk = IsLink $i
    'TEMPITEM|' + $i.FullName + '|' + [int64]$i.Length + '|' + $i.LastWriteTime.ToString('s') + '|' + $(if ($lnk) { 'R' } else { '-' })
  }
  } catch { 'SKIPPROFILE|' + $u.Name }
}
# the roaming volume's per-user Documents dirs: candidates for whole-dir
# deletion once stale (select_roam on the python side); a per-dir failure is
# counted, not fatal. The emitted mtime is the newest of the dir itself and
# its direct children: an active profile (Documents touched today) keeps its
# parent's own mtime old, and only the children's activity tells the truth.
foreach ($d in @(Get-ChildItem -LiteralPath 'D:\Users' -Directory -Force -ErrorAction SilentlyContinue)) {
  if (IsLink $d) { continue }
  try {
    $m = $d.LastWriteTime
    foreach ($c in @(Get-ChildItem -LiteralPath $d.FullName -Force -ErrorAction SilentlyContinue)) {
      if ($c.LastWriteTime -gt $m) { $m = $c.LastWriteTime }
    }
    'DUSER|' + $d.FullName + '|' + (Sz $d.FullName) + '|' + $m.ToString('s')
  } catch { 'SKIPPROFILE|' + $d.Name }
}
'END|'
"""

# Deletes exact paths inside a profile Temp/CrashDumps dir. Re-checked in the
# guest right before each removal: the parent must be exactly such a dir, the
# item must not be a reparse point and must not hold one (SKIP|path).
PROFILE_DELETE_SCRIPT = r"""
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'
foreach ($p in @(@PATHS@)) {
  $it = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
  if (-not $it) { 'GONE|' + $p; continue }
  $par = Split-Path -Parent $p
  if ($par -notmatch '^C:\\ProfileDisk\\Users\\[^\\]+\\AppData\\Local\\(Temp|CrashDumps)$' -and $par -ne 'D:\Users' -and $par -ne 'E:\bc-guest\usertemp') { 'SKIP|' + $p; continue }
  if ($it.Attributes -band [IO.FileAttributes]::ReparsePoint) { 'SKIP|' + $p; continue }
  if ($it.PSIsContainer -and @(Get-ChildItem -LiteralPath $p -Recurse -Force -Attributes ReparsePoint -ErrorAction SilentlyContinue).Count -gt 0) { 'SKIP|' + $p; continue }
  $why = ""
  for ($try = 1; $try -le 2; $try++) {
    $e = $null
    Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue -ErrorVariable e
    if (-not (Test-Path -LiteralPath $p)) { break }
    if ($e -and $e.Count -gt 0) { $why = ([string]$e[0]) -replace "[\r\n|]+", " " }
    if ($try -lt 2) { Start-Sleep -Seconds 2 }
  }
  if (Test-Path -LiteralPath $p) { 'LEFT|' + $p + '|' + $why } else { 'GONE|' + $p }
}
"""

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
Get-ChildItem -Path 'E:\bc-guest\tmp\input*' -Force -ErrorAction SilentlyContinue |
  ForEach-Object {
    if ($_.PSIsContainer) { $n = Sz $_.FullName } else { $n = [int64]$_.Length }
    'ITEM|' + $_.FullName + '|' + $n
  }
Get-ChildItem -Path 'C:\bc-store\core\*\*', 'E:\bc-store\core\*\*' -Directory -Force -ErrorAction SilentlyContinue |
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


END_MARK = "END|"


def has_end(text):
    """True when the script reached its last statement (END| as last line)."""
    lines = [l.strip() for l in text.splitlines() if l.strip()]
    return bool(lines) and lines[-1] == END_MARK


def chunk_paths(paths, template=None):
    """Split paths into groups whose delete script fits one command line."""
    template = template or DELETE_SCRIPT
    groups, cur = [], []
    for p in paths:
        trial = cur + [p]
        script = template.replace(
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
    r = _norm(TEMP_ROOT_E) + "\\"
    if p.startswith(r) and p[len(r):].startswith(TEMP_PREFIX) and \
            "\\" not in p[len(r):] and ".." not in p:
        return False   # the one carve-out inside the protected E:\\bc-guest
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
    for root, prefix in ((BUILD_ROOT, BUILD_PREFIX), (TEMP_ROOT, TEMP_PREFIX),
                         (TEMP_ROOT_E, TEMP_PREFIX)):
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
    return len(parts) == 5 and "\\".join(parts[:3]) in (
        _norm(STORE_ROOT), _norm(STORE_ROOT_E)) and ".." not in parts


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
    dirs, oldest first. E:\\bc-store\\core: the newest `keep` per target
    stay. C:\\bc-store\\core (old location): once E: holds any core for the
    target every C: id of it is old; else the same newest-`keep` rule."""
    by_target = {}   # (drive, target) -> [(mtime, id, path, size)]
    for path, size, mtime in store:
        parts = path.rstrip("\\").split("\\")
        by_target.setdefault((parts[0].lower(), parts[-2].lower()), []).append(
            (mtime, parts[-1].lower(), path, size))
    todo = []
    for (drive, target), lst in by_target.items():
        lst.sort(reverse=True)
        n = 0 if drive == "c:" and by_target.get(("e:", target)) else keep
        todo.extend((path, size) for _, _, path, size in lst[n:])
    return todo


def parse_profile(text):
    """-> (now, [(user, free, total, temp, top[(name, size)])],
    [(path, size, mtime, reparse)], [(path, size, mtime)]) — the last list is
    the roaming volume's per-user dirs (DUSER lines)."""
    now, profiles, items, roams = None, [], [], []
    for line in text.splitlines():
        line = line.rstrip("\r\n")
        if line.startswith("NOW|"):
            now = _parse_time(line[4:])
        elif line.startswith("PROFILE|"):
            _, user, free, total, temp, top = line.split("|", 5)
            tops = []
            for t in top.split(";"):
                if "=" in t:
                    n, _, b = t.rpartition("=")
                    tops.append((n, int(b)))
            profiles.append((user, int(free), int(total), int(temp), tops))
        elif line.startswith("TEMPITEM|"):
            _, path, size, mtime, flag = line.split("|", 4)
            items.append((path, int(size), mtime, flag.strip() == "R"))
        elif line.startswith("DUSER|"):
            _, path, size, mtime = line.split("|", 3)
            roams.append((path, int(size), mtime))
    return now, profiles, items, roams


def _parse_time(text):
    try:
        return datetime.datetime.fromisoformat(text.strip())
    except ValueError:
        return None


def profile_line(p):
    user, free, total, temp, tops = p
    top = ",".join(f"{n}={b}" for n, b in tops)
    return (f"PROFILE {NAME}: {user} free={free} total={total} temp={temp} "
            f"top=[{top}]")


def is_profile_entry(path):
    """True for exactly a direct child of <profile>\\AppData\\Local\\Temp
    (any name) or a *.dmp directly inside ...\\CrashDumps. Never the dir
    itself, never anything deeper, no '..'."""
    p = _norm(path)
    if ".." in p or any(c in p for c in "*?[]"):
        return False
    if _USERTEMP_ENTRY.match(p):
        return True
    m = _PROFILE_ENTRY.match(p)
    if not m:
        return False
    user, kind, name = m.groups()
    return kind == "temp" or name.endswith(".dmp")


def is_roam_profile(path):
    """True for exactly a direct child dir of the roaming volume's Users root
    (D:\\Users\\<user>). Never deeper, no '..', no wildcards."""
    p = _norm(path)
    if ".." in p or any(c in p for c in "*?[]"):
        return False
    return bool(_ROAM_ENTRY.match(p))


def check_profile_deletable(path):
    """Raise unless path is a deletable profile Temp/CrashDumps entry or a
    deletable roaming-volume profile dir."""
    if is_roam_profile(path):
        return
    if not is_profile_entry(path):
        raise G.GuestError(f"refusing {path}: not inside a profile "
                           f"Temp/CrashDumps dir")


def select_profile(now, items, hours=PROFILE_MAX_AGE_HOURS):
    """-> [(path, size)] older than `hours` by LastWriteTime, not reparse."""
    if now is None:
        return []
    out = []
    for path, size, mtime, reparse in items:
        t = _parse_time(mtime)
        if reparse or t is None or not is_profile_entry(path):
            continue
        if now - t > datetime.timedelta(hours=hours):
            out.append((path, size))
    return out


def select_roam(now, roams, live, hours=ROAM_MAX_AGE_HOURS):
    """-> [(path, size)] stale roaming-volume profile dirs: the emitted mtime
    is the newest of the dir and its direct children, so `older than `hours``
    means the dir AND every direct child are that old; the name must not be a
    live profile of the same listing."""
    if now is None:
        return []
    live = {u.lower() for u in live}
    out = []
    for path, size, mtime in roams:
        if not is_roam_profile(path):
            continue
        t = _parse_time(mtime)
        if t is None or now - t <= datetime.timedelta(hours=hours):
            continue
        if path.rsplit("\\", 1)[-1].lower() in live:
            continue
        out.append((path, size))
    return out


def user_of(path):
    return _PROFILE_ENTRY.match(_norm(path)).group(1)


def is_sharing_violation(why):
    w = why.lower()
    if SHARING_HRESULT in w:
        return True
    return any(m in w for m in SHARING_MARKERS)


_INPUT_OWNER = re.compile(r"^input(\d+)(?:-\d+)?(?:\.ps1)?$")


def input_owner_pid(path):
    """Host pid N of a direct child input<N>[-<seq>][.ps1] of a guest tmp
    root (the scratch of a guest_input.py run), else None."""
    p = _norm(path)
    for root in (TEMP_ROOT, TEMP_ROOT_E):
        r = _norm(root) + "\\"
        if p.startswith(r) and "\\" not in p[len(r):]:
            m = _INPUT_OWNER.match(p[len(r):])
            if m:
                return int(m.group(1))
    return None


def owner_gone(pid):
    """True only when the host process is certainly not running."""
    if pid is None or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except (PermissionError, OverflowError, OSError):
        return False
    return False


def _list_guest_procs():
    import guest_input   # reuse: process list and exact-path holder match
    return guest_input._list_procs()


def stop_dead_owner_holders(path, pid):
    """Stop the guest powershell processes whose command line names exactly
    `path` (guest_input.own_holders). -> [(holder pid, name)]."""
    import guest_input
    holders = guest_input.own_holders(_list_guest_procs(), [path])
    if holders:
        ids = ",".join(str(h) for h, _ in holders)
        run_ps(f"Stop-Process -Id {ids} -Force -ErrorAction "
               "SilentlyContinue\n'CHECKED'\n", timeout=90)
        for h, name in holders:
            print(f"STOPPED {NAME}: {path} holder={name}:{h} "
                  f"owner={pid} gone")
    return holders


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

    def profile_script(quick):
        return PROFILE_SCRIPT.replace(
            "@QUICK@", "$true" if quick else "$false").replace(
            "@MINTOP@", str(PROFILE_TOP_MIN))

    def profile_cleanup(now, ptodo):
        """-> (removed, freed, locked, skipped) for the profile entries."""
        gone, locked, skipped = set(), 0, 0
        for group in chunk_paths([p for p, _ in ptodo], PROFILE_DELETE_SCRIPT):
            for p in group:   # right before this group goes to the guest
                check_profile_deletable(p)
            paths = ", ".join(G.ps_quote(p) for p in group)
            rc, text = run_ps(
                PROFILE_DELETE_SCRIPT.replace("@PATHS@", paths), timeout=1800)
            for l in text.splitlines():
                if l.startswith("GONE|"):
                    gone.add(l[5:].strip())
                elif l.startswith("SKIP|"):
                    skipped += 1
        sizes = dict(ptodo)
        locked = sum(1 for p, _ in ptodo if p not in gone) - skipped
        removed = [p for p, _ in ptodo if p in gone]
        return len(removed), sum(sizes[p] for p in removed), \
            max(locked, 0), skipped

    def go():
        keep = keep_set(args.candidate, args.keep)
        rc, text = run_ps(LIST_SCRIPT + profile_script(False), timeout=900)
        if not has_end(text):
            raise G.GuestError(
                f"listing failed rc={rc} (no END| marker): {text[-200:]}")
        items, store_items, fb_items = parse_listing(text)
        fb_todo, fb_kept = select_flutter_build(fb_items)
        keep = keep | fb_kept
        todo = select(items, keep) + select_store(store_items) + fb_todo
        total = sum(s for _, s in todo)
        now, profiles, pitems, roams = parse_profile(text)
        for pr in profiles:
            print(profile_line(pr))
        ptodo = select_profile(now, pitems) + select_roam(
            now, roams, [p[0] for p in profiles])
        ptotal = sum(s for _, s in ptodo)
        if not args.apply:
            for p, s in todo + ptodo:
                print(f"{s} {p}")
            return True, f"n={len(todo) + len(ptodo)} bytes={total + ptotal}", \
                True
        gone, left = set(), {}
        for group in chunk_paths([p for p, _ in todo]) if todo else []:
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
        stale = [p for p, why in lefts if is_sharing_violation(why)]
        if stale:   # one reclaim, one retry, then the failure stands
            try:
                closed = G.reclaim_stale_handles()
            except G.GuestError:
                closed = []
            if closed:
                print(f"RECLAIM {NAME}: closed {len(closed)} stale agent "
                      f"handles")
                for p in stale:
                    check_deletable(p, keep)
                paths = ", ".join(G.ps_quote(p) for p in stale)
                rc, text = run_ps(DELETE_SCRIPT.replace("@PATHS@", paths),
                                  timeout=1800)
                for l in text.splitlines():
                    if l.startswith("GONE|"):
                        gone.add(l[5:].strip())
                    elif l.startswith("LEFT|"):
                        parts = l.rstrip("\r\n").split("|", 2)
                        left[parts[1]] = parts[2] if len(parts) > 2 else ""
                lefts = [(p, left.get(p, "")) for p, _ in todo
                         if p not in gone]
        again = []
        for p, why in lefts:
            n = input_owner_pid(p)
            if is_sharing_violation(why) and owner_gone(n):
                try:
                    stopped = stop_dead_owner_holders(p, n)
                except G.GuestError:
                    stopped = []
                if stopped:
                    again.append(p)
        if again:
            for p in again:
                check_deletable(p, keep)
            paths = ", ".join(G.ps_quote(p) for p in again)
            rc, text = run_ps(DELETE_SCRIPT.replace("@PATHS@", paths),
                              timeout=1800)
            for l in text.splitlines():
                if l.startswith("GONE|"):
                    gone.add(l[5:].strip())
                elif l.startswith("LEFT|"):
                    parts = l.rstrip("\r\n").split("|", 2)
                    left[parts[1]] = parts[2] if len(parts) > 2 else ""
            lefts = [(p, left.get(p, "")) for p, _ in todo if p not in gone]
        hard, skipped, ticks = classify_left(lefts, load_ticks(args.state))
        save_ticks(args.state, ticks)
        t_rem, t_freed, t_locked, t_skip = (
            profile_cleanup(now, ptodo) if ptodo else (0, 0, 0, 0))
        if profiles and ptodo:   # free space after the cleanup, measured
            rc, qtext = run_ps(profile_script(True), timeout=600)
            if has_end(qtext):
                profiles = parse_profile(qtext)[1]
        for user, free, _total, _t, _top in profiles:
            if free < PROFILE_MIN_FREE:
                print(f"WARN {NAME}: {user} profile volume free={free} "
                      f"< 1GiB")
        if hard:
            return False, "; ".join(
                f"{p} left: {w}" if w else f"{p} left" for p, w in hard), False
        if skipped:
            return None, "; ".join(
                f"{p} locked ({w}) tick={n}" for p, w, n in skipped), False
        freed = total + t_freed
        return True, (f"removed={len(todo) + t_rem} freed={freed} "
                      f"temp_removed={t_rem} temp_freed={t_freed} "
                      f"temp_locked={t_locked} temp_skipped={t_skip}"), False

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
