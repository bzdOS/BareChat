# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Capture tool tests: fakes of guest_input / guest ps / adb only, nothing live."""
import io, json, os, shutil, subprocess, sys, tempfile, unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import capture
import seed

DATA_PATH = os.path.join(capture.HERE, 'showcase.json')
REAL = 'https://stand.real.example:8448'
ENV = {'SHOWCASE_USER': 'acct-user', 'SHOWCASE_PASSWORD': 'p4ss w0rd!', 'STAND_HOMESERVER': REAL + '/'}
RECT = (100, 50, 1380, 770)


def png(w, h, color):
    from PIL import Image
    b = io.BytesIO()
    Image.new('RGB', (w, h), color).save(b, 'PNG')
    return b.getvalue()


def load():
    with open(DATA_PATH, encoding='utf-8') as f:
        return json.load(f)


def node(i, box, name=''):
    return {'id': i, 'type': 'x', 'name': name, 'box': box, 'offscreen': False}


class FakeRun:
    """subprocess.run stand-in: records argv; answers per script name."""
    def __init__(self, reset=(0, 'OK guest_reset_app: reset'), launch=(0, 'OK guest_launch: up')):
        self.cmds, self.answers = [], {'guest_reset_app.py': reset, 'guest_launch.py': launch}

    def __call__(self, cmd, **kw):
        self.cmds.append(list(cmd))
        rc, out = self.answers[os.path.basename(cmd[1])]
        return subprocess.CompletedProcess(cmd, rc, out + '\n', '')


class FakeGuest:
    def __init__(self, screen=(1600, 900), run=None):
        self.calls, self.stdins, self.screen = [], [], screen
        self.n = 0
        self.run = run or FakeRun()

    def gi(self, *args, stdin=None):
        self.calls.append(('gi',) + tuple(str(a) for a in args))
        self.stdins.append(stdin)
        if args[0] == 'screenshot':
            self.n += 1
            with open(args[1], 'wb') as f:
                f.write(png(*self.screen, (self.n, 0, 0)))
        return 'OK'

    def ps(self, script):
        self.calls.append(('ps',))
        x0, y0, x1, y1 = RECT
        return 0, 'junk\nWIN1\t%d\t%d\t%d\t%d\n' % (x0, y0, x1 - x0, y1 - y0)

    def nodes(self):
        import uia_reader
        ids = uia_reader.login_ids()
        return [node(ids['server'], (200, 200, 600, 240)), node(ids['user'], (200, 260, 600, 300)),
                node(ids['password'], (200, 320, 600, 360)),
                node('r1', (150, 100, 500, 160), 'Дача: планы на выходные'),
                node('r2', (150, 170, 500, 230), 'Книжный клуб'),
                node('s', (150, 600, 500, 660), 'Настройки')]

    def driver(self):
        return capture.WindowsDriver(self.gi, self.ps, self.nodes, sleep=lambda s: None, run=self.run,
                                     exe_dir='C:\\bc', environ={})

    def names(self):
        return [c[1:3] if c[0] == 'gi' else c for c in self.calls]


ANDROID_XML = '''<hierarchy>
<node class="android.widget.EditText" text="" content-desc="" bounds="[10,300][1070,400]"/>
<node class="android.widget.EditText" text="" content-desc="" bounds="[10,420][1070,520]"/>
<node class="android.widget.EditText" text="" content-desc="" bounds="[10,540][1070,640]"/>
<node class="android.view.View" text="Дача: планы на выходные" content-desc="" bounds="[0,200][1080,300]"/>
<node class="android.view.View" text="Книжный клуб" content-desc="" bounds="[0,320][1080,420]"/>
<node class="android.view.View" text="" content-desc="Настройки" bounds="[0,1700][500,1800]"/>
</hierarchy>'''


class FakeAdb:
    def __init__(self, identical=False):
        self.calls, self.identical, self.n = [], identical, 0

    def __call__(self, *args, stdin=None, binary=False):
        self.calls.append((args, stdin))
        if args[:2] == ('exec-out', 'cat'):
            return ANDROID_XML
        if args[:3] == ('shell', 'pm', 'clear'):
            return 'Success\n'
        if args[:2] == ('exec-out', 'screencap'):
            self.n += 0 if self.identical else 1
            return png(8, 8, (self.n, 1, 1))
        return b'' if binary else ''


class Boom:
    def __call__(self, *a, **k):
        raise AssertionError('transport touched')


