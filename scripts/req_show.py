#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""Print one requirement and its audit entry, as plain text.

Exists so that a reconciliation worker never has to parse the requirement XML
itself — that was the single most error-prone step when the job was described
in prose. Read-only: this script never writes to requirements/.

    python3 scripts/req_show.py REQ-CHAT-056     # one requirement
    python3 scripts/req_show.py --list           # every ID, with its verdict
    python3 scripts/req_show.py --list missing   # only IDs with that verdict
"""

import glob
import sys
import xml.etree.ElementTree as ET


def entries(kind):
    """Yield (area, element) for every requirement in map/ or audit/."""
    for path in sorted(glob.glob(f'requirements/{kind}/*.xml')):
        area = path.split('/')[-1].removesuffix('.xml')
        if area == 'index':
            continue
        for el in ET.parse(path).getroot():
            if el.get('ID'):
                yield area, el


def find(kind, req_id):
    for area, el in entries(kind):
        if el.get('ID') == req_id:
            return area, el
    return None, None


def field(el, name):
    return ' '.join((el.findtext(name) or '').split()) or '(empty)'


def show(req_id):
    area, req = find('map', req_id)
    if req is None:
        print(f'NOT FOUND: {req_id}')
        print('Run `python3 scripts/req_show.py --list` to see valid IDs.')
        return 1
    _, audit = find('audit', req_id)

    print(f'ID:      {req_id}')
    print(f'AREA:    {area}')
    print(f'MAP:     requirements/map/{area}.xml')
    print(f'AUDIT:   requirements/audit/{area}.xml')
    print(f'VERDICT: {audit.get("VERDICT") if audit is not None else "(no audit entry)"}')
    print(f'ISSUES:  {field(req, "issues")}')
    print()
    for name in ('actor', 'action', 'goal'):
        print(f'{name.upper():8s} {field(req, name)}')
    print()
    print('VERIFY (this is the text you split into clauses):')
    print(field(req, 'verify'))

    if audit is not None:
        for name in ('evidence', 'gap'):
            print()
            print(f'{name.upper()}:')
            print(field(audit, name))
    return 0


def show_list(verdict_filter=None):
    audits = {el.get('ID'): el.get('VERDICT') for _, el in entries('audit')}
    n = 0
    for area, el in entries('map'):
        rid = el.get('ID')
        verdict = audits.get(rid, '(none)')
        if verdict_filter and verdict != verdict_filter:
            continue
        print(f'{rid:16s} {verdict:12s} {area}')
        n += 1
    print(f'\n{n} requirement(s)')
    return 0


if __name__ == '__main__':
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        sys.exit(2)
    if args[0] == '--list':
        sys.exit(show_list(args[1] if len(args) > 1 else None))
    sys.exit(show(args[0]))
