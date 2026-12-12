#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""Print one requirement from requirements/map/ as plain text.

Exists so that nobody has to parse the requirement XML by hand. Read-only:
this script never writes to requirements/.

    python3 scripts/req_show.py REQ-CHAT-056     # one requirement
    python3 scripts/req_show.py --list           # every ID, with its area
"""

import glob
import sys
import xml.etree.ElementTree as ET


def entries(kind):
    """Yield (area, element) for every requirement in requirements/<kind>/."""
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

    print(f'ID:      {req_id}')
    print(f'AREA:    {area}')
    print(f'MAP:     requirements/map/{area}.xml')
    print(f'ISSUES:  {field(req, "issues")}')
    print()
    for name in ('actor', 'action', 'goal'):
        print(f'{name.upper():8s} {field(req, name)}')
    print()
    print('VERIFY (this is the text you split into clauses):')
    print(field(req, 'verify'))

    return 0


def show_list():
    n = 0
    for area, el in entries('map'):
        print(f'{el.get("ID"):16s} {area}')
        n += 1
    print(f'\n{n} requirement(s)')
    return 0


if __name__ == '__main__':
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        sys.exit(2)
    if args[0] == '--list':
        sys.exit(show_list())
    sys.exit(show(args[0]))
