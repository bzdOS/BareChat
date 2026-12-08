# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_UIA_READER_HELPERS_MODULE
# MODULE: test_uia_reader_helpers.py
# purpose: A hit and a miss for each uia_reader lookup the scenario uses in
#   place of a frame's OCR or a fixed click point.
# input: none (pytest)
# output: pass/fail
# END_TEST_UIA_READER_HELPERS_MODULE
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import uia_reader as U  # noqa: E402


def N(id="", name="", box=(10, 10, 110, 50), off=False, value=""):
    return {"id": id, "type": "ControlType.Button", "name": name, "box": box,
            "offscreen": off, "value": value, "focus": False}


def sid(g, k):
    return U.semantics_id(g, k)


def test_text_of_hit_names_and_values_lowercase_and_miss_offscreen():
    nodes = [N(name="Hello"), N(name="x", value="World"),
             N(name="Hidden", off=True)]
    t = U.text_of(nodes)
    assert "hello" in t and "world" in t and "hidden" not in t


def test_login_form_open_hit_and_miss():
    assert U.login_form_open([N(U.login_ids()["server"])])
    assert not U.login_form_open([N("other")])
    assert not U.login_form_open([])


def test_menu_button_list_by_id_hit_and_miss():
    n = N(sid("chatlist", "popup-room-options"))
    assert U.menu_button([n], "list")[0] is n
    node, why = U.menu_button([N("x")], "list")
    assert node is None and "popup-room-options" in why


def test_cancel_upload_found_by_name_when_msaa_has_no_ids():
    """The MSAA walk carries no AutomationId: the pending bubble's X control
    must be found by its l10n name in both languages, and a miss must name
    the label it looked for."""
    en, ru = U.arb_names("chatViewCancelUpload")
    n = N(name=ru)
    assert U.unique_node_by_id([n], sid("chat", "cancel-upload"))[0] is n
    n_en = N(name=en)
    assert U.unique_node_by_id([n_en], sid("chat", "cancel-upload"))[0] is n_en
    node, why = U.unique_node_by_id([N(name="Something")],
                                    sid("chat", "cancel-upload"))
    assert node is None
    assert "отменить отправку" in why or "cancel upload" in why


def test_menu_button_room_by_label_hit_and_miss():
    n = N(name=U.arb_names("chatViewRoomOptionsTooltip")[0])
    assert U.menu_button([n], "room")[0] is n
    assert U.menu_button([N(name="Something")], "room")[0] is None


def test_enable_and_confirm_buttons_by_id_hit_and_miss():
    e = N(sid("room-settings", "enable-encryption"))
    c = N(sid("dialog", "confirm"))
    assert U.enable_encryption_button([e, c])[0] is e
    assert U.confirm_button([e, c])[0] is c
    assert U.enable_encryption_button([c])[0] is None
    assert U.confirm_button([e])[0] is None


def test_back_button_settings_id_label_and_miss():
    b = N(sid("room-settings", "back"))
    assert U.back_button([b])[0] is b
    a = N(sid("app-settings", "back"))
    assert U.back_button([a])[0] is a
    lab = N(name=U.arb_names("chatViewShortcutBackToRooms")[0])
    assert U.back_button([lab])[0] is lab
    node, why = U.back_button([N("x", "Rooms")])
    assert node is None and why


def test_encryption_state_off_on_and_dialog():
    off = [N(name=U.arb_names("roomSettingsNotEncryptedAnyoneCanRead")[0]),
           N(sid("room-settings", "enable-encryption"))]
    s = U.encryption_state(off)
    assert s == {"on": False, "off_button": True, "dialog": False}
    on = [N(name=U.arb_names("roomSettingsThisRoomIsEncrypted")[0])]
    assert U.encryption_state(on)["on"] is True
    assert U.encryption_state(off + [N(sid("dialog", "confirm"))])["dialog"]
    assert U.encryption_state([N(name="nothing")]) == {
        "on": False, "off_button": False, "dialog": False}


def test_empty_own_bubbles_counts_only_empty_ones_in_the_right_half():
    bid = sid("chat", "message-bubble")
    full = N(bid, box=(700, 100, 900, 150))
    text = N(name="hi", box=(710, 110, 800, 140))
    empty = N(bid, box=(700, 200, 900, 250))
    tick = N(sid("chat", "x-tick-sent"), name="sent", box=(850, 220, 890, 240))
    other = N(bid, box=(10, 300, 200, 350))        # left half: not ours
    assert U.empty_own_bubbles([full, text, empty, tick, other]) == 1
    assert U.empty_own_bubbles([full, text]) == 0
    assert U.empty_own_bubbles([]) == 0


