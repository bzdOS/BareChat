#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
import tempfile
import unittest
from pathlib import Path

from check_external_open import violations


class ExternalOpenTest(unittest.TestCase):
    def check(self, name, text):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root, name)
            path.parent.mkdir(parents=True)
            path.write_text(text, encoding='utf-8')
            return violations(root)

    def test_a_new_direct_open_is_found(self):
        for call in ('await launchUrl(u);', 'launchUrlString(s);', 'OpenFilex.open(p);'):
            self.assertTrue(self.check('lib/barechat/ui/widgets/bubble/x.dart', call), call)

    def test_more_calls_than_listed_are_found(self):
        self.assertTrue(self.check('lib/barechat/features/open_external.dart',
                                   'launchUrl(a);\n' * 2))

    def test_asking_first_is_found(self):
        for ask in ('if (await canLaunchUrl(u)) {}', 'canLaunchUrlString(s);'):
            self.assertTrue(self.check('lib/barechat/features/open_external.dart', ask), ask)

    def test_listed_calls_helpers_and_comments_pass(self):
        self.assertEqual(self.check('lib/barechat/features/open_external.dart',
                                    'launchUrl(a);'), [])
        self.assertEqual(self.check('lib/a.dart', '// canLaunchUrl(x)\nopenOutside(u);'), [])


if __name__ == '__main__':
    unittest.main()
