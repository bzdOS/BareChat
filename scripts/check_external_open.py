#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""What leaves the app for the system goes through features/open_external.dart,
and only it (and the few files below) calls the system. canLaunchUrl is not
called anywhere: Android 11 and later answers no for every address whose kind
the manifest does not list, so a button that asks first does nothing."""

import re
import sys
from pathlib import Path

CALL = re.compile(r'\b(?:launchUrl|launchUrlString|OpenFilex\.open)\(')
ASK = re.compile(r'\bcanLaunch(?:Url|UrlString)?\b')
OWN = {
    'lib/barechat/features/open_external.dart': 1,
    'lib/barechat/features/contact_export.dart': 1,  # the card it wrote
    'lib/barechat/features/download_history.dart': 1,  # a file it saved
}


def violations(root):
    found = []
    for path in sorted(Path(root, 'lib').rglob('*.dart')):
        name = path.relative_to(root).as_posix()
        code = [line for line in path.read_text(encoding='utf-8').splitlines()
                if not line.lstrip().startswith('//')]
        calls = sum(len(CALL.findall(line)) for line in code)
        if calls > OWN.get(name, 0):
            found.append(f'{name}: {calls} direct opens, {OWN.get(name, 0)} allowed')
        if any(ASK.search(line) for line in code):
            found.append(f'{name}: asks canLaunchUrl')
    return found


def main():
    found = violations(Path(__file__).resolve().parent.parent)
    for line in found:
        print(line)
    if found:
        print('open through openOutside in features/open_external.dart')
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main())
