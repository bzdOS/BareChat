#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""Build the requirement -> test graph from in-test annotations, and show the holes.

A test declares what it covers with a comment on the line above it, or anywhere
inside its body:

    // covers: REQ-CHAT-056 C2
    testWidgets('a message with a link shows the hint, not a preview card', ...)

    // covers: REQ-CHAT-056 C1, C2
    // covers: REQ-MISC-017          <- whole requirement, no clause breakdown

`covers:` reuses the `realizes:` convention this repo already documents for
production code (see the header of requirements/map/*.xml), kept as a distinct
word so the two directions — code implements, test checks — stay greppable
apart.

Why annotations rather than a separate mapping file: a mapping file drifts the
first time somebody renames a test, and nothing notices. An annotation moves
with the test it belongs to.

    python3 scripts/req_coverage.py              # summary + the holes
    python3 scripts/req_coverage.py REQ-CHAT-056 # one requirement in detail
    python3 scripts/req_coverage.py --orphans    # test files with no annotation
    python3 scripts/req_coverage.py --strict     # exit 1 if an implemented
                                                 # requirement has no test
"""

import collections
import glob
import re
import sys
import xml.etree.ElementTree as ET

# [A-Z0-9]+ and not [A-Z]+: area codes may carry digits, e.g. REQ-E2EE-014,
# which an [A-Z]+ class silently refuses to match.
COVERS = re.compile(r'covers:\s*(REQ-[A-Z0-9]+-\d+)((?:\s*,?\s*C\d+)*)', re.I)
CLAUSE = re.compile(r'C(\d+)')
DECL = re.compile(r'^\s*(?:testWidgets|test)\(', re.M)

TEST_GLOBS = ('test/**/*.dart', 'integration_test/**/*.dart', 'native/barechat_core/src/lib.rs', 'tool/*.dart')


def requirements():
    """{req_id: (area, verdict)} for every requirement that has an audit entry."""
    verdicts = {}
    for path in sorted(glob.glob('requirements/audit/*.xml')):
        if path.endswith('index.xml'):
            continue
        for el in ET.parse(path).getroot():
            if el.get('ID'):
                verdicts[el.get('ID')] = el.get('VERDICT') or '(none)'
    out = {}
    for path in sorted(glob.glob('requirements/map/*.xml')):
        if path.endswith('index.xml'):
            continue
        area = path.split('/')[-1].removesuffix('.xml')
        for el in ET.parse(path).getroot():
            rid = el.get('ID')
            if rid:
                out[rid] = (area, verdicts.get(rid, '(no audit entry)'))
    return out


def annotations():
    """(graph, files_seen, files_annotated, declared_tests)."""
    graph = collections.defaultdict(list)   # req_id -> [(file, line, clauses)]
    files_seen = files_annotated = declared = 0
    for pattern in TEST_GLOBS:
        for path in sorted(glob.glob(pattern, recursive=True)):
            try:
                lines = open(path, encoding='utf-8', errors='ignore').read().splitlines()
            except OSError:
                continue
            files_seen += 1
            hit = False
            for n, line in enumerate(lines, 1):
                declared += 1 if DECL.match(line) else 0
                m = COVERS.search(line)
                if m:
                    hit = True
                    clauses = CLAUSE.findall(m.group(2) or '')
                    graph[m.group(1).upper()].append((path, n, clauses))
            files_annotated += 1 if hit else 0
    return graph, files_seen, files_annotated, declared


def show_one(req_id, reqs, graph):
    if req_id not in reqs:
        print(f'NOT FOUND: {req_id}')
        return 1
    area, verdict = reqs[req_id]
    print(f'{req_id}  [{verdict}]  {area}')
    hits = graph.get(req_id, [])
    if not hits:
        print('  covered by: NOTHING')
        print('  (no test anywhere carries `covers: ' + req_id + '`)')
        return 0
    by_clause = collections.defaultdict(list)
    for path, line, clauses in hits:
        for c in (clauses or ['-']):
            by_clause[c].append(f'{path}:{line}')
    for clause in sorted(by_clause, key=lambda c: (c == '-', c)):
        label = 'whole requirement' if clause == '-' else f'C{clause}'
        print(f'  {label:20s} {", ".join(by_clause[clause])}')
    return 0


def main(argv):
    reqs = requirements()
    graph, files_seen, files_annotated, declared = annotations()

    if argv and argv[0].startswith('REQ-'):
        return show_one(argv[0].upper(), reqs, graph)

    if '--orphans' in argv:
        print('Test files with no `covers:` annotation at all:\n')
        n = 0
        for pattern in TEST_GLOBS:
            for path in sorted(glob.glob(pattern, recursive=True)):
                try:
                    src = open(path, encoding='utf-8', errors='ignore').read()
                except OSError:
                    continue
                if not DECL.search(src):
                    continue          # no tests in it, not an orphan
                if not COVERS.search(src):
                    print(f'  {path}')
                    n += 1
        print(f'\n{n} file(s) declare tests but map to no requirement')
        return 0

    by_verdict = collections.Counter()
    uncovered = collections.defaultdict(list)
    for rid, (area, verdict) in sorted(reqs.items()):
        covered = rid in graph
        by_verdict[(verdict, covered)] += 1
        if not covered:
            uncovered[verdict].append(rid)

    print(f'annotated test files: {files_annotated} of {files_seen}')
    print(f'test declarations:    {declared}')
    print(f'requirements:         {len(reqs)}')
    print(f'mapped requirements:  {len(graph)}\n')

    print(f'{"verdict":14s} {"covered":>8s} {"uncovered":>10s}')
    for verdict in sorted({verdict for _, verdict in reqs.values()}):
        c = by_verdict[(verdict, True)]
        u = by_verdict[(verdict, False)]
        print(f'{verdict:14s} {c:8d} {u:10d}')

    holes = uncovered.get('implemented', [])
    if holes:
        print(f'\nimplemented but mapped to no test ({len(holes)}):')
        for rid in holes:
            print(f'  {rid}')

    if '--strict' in argv and holes:
        print(f'\nFAIL: {len(holes)} implemented requirement(s) have no covering test')
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
