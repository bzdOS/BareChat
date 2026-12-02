# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_BUILD_FRESHNESS_MODULE
# MODULE: build_freshness.py
# purpose: The one rule that decides whether a Windows build wrote anything,
#   as a pure function the host can test; build.ps1 mirrors the witness list
#   and a test keeps the two equal.
# intent: MSBuild exits 0 over an up-to-date tree. A Dart-only edit rewrites
#   the Dart payload but does not relink barechat.exe, so the exe alone is the
#   wrong witness; the Rust core dll alone is no witness of the app at all
#   (it is copied with the source timestamp, so its mtime says nothing about
#   this run). The verdict is: the exe exists AND the exe or the Dart payload
#   was written since the run started; a relinked exe additionally needs a
#   written Dart payload and an app.so that is not stale (half-built bundle).
# input: mtimes of the bundle files (UTC), the run start (UTC)
# output: (ok, fresh names, reason)
# sideEffects: none
# usedBy: [guest_build, test_build_freshness]
# END_BUILD_FRESHNESS_MODULE
"""Freshness verdict for a Windows release bundle (pure, no I/O)."""
import re
from datetime import datetime, timedelta

EXE = "barechat.exe"
# Written when Dart code changed: AOT snapshot (Release), kernel blob (Debug).
DART_PAYLOAD = ("data/app.so", "data/flutter_assets/kernel_blob.bin")
APP_SO = "data/app.so"
WITNESSES = (EXE,) + DART_PAYLOAD
SLACK_SECONDS = 2   # FAT/exFAT keep mtimes at 2 s granularity


# START_JUDGE
# purpose: Decide from file mtimes whether this run rebuilt the bundle.
# input:
#   mtimes: dict name -> aware UTC datetime or None (absent); names as WITNESSES
#   run_start: aware UTC datetime taken before any build step
# output:
#   return: (ok: bool, fresh: list[str], reason: str)
# postconditions:
#   - ok only if the exe exists and at least one of WITNESSES is fresh
#   - a file other than WITNESSES (the core dll) never makes a run fresh
# tags: [computation]
# usedBy: [guest_build]
def judge(mtimes, run_start, slack=SLACK_SECONDS, allow_up_to_date=False):
    if mtimes.get(EXE) is None:
        return False, [], f"{EXE} is missing from the bundle"
    floor = run_start - timedelta(seconds=slack)
    fresh = [n for n in WITNESSES
             if mtimes.get(n) is not None and mtimes[n] >= floor]
    if not fresh:
        if allow_up_to_date:
            return True, [], "up to date: bundle untouched (allowed)"
        return False, [], ("nothing rebuilt: none of " + ", ".join(WITNESSES)
                           + " was written since the run started")
    if EXE in fresh:
        so = mtimes.get(APP_SO)
        if so is not None and APP_SO not in fresh:
            age = int((run_start - so).total_seconds())
            return False, fresh, (f"half-built bundle: {EXE} was relinked but "
                                  f"{APP_SO} is untouched, {age} s older than "
                                  f"run start (mtime {so.isoformat()}, run "
                                  f"start {run_start.isoformat()})")
        if not any(n in fresh for n in DART_PAYLOAD):
            return False, fresh, (f"half-built bundle: {EXE} was relinked but "
                                  f"{APP_SO} is absent")
    return True, fresh, "fresh: " + ", ".join(fresh)
# END_JUDGE


# CONTRACT: ISO 8601 UTC stamp, any run of Z / +00:00 markers, 0-7 fraction digits -> aware datetime
def parse_utc(text):
    """One rule: drop every trailing zone marker, fix the fraction to 6
    digits, and read the rest as UTC. Callers never need to know whether the
    guest or an earlier step already added a marker."""
    t = re.sub(r"(?:Z|[+-]00:?00)+$", "", text.strip())
    m = re.fullmatch(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,7}))?", t)
    if not m:
        raise ValueError(f"not a UTC timestamp: {text!r}")
    frac = (m.group(2) or "").ljust(6, "0")[:6]
    return datetime.fromisoformat(m.group(1) + "." + frac + "+00:00")