class DryRun(unittest.TestCase):
    def test_lists_five_steps_and_touches_nothing(self):
        for plat in ('windows', 'android'):
            out = []
            d = os.path.join(tempfile.mkdtemp(), 'never')
            rc = capture.main(['--platform', plat, '--out', d, '--dry-run'],
                              driver_factory=Boom(), checker=Boom(), environ={}, say=out.append)
            self.assertEqual(rc, 0)
            self.assertEqual(len(out), 5, out)
            for name, line in zip(capture.FRAMES, out):
                self.assertIn(name, line)
            self.assertFalse(os.path.exists(d))

    def test_plan_names_match_checker_set(self):
        self.assertEqual(capture.FRAMES, ['01-login', '02-chat-list', '03-chat', '04-reactions', '05-settings'])


class WindowsTest(unittest.TestCase):
    def setUp(self):
        self.out = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.out)
        self.g = FakeGuest()
        capture.run_capture(self.g.driver(), 'windows', load(), self.out, 'acct-user', 'p4ss w0rd!',
                            'https://matrix.example.org', 'Анна Соколова', REAL, say=lambda s: None)

    def test_five_frames_written(self):
        self.assertEqual(sorted(os.listdir(self.out)), [f + '.png' for f in capture.FRAMES])

    def test_crop_is_window_rect_not_screen(self):
        from PIL import Image
        for f in capture.FRAMES:
            with Image.open(os.path.join(self.out, f + '.png')) as im:
                self.assertEqual(im.size, (RECT[2] - RECT[0], RECT[3] - RECT[1]))
                self.assertNotEqual(im.size, self.g.screen)

    def test_maximize_before_first_frame(self):
        names = self.g.names()
        mx = names.index(('key', 'Win+Up'))
        self.assertLess(mx, names.index(('screenshot', names[[i for i, c in enumerate(self.g.calls)
                                                              if c[:2] == ('gi', 'screenshot')][0]][1])))
        self.assertEqual(names[0], ('close', 'barechat'))   # prepare() closes first, then maximizes
        self.assertEqual(mx, 1)

    def test_mouse_parked_off_window_before_each_screenshot(self):
        calls = self.g.calls
        shots = [i for i, c in enumerate(calls) if c[:2] == ('gi', 'screenshot')]
        self.assertEqual(len(shots), 5)
        for i in shots:
            # scroll X Y 0 with the point outside the window rect, right before the screenshot
            prev = [c for c in calls[:i] if c[0] == 'gi' and c[1] == 'scroll'][-1]
            self.assertEqual(prev[-1], '0')
            x, y = int(prev[2]), int(prev[3])
            self.assertFalse(RECT[0] <= x < RECT[2] and RECT[1] <= y < RECT[3])

    def test_settings_frame_preceded_by_scroll_down_to_anchor(self):
        calls = self.g.calls
        last_shot = [i for i, c in enumerate(calls) if c[:2] == ('gi', 'screenshot')][-1]
        ups = [i for i, c in enumerate(calls) if c[:3] == ('gi', 'scroll', '--up')]
        self.assertEqual(ups, [])   # settings is reached by scrolling down, never up
        downs = [i for i, c in enumerate(calls) if c[:2] == ('gi', 'scroll') and c[-1] != '0']
        self.assertTrue(downs and downs[-1] < last_shot)
        # and no earlier frame is preceded by such a scroll
        first_shots = [i for i, c in enumerate(calls) if c[:2] == ('gi', 'screenshot')][:4]
        self.assertTrue(all(d > first_shots[-1] for d in downs))

    def test_login_frame_has_seed_server_and_display_name_before_screenshot(self):
        calls = self.g.calls
        first = [i for i, c in enumerate(calls) if c[:2] == ('gi', 'screenshot')][0]
        typed = [c[2] for c in calls[:first] if c[:2] == ('gi', 'type')]
        self.assertEqual(typed, ['https://matrix.example.org', 'Анна Соколова'])

    def test_real_server_typed_after_login_frame_before_enter(self):
        calls = self.g.calls
        first = [i for i, c in enumerate(calls) if c[:2] == ('gi', 'screenshot')][0]
        enter = [i for i, c in enumerate(calls) if c[:3] == ('gi', 'key', 'Enter')][0]
        self.assertGreater(enter, first)
        typed = [c[2] for c in calls[first:enter] if c[:2] == ('gi', 'type') and c[2] != '--stdin']
        self.assertEqual(typed, [REAL])
        # the field is selected and replaced (Ctrl+A right before the typing), never appended to
        i = [k for k, c in enumerate(calls) if c[:2] == ('gi', 'type') and c[2] == REAL and k > first][0]
        self.assertEqual(calls[i - 1], ('gi', 'key', 'Ctrl+A'))

    def test_password_only_on_stdin(self):
        flat = json.dumps(self.g.calls, ensure_ascii=False)
        self.assertNotIn('p4ss', flat)
        self.assertIn('p4ss w0rd!', self.g.stdins)


