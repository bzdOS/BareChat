# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
import importlib.util, os, shutil, subprocess, sys, tempfile, unittest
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


PRIV = ['10.1.2.3', 'http://10.1.2.3:8448', '172.16.0.9', '172.31.255.1:80', '127.0.0.1', '169.254.7.7',
        '192.' + '168.1.20', 'http://192.' + '168.0.5:8448/x']
CLEAN = ['version 1.0.1', '2.10.3.1 beta', 'at 10.30 on 12.11.2026', 'server 8.8.8.8', '172.32.0.1',
         '172.15.0.1', '1.10.1.2.3', '110.1.2.3', 'build 10.1.2', '11.1.2.3']


class PrivateIpTest(unittest.TestCase):
    def one(self, label):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        with open(os.path.join(d, 'a.xml'), 'w', encoding='utf-8') as f:
            f.write(XML % label)
        return run(d)

    def test_private_addresses_flagged_in_scan(self):
        for a in PRIV:
            self.assertIn('private-ip', {n for n, _ in check_frames.scan('Сервер ' + a + ' готов')}, a)

    def test_private_addresses_fail_cli_xml(self):
        for a in PRIV:
            r = self.one('Сервер ' + a)
            self.assertEqual(r.returncode, 1, a + r.stdout)
            self.assertIn('a.xml:', r.stdout)

    def test_clean_strings_stay_clean(self):
        for a in CLEAN:
            r = self.one('Анна: ' + a)
            self.assertEqual(r.returncode, 0, a + r.stdout)

    @unittest.skipUnless(shutil.which('tesseract'), 'no tesseract')
    def test_png_private_ip(self):
        d = PngTest.png(self, 'Server http://10.1.2.3:8448')
        self.assertEqual(run(d).returncode, 1)
        self.assertEqual(run(PngTest.png(self, 'Version 1.0.1 at 10.30')).returncode, 0)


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


class NewChecksTest(unittest.TestCase):
    def dirx(self, files):
        d = tempfile.mkdtemp(); self.addCleanup(shutil.rmtree, d)
        for n, label in files.items():
            with open(os.path.join(d, n), 'w', encoding='utf-8') as f:
                f.write(XML % label)
        return d

    def test_duplicate_frames_red_distinct_green(self):
        r = run(self.dirx({'2-work.xml': 'Анна', '3-showmore.xml': 'Анна'}))
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn('duplicate:2-work.xml==3-showmore.xml', r.stdout)
        self.assertEqual(run(self.dirx({'2-work.xml': 'Анна', '3-showmore.xml': 'Илья'})).returncode, 0)

    def test_banner_and_placeholder_server_red(self):
        for bad in ('Эта комната не защищена сквозным шифрованием', 'This room is not end-to-end encrypted',
                    'Сервер: https://server.invalid/', 'Activate Windows'):
            self.assertEqual(run(self.dirx({'a.xml': bad})).returncode, 1, bad)
        self.assertEqual(run(self.dirx({'a.xml': 'Сервер: https://matrix.example.org/'})).returncode, 0)

    def test_foreign_server_address_red_neutral_green(self):
        for bad in ('Сервер: https://chat.corp.test/', 'https://matrix.example.org.evil.test/', 'http://matrix.example.com'):
            self.assertEqual(run(self.dirx({'a.xml': bad})).returncode, 1, bad)
        self.assertEqual(run(self.dirx({'a.xml': 'https://matrix.example.org/x'})).returncode, 0)

    def test_neutral_address_matches_data_file(self):
        import json
        d = json.load(open(os.path.join(os.path.dirname(check_frames.__file__), 'showcase.json'), encoding='utf-8'))
        import seed
        addr = seed.client_value(d, 'server_address')
        self.assertEqual(run(self.dirx({'a.xml': 'Сервер: ' + addr})).returncode, 0)
        self.assertEqual(seed.client_value(d, 'windows_display_name'), d['personas']['anna'])
        out = subprocess.run([sys.executable, seed.__file__, '--print-client', 'server_address'],
                             capture_output=True, text=True)
        self.assertEqual(out.stdout.strip(), addr)


@unittest.skipUnless(importlib.util.find_spec('PIL') and importlib.util.find_spec('numpy'), 'no PIL/numpy')
class SliverTest(unittest.TestCase):
    """A line scrolled off under the app bar leaves descender tips: a thin
    isolated speck group must be red, a whole first line must stay green."""

    def frame(self, draw):
        from PIL import Image, ImageDraw
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        im = Image.new('RGB', (400, 200), (249, 249, 249))
        draw(ImageDraw.Draw(im))
        im.save(os.path.join(d, 'f.png'))
        return os.path.join(d, 'f.png')

    def test_descender_tips_red(self):
        def draw(dr):
            dr.text((20, 30), 'Настройки', fill='black')
            for x in (45, 118, 322, 394):
                dr.rectangle([x, 72, x + 1, 72], fill='black')
        p = self.frame(draw)
        self.assertEqual(check_frames.slivers(p), [(72, 72)])
        r = run(os.path.dirname(p))
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn('partial-row@y72', r.stdout)

    def test_whole_first_line_green(self):
        def draw(dr):
            dr.text((20, 30), 'Настройки', fill='black')
            dr.text((16, 90), 'Отображаемое имя', fill='black')
        p = self.frame(draw)
        self.assertEqual(check_frames.slivers(p), [])
        r = run(os.path.dirname(p))
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_half_clipped_line_red(self):
        # lower half of a line left under the app bar: its first visible row
        # is already dense glyph strokes, and tesseract cannot read it
        def draw(dr):
            from PIL import ImageFont
            dr.text((16, 66), 'Сервер: https://matrix.example.org', fill='black',
                    font=ImageFont.load_default(size=20))
            dr.rectangle([0, 0, 400, 78], fill=(249, 249, 249))  # app bar covers the top
        p = self.frame(draw)
        hits = check_frames.slivers(p)
        self.assertEqual(len(hits), 1, hits)
        self.assertLessEqual(hits[0][1] - hits[0][0], 16)
        r = run(os.path.dirname(p))
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn('partial-row', r.stdout)

    def test_whole_caps_line_green(self):
        # a whole line whose first row is dense (all caps) must stay green
        def draw(dr):
            from PIL import ImageFont
            f = ImageFont.load_default(size=40)
            dr.text((16, 80), 'УСТРОЙСТВА', fill='black', font=f)
        p = self.frame(draw)
        self.assertEqual(check_frames.slivers(p), [])
        r = run(os.path.dirname(p))
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_rule_and_dust_not_flagged(self):
        def draw(dr):
            dr.text((20, 30), 'Настройки', fill='black')
            dr.line([16, 80, 384, 80], fill='black', width=1)  # field border: one wide run
            dr.point((200, 140), fill='black')                 # single dust speck
        p = self.frame(draw)
        self.assertEqual(check_frames.slivers(p), [])


if __name__ == '__main__':
    unittest.main()
