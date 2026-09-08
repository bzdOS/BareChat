#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""Verify that each reconciliation report's SUMMARY line matches its own tables.

The SUMMARY line exists to be read in bulk — it is the only part of a report an
aggregate ever looks at. That makes it the one part that can quietly stop being
true: a later pass edits the clause table, or appends a counter instead of
updating one, and the aggregate keeps reporting the old answer with a straight
face. That has already happened here once: 37 of 119 reports carried
`device-done` twice, with `device-todo=0` alongside a table whose clauses all
said DEVICE-TODO.

So this checker treats the tables as ground truth and the SUMMARY as a claim:

  * clause-status counters (test / test-weak / e2e-tool / device-done /
    device-todo / none / unknown) are DERIVED from the clause table's
    rightmost status cell;
  * `annotated` is CHECKED against the tree — how many `covers: <REQ-ID>`
    annotations actually exist;
  * fixed / added / deleted / dupes / escalations are not derivable from the
    report, so they are preserved as written rather than invented.

    python3 scripts/reconcile_check.py           # verify, exit 1 on mismatch
    python3 scripts/reconcile_check.py --fix     # rewrite the SUMMARY lines
    python3 scripts/reconcile_check.py --totals  # the honest aggregate
"""

import collections
import glob
import re
import sys

CLAUSE_STATUSES = ('test', 'test-weak', 'e2e-tool', 'device-done', 'device-todo',
                   'none', 'unknown')
PRESERVED = ('fixed', 'added', 'deleted', 'dupes', 'escalations')

STATUS_TO_KEY = {
    'TEST': 'test',
    'TEST-WEAK': 'test-weak',
    'DEVICE-DONE': 'device-done',
    'DEVICE-TODO': 'device-todo',
    'E2E-TOOL': 'e2e-tool',
    'NONE': 'none',
    'UNKNOWN': 'unknown',
}


def clause_rows(txt):
    """The `after` status of every clause row in the report's table.

    Reads the LAST status-shaped cell in the row rather than a fixed column
    index: reports vary between a 4-column (status, evidence) and a 5-column
    (before, after, evidence) table, and the current status is the rightmost
    status either way.
    """
    out = []
    for row in re.findall(r'^\|\s*C\d+\s*\|.*$', txt, re.M):
        cells = [c.strip() for c in row.split('|')]
        found = [c for c in cells if c.upper() in STATUS_TO_KEY]
        if found:
            out.append(found[-1].upper())
    return out


def annotations_for(req_id):
    """How many `covers: <REQ-ID>` annotations actually exist in the tree."""
    n = 0
    for pattern in ('test/**/*.dart', 'integration_test/**/*.dart',
                    'native/barechat_core/src/lib.rs', 'tool/*.dart'):
        for path in glob.glob(pattern, recursive=True):
            try:
                src = open(path, encoding='utf-8', errors='ignore').read()
            except OSError:
                continue
            n += len(re.findall(rf'covers:\s*{req_id}\b', src, re.I))
    return n


def parse_summary(line):
    return {k: int(v) for k, v in re.findall(r'\b([a-z-]+)=(\d+)', line)}


def build_summary(req_id, statuses, annotated, preserved):
    counts = collections.Counter(STATUS_TO_KEY[s] for s in statuses)
    parts = [f'clauses={len(statuses)}']
    parts += [f'{k}={counts.get(k, 0)}' for k in CLAUSE_STATUSES]
    parts.append(f'annotated={annotated}')
    parts += [f'{k}={preserved.get(k, 0)}' for k in PRESERVED]
    return f'SUMMARY: {req_id} ' + ' '.join(parts)


def main(argv):
    fix = '--fix' in argv
    totals_only = '--totals' in argv

    reports = sorted(glob.glob('requirements/reconcile/*.md'))
    problems, fixed = [], 0
    totals = collections.Counter()

    for path in reports:
        req_id = path.split('/')[-1].removesuffix('.md')
        txt = open(path, encoding='utf-8').read()
        statuses = clause_rows(txt)
        for s in statuses:
            totals[STATUS_TO_KEY[s]] += 1
        totals['clauses'] += len(statuses)

        m = re.search(r'^SUMMARY: .*$', txt, re.M)
        annotated = annotations_for(req_id)
        old = m.group(0) if m else ''
        preserved = {k: v for k, v in parse_summary(old).items() if k in PRESERVED}
        want = build_summary(req_id, statuses, annotated, preserved)

        if old != want:
            why = []
            if not m:
                why.append('no SUMMARY line')
            else:
                keys = re.findall(r'\b([a-z-]+)=', old)
                dups = [k for k, c in collections.Counter(keys).items() if c > 1]
                if dups:
                    why.append(f'duplicated key(s): {",".join(dups)}')
                got = parse_summary(old)
                for k in ('clauses',) + CLAUSE_STATUSES + ('annotated',):
                    exp = parse_summary(want).get(k, 0)
                    if got.get(k, 0) != exp:
                        why.append(f'{k}: says {got.get(k, 0)}, tables/tree say {exp}')
            problems.append((req_id, '; '.join(why) or 'formatting'))
            if fix:
                txt = (txt.replace(old, want) if m
                       else txt.rstrip('\n') + '\n\n' + want + '\n')
                open(path, 'w', encoding='utf-8').write(txt)
                fixed += 1

    if totals_only or fix or not problems:
        print(f'reports: {len(reports)}   clauses: {totals["clauses"]}')
        for k in CLAUSE_STATUSES:
            print(f'  {totals.get(k, 0):5d}  {k}')

    if problems and not fix:
        print(f'\nMISMATCH: {len(problems)} report(s) whose SUMMARY disagrees '
              f'with their own tables or the tree:')
        for rid, why in problems[:40]:
            print(f'  {rid:16s} {why}')
        if len(problems) > 40:
            print(f'  ... and {len(problems) - 40} more')
        print('\nRun with --fix to regenerate them from the tables.')
        return 1

    if fix:
        print(f'\nrewrote {fixed} SUMMARY line(s)')
    else:
        print('\nOK: every SUMMARY matches its tables and the tree')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
