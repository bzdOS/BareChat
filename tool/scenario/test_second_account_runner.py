# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_SECOND_ACCOUNT_RUNNER
# purpose: Gates for the second-account-on-a-second-server leg: the distinct-server guard holds and fires,
#   both generated tables are green, and the two message markers are logged from both sides.
# input: none (the shared core, this runner and the committed generated tables).
# output: assertions; non-zero on unittest/pytest failure.
# END_TEST_SECOND_ACCOUNT_RUNNER
"""Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_second_account_runner.py"""
import os
import unittest

import second_account_core as SA
import second_account_runner as R

HERE = os.path.dirname(os.path.abspath(__file__))
TABLES = [
    os.path.join(HERE, "generated", "add-second-account.linux.g.tsv"),
    os.path.join(HERE, "generated", "add-second-account.windows.g.tsv"),
]
A, B = SA.DATA["server_a_env"], SA.DATA["server_b_env"]


class TestGuard(unittest.TestCase):
    def test_holds_on_two_different_stands(self):
        self.assertEqual(R.check_servers({A: "one", B: "two"}), ("one", "two"))

    def test_fires_on_equal_or_missing(self):
        for bad in ({A: "one", B: "one"}, {A: "one"}, {}):
            with self.assertRaises(SA.Fail):
                R.check_servers(bad)


class TestTables(unittest.TestCase):
    def test_both_generated_tables_are_green(self):
        for path in TABLES:
            with self.subTest(table=os.path.basename(path)):
                results = R.run_table(path, R.ModelDriver(), lambda line: None)
                failed = [(s, why) for s, res, why in results if res == R.FAIL]
                self.assertEqual(failed, [], failed)

    def test_markers_are_logged_from_both_sides(self):
        for path in TABLES:
            with self.subTest(table=os.path.basename(path)):
                log = []
                R.run_table(path, R.ModelDriver(), log.append)
                text = "\n".join(log)
                for marker, (src, dst) in R.MARKERS.items():
                    self.assertIn("from=%s" % src, text)
                    self.assertIn("seen_by=%s" % dst, text)
                    self.assertIn(marker, text)

    def test_element_lookup_uses_schema_ids(self):
        rows = R.load_table(TABLES[0])
        sids = {r["semantics-id"] for r in rows if r["semantics-id"]}
        self.assertTrue(set(SA.wire_ids()) <= sids)


if __name__ == "__main__":
    unittest.main()
