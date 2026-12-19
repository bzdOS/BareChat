#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Capture the five release-showcase frames on Windows or Android.

Usage: capture.py --platform windows|android --out DIR [--dry-run] [--data showcase.json]
                  [--serial ADB_SERIAL]

Frames, the same names on every platform: 01-login, 02-chat-list, 03-chat,
04-reactions, 05-settings (.png). After the last frame check_frames.py runs on
the output directory; the exit code is non-zero unless it reports clean.
--dry-run prints the plan and touches nothing (no guest, no adb, no files).

The account comes from the environment variables named in showcase.json
(capture.user_env / capture.password_env), read at run time; the password is
only ever passed on stdin and never printed. No account is registered.
The server address (and, on Windows, the cosmetic login name) is the value of
`seed.py --print-client`, the one source for every platform. That address is a
placeholder for frame 01-login only: before the credentials are typed, sign-in
overwrites the server field with the real homeserver as the client sees it,
STAND_HOMESERVER (the variable tool/windows/stand_scenario.py and
tool/android_scenario/scenario.py type into the field; missing = CaptureError).

Windows: the client window is maximized, every frame is the screenshot of the
guest screen cropped to the client window rectangle read through UI Automation,
the mouse is parked outside the window first (no tooltip).
Android: after each frame the screen must differ from the previous frame.
Settings: scrolled to the top before the frame.
"""
import argparse, json, os, re, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
for _d in (HERE, os.path.join(TOOL, 'windows'), os.path.join(TOOL, 'android_scenario')):
    if _d not in sys.path:
        sys.path.insert(0, _d)
import seed  # noqa: E402

REAL_SERVER_ENV = 'STAND_HOMESERVER'
FRAMES = ['01-login', '02-chat-list', '03-chat', '04-reactions', '05-settings']

PLAN = {
    'windows': [
        '01-login: maximize the client window, fill the server address (seed print-client), '
        'neutral login name, park the mouse off the window, frame cropped to the window rect',
        '02-chat-list: type the real server (STAND_HOMESERVER) into the server field, sign in with the env account, wait for the room list, frame',
        '03-chat: open the chat room, frame',
        '04-reactions: open the room with a reaction, frame',
        '05-settings: open settings, scroll to top, frame',
    ],
    'android': [
        '01-login: fill the server address (seed print-client), frame',
        '02-chat-list: type the real server (STAND_HOMESERVER) into the server field, sign in with the env account, wait for the room list, frame',
        '03-chat: open the chat room, frame',
        '04-reactions: back, open the room with a reaction, frame',
        '05-settings: back, open settings, scroll to top, frame',
    ],
}


class CaptureError(Exception):
    pass


def plan(platform):
    return list(PLAN[platform])


def credentials(data, environ=None):
    """(user, password) from the env vars named in the data file; names only in errors."""
    env = os.environ if environ is None else environ
    cap = data['capture']
    missing = [cap[k] for k in ('user_env', 'password_env') if not env.get(cap[k])]
    if missing:
        raise CaptureError('environment variable(s) not set: ' + ', '.join(missing))
    return env[cap['user_env']], env[cap['password_env']]


def poll(pred, timeout, step, sleep=time.sleep, clock=time.monotonic):
    end = clock() + timeout
    while True:
        r = pred()
        if r:
            return r
        if clock() >= end:
            return None
        sleep(step)


# --------------------------------------------------------------------------- Windows

WIN_SCRIPT = r"""
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
foreach ($p in @(Get-Process -Name 'barechat' -ErrorAction SilentlyContinue)) {
  if ($p.MainWindowHandle -ne 0) {
    $r = [System.Windows.Automation.AutomationElement]::FromHandle($p.MainWindowHandle).Current.BoundingRectangle
    Write-Output ("WIN1`t{0}`t{1}`t{2}`t{3}" -f [int]$r.X, [int]$r.Y, [int]$r.Width, [int]$r.Height)
  }
}
"""


def parse_window_rect(text):
    """(x0, y0, x1, y1) of the single client window from the guest output."""
    rects = []
    for line in text.splitlines():
        p = line.rstrip('\r').split('\t')
        if len(p) == 5 and p[0] == 'WIN1':
            try:
                x, y, w, h = (int(v) for v in p[1:])
            except ValueError:
                continue
            if w > 0 and h > 0:
                rects.append((x, y, x + w, y + h))
    if len(rects) != 1:
        raise CaptureError('client window rectangle: %d candidate(s), need exactly one' % len(rects))
    return rects[0]


def crop_png(src, dst, rect):
    from PIL import Image
    with Image.open(src) as im:
        x0, y0, x1, y1 = rect
        box = (max(x0, 0), max(y0, 0), min(x1, im.width), min(y1, im.height))
        if box[2] <= box[0] or box[3] <= box[1]:
            raise CaptureError('window rectangle %r is outside the %dx%d screen' % (rect, im.width, im.height))
        im.crop(box).save(dst)


def _box_center(box):
    return (box[0] + box[2]) // 2, (box[1] + box[3]) // 2


class WindowsDriver:
    """gi(*args, stdin=None): guest_input.py call; ps(script) -> (rc, text);
    nodes(): UIA node list; all injected so tests use fakes."""

    def __init__(self, gi, ps, nodes, crop=crop_png, sleep=time.sleep, tmpdir=None,
                 run=subprocess.run, exe_dir=None, environ=None):
        self.gi, self.ps, self.nodes, self.crop = gi, ps, nodes, crop
        self.sleep, self.tmpdir, self.run = sleep, tmpdir, run
        self.environ = os.environ if environ is None else environ
        self.exe_dir = exe_dir

    def _tool(self, script, *args):
        """Run tool/windows/<script> with this python; CaptureError on rc != 0 or a FAIL line."""
        cmd = [sys.executable, os.path.join(TOOL, 'windows', script), *map(str, args)]
        r = self.run(cmd, capture_output=True, text=True, timeout=300, errors='replace')
        lines = (r.stdout or '').strip().splitlines()
        line = lines[-1] if lines else ''
        if r.returncode != 0 or line.startswith('FAIL') or not line.startswith('OK'):
            raise CaptureError((line or (r.stderr or '').strip()[-160:] or
                                '%s: rc=%s, no output' % (script, r.returncode))[:160])
        return line

    def prepare(self):
        # same order as tool/windows/stand_scenario.py start_app(): close, then launch the
        # release exe from STAND_WIN_EXE_DIR; the reset runs while the app is closed
        exe_dir = self.exe_dir or self.environ.get('STAND_WIN_EXE_DIR', '')
        if not exe_dir:
            raise CaptureError('STAND_WIN_EXE_DIR is not set (guest directory of the release barechat.exe)')
        exe = exe_dir.rstrip('\\/') + '\\barechat.exe'
        try:
            self.gi('close', 'barechat')
            self.sleep(3)
        except CaptureError:
            pass   # nothing was running
        reset = ['--run-as', self.environ['BC_GUEST_RUN_AS']] if self.environ.get('BC_GUEST_RUN_AS') else []
        self._tool('guest_reset_app.py', *reset)
        frame = tempfile.NamedTemporaryFile(suffix='.png', dir=self.tmpdir, delete=False)
        frame.close()
        try:
            self._tool('guest_launch.py', '--exe', exe, '--frame', frame.name, '--wait', 15)
        finally:
            if os.path.exists(frame.name):
                os.unlink(frame.name)
        self.gi('key', 'Win+Up')   # maximize
        self.sleep(1.5)

    def rect(self):
        rc, text = self.ps(WIN_SCRIPT)
        if rc != 0:
            raise CaptureError('window rectangle read failed rc=%s' % rc)
        return parse_window_rect(text)

    def _find(self, needle):
        low = needle.lower()
        hits = [n for n in self.nodes() if low in n['name'].lower() and not n['offscreen']
                and n['box'][2] > n['box'][0] and n['box'][3] > n['box'][1]]
        return hits[0] if hits else None

    def _field(self, name):
        import uia_reader
        found, missing = uia_reader.login_boxes(self.nodes(), (name,))
        if missing:
            raise CaptureError('login field not found: ' + '; '.join(missing))
        return found[name]

    def _type_into(self, field, text=None, secret=None):
        self.gi('click', *_box_center(self._field(field)))
        self.gi('key', 'Ctrl+A')
        if secret is not None:
            self.gi('type', '--stdin', stdin=secret)
        elif text:
            self.gi('type', text)
        else:
            self.gi('key', 'Delete')

    def fill_server(self, address, neutral_user):
        self._type_into('server', text=address)
        self._type_into('user', text=neutral_user)

    def sign_in(self, real_server, user, password):
        self._type_into('server', text=real_server)   # replaces the cosmetic frame-01 address
        self._type_into('user', secret=user)
        self._type_into('password', secret=password)
        self.gi('key', 'Enter')

    def wait_for_text(self, text, timeout):
        if not poll(lambda: self._find(text), timeout, 2, self.sleep):
            raise CaptureError('text not shown in time: %r' % text)

    def open_item(self, text):
        n = self._find(text)
        if not n:
            raise CaptureError('nothing named %r on screen' % text)
        self.gi('click', *_box_center(n['box']))
        self.sleep(1.5)

    def back_to_list(self):
        self.gi('key', 'Escape')
        self.sleep(1)

    def scroll_top(self):
        # the settings frame must carry neither the session block (it shows the
        # user's mxid and the stand server address) nor an empty footer: scroll
        # down until the session block is gone and a lower section is on screen
        # (the linux shooter's anchor rule)
        x0, y0, x1, y1 = self.rect()
        cx, cy = (x0 + x1) // 2, (y0 + y1) // 2
        for _ in range(15):
            self.gi('scroll', cx, cy, 3)
            self.sleep(1)
            text = ' '.join(n['name'] for n in self.nodes())
            if ('Сессия' not in text and '@' not in text
                    and any(a in text for a in ('Тема', 'Язык', 'Уведомл'))):
                return

    def frame(self, path):
        x0, y0, x1, y1 = self.rect()
        # park the mouse just outside the window (clamped to the screen by the guest): no tooltip
        self.gi('scroll', x1 + 2, y1 + 2, 0)
        self.sleep(0.8)
        tmp = tempfile.NamedTemporaryFile(suffix='.png', dir=self.tmpdir, delete=False)
        tmp.close()
        try:
            os.unlink(tmp.name)
            self.gi('screenshot', tmp.name)
            self.crop(tmp.name, path, (x0, y0, x1, y1))
        finally:
            if os.path.exists(tmp.name):
                os.unlink(tmp.name)


# --------------------------------------------------------------------------- Android

class AndroidDriver:
    """adb(*args, stdin=None, binary=False) -> text or bytes; sleep injected."""

    def __init__(self, adb, sleep=time.sleep):
        self.adb, self.sleep = adb, sleep

    def nodes(self):
        import scenario_lib as lib
        for _ in range(3):
            self.adb('shell', 'uiautomator', 'dump', '/sdcard/showcase.xml')
            ns = lib.parse_dump(self.adb('exec-out', 'cat', '/sdcard/showcase.xml'))
            if ns:
                return ns
            self.sleep(1)
        return []

    def prepare(self):
        # same commands as tool/android_scenario/scenario.py s_login (lines 460-466): stop, clear
        # data, launch via monkey; the app then shows the sign-in form
        from scenario import PKG
        self.adb('shell', 'am', 'force-stop', PKG)
        if 'Success' not in self.adb('shell', 'pm', 'clear', PKG):
            raise CaptureError('pm clear %s did not report Success' % PKG)
        self.adb('shell', 'monkey', '-p', PKG, '-c', 'android.intent.category.LAUNCHER', '1')
        self.sleep(3)
        self.adb('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP')

    def _find(self, needle, cls=None):
        import scenario_lib as lib
        return lib.find(self.nodes(), needle, cls)

    def _edits(self):
        import scenario_lib as lib
        e = [n for n in self.nodes() if n['cls'] == 'EditText' and lib.visible(n)]
        return sorted(e, key=lambda n: (n['bounds'][1], n['bounds'][0]))

    def _tap(self, node):
        import scenario_lib as lib
        x, y = lib.center(node)
        self.adb('shell', 'input', 'tap', str(x), str(y))
        self.sleep(0.7)

    def _fill(self, idx, text=None, secret=None):
        edits = self._edits()
        if len(edits) < 3:
            raise CaptureError('login screen: %d input field(s), need 3' % len(edits))
        node = edits[idx]
        self._tap(node)
        self.adb('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END')
        self.adb('shell', 'input', 'keyevent', *(['KEYCODE_DEL'] * (len(node['text']) + 5)))
        if secret is not None:
            # read from stdin on the device side: the secret is on no host command line
            self.adb('shell', 'IFS= read -r v; input text "$v"', stdin=secret.replace(' ', '%s') + '\n')
        elif text:
            self.adb('shell', 'input', 'text', text.replace(' ', '%s'))

    def fill_server(self, address, neutral_user=None):
        self._fill(0, text=address)
        self.adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')   # close the keyboard
        self.sleep(0.5)

    def sign_in(self, real_server, user, password):
        self._fill(0, text=real_server)   # replaces the cosmetic frame-01 address
        self.adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')   # close the keyboard
        self.sleep(0.5)
        self._fill(1, secret=user)
        self._fill(2, secret=password)
        self.adb('shell', 'input', 'keyevent', 'KEYCODE_ENTER')

    def wait_for_text(self, text, timeout):
        if not poll(lambda: self._find(text), timeout, 2, self.sleep):
            raise CaptureError('text not shown in time: %r' % text)

    def open_item(self, text):
        n = self._find(text)
        if not n:
            raise CaptureError('nothing named %r on screen' % text)
        self._tap(n)
        self.sleep(1.5)

    def back_to_list(self):
        self.adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
        self.sleep(1)

    def scroll_top(self):
        ns = self.nodes()
        w = max([n['bounds'][2] for n in ns] or [1080])
        h = max([n['bounds'][3] for n in ns] or [1920])
        for _ in range(6):
            self.adb('shell', 'input', 'swipe', str(w // 2), str(h // 4), str(w // 2), str(h * 3 // 4), '250')
        self.sleep(1)

    def frame(self, path):
        self.adb('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP')
        png = self.adb('exec-out', 'screencap', '-p', binary=True)
        if not png.startswith(b'\x89PNG'):
            raise CaptureError('screencap did not return a PNG')
        with open(path, 'wb') as f:
            f.write(png)


# --------------------------------------------------------------------------- run

def run_capture(driver, platform, data, out, user, password, server, neutral_user,
                real_server, dedupe=True, say=print):
    """The five steps. Returns the list of frame paths. A frame byte-identical
    to the previous one fails the run (a step that navigated nowhere)."""
    cap = data['capture']
    timeout = cap.get('ready_timeout_s', 90)
    paths, last = [], [None]

    def shot(name):
        path = os.path.join(out, name + '.png')
        driver.frame(path)
        with open(path, 'rb') as f:
            blob = f.read()
        if dedupe and last[0] is not None and blob == last[0]:
            raise CaptureError('%s is identical to the previous frame (no navigation happened)' % name)
        last[0] = blob
        paths.append(path)
        say('frame ' + name)

    os.makedirs(out, exist_ok=True)
    driver.prepare()
    driver.fill_server(server, neutral_user if platform == 'windows' else None)
    shot(FRAMES[0])
    driver.sign_in(real_server, user, password)
    driver.wait_for_text(cap['chat_room'], timeout)
    shot(FRAMES[1])
    driver.open_item(cap['chat_room'])
    shot(FRAMES[2])
    driver.back_to_list()
    driver.open_item(cap['reactions_room'])
    shot(FRAMES[3])
    driver.back_to_list()
    driver.open_item(cap['settings_label'])
    driver.scroll_top()
    shot(FRAMES[4])
    return paths


def check_dir(out):
    r = subprocess.run([sys.executable, os.path.join(HERE, 'check_frames.py'), out],
                       capture_output=True, text=True)
    return r.returncode, r.stdout.strip()


def real_driver(platform, serial):
    if platform == 'windows':
        import guest_input, uia_reader

        def gi(*args, stdin=None):
            r = subprocess.run([sys.executable, os.path.join(TOOL, 'windows', 'guest_input.py'),
                                *map(str, args)], capture_output=True, text=True, input=stdin,
                               timeout=300, errors='replace')
            line = (r.stdout.strip().splitlines() or [''])[-1]
            if r.returncode != 0 or not line.startswith('OK'):
                raise CaptureError('guest_input %s: %s' % (args[0], line or r.stderr.strip()[-120:]))
            return line

        def ps(script):
            # session 1: the app and its UI Automation tree live in the guest's
            # interactive session; the agent's own session 0 sees an empty
            # desktop (same contract as stand_scenario.ps1)
            return guest_input.run_session1_text(script)

        return WindowsDriver(gi, ps, lambda: uia_reader.read_tree(ps))

    def adb(*args, stdin=None, binary=False):
        r = subprocess.run(['adb', '-s', serial, *args], capture_output=True, timeout=120,
                           input=None if stdin is None else stdin.encode())
        return r.stdout if binary else r.stdout.decode('utf-8', 'replace')

    return AndroidDriver(adb)


def main(argv, driver_factory=None, checker=None, environ=None, say=print):
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--platform', required=True, choices=sorted(PLAN))
    ap.add_argument('--out', required=True)
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--data', default=os.path.join(HERE, 'showcase.json'))
    ap.add_argument('--serial', default=None, help='adb serial (default: ANDROID_SERIAL)')
    a = ap.parse_args(argv)
    if a.dry_run:
        for i, line in enumerate(plan(a.platform), 1):
            say('step %d: %s' % (i, line))
        return 0
    with open(a.data, encoding='utf-8') as f:
        data = json.load(f)
    env = os.environ if environ is None else environ
    try:
        user, password = credentials(data, env)
        server = seed.client_value(data, 'server_address')
        neutral = seed.client_value(data, 'windows_display_name')
        real_server = env.get(REAL_SERVER_ENV, '')
        if not real_server:
            raise CaptureError('environment variable not set: %s (the homeserver address the client types)'
                               % REAL_SERVER_ENV)
        if a.platform == 'windows':
            real_server = real_server.rstrip('/')   # as stand_scenario.py types it
        serial = a.serial or env.get('ANDROID_SERIAL')
        if a.platform == 'android' and not serial and driver_factory is None:
            raise CaptureError('no adb serial: pass --serial or set ANDROID_SERIAL')
        driver = (driver_factory or real_driver)(a.platform, serial)
        run_capture(driver, a.platform, data, a.out, user, password, server, neutral, real_server, say=say)
    except CaptureError as e:
        say('CAPTURE FAIL: %s' % e)
        return 1
    rc, line = (checker or check_dir)(a.out)
    say(line)
    return 0 if rc == 0 else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