class WindowsPrepareTest(unittest.TestCase):
    def make(self, **kw):
        order = []
        g = FakeGuest(run=FakeRun(**kw))
        gi, run = g.gi, g.run
        g.gi = lambda *a, stdin=None: (order.append(('gi',) + tuple(a)), gi(*a, stdin=stdin))[1]
        g.run = lambda cmd, **k: (order.append(('run', os.path.basename(cmd[1]))), run(cmd, **k))[1]
        g.run.__self__ = run
        return g, order, run

    def test_order_close_reset_launch_maximize(self):
        g, order, run = self.make()
        g.driver().prepare()
        self.assertEqual(order, [('gi', 'close', 'barechat'), ('run', 'guest_reset_app.py'),
                                 ('run', 'guest_launch.py'), ('gi', 'key', 'Win+Up')])
        launch = run.cmds[1]
        self.assertEqual(launch[launch.index('--exe') + 1], 'C:\\bc\\barechat.exe')
        self.assertIn('--frame', launch)

    def test_run_as_passed_from_env(self):
        g, order, run = self.make()
        d = capture.WindowsDriver(g.gi, g.ps, g.nodes, sleep=lambda s: None, run=g.run, exe_dir='C:\\bc',
                                  environ={'BC_GUEST_RUN_AS': 'bob'})
        d.prepare()
        self.assertEqual(run.cmds[0][2:], ['--run-as', 'bob'])

    def test_reset_fail_raises_and_no_launch(self):
        g, order, run = self.make(reset=(1, 'FAIL guest_reset_app: x'))
        with self.assertRaises(capture.CaptureError) as cm:
            g.driver().prepare()
        self.assertIn('FAIL guest_reset_app: x', str(cm.exception))
        self.assertNotIn(('run', 'guest_launch.py'), order)
        self.assertNotIn(('gi', 'key', 'Win+Up'), order)

    def test_launch_fail_raises(self):
        g, order, run = self.make(launch=(1, 'FAIL guest_launch: no window ' + 'y' * 300))
        with self.assertRaises(capture.CaptureError) as cm:
            g.driver().prepare()
        self.assertIn('FAIL guest_launch', str(cm.exception))
        self.assertLessEqual(len(str(cm.exception)), 160)
        self.assertNotIn(('gi', 'key', 'Win+Up'), order)


class SeedValueTest(unittest.TestCase):
    def test_server_comes_from_print_client(self):
        r = subprocess.run([sys.executable, os.path.join(capture.HERE, 'seed.py'), '--print-client',
                            'server_address'], capture_output=True, text=True)
        want = r.stdout.strip()
        self.assertNotIn('server.invalid', want)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        data = load()
        data['client']['server_address'] = 'https://chat.custom.example'
        p = os.path.join(d, 'x.json')
        json.dump(data, open(p, 'w', encoding='utf-8'), ensure_ascii=False)
        g = FakeGuest()
        rc = capture.main(['--platform', 'windows', '--out', os.path.join(d, 'o'), '--data', p],
                          driver_factory=lambda plat, serial: g.driver(), checker=lambda o: (0, 'OK'),
                          environ=ENV, say=lambda s: None)
        self.assertEqual(rc, 0)
        typed = [c[2] for c in g.calls if c[:2] == ('gi', 'type')]
        self.assertEqual(typed[0], 'https://chat.custom.example')
        # default data: the same value seed prints
        g2 = FakeGuest()
        capture.main(['--platform', 'windows', '--out', os.path.join(d, 'o2')],
                     driver_factory=lambda plat, serial: g2.driver(), checker=lambda o: (0, 'OK'),
                     environ=ENV, say=lambda s: None)
        self.assertEqual([c[2] for c in g2.calls if c[:2] == ('gi', 'type')][0], want)


