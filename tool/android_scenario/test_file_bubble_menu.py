# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_FILE_BUBBLE_MENU
# purpose: A file message's bubble has no file name in its own description (the name is the text of
#   a child node), so the long press target is found through the child; the shape is the one of the
#   failed 2026-12-05 release run. File present -> bubble pressed; absent -> None, nothing pressed.
# input: none. output: unittest/pytest result. sideEffects: none.
# END_TEST_FILE_BUBBLE_MENU

import os
import sys
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402

NAME = "saved-123458-отчёт-тест.pdf"
BUBBLE = '<node class="android.widget.Button" resource-id="chat.message-bubble" text="" ' \
         'content-desc="%s" bounds="[%d,%d][%d,%d]">%s</node>'
CHILD = '<node class="android.view.View" text="%s" content-desc="" bounds="[%d,%d][%d,%d]"/>'


def screen(with_file=True):
    other = BUBBLE % ("Зашифровано, Параметры сообщения", 88, 538, 400, 651,
                      CHILD % ("offline-123458-media-test.pdf", 106, 551, 382, 621))
    mine = BUBBLE % ("@peer — нажмите, чтобы открыть профиль\nзашифровано, Параметры сообщения", 0, 651, 370, 783,
                     CHILD % (NAME, 76, 682, 353, 753))
    return '<hierarchy>%s%s</hierarchy>' % (other, mine if with_file else "")


class Dev:
    def __init__(self, xml):
        self.xml, self.pressed = xml, []

    def nodes(self):
        return lib.parse_dump(self.xml)

    def long_press(self, node):
        self.pressed.append(node["bounds"])

    def wait_for(self, pred, secs=15, step=1.5):
        ns = self.nodes()
        return ns


class FileBubbleMenu(unittest.TestCase):
    def runner(self, with_file):
        import scenario as sc
        r = sc.Runner.__new__(sc.Runner)
        r.dev = Dev(screen(with_file))
        r.hide_keyboard = lambda: None
        return sc, r

    def test_file_bubble_is_pressed(self):
        sc, r = self.runner(True)
        with unittest.mock.patch.object(sc.time, "sleep", lambda s: None):
            ns = r.open_menu_for(NAME)
        self.assertIsNotNone(ns)
        self.assertEqual(r.dev.pressed, [(0, 651, 370, 783)])

    def test_file_absent_presses_nothing(self):
        sc, r = self.runner(False)
        with unittest.mock.patch.object(sc.time, "sleep", lambda s: None):
            self.assertIsNone(r.open_menu_for(NAME))
        self.assertEqual(r.dev.pressed, [])


if __name__ == "__main__":
    unittest.main()
