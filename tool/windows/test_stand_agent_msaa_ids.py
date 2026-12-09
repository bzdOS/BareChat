# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_AGENT_MSAA_IDS_MODULE
# MODULE: test_stand_agent_msaa_ids.py
# purpose: stand_agent.has_id / _pick_by_id (so click_by_id) find a widget by AutomationId, and
#   under MSAA (no AutomationId on any node) by its l10n accessible name (uia_reader.NAME_SPECS).
# input: none (python3 test_stand_agent_msaa_ids.py)
# output: pass/fail
# sideEffects: none
# usedBy: [manual, pytest]
# END_TEST_STAND_AGENT_MSAA_IDS_MODULE
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "scenario"))
sys.path.insert(0, os.path.join(HERE, "..", "scenario", "generated"))
import stand_agent as A  # noqa: E402
import uia_reader as U  # noqa: E402

ID = "user-settings.app-settings"


def node(name, typ="Button", nid="", box=(10, 10, 200, 50)):
    return {"id": nid, "type": typ, "name": name, "value": "", "box": box, "offscreen": False}


class MsaaIds(unittest.TestCase):
    def test_msaa_en_name(self):
        n = node("App settings")
        nodes = [node("User settings", "Text", box=(0, 0, 300, 20)), n]
        self.assertTrue(A.has_id(nodes, ID))
        self.assertIs(A._pick_by_id(ID)(nodes)[0], n)

    def test_msaa_ru_name(self):
        n = node("Настройки приложения")
        self.assertTrue(A.has_id([n], ID))
        self.assertIs(A._pick_by_id(ID)([n])[0], n)

    def test_by_id(self):
        n = node("whatever", nid=ID)
        self.assertTrue(A.has_id([node("x"), n], ID))
        self.assertIs(A._pick_by_id(ID)([node("x"), n])[0], n)

    def test_neither_names_id_and_counts(self):
        nodes = [node("Other"), node("Media & Display")]
        self.assertFalse(A.has_id(nodes, ID))
        got, why = A._pick_by_id(ID)(nodes)
        self.assertIsNone(got)
        self.assertIn(ID, why)
        self.assertIn("0 hits", why)
        self.assertNotIn("Media", why)

    def test_two_same_named_buttons_is_a_miss(self):
        nodes = [node("App settings"), node("App settings", box=(10, 60, 200, 100))]
        self.assertFalse(A.has_id(nodes, ID))
        got, why = A._pick_by_id(ID)(nodes)
        self.assertIsNone(got)
        self.assertIn("2 hits", why)

    def test_name_spec_is_the_l10n_title(self):
        self.assertEqual(U.name_spec_for_id(ID)[0], ("appSettingsTitle",))

    def _search_id(self):
        import json
        with open(os.path.join(HERE, "..", "scenario", "search_steps.json"), encoding="utf-8") as fh:
            return json.load(fh)["field_id"]

    def test_search_field_id_of_the_shared_json_has_a_name_entry(self):
        self.assertIsNotNone(U.name_spec_for_id(self._search_id()))

    def test_search_field_found_by_name_in_a_tree_without_ids(self):
        # MSAA: no AutomationId anywhere (with_id=0); the field is the Edit node named by its l10n label
        sid = self._search_id()
        field = node("Search chats\nSearch rooms\u2026", "ControlType.Edit", box=(10, 10, 400, 50))
        tip = node("Search chats (Ctrl+F)", "ControlType.Button", box=(420, 10, 460, 50))
        nodes = [tip, field, node("Other", "Text", box=(0, 60, 100, 80))]
        self.assertEqual(U.nodes_with_id(nodes, sid), [field])
        self.assertIs(U.unique_node_by_id(nodes, sid)[0], field)
        self.assertIs(A._pick_by_id(sid)(nodes)[0], field)
        self.assertTrue(A.has_id(nodes, sid))

    def test_search_field_without_the_entry_is_not_found(self):
        # falsification: with the entry gone the same tree finds nothing
        sid = self._search_id()
        field = node("Search chats", "ControlType.Edit")
        saved = dict(U.NAME_SPECS)
        try:
            del U.NAME_SPECS[("chatlist", "search-field")]
            self.assertEqual(U.nodes_with_id([field], sid), [])
            self.assertFalse(A.has_id([field], sid))
        finally:
            U.NAME_SPECS.clear(); U.NAME_SPECS.update(saved)


def _entry_ids():
    import json
    with open(os.path.join(HERE, "..", "scenario", "agent_entry_steps.json"), encoding="utf-8") as fh:
        return json.load(fh)


class AgentRowIds(unittest.TestCase):
    """The agent row is tapped by its id (shared agent_entry_steps.json); under MSAA by NAME_SPECS, and the
    add-a-key row, which has the same title, is never taken for it."""

    def test_both_ids_have_name_entries(self):
        for ident in _entry_ids().values():
            if ident.startswith("agent-list-"):
                self.assertIsNotNone(U.name_spec_for_id(ident), ident)

    def test_conversation_row_by_id_and_by_name(self):
        ids = _entry_ids()
        by_id = node("anything", "ControlType.ListItem", nid=ids["conversation"])
        self.assertIs(A.agent_row([node("x"), by_id]), by_id)
        msaa = node("AI agent: groceries", "ControlType.ListItem")
        self.assertIs(A.agent_row([node("Chats"), msaa]), msaa)
        ru = node("ИИ-агент: продукты", "ControlType.ListItem")
        self.assertIs(A.agent_row([ru]), ru)

    def test_entry_row_when_no_conversation(self):
        ids = _entry_ids()
        e = node("x", "ControlType.ListItem", nid=ids["new_chat"])
        self.assertIs(A.agent_row([e]), e)

    def test_add_a_key_row_is_never_the_agent_row(self):
        for name in ("AI agent. Add an API key to chat with the agent",
                     "ИИ-агент. Добавьте API-ключ для чата с агентом"):
            setup = node(name, "ControlType.ListItem")
            self.assertIsNone(A.agent_row([setup]), name)
        # a real row after the setup row (the store answered meanwhile) is still found
        real = node("AI agent: hi", "ControlType.ListItem")
        self.assertIs(A.agent_row([node("AI agent. Add an API key to chat with the agent"), real]), real)

    def test_open_chat_clicks_the_row_found_by_id(self):
        ids = _entry_ids()
        row = node("anything", "ControlType.ListItem", nid=ids["conversation"])
        clicked = []

        class Sc:
            def click_uia(self, step, pick):
                clicked.append(pick([node("x"), row])[0])

            def uia_nodes(self, step):
                return [node("Chip")]

            def frame_a(self, name):
                return None

            def await_frame(self, *a, **k):
                pass
        try:
            A.open_chat(Sc(), "s", "f")
        except Exception:
            pass
        self.assertEqual(clicked, [row])


if __name__ == "__main__":
    unittest.main()
