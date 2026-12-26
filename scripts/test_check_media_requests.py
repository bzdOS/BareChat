#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""check_media_requests.py is red on a second place and green on the one."""

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from check_media_requests import HOME, problems  # noqa: E402


def tree(files):
    root = Path(tempfile.mkdtemp())
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
    return root


class Check(unittest.TestCase):
    def test_the_one_file_is_green(self):
        self.assertEqual(problems(tree({HOME: "h.set(HttpHeaders.authorizationHeader, t);"})), [])

    def test_each_other_place_is_red(self):
        for text in [
            "NetworkImage(url, headers: backend.mediaAuthHeaders)",
            "final t = backend.getAccessTokenSync();",
            "request.headers.set(HttpHeaders.authorizationHeader, x);",
            "final h = {'Authorization': 'Bearer $t'};",
            "VideoPlayerController.networkUrl(Uri.parse(u), httpHeaders: h)",
        ]:
            self.assertTrue(problems(tree({'lib/barechat/ui/a.dart': text})), text)

    def test_an_address_in_a_player_or_handed_out_is_red(self):
        for text in [
            "VideoPlayerController.networkUrl(Uri.parse(u))",
            "return UrlSource(widget.url);",
            "Clipboard.setData(ClipboardData(text: resolveMxc(mxc)));",
            "final md = '[$name](${resolveMxc(mxc)})';",
            "await launchUrl(Uri.parse(resolveMxc(mxc)));",
        ]:
            for name in ['lib/barechat/ui/a.dart', HOME]:
                self.assertTrue(problems(tree({name: text})), text)


if __name__ == '__main__':
    unittest.main()
