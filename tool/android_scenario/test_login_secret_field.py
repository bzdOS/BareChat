# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_LOGIN_SECRET_FIELD
# MODULE: test_login_secret_field.py
# purpose: Runner.s_login against a fake device whose password field is obscured the way Flutter's is on a real
#   device: text="" before and after typing. The password is typed and never read back; a password that does not
#   sign in fails with a reason naming the password field and never the value; server and user are still read back.
# usedBy: [pytest]
# END_TEST_LOGIN_SECRET_FIELD
import itertools
import os
import sys
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

PW = "right-pass-1"


def node(cls, text="", desc="", rid="", y=0):
    return dict(cls=cls, text=text, desc=desc, rid=rid, pkg="im.barechat", bounds=(0, y, 400, y + 90),
                focused=False, checked=False)


class LoginDev:
    def __init__(self, drop_server=False):
        self.vals = {"server": "", "user": "", "password": ""}
        self.focus, self.signed_in, self.drop_server, self.typed = None, False, drop_server, []
        self.seq, self.made, self.flat, self.dump_failures = 0, [], [], []

    def adb(self, *a, binary=False):
        if a[:3] == ("shell", "input", "text"):
            t = a[3].replace("%s", " ")
            self.typed.append(t)
            if not (self.focus == "server" and self.drop_server):
                self.vals[self.focus] += t
        if a[:2] == ("shell", "pm"):
            return "Success"
        return ""

    def type_text(self, text):
        scenario.Device.type_text(self, text)

    def keyboard_shown(self):
        return False

    def clear_field(self, n):
        rid = n["rid"].split("/")[-1]
        self.focus = {lib.LOGIN_IDS["homeserver"]: "server", lib.LOGIN_IDS["username"]: "user",
                      lib.LOGIN_IDS["password"]: "password"}[rid]
        self.vals[self.focus] = ""

    def tap_node(self, n):
        if n["cls"] == "Button":
            self.signed_in = self.vals["password"] == PW

    def nodes(self):
        if self.signed_in:
            return [node("TextView", desc=lib.N_CHAT_LIST[0], y=0)]
        I = lib.LOGIN_IDS
        # the password field exposes no text, as on a real device
        return [node("EditText", text=self.vals["server"], rid="im.barechat:id/" + I["homeserver"], y=100),
                node("EditText", text=self.vals["user"], rid="im.barechat:id/" + I["username"], y=200),
                node("EditText", text="", rid="im.barechat:id/" + I["password"], y=300),
                node("Button", desc="Sign in", rid="im.barechat:id/" + I["sign-in"], y=400)]

    def wait_for(self, pred, secs=15, step=0.5):
        return self.nodes()

    def evidence(self, label):
        return label + ".xml", self.nodes()


class LoginSecretField(unittest.TestCase):
    def run_login(self, password, drop_server=False):
        dev = LoginDev(drop_server)
        r = scenario.Runner.__new__(scenario.Runner)
        r.dev, r.login_notes, r.push_dialogs = dev, [], 0
        clock = itertools.count(0, 20)
        env = {"SCENARIO_PHONE": "a", "STAND_HOMESERVER": "http://h:8008"}
        with unittest.mock.patch.dict(os.environ, env), \
                unittest.mock.patch.object(lib, "password", lambda s: password), \
                unittest.mock.patch.object(scenario.Runner, "flags", lambda s, l: "granted=false"), \
                unittest.mock.patch.object(scenario.time, "sleep", lambda s: None), \
                unittest.mock.patch.object(scenario.time, "time", lambda: next(clock)):
            return dev, r.s_login()

    def test_obscured_password_field_is_typed_and_not_read_back(self):
        dev, (ok, _ev, note) = self.run_login(PW)
        self.assertTrue(ok, note)
        self.assertIn(PW, dev.typed)

    def test_wrong_password_fails_naming_the_password_field_not_the_value(self):
        # the stand hands out a password the app does not accept
        _dev, (ok, _ev, note) = self.run_login("wrong-pass-9")
        self.assertFalse(ok)
        self.assertIn("password field", note)
        self.assertNotIn("wrong-pass-9", note)

    def test_untypeable_password_is_refused_without_naming_it(self):
        with self.assertRaises(RuntimeError) as cm:
            self.run_login("pаss;word")
        self.assertIn("password field", str(cm.exception))
        self.assertNotIn("pаss", str(cm.exception))

    def test_empty_password_fails_naming_it(self):
        _dev, (ok, _ev, note) = self.run_login("")
        self.assertFalse(ok)
        self.assertIn("password", note)

    def test_server_field_is_still_read_back(self):
        with self.assertRaises(RuntimeError) as cm:
            self.run_login(PW, drop_server=True)
        self.assertIn("is not in the server field", str(cm.exception))


if __name__ == "__main__":
    unittest.main()
