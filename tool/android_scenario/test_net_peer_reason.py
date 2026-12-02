# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_NET_PEER_REASON
# purpose: The peer-message-after-restore step says what the screen showed.
# input: none. output: unittest result. sideEffects: reads the arb files.
# END_TEST_NET_PEER_REASON

import os
import sys
import unittest
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402

TEXT = "offline 120000"


def dump(*descs):
    rows = ['<node class="android.widget.Button" text="" content-desc=%s bounds="[0,%d][400,%d]"/>'
            % (quoteattr(d), 100 + i * 100, 190 + i * 100) for i, d in enumerate(descs)]
    return lib.parse_dump("<hierarchy>" + "".join(rows) + "</hierarchy>")


BANNER = lib.arb_strings(lib.OFFLINE_BANNER_KEYS)[0]


class Reason(unittest.TestCase):
    def test_ok_is_empty(self):
        self.assertEqual("", lib.encrypted_message_reason(dump("peer\n" + TEXT + "\nЗашифровано"), TEXT))

    def test_banner_and_absent(self):
        r = lib.encrypted_message_reason(dump(BANNER), TEXT)
        self.assertIn("offline banner shown", r)
        self.assertIn("text not visible", r)

    def test_absent_no_banner(self):
        r = lib.encrypted_message_reason(dump("other"), TEXT)
        self.assertEqual("text not visible", r)

    def test_not_encrypted(self):
        self.assertEqual("text visible but not encrypted",
                         lib.encrypted_message_reason(dump("peer\n" + TEXT), TEXT))


if __name__ == "__main__":
    unittest.main()
