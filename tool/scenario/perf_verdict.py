#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Read the app's performance trace and say whether switching accounts and opening a room freeze the UI:
#   median and maximum of the longest UI stall per action, against a limit.
# context: The app writes `account_switch_stall` / `room_open_stall` events (PerfTrace.watchStall), one per action,
#   with the longest stretch in ms in which the UI isolate ran nothing. An action with fewer samples than asked
#   for is "not measured", which is not a pass.
# PUBLIC_API: LIMITS_MS, stalls(lines), verdict(lines, samples, limits), main(argv)
# END_AI_HEADER
"""Run: python3 tool/scenario/perf_verdict.py perf-trace.jsonl [--samples N]"""
import argparse
import json
import statistics
import sys

# The longest UI stall allowed, ms. Measured with perf_switch.py on a release build, Linux, software rendering,
# the machine busy with other builds (load 90-165): 210 rooms x 20 members, 6 switches, max 271 (switch) and
# 182 (room open); 12 rooms, max 334 and 426. The limit sits above that noise, so it catches a freeze a person
# notices as a hang, not a regression of tens of ms; it was not yet measured on a quiet machine or a Mac.
LIMITS_MS = {
    "account_switch": 500,
    "room_open": 500,
}


# START_STALLS
# purpose: Collect the stall samples of each action from trace lines; other and broken lines are skipped.
# input: iterable of JSON lines. output: {action: [ms, ...]} for every action of LIMITS_MS.
# END_STALLS
def stalls(lines):
    out = {name: [] for name in LIMITS_MS}
    for line in lines:
        try:
            e = json.loads(line)
            name, ms = e["call"][: -len("_stall")], int(e["ms"])
            if e["call"].endswith("_stall") and name in out:
                out[name].append(ms)
        except (ValueError, KeyError, TypeError):
            continue
    return out


# START_VERDICT
# purpose: Judge the samples. input: trace lines, samples wanted per action, limits in ms.
# output: (exit code, report lines): 0 all within limits, 1 a stall over its limit, 2 not enough samples.
# END_VERDICT
def verdict(lines, samples=1, limits=None):
    limits = limits or LIMITS_MS
    code, report = 0, []
    for name, got in stalls(lines).items():
        if len(got) < samples:
            code = 2
            report.append("perf %s stall: n=%d of %d NOT MEASURED" % (name, len(got), samples))
            continue
        ok = max(got) <= limits[name]
        if not ok and code == 0:
            code = 1
        report.append("perf %s stall: n=%d median=%d ms max=%d ms limit=%d ms %s"
                      % (name, len(got), statistics.median(got), max(got), limits[name], "OK" if ok else "FAIL"))
    report.append({0: "PERF OK", 1: "PERF FAIL", 2: "PERF NOT MEASURED"}[code])
    return code, report


# START_MAIN
# purpose: CLI of verdict() over a trace file. input: argv. output: the report on stdout, rc of verdict().
# END_MAIN
def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("trace")
    ap.add_argument("--samples", type=int, default=1)
    a = ap.parse_args(argv)
    with open(a.trace, encoding="utf-8", errors="replace") as f:
        code, report = verdict(f, a.samples)
    print("\n".join(report))
    return code


if __name__ == "__main__":
    sys.exit(main())
