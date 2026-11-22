# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
import os, shutil, subprocess, sys, tempfile, unittest
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_frames

XML = '<semantics><node label="%s"/></semantics>'


def run(d):
    return subprocess.run([sys.executable, check_frames.__file__, d], capture_output=True, text=True)


class XmlTest(unittest.TestCase):
    def one(self, label):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        with open(os.path.join(d, 'a.xml'), 'w', encoding='utf-8') as f:
            f.write(XML % label)
        return run(d)

    def test_clean_green(self):
        r = self.one('Анна Соколова: Привет, едем на дачу в субботу')
        self.assertEqual((r.returncode, r.stdout.count('\n')), (0, 1), r.stdout)

    def test_dirty_red(self):
        for bad in ('bc_lin_anna', 'scn-12 step', 'hello from peer', '@anna:host.example', 'room_id_x', 'abc123'):
            r = self.one('Привет ' + bad)
            self.assertEqual(r.returncode, 1, bad + r.stdout)

    def test_empty_dir(self):
        d = tempfile.mkdtemp(); self.addCleanup(shutil.rmtree, d)
        self.assertNotEqual(run(d).returncode, 0)


CLASSES = {
    'scn-': 'шаг scn-42 пройден',
    'bc_': 'Привет, bc_анна на связи',
    'hello-from': 'сообщение hello-from-peer',
    'mxid': 'пишет @анна:сервер.example',
}


class RuleTest(unittest.TestCase):
    def classes(self, text):
        return {n for n, _ in check_frames.scan(text)}

    def test_clean_no_findings(self):
        self.assertEqual(check_frames.scan('Анна Соколова: едем на дачу в субботу'), [])

    def test_each_class_found(self):
        for name, text in CLASSES.items():
            self.assertIn(name, self.classes(text), name)

    def test_each_rule_alone_is_load_bearing(self):
        import re
        orig = list(check_frames.PATTERNS)
        self.addCleanup(lambda: setattr(check_frames, 'PATTERNS', orig))
        for name, text in CLASSES.items():
            check_frames.PATTERNS = [(n, re.compile(r'(?!x)x') if n == name else rx) for n, rx in orig]
            self.assertNotIn(name, self.classes(text), 'disabling %s did not silence it' % name)
            for other in CLASSES:
                if other != name:
                    self.assertIn(other, self.classes(CLASSES[other]))
        check_frames.PATTERNS = orig

    def test_bc_inside_russian_phrase_only_bc_rule(self):
        import re
        self.assertEqual(self.classes(CLASSES['bc_']), {'bc_'})
        orig = list(check_frames.PATTERNS)
        self.addCleanup(lambda: setattr(check_frames, 'PATTERNS', orig))
        check_frames.PATTERNS = [(n, re.compile(r'(?!x)x') if n == 'bc_' else rx) for n, rx in orig]
        self.assertEqual(check_frames.scan(CLASSES['bc_']), [])


@unittest.skipUnless(shutil.which('tesseract'), 'no tesseract')
class PngTest(unittest.TestCase):
    def png(self, text):
        from PIL import Image, ImageDraw, ImageFont
        d = tempfile.mkdtemp(); self.addCleanup(shutil.rmtree, d)
        im = Image.new('RGB', (900, 120), 'white')
        font = ImageFont.load_default(size=40)
        ImageDraw.Draw(im).text((20, 30), text, fill='black', font=font)
        im.save(os.path.join(d, 'f.png'))
        return d

    def test_dirty_red_clean_green(self):
        self.assertEqual(run(self.png('Signed in as bc_lin_anna')).returncode, 1)
        r = run(self.png('Showcase chat room'))
        self.assertEqual(r.returncode, 0, r.stdout)


if __name__ == '__main__':
    unittest.main()
