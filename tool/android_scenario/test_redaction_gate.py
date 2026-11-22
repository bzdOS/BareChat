# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_REDACTION_GATE
# purpose: Offline tests of redaction_gate on dump fixtures shaped like real
#   screens: a reaction shown (clean state), a taken-back reaction that leaves
#   a removed-message bubble (the defect), and a clean screen after redaction.
# input: none. output: unittest result. sideEffects: none.
# END_TEST_REDACTION_GATE

import os
import sys
import unittest
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import redaction_gate as gate  # noqa: E402
import scenario_lib as lib  # noqa: E402

OWN = "Вы\nsecret 1\nЗашифровано\nОтправлено 17 нояб., 15:21\nДоставлено, Параметры сообщения"
PEER = "peer-enc 1\nЗашифровано\nПолучено 17 нояб., 15:22, Параметры сообщения"
GONE = "Вы\n(удалено)\nСообщение удалено\nЗашифровано\nОтправлено 17 нояб., 15:27\nДоставлено"
CHIP = "You and someone reacted \U0001F44D — tap to toggle · long-press to copy"


def dump(*descs):
    rows = []
    for i, d in enumerate(descs):
        rows.append('<node class="android.widget.Button" text="" content-desc=%s '
                    'bounds="[0,%d][400,%d]"/>' % (quoteattr(d), 100 + i * 100, 190 + i * 100))
    return lib.parse_dump("<hierarchy>" + "".join(rows) + "</hierarchy>")


class RedactionGate(unittest.TestCase):
    def test_bubble_count(self):
        self.assertEqual(gate.own_bubble_count(dump(OWN, PEER)), 1)
        self.assertEqual(gate.own_bubble_count(dump(OWN, PEER, GONE)), 2)

    def test_marker_both_languages(self):
        self.assertIsNotNone(gate.removed_marker(dump(OWN, GONE)))
        self.assertIsNotNone(gate.removed_marker(dump("You\nMessage removed\nSent")))
        self.assertIsNone(gate.removed_marker(dump(OWN, PEER)))

    def test_real_nodes(self):
        defect = ("Вы\n(удалено)\nСообщение удалено\nЗашифровано\nОтправлено 17 нояб., 15:43\n"
                  "Доставлено, Параметры сообщения\nНажмите, чтобы посмотреть подробности")
        normal = ("Вы\nsecret 183557\nЗашифровано\nОтправлено 17 нояб., 15:38\n"
                  "Доставлено, Параметры сообщения\nНажмите, чтобы посмотреть подробности")
        ok, why = gate.verdict(dump(defect), 1, 0)
        self.assertFalse(ok)
        self.assertTrue(any("Сообщение удалено" in w for w in why), why)
        self.assertIsNone(gate.removed_marker(dump(normal)))
        self.assertTrue(gate.verdict(dump(normal), 1, 0)[0])

    def test_peer_count(self):
        self.assertEqual(gate.peer_reaction_count("peer react FAIL room=enc decrypted_reactions=0"), 0)
        self.assertEqual(gate.peer_reaction_count("peer react ok room=enc decrypted_reactions=2"), 2)
        self.assertIsNone(gate.peer_reaction_count("peer: error"))

    def test_clean_passes(self):
        ok, why = gate.verdict(dump(OWN, PEER), 1, 0)
        self.assertTrue(ok, why)

    def test_defect_fails(self):
        ok, why = gate.verdict(dump(OWN, PEER, GONE), 1, 0)
        self.assertFalse(ok)
        self.assertTrue(any("grew 1 -> 2" in w for w in why))
        self.assertTrue(any("removed-message" in w for w in why))

    def test_each_check_alone(self):
        ok, why = gate.verdict(dump(OWN, CHIP), 1, 0)
        self.assertEqual((ok, len(why)), (False, 1))
        self.assertIn("phone", why[0])
        ok, why = gate.verdict(dump(OWN), 1, 1)
        self.assertEqual((ok, len(why)), (False, 1))
        self.assertIn("peer", why[0])
        ok, why = gate.verdict(dump(OWN, "Вы\nещё\nОтправлено 15:30"), 1, 0)
        self.assertFalse(ok)
        self.assertIn("grew", why[0])
        self.assertFalse(gate.verdict(dump(OWN), 1, None)[0])
        self.assertFalse(gate.verdict(dump(OWN), None, 0)[0])


if __name__ == "__main__":
    unittest.main()
