# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_PHONE_TO_PEER_WAIT
# purpose: Offline tests of the phone-to-peer step: the sent bubble that is
#   drawn a few dumps after the send passes; a bubble that never carries the
#   encrypted marker still fails; the peer verdict still gates the step.
# input: none. output: unittest/pytest result. sideEffects: none.
# END_TEST_PHONE_TO_PEER_WAIT

import os
import sys
import unittest
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
os.environ.setdefault("SCENARIO_PHONE", "phone")
import scenario_lib as lib  # noqa: E402
import scenario  # noqa: E402

STAMP = "120000"
TEXT = "secret " + STAMP


def dump(*descs):
    rows = ['<node class="android.widget.Button" text="" content-desc=%s bounds="[0,%d][400,%d]"/>'
            % (quoteattr(d), 100 + i * 100, 190 + i * 100) for i, d in enumerate(descs)]
    return lib.parse_dump("<hierarchy>" + "".join(rows) + "</hierarchy>")


class FakeDev:
    def __init__(self, screens):
        self.screens = list(screens)

    def nodes(self):
        return self.screens.pop(0) if len(self.screens) > 1 else self.screens[0]

    wait_for = scenario.Device.wait_for

    def evidence(self, label):
        return label, self.nodes()


class FakeRun:
    def __init__(self, screens, peer_ok=True):
        self.dev = FakeDev(screens)
        self.stamp = STAMP
        self.peer_ok = peer_ok

    def compose(self, text):
        pass

    def hide_keyboard(self):
        pass

    def peer(self, *args):
        return self.peer_ok, "peer wait ok" if self.peer_ok else "peer wait FAIL"


EMPTY = dump("Сообщений нет")
SENT = dump("Вы\n" + TEXT + "\nЗашифровано\nОтправлено")
PLAIN = dump("Вы\n" + TEXT + "\nОтправлено")


def run(screens, peer_ok=True):
    r = FakeRun(screens, peer_ok)
    return scenario.Runner.s_phone_to_peer(r)


class PhoneToPeerWait(unittest.TestCase):
    def setUp(self):
        clock = [0.0]

        class FakeTime:
            @staticmethod
            def time():
                return clock[0]

            @staticmethod
            def sleep(s):
                clock[0] += s

        self.real_time = scenario.time
        scenario.time = FakeTime

    def tearDown(self):
        scenario.time = self.real_time

    def test_bubble_drawn_after_a_few_dumps_passes(self):
        ok, _, _ = run([EMPTY, EMPTY, EMPTY, SENT])
        self.assertTrue(ok)

    def test_bubble_without_encrypted_marker_fails(self):
        ok, _, _ = run([EMPTY, PLAIN])
        self.assertFalse(ok)

    def test_peer_failure_still_fails(self):
        ok, _, _ = run([SENT], peer_ok=False)
        self.assertFalse(ok)


if __name__ == "__main__":
    unittest.main()
