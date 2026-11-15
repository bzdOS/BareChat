#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_CRASHES_MODULE
# MODULE: guest_crashes.py
# purpose: List application crashes of an exe in the Windows guest since a
#   given guest-clock time, and fail if there are any.
# intent: One command instead of an event-log one-liner, with the output never
#   cut at the agent's ~4000 characters and the build label (file version and
#   PE timestamp) shown, which is what ties a crash to one particular build.
# input:
#   --since/--until: guest local time "yyyy-MM-dd HH:mm:ss" (until optional)
#   --exe: image name to match, default barechat.exe
#   BC_GUEST_DOMAIN: env, required
# output:
#   table on stdout; last line `OK guest_crashes: 0 crashed processes (0
#   events) since ...` or `FAIL guest_crashes: N crashed processes (M events)
#   since ...`; exit 0/1. N = distinct (process id, start time) among Application
#   log Id 1000 events, M = those events.
# sideEffects: none beyond guest scratch files (read-only on the event log)
# usedBy: [operators, build runners]
# END_GUEST_CRASHES_MODULE
"""List application crashes of an exe in the Windows guest since a given time.

  guest_crashes.py --since "2026-11-15 08:30:00" [--exe barechat.exe]

--since (and optional --until) is the GUEST's local clock (the guest's own time zone), not the host's.
Reads the Application log, Id 1000 (Application Error) and Id 1001 (Windows
Error Reporting, APPCRASH only), keeps events about --exe, and prints a table:
time, event id, exe, build label (file version + PE timestamp), exception code,
faulting module, fault offset. The build label is what ties a crash to one
particular build.

One crash normally shows up as one Id 1000 plus one Id 1001, and a fault inside
the crash handler as a second pair (c000041d after c0000005). The verdict
counts crashed PROCESSES: Id 1000 events grouped by the process id and process
start time recorded in the event, with the event count in brackets (if there
are no Id 1000 events, the Id 1001 count is used for both numbers).

The guest writes the table into a guest file and the host reads the whole file,
so nothing is cut at the agent's ~4000-character output limit.

Last line: `OK guest_crashes: 0 crashed processes (0 events) since ...` or
`FAIL guest_crashes: N crashed processes (M events) since ...`; exit 0/1. Needs BC_GUEST_DOMAIN.
"""
import argparse
import datetime
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

NAME = "guest_crashes"

SCRIPT = r"""
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$since = [datetime]::ParseExact(@SINCE@, 'yyyy-MM-dd HH:mm:ss', $null)
$until = [datetime]::ParseExact(@UNTIL@, 'yyyy-MM-dd HH:mm:ss', $null)
$exe = @EXE@
$events = Get-WinEvent -FilterHashtable @{LogName='Application'; Id=1000,1001; StartTime=$since; EndTime=$until} -ErrorAction SilentlyContinue
foreach ($e in ($events | Sort-Object TimeCreated)) {
  $v = @($e.Properties | ForEach-Object { [string]$_.Value })
  if ($e.Id -eq 1000) { $o = 0 }
  elseif ($e.Id -eq 1001 -and $v[2] -eq 'APPCRASH') { $o = 5 }
  else { continue }
  if ($v[$o] -ne $exe) { continue }
  Write-Output (($e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'), $e.Id, $v[$o], $v[$o+1], $v[$o+2], $v[$o+3], $v[$o+6], $v[$o+7], $(if ($e.Id -eq 1000) { $v[$o+8] } else { '' }), $(if ($e.Id -eq 1000) { $v[$o+9] } else { '' })) -join "`t")
}
"""


# CONTRACT: PE TimeDateStamp hex -> UTC "yyyy-MM-dd HH:MM" | "?"
def pe_stamp(hexts):
    try:
        return datetime.datetime.fromtimestamp(
            int(hexts, 16), datetime.timezone.utc).strftime("%Y-%m-%d %H:%M")
    except ValueError:
        return "?"


# CONTRACT: argv -> validate times -> guest query -> table + verdict
def main():
    # START_GUEST_CRASHES_ARGS
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--since", required=True,
                    help='guest local time "yyyy-MM-dd HH:mm:ss"')
    ap.add_argument("--until", default="2999-01-01 00:00:00",
                    help="optional upper bound, same format (guest time)")
    ap.add_argument("--exe", default="barechat.exe")
    args = ap.parse_args()
    for flag in ("since", "until"):
        if not re.fullmatch(r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d",
                            getattr(args, flag)):
            G.finish(False, NAME, f'--{flag} must be "yyyy-MM-dd HH:mm:ss", '
                                  f'got {getattr(args, flag)!r}')
    # END_GUEST_CRASHES_ARGS

    def go():
        # START_GUEST_CRASHES_QUERY
        script = (SCRIPT.replace("@SINCE@", G.ps_quote(args.since))
                  .replace("@UNTIL@", G.ps_quote(args.until))
                  .replace("@EXE@", G.ps_quote(args.exe)))
        rc, text = G.guest_ps(script, timeout=300)
        if rc != 0:
            raise G.GuestError(f"guest script failed ({rc}): {text[-300:]}")
        rows = [l.split("\t") for l in text.lstrip("\ufeff").splitlines()
                if l.count("\t") == 9]
        stray = [l for l in text.splitlines()
                 if l.strip() and l.count("\t") != 9]
        if stray:
            raise G.GuestError("unexpected guest output: " + stray[0][:200])
        # END_GUEST_CRASHES_QUERY
        # START_GUEST_CRASHES_TABLE
        if rows:
            hdr = ("time", "id", "exe", "pid", "build", "exception", "module",
                   "offset")
            table = [hdr] + [(r[0], r[1], r[2], r[8] or "-",
                              f"{r[3]} ts {r[4]} ({pe_stamp(r[4])}Z)",
                              r[6], r[5], r[7]) for r in rows]
            widths = [max(len(t[i]) for t in table) for i in range(len(hdr))]
            for t in table:
                print("  ".join(c.ljust(w) for c, w in zip(t, widths)).rstrip())
        # END_GUEST_CRASHES_TABLE
        # START_GUEST_CRASHES_VERDICT
        # A crashed PROCESS is one (process id, process start time) pair from
        # the Id 1000 events; the pair also tells apart a reused pid.
        events = [r for r in rows if r[1] == "1000"]
        procs = {(r[8], r[9]) for r in events}
        n, nev = (len(procs), len(events)) if events else (len(rows),
                                                          len(rows))
        until = "" if args.until.startswith("2999") else f" until {args.until}"
        return n == 0, (f"{n} crashed processes ({nev} events) since "
                        f"{args.since}{until} ({args.exe})")
        # END_GUEST_CRASHES_VERDICT

    G.run(NAME, go)


if __name__ == "__main__":
    main()
