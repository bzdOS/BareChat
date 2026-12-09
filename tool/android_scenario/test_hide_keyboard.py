"""The one hide-keyboard function (scenario_lib.hide_keyboard): Back when the IME is shown, never Escape.

Escape (keyevent 111) is bound by the app in the chat-list search field to "clear the search", so the old
hide erased the query agent_search had just typed (runs 0dccbfcc, d6f6553a). The fake device here models
that: it records every keyevent, the IME consumes Back, Escape in the search field clears the query."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402
import test_agent_steps as T  # noqa: E402

ESCAPE = ("111", "KEYCODE_ESCAPE", "ESCAPE")


def keys(dev):
    return [a[3] for a in dev.argv if a[:3] == ("shell", "input", "keyevent")]


class ImeDev:
    """Minimal device for lib.hide_keyboard: scripted keyboard_shown answers, records adb."""

    def __init__(self, shown):
        self.shown, self.calls = list(shown), []

    def keyboard_shown(self):
        return self.shown.pop(0) if len(self.shown) > 1 else self.shown[0]

    def adb(self, *a):
        self.calls.append(a)
        return ""


class Clock:
    def __init__(self):
        self.t = 0.0

    def now(self):
        return self.t

    def sleep(self, s):
        self.t += s


class HideKeyboardUnit(unittest.TestCase):
    def hide(self, shown):
        c, dev = Clock(), ImeDev(shown)
        return dev, lib.hide_keyboard(dev, c.sleep, c.now)

    def test_shown_sends_exactly_one_back(self):
        dev, why = self.hide([True, False])
        self.assertEqual(dev.calls, [("shell", "input", "keyevent", "KEYCODE_BACK")])
        self.assertEqual(why, "")

    def test_not_shown_sends_nothing(self):
        dev, why = self.hide([False])
        self.assertEqual(dev.calls, [])
        self.assertEqual(why, "")

    def test_never_escape(self):
        for shown in ([True, False], [False], [True]):
            dev, _ = self.hide(shown)
            self.assertFalse([a for a in dev.calls if a[-1] in ESCAPE], shown)

    def test_still_shown_is_a_reason_and_no_retry(self):
        dev, why = self.hide([True])
        self.assertIn("still shown", why)
        self.assertEqual(len(dev.calls), 1)

    def test_waits_until_hidden_within_the_bound(self):
        dev, why = self.hide([True, True, True, False])
        self.assertEqual(why, "")
        self.assertEqual(len(dev.calls), 1)


class ImeFakeDev(T.FakeDev):
    """The agent-steps fake with an IME: typing raises it, Back lowers it, Escape in search clears the query."""

    def __init__(self, outdir):
        super().__init__(outdir)
        self.ime = False

    def keyboard_shown(self):
        return self.ime

    def adb(self, *a, binary=False):
        out = super().adb(*a, binary=binary)
        if a[:3] == ("shell", "input", "keyevent"):
            if a[3] in ESCAPE and self.app.field_text.get("focus") == "search":
                self.app.query = ""
            if a[3] in ("KEYCODE_BACK", "4"):
                self.ime = False
        if a[:3] == ("shell", "input", "text"):
            self.ime = True
        return out

    def adb_stdin(self, script):
        self.ime = True
        return super().adb_stdin(script)


class SearchStep(T.Base):
    def setUp(self):
        super().setUp()
        self.dev = ImeDev_for(self)

    def test_search_keeps_its_query_and_emits_no_escape(self):
        self.run_agent()
        self.assertTrue(dict(self.results())["agent_search"], self.reason("agent_search"))
        self.assertFalse([k for k in keys(self.dev) if k in ESCAPE], keys(self.dev))
        self.assertIn("KEYCODE_BACK", keys(self.dev))

    def test_agent_hide_keyboard_routes_through_the_lib(self):
        a = T.ag.Agent(self.r)
        self.dev.ime = True
        a.hide_keyboard()
        self.assertEqual(keys(self.dev), ["KEYCODE_BACK"])
        self.assertFalse(self.dev.ime)


def ImeDev_for(case):
    """Rebuild the Base fixture on the IME device (Base.setUp bound everything to a plain FakeDev)."""
    dev = ImeFakeDev(case.out)
    dev.app.run_stamp = case.r.stamp
    app = dev.app
    case.r.dev = case.r.d = dev
    case.r.rooms = {"names": {"enc": T.ROOM}}

    def relaunch():
        app.restart()
        return True, "x", ""
    case.r.s_relaunch = relaunch
    case.r.s_home = lambda failed=None: relaunch()
    return dev


class Guard(T.Base):
    """Every routed caller, run against the recording fake: no Escape keyevent, ever."""

    def setUp(self):
        super().setUp()
        self.dev = ImeDev_for(self)

    def test_login_fields_emits_no_escape(self):
        self.dev.ime = True
        lib.login_fields(self.dev, sleep=lambda s: None)   # the fake screen has no login fields: only the keys matter
        self.assertEqual(keys(self.dev), ["KEYCODE_BACK"])

    def test_whole_agent_run_emits_no_escape(self):
        self.run_agent()
        self.assertFalse([k for k in keys(self.dev) if k in ESCAPE], keys(self.dev))


if __name__ == "__main__":
    unittest.main()