class AndroidTest(unittest.TestCase):
    def run_it(self, identical):
        out = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, out)
        adb = FakeAdb(identical)
        say = []
        rc = capture.main(['--platform', 'android', '--out', out],
                          driver_factory=lambda plat, serial: capture.AndroidDriver(adb, sleep=lambda s: None),
                          checker=lambda o: (0, 'OK 5 frame(s) clean'), environ=ENV, say=say.append)
        return rc, adb, out, say

    def test_distinct_frames_pass(self):
        rc, adb, out, say = self.run_it(False)
        self.assertEqual(rc, 0, say)
        self.assertEqual(sorted(os.listdir(out)), [f + '.png' for f in capture.FRAMES])

    def test_identical_consecutive_frames_fail(self):
        rc, adb, out, say = self.run_it(True)
        self.assertEqual(rc, 1)
        self.assertTrue(any('identical' in s for s in say), say)

    def test_settings_scrolled_to_top_and_secret_not_in_argv(self):
        rc, adb, out, say = self.run_it(False)
        shots = [i for i, (a, _) in enumerate(adb.calls) if a[:2] == ('exec-out', 'screencap')]
        swipes = [i for i, (a, _) in enumerate(adb.calls) if a[:3] == ('shell', 'input', 'swipe')]
        self.assertTrue(swipes and max(swipes) < shots[-1] and min(swipes) > shots[-2])
        self.assertNotIn('p4ss', json.dumps([a for a, _ in adb.calls]))
        self.assertTrue(any(s and 'p4ss%sw0rd!' in s for _, s in adb.calls))

    def test_server_typed_before_login_frame(self):
        rc, adb, out, say = self.run_it(False)
        first = [i for i, (a, _) in enumerate(adb.calls) if a[:2] == ('exec-out', 'screencap')][0]
        typed = [a[3] for a, _ in adb.calls[:first] if a[:3] == ('shell', 'input', 'text')]
        self.assertEqual(typed, ['https://matrix.example.org'])

    def test_real_server_typed_after_login_frame_before_enter(self):
        rc, adb, out, say = self.run_it(False)
        c = adb.calls
        first = [i for i, (a, _) in enumerate(c) if a[:2] == ('exec-out', 'screencap')][0]
        enter = [i for i, (a, _) in enumerate(c) if a[:3] == ('shell', 'input', 'keyevent') and a[3] == 'KEYCODE_ENTER'][0]
        typed = [a[3] for a, _ in c[first:enter] if a[:3] == ('shell', 'input', 'text')]
        self.assertEqual(typed, [REAL + '/'])   # raw env value, as scenario.py types it; secrets go via stdin


class AndroidPrepareTest(unittest.TestCase):
    def test_stop_clear_launch_then_wake(self):
        adb = FakeAdb()
        capture.AndroidDriver(adb, sleep=lambda s: None).prepare()
        pkg = 'im.barechat'
        self.assertEqual([a for a, _ in adb.calls], [
            ('shell', 'am', 'force-stop', pkg),
            ('shell', 'pm', 'clear', pkg),
            ('shell', 'monkey', '-p', pkg, '-c', 'android.intent.category.LAUNCHER', '1'),
            ('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP')])

    def test_clear_not_success_raises_without_launch(self):
        adb = FakeAdb()
        inner = adb.__call__
        adb2 = lambda *a, **k: ('Failed' if a[:3] == ('shell', 'pm', 'clear') else inner(*a, **k))
        with self.assertRaises(capture.CaptureError):
            capture.AndroidDriver(adb2, sleep=lambda s: None).prepare()


class RealServerEnvTest(unittest.TestCase):
    def test_missing_env_is_capture_error_naming_variable(self):
        for plat in ('windows', 'android'):
            out = []
            env = {k: v for k, v in ENV.items() if k != 'STAND_HOMESERVER'}
            rc = capture.main(['--platform', plat, '--out', tempfile.mkdtemp()],
                              driver_factory=Boom(), environ=dict(env, ANDROID_SERIAL='x'), say=out.append)
            self.assertEqual(rc, 1)
            self.assertIn('STAND_HOMESERVER', out[0])
            self.assertTrue(out[0].startswith('CAPTURE FAIL'))

    def test_windows_trailing_slash_stripped_like_stand_scenario(self):
        g = FakeGuest()
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d)
        env = dict(ENV, ANDROID_SERIAL='x')
        capture.main(['--platform', 'windows', '--out', d], driver_factory=lambda p, s: g.driver(),
                     checker=lambda o: (0, 'OK'), environ=env, say=lambda s: None)
        self.assertIn(REAL, [c[2] for c in g.calls if c[:2] == ('gi', 'type')])


class CheckerTest(unittest.TestCase):
    def go(self, rc):
        out = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, out)
        g = FakeGuest()
        return capture.main(['--platform', 'windows', '--out', out],
                            driver_factory=lambda plat, serial: g.driver(),
                            checker=lambda o: (rc, 'FAIL 1 finding(s)' if rc else 'OK'),
                            environ=ENV, say=lambda s: None)

    def test_defects_exit_nonzero(self):
        self.assertEqual(self.go(1), 1)
        self.assertEqual(self.go(2), 1)

    def test_clean_exit_zero(self):
        self.assertEqual(self.go(0), 0)

    def test_missing_credentials_fail_naming_variables_only(self):
        out = []
        rc = capture.main(['--platform', 'windows', '--out', tempfile.mkdtemp()],
                          driver_factory=Boom(), environ={'SHOWCASE_USER': 'u'}, say=out.append)
        self.assertEqual(rc, 1)
        self.assertIn('SHOWCASE_PASSWORD', out[0])


class RectParse(unittest.TestCase):
    def test_zero_or_two_windows_rejected(self):
        for t in ('', 'WIN1\t0\t0\t10\t10\nWIN1\t5\t5\t10\t10\n', 'WIN1\t0\t0\t0\t0\n'):
            with self.assertRaises(capture.CaptureError):
                capture.parse_window_rect(t)


if __name__ == '__main__':
    unittest.main()
