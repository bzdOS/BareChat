#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Turns the stage journals of several Android builds into one table.

Journal line (written by scripts/lib/android_build_common.sh):
    stage=<name> started_at=<UTC ISO 8601> duration_s=<N>

Usage:
    android_stage_table.py <journal1> <journal2> ... [--wall S1,S2,...]

--wall adds a "total (wall)" row from the caller's own stopwatch, so a build
whose recipe wrote no journal lines still shows something. Prints the table,
then one summary line starting with "RESULT". A journal that is missing or
holds no stage line is reported, never silently shown as zeros.
"""
import re
import sys

LINE = re.compile(
    r'^stage=(?P<name>[A-Za-z0-9_]+) started_at=(?P<at>\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)'
    r' duration_s=(?P<dur>\d+)$')


def parse_journal(text):
    """Returns [(stage, started_at, duration_s)] in file order; other lines are ignored."""
    out = []
    for raw in text.splitlines():
        m = LINE.match(raw.strip())
        if m:
            out.append((m['name'], m['at'], int(m['dur'])))
    return out


def per_stage(rows):
    """Sums durations of the same stage name (a stage may run twice)."""
    d = {}
    for name, _, dur in rows:
        d[name] = d.get(name, 0) + dur
    return d


def render(builds, walls=None):
    """builds: list of {stage: seconds}. Returns the table as text."""
    names = []
    for b in builds:
        for n in b:
            if n not in names:
                names.append(n)
    head = ['stage'] + ['build %d' % (i + 1) for i in range(len(builds))]
    rows = [head]
    for n in names:
        rows.append([n] + [str(b[n]) if n in b else '-' for b in builds])
    if names:
        rows.append(['total (stages)'] + [str(sum(b.values())) for b in builds])
    if walls:
        rows.append(['total (wall)'] + [str(w) for w in walls])
    w = [max(len(r[c]) for r in rows) for c in range(len(head))]
    return '\n'.join('  '.join(cell.ljust(w[c]) for c, cell in enumerate(r)).rstrip()
                     for r in rows)


def judge(shas, id_ok, probe):
    """Verdict on three builds: (ok, [reasons]).

    shas: sha256 of libapp.so per build; id_ok: build id found in libapp.so;
    probe: the temporary edit's marker found in libapp.so. Build 2 had the
    same inputs as build 1 (same bytes expected); build 3 had one dart file
    edited (different bytes, marker present, and only there).
    """
    why = []
    if len(shas) != 3 or len(id_ok) != 3 or len(probe) != 3:
        return False, ['need exactly three builds']
    if not all(shas):
        why.append('a libapp.so hash is missing')
    for i, ok in enumerate(id_ok):
        if not ok:
            why.append('build %d: build id not found in libapp.so' % (i + 1))
    if shas[0] != shas[1]:
        why.append('build 2 (unchanged inputs) differs from build 1')
    if shas[2] == shas[1]:
        why.append('build 3 (dart file edited) has the same libapp.so as build 2')
    if probe[0] or probe[1]:
        why.append('edit marker present in a build made without the edit')
    if not probe[2]:
        why.append('build 3: edit marker not found in libapp.so')
    return not why, why


def main(argv):
    if argv and argv[0] == '--judge':
        # --judge sha1,sha2,sha3 id1,id2,id3 probe1,probe2,probe3  (flags are 0/1)
        shas = argv[1].split(',')
        ok, why = judge(shas, [x == '1' for x in argv[2].split(',')],
                        [x == '1' for x in argv[3].split(',')])
        print('VERDICT: %s%s' % ('PASS' if ok else 'FAIL', '' if ok else ' - ' + '; '.join(why)))
        return 0 if ok else 1
    walls = None
    paths = []
    it = iter(argv)
    for a in it:
        if a == '--wall':
            walls = [int(x) for x in next(it).split(',')]
        else:
            paths.append(a)
    builds = []
    for p in paths:
        try:
            with open(p) as fh:
                builds.append(per_stage(parse_journal(fh.read())))
        except OSError:
            builds.append({})
    print(render(builds, walls))
    empty = [i + 1 for i, b in enumerate(builds) if not b]
    if empty:
        print('RESULT: no stage lines for build(s) %s' % ','.join(map(str, empty)))
        return 1
    totals = [sum(b.values()) for b in builds]
    print('RESULT: stage totals per build (s): %s' % ' / '.join(map(str, totals)))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
