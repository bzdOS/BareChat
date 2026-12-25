#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The access header is attached in one file: features/media_request.dart.

Red when another Dart file reads the token a media request is made with, sets
the access header, or hands headers to a picture or player request.
The assistant's provider keys (lib/barechat/agent/) are not that token.
"""

import re
import sys
from pathlib import Path

HOME = 'lib/barechat/features/media_request.dart'
# where the token and the account's address come from
SOURCES = {
    'lib/barechat/barechat_backend.dart',
    'lib/barechat/session_backend.g.dart',
    'lib/barechat/domain/matrix_backend.dart',
    'lib/barechat/backend/rust_sdk_backend.dart',
}
RULES = [
    ('the media token', re.compile(r'\b(getAccessTokenSync|mediaAccess|mediaAuthHeaders)\b')),
    ('an access header', re.compile(r'authorizationHeader|[\'"]Authorization[\'"]', re.I)),
    ('headers on a media request',
     re.compile(r'\b(NetworkImage|Image\.network|networkUrl|UrlSource)\s*\((?:[^()]|\([^()]*\))*?\b(headers|httpHeaders)\s*:')),
]


def problems(root: Path) -> list[str]:
    found = []
    for path in sorted((root / 'lib').rglob('*.dart')):
        rel = path.relative_to(root).as_posix()
        if rel == HOME or rel.startswith('lib/barechat/agent/'):
            continue
        code = re.sub(r'(?m)^\s*//.*$', '', path.read_text(encoding='utf-8'))
        for what, rule in RULES:
            if rel in SOURCES and what == 'the media token':
                continue
            for match in rule.finditer(code):
                line = code.count('\n', 0, match.start()) + 1
                found.append(f'{rel}:{line}: {what} outside {HOME}')
    return found


if __name__ == '__main__':
    bad = problems(Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).parent.parent))
    print('\n'.join(bad) if bad else 'check_media_requests: OK')
    sys.exit(1 if bad else 0)
