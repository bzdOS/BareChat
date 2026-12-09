# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_AGENT_PROVIDER_ROW_MODULE
# MODULE: test_stand_agent_provider_row.py
# purpose: Guard for the agent_restart/agent_setup defect: once a key is saved the default-provider
#   dropdown shows "Custom (OpenAI-compatible)", the same title as the provider row, and the name
#   lookup took the smaller node, the dropdown (its click opened the menu, not the row). The row
#   lookup (stand_agent.pick_provider_row -> uia_reader.provider_row) must take the row.
# input: none (python3 test_stand_agent_provider_row.py)
# output: pass/fail
# sideEffects: none
# usedBy: [manual, pytest]
# END_TEST_STAND_AGENT_PROVIDER_ROW_MODULE
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "scenario"))
sys.path.insert(0, os.path.join(HERE, "..", "scenario", "generated"))
import stand_agent as A  # noqa: E402
import uia_reader as U  # noqa: E402

TITLE = "Custom (OpenAI-compatible)"
ROW_ID = U._ids_module().SEMANTICS_IDS["agent-settings"]["agent-provider-row"]
SELECT_ID = U._ids_module().SEMANTICS_IDS["agent-settings"]["agent-provider-select"]


def node(name, typ="Button", nid="", box=(10, 10, 200, 50)):
    return {"id": nid, "type": typ, "name": name, "box": box, "offscreen": False}


# the page as MSAA shows it: rows first, then the dropdown, SMALLER than the row (the old
# smallest-area pick took it)
ROW = node(TITLE, box=(10, 400, 600, 460))
DROP = node(TITLE, box=(10, 700, 300, 730))
OTHER = node("Anthropic (no key)", box=(10, 100, 600, 160))


class ProviderRow(unittest.TestCase):
    def test_msaa_row_not_dropdown(self):
        nodes = [OTHER, ROW, node("Default provider", "Text"), DROP]
        self.assertIs(A.pick_provider_row(A.CUSTOM_ROW)(nodes)[0], ROW)

    def test_by_id_row(self):
        row = node(TITLE, nid=ROW_ID, box=(10, 400, 600, 460))
        drop = node(TITLE, nid=SELECT_ID, box=(10, 700, 300, 730))
        self.assertIs(A.pick_provider_row(A.CUSTOM_ROW)([drop, row])[0], row)

    def test_dropdown_id_is_never_a_row(self):
        drop = node(TITLE, nid=SELECT_ID)
        got, why = A.pick_provider_row(A.CUSTOM_ROW)([drop])
        self.assertIsNone(got)
        self.assertIn("no provider row", why)

    def test_unselected_provider_single_row(self):
        nodes = [ROW, node("Custom (OpenAI-compatible)", box=(1, 1, 5, 5), nid=SELECT_ID)]
        self.assertIs(A.pick_provider_row(A.CUSTOM_ROW)(nodes)[0], ROW)

    def test_miss_names_counts_only(self):
        got, why = A.pick_provider_row(A.CUSTOM_ROW)([OTHER])
        self.assertIsNone(got)
        self.assertIn("1 nodes read", why)
        self.assertNotIn("Anthropic", why)


if __name__ == "__main__":
    unittest.main()