def test_name_matches_label_and_tooltip_joined_by_newline_or_dot_space():
    # the engine joins label and tooltip ("More" + "More"); either separator
    for joined in ("More\nMore", "More\r\nMore", "More. More", "Больше\nБольше"):
        n = N(name=joined)
        assert U.nodes_by_name([n], ["more", "больше"], mode="exact") == [n]
    assert U.nodes_by_name([N(name="More options")], ["more"]) == []
    node, why = U.node_by_id([N(name="More\nMore")], sid("chatlist",
                                                          "popup-room-options"))
    assert why is None and node["name"] == "More\nMore"


def test_name_miss_lists_masked_cut_button_names():
    nodes = [N(name="Alice be_alice_x7 menu"), N(name="syt_AbC_123 tok"),
             N(name="!AbCdEfGhIjK:srv.example room"), N(name="x" * 80),
             N(name="Hidden", off=True),
             dict(N(name="Not a button"), type="ControlType.Text")]
    node, why = U.node_by_id(nodes, sid("chatlist", "popup-room-options"))
    assert node is None
    assert "0 hits; buttons seen: [" in why
    for leak in ("be_alice", "syt_AbC", "AbCdEfGhIjK", "Hidden",
                 "Not a button"):
        assert leak not in why
    assert "<L>" in why and "<T>" in why and "<R>" in why
    assert "x" * 40 in why and "x" * 41 not in why


def test_button_names_caps_at_thirty():
    nodes = [N(name=f"b{i}") for i in range(50)]
    assert U.button_names(nodes).count(" | ") == 29
    assert U.button_names([]) == "(none)"


def test_menu_item_miss_lists_masked_named_nodes_of_any_type():
    """The 05.12 encrypt failure recorded only '0 hits' and counts; the miss
    now carries the names the read saw (any node type, masked, visible only),
    so the next run shows the real name of the room-settings menu item."""
    nodes = [dict(N(name="Edit profile\nbe_alice_x7"), type="ControlType.Custom"),
             N(name="Hidden", off=True), N(name="")]
    node, why = U.menu_item(nodes, "settings")
    assert node is None
    assert "menu item settings:0 hits" in why
    assert "named nodes seen: [Custom:Edit profile / <L>" in why
    assert "be_alice" not in why and "Hidden" not in why


def test_room_settings_menu_item_by_id_then_by_name_tooltip_merged():
    """The room options entry: by id chat.menu-room-settings; under MSAA (no id)
    by its l10n name even with the tooltip appended to the label, both locales."""
    nodes = [N(id=sid("chat", "menu-room-settings"), name="x",
               box=(1, 1, 50, 20))]
    assert U.menu_item(nodes, "room_settings") == ((1, 1, 50, 20), None)
    for name in ("Room Settings\nConfigure this room",
                 "Room Settings. Configure this room",
                 "Настройки комнаты\nНастроить эту комнату"):
        nodes = [N(name=name, box=(2, 2, 60, 30))]
        assert U.menu_item(nodes, "room_settings") == ((2, 2, 60, 30), None)
    node, why = U.menu_item([N(name="Members")], "room_settings")
    assert node is None and "chat.menu-room-settings" in why


def _close_world(flutter, titlebar):
    from uia_fake import FakeUia
    fu = FakeUia()
    if titlebar:
        fu.add("", "Закрыть", (1200, 0, 1280, 30), type="ControlType.Button")
    if flutter:
        fu.add("", "Закрыть. Закрыть", (10, 10, 50, 50),
               type="ControlType.Button", msaa=True)
    return U.parse_tree(fu.render())


def test_back_button_takes_flutter_close_not_titlebar_close():
    n, why = U.back_button(_close_world(True, True))
    assert why is None and n["box"] == (10, 10, 50, 50) and n["msaa"]


def test_back_button_titlebar_close_alone_is_a_miss():
    n, why = U.back_button(_close_world(False, True))
    assert n is None and "back control" in why


def test_back_button_id_and_back_to_rooms_win_over_close():
    nodes = _close_world(True, True)
    b = N(sid("app-settings", "back"), box=(300, 300, 340, 340))
    assert U.back_button(nodes + [b])[0] is b
    lab = N(name=U.arb_names("chatViewShortcutBackToRooms")[0],
            box=(400, 400, 440, 440))
    assert U.back_button(nodes + [lab])[0] is lab


def test_parse_tree_marks_msaa_nodes_and_merges_duplicates():
    from uia_fake import FakeUia
    fu = FakeUia()
    fu.add("", "Pane", (0, 0, 9, 9), type="ControlType.Pane")
    fu.add("", "Pane", (0, 0, 9, 9), type="ControlType.Pane", msaa=True)
    fu.add("", "Закрыть", (5, 5, 9, 9), type="ControlType.Button")
    nodes = U.parse_tree(fu.render())
    assert [n["msaa"] for n in nodes] == [True, False]
