#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""What no person can get to: each kind is red on a tree built with it, and its near miss is not."""
import importlib.util
import pathlib
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location('route_reach', HERE / 'check_route_reachability.py')
reach = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(reach)

APP = '''
void main() => runApp(const Shell());

class Shell extends StatelessWidget {
  const Shell();
  Widget build(BuildContext c) =>
      Bar(onUsed: () {}, onDead: () {}, child: const Leaf());
}

class Bar extends StatelessWidget {
  const Bar({this.onUsed, this.onDead});
  final VoidCallback? onUsed;
  final VoidCallback? onDead;
  Widget build(BuildContext c) {
    if (onDead == null) return const Text('');
    return Button(onTap: onUsed);
  }
}

// Orphan( is only named in a comment.
class Orphan extends StatelessWidget {
  const Orphan();
  Widget build(BuildContext c) => const OnlyFromOrphan();
}

class OnlyFromOrphan extends StatelessWidget {
  const OnlyFromOrphan();
  Widget build(BuildContext c) => const Text('');
}

class Base extends StatelessWidget {
  const Base({this.onPart});
  final VoidCallback? onPart;
  Widget build(BuildContext c) => const Text('');
}

extension Parts on Base {
  Widget part() => Button(onTap: onPart);
}

class Leaf extends Base {
  const Leaf();
}

class Lost extends Base {
  const Lost();
}
'''

UI = '''
void show() => _reached();
void _reached() {}
void _left() => _leftToo();
void _leftToo() {}
'''

FIXTURES = '''
Fixture _orphanFixture() {
  return Fixture(body: Orphan());
}
Fixture _plainFixture() {
  // Orphan() in a comment
  return Fixture(body: Shell());
}
final fixtures = {
  'orphan-view': _orphanFixture(),
  'plain': _plainFixture(),
};
'''


class Unreached(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / 'lib/barechat/ui').mkdir(parents=True)
            (root / 'lib/main.dart').write_text(APP)
            (root / 'lib/barechat/ui/screen.dart').write_text(UI)
            cls.findings = reach.unreached(tmp)
        cls.names = {f['name'] for f in cls.findings}

    def test_screen_nothing_constructs_and_what_only_it_opens(self):
        self.assertLessEqual({'Orphan', 'OnlyFromOrphan', 'Lost'}, self.names)
        self.assertFalse({'Shell', 'Bar', 'Leaf', 'Base'} & self.names)

    def test_handler_only_compared_with_null(self):
        self.assertIn('Bar.onDead', self.names)
        self.assertNotIn('Bar.onUsed', self.names)
        self.assertNotIn('Base.onPart', self.names)

    def test_private_method_no_public_code_reaches(self):
        self.assertLessEqual({'_left', '_leftToo'}, self.names)
        self.assertNotIn('_reached', self.names)

    def test_a_fixture_that_mounts_it_is_not_coverage(self):
        allowed = {f"{f['file']} {f['name']}": 'x' for f in self.findings}
        wrong = reach.report_unreached(self.findings, FIXTURES, allowed, set())
        self.assertEqual(len(wrong), 1, wrong)
        self.assertIn('orphan-view', wrong[0])
        self.assertEqual(reach.report_unreached(self.findings, FIXTURES, allowed, {'orphan-view'}), [])

    def test_stale_excuse_is_red(self):
        allowed = {f"{f['file']} {f['name']}": 'x' for f in self.findings}
        allowed['lib/gone.dart Gone'] = 'x'
        wrong = reach.report_unreached(self.findings, '', allowed, set())
        self.assertEqual(len(wrong), 1, wrong)


if __name__ == '__main__':
    unittest.main()
