# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_UIA_LOOKUPS_MODULE
# MODULE: test_uia_lookups.py
# purpose: Behaviour tests of every uia_reader lookup that replaced a frame or
#   OCR read of app state: each has a hit (from a tree rendered in the guest's
#   line format and parsed by the real parse_tree) and a miss with its reason.
#   No guest, no frames.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_UIA_LOOKUPS_MODULE
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import uia_reader as U  # noqa: E402
from uia_fake import FakeUia  # noqa: E402

LOGIN = U.login_ids()
BOX = (100, 200, 300, 240)


def tree(fu):
    return U.parse_tree(fu.render())


def test_focus_and_value_columns_are_parsed():
    fu = FakeUia()
    fu.edit(LOGIN["user"], "Username", BOX, value="alice", focus=True)
    fu.edit(LOGIN["server"], "Homeserver", (100, 300, 300, 340), value="srv")
    nodes = tree(fu)
    assert U.focus_of(nodes, LOGIN["user"]) == (True, None)
    assert U.focus_of(nodes, LOGIN["server"]) == (False, None)
    assert U.value_of(nodes, LOGIN["user"]) == ("alice", None)


def test_focus_and_value_miss_give_the_reason():
    nodes = tree(FakeUia())
    assert U.focus_of(nodes, LOGIN["user"])[0] is None
    assert "0 hits" in U.focus_of(nodes, LOGIN["user"])[1]
    assert "0 hits" in U.value_of(nodes, LOGIN["user"])[1]


def test_value_of_a_node_without_value_is_no_contract():
    fu = FakeUia()
    fu.add(LOGIN["user"], "Username", BOX)
    v, why = U.value_of(tree(fu), LOGIN["user"])
    assert v is None and "no UIA contract" in why


def test_password_length_is_a_count_and_the_text_is_never_in_the_tree():
    fu = FakeUia()
    fu.edit(LOGIN["password"], "Password", BOX, value=None, secret=7)
    nodes = tree(fu)
    assert U.password_length(nodes) == (7, None)
    assert all(n["value"] is None for n in nodes)
    assert "7" in fu.render().splitlines()[1].split("\t")[10]


def test_password_hidden_value_fails_no_contract_with_file_line():
    fu = FakeUia()
    fu.edit(LOGIN["password"], "Password", BOX, value=None, secret=0)
    n, why = U.password_length(tree(fu))
    assert n is None
    assert "no UIA contract" in why and "utils.dart:990" in why
    n, why = U.password_length(tree(FakeUia()))
    assert n is None and "0 hits" in why


@pytest.mark.parametrize("name,label", [
    ("en", "Room name"), ("ru", "Название комнаты"),
    ("en-case", "ROOM NAME")])
def test_group_name_field_hit_both_locales(name, label):
    fu = FakeUia()
    fu.edit("", label, BOX)
    n, why = U.group_field(tree(fu), "name")
    assert why is None and n["box"] == BOX


@pytest.mark.parametrize("label", [
    "Invite users (comma-separated)",
    "Пригласить пользователей (через запятую)"])
def test_group_invite_field_hit_both_locales(label):
    fu = FakeUia()
    fu.edit("", label, BOX)
    assert U.group_field(tree(fu), "invite")[0]["box"] == BOX
    assert U.group_dialog_open(tree(fu)) is False   # no name field yet


def test_group_field_miss_and_non_edit_is_not_a_field():
    fu = FakeUia()
    fu.add("", "Room name", BOX)          # a Text node, not an Edit
    n, why = U.group_field(tree(fu), "name")
    assert n is None and "group name field:0 hits" in why
    assert U.group_dialog_open(tree(fu)) is False


@pytest.mark.parametrize("label", ["Create", "Создать"])
def test_group_create_hit_returns_the_rectangle(label):
    fu = FakeUia()
    fu.add("", label, (880, 484, 984, 523), "ControlType.Button")
    assert U.group_create(tree(fu)) == ((880, 484, 984, 523), None)


def test_group_create_miss_fails_with_reason():
    fu = FakeUia()
    fu.add("", "Created yesterday", BOX)
    box, why = U.group_create(tree(fu))
    assert box is None and "group create button:0 hits" in why


def test_reaction_chip_hit_and_absence_and_ambiguity():
    cid = U.semantics_id("chat", "reaction-chip")
    fu = FakeUia()
    assert U.reaction_chip(tree(fu)) == (None, f"{cid}:0 hits")
    fu.add(cid, "👍 1", (400, 300, 450, 330))
    assert U.reaction_chip(tree(fu)) == ((400, 300, 450, 330), None)
    fu.add(cid, "❤ 1", (460, 300, 510, 330))
    box, why = U.reaction_chip(tree(fu))
    assert box is None and why == f"{cid}:2 hits"


def test_reaction_chip_offscreen_is_absent():
    cid = U.semantics_id("chat", "reaction-chip")
    fu = FakeUia()
    fu.add(cid, "👍 1", (400, 300, 450, 330), off=True)
    assert U.reaction_chip(tree(fu))[0] is None


@pytest.mark.parametrize("lead", ["React with ", "Реагировать: "])
def test_hover_emojis_left_to_right_above_the_point(lead):
    fu = FakeUia()
    for i, e in enumerate(["👍", "❤", "😂"]):
        fu.add("", lead + e, (500 + i * 40, 280, 530 + i * 40, 310),
               "ControlType.Button")
    fu.add("", lead + "👍", (500, 600, 530, 630))      # far below: not the bar
    nodes = tree(fu)
    row = U.hover_emojis(nodes, 330)
    assert [n["box"][0] for n in row] == [500, 540, 580]
    assert U.hover_emoji(nodes, 330, 1) == ((540, 280, 570, 310), None)


def test_hover_emoji_miss_counts_and_menu_quick_reactions_are_not_the_bar():
    quick = U.semantics_id("chat", "quick-reaction")
    fu = FakeUia()
    fu.add(quick, "React with 👍", (500, 280, 530, 310))
    box, why = U.hover_emoji(tree(fu), 330, 0)
    assert box is None and "hover emoji 0:0 in the bar" in why


@pytest.mark.parametrize("label", ["Reply", "Ответить"])
def test_hover_reply_hit_and_miss(label):
    fu = FakeUia()
    fu.add("", label, (620, 280, 650, 310), "ControlType.Button")
    assert U.hover_reply(tree(fu), 330) == ((620, 280, 650, 310), None)
    box, why = U.hover_reply(tree(fu), 900)             # nothing above 900
    assert box is None and "hover reply:0 hits" in why


@pytest.mark.parametrize("label", ["Permalink", "Постоянная ссылка"])
def test_message_menu_open_by_permalink_both_locales(label):
    fu = FakeUia()
    assert U.message_menu_open(tree(fu)) is False
    fu.add("", label, BOX)
    assert U.message_menu_open(tree(fu)) is True


def test_menu_items_by_id_and_by_name_both_locales():
    fu = FakeUia()
    fu.add(U.semantics_id("chatlist", "menu-new-group"), "New group",
           (10, 10, 110, 40))
    fu.add(U.semantics_id("chatlist", "menu-logout"), "Log out",
           (10, 50, 110, 80))
    fu.add("", "Настройки", (10, 90, 110, 120))
    nodes = tree(fu)
    assert U.menu_item(nodes, "new_group") == ((10, 10, 110, 40), None)
    assert U.menu_item(nodes, "logout") == ((10, 50, 110, 80), None)
    assert U.menu_item(nodes, "settings") == ((10, 90, 110, 120), None)


def test_menu_item_miss_fails_with_reason():
    fu = FakeUia()
    fu.add("", "Something else", BOX)
    nodes = tree(fu)
    box, why = U.menu_item(nodes, "settings")
    assert box is None and "menu item settings:0 hits" in why
    box, why = U.menu_item(nodes, "logout")
    assert box is None and "0 hits" in why


def _row_world():
    rid = U.semantics_id("chatlist", "room-row")
    pid = U.semantics_id("chatlist", "room-preview")
    fu = FakeUia()
    fu.add(rid, "scen-1", (0, 100, 400, 160), "ControlType.ListItem")
    fu.add(rid, "scen-2, bob", (0, 170, 400, 230), "ControlType.ListItem")
    fu.add(pid, "hello there", (60, 130, 380, 150))
    fu.add("", "3 unread messages", (350, 110, 390, 130))
    fu.add(pid, "other preview", (60, 200, 380, 220))
    return fu


def test_room_row_hit_case_insensitive_and_disambiguated_name():
    nodes = tree(_row_world())
    assert U.room_row(nodes, "SCEN-1")[0]["box"] == (0, 100, 400, 160)
    assert U.room_row(nodes, "scen-2")[0]["box"] == (0, 170, 400, 230)


def test_room_row_miss_fails_with_counts():
    n, why = U.room_row(tree(_row_world()), "scen-9")
    assert n is None and "id chatlist.room-row: 0 hits; name /scen-9/" in why


def test_row_unread_and_preview_stay_inside_their_row():
    nodes = tree(_row_world())
    r1 = U.room_row(nodes, "scen-1")[0]["box"]
    r2 = U.room_row(nodes, "scen-2")[0]["box"]
    assert U.row_unread(nodes, r1) == ((350, 110, 390, 130), None)
    assert U.row_preview(nodes, r1) == ("hello there", None)
    assert U.row_preview(nodes, r2) == ("other preview", None)
    box, why = U.row_unread(nodes, r2)
    assert box is None and "unread marker in the room row:0 hits" in why


def _row_world_msaa():
    # the same rows read through MSAA: no node carries an AutomationId
    fu = FakeUia()
    fu.add("", "scen-1", (0, 100, 400, 160), "ControlType.Button")
    fu.add("", "scen-2, bob", (0, 170, 400, 230), "ControlType.Button")
    fu.add("", "20:22", (340, 104, 390, 124), "ControlType.Text")
    fu.add("", "hello   there", (60, 130, 330, 150), "ControlType.Text")
    fu.add("", "3 unread messages", (340, 130, 390, 150), "ControlType.Text")
    fu.add("", "other preview", (60, 200, 380, 220), "ControlType.Text")
    fu.add("", "", (5, 110, 50, 150), "ControlType.Group")
    return fu


def test_row_preview_without_automation_ids_reads_the_rows_own_names():
    nodes = tree(_row_world_msaa())
    r1 = U.room_row(nodes, "scen-1")[0]["box"]
    r2 = U.room_row(nodes, "scen-2")[0]["box"]
    assert U.row_preview(nodes, r1) == (
        "20:22 / hello there / 3 unread messages", None)
    assert U.row_preview(nodes, r2) == ("other preview", None)


def test_row_preview_with_ids_in_the_read_never_falls_back_to_names():
    fu = _row_world_msaa()
    fu.add("some-other-id", "x", (600, 0, 700, 20))
    text, why = U.row_preview(tree(fu), (0, 100, 400, 160))
    assert text is None and "room-preview in the row:0 hits" in why


def test_row_preview_without_ids_and_without_names_in_the_row_misses():
    fu = FakeUia()
    fu.add("", "scen-1", (0, 100, 400, 160), "ControlType.Button")
    text, why = U.row_preview(tree(fu), (0, 100, 400, 160))
    assert text is None and "no named node inside the row" in why


def test_row_preview_miss_counts():
    fu = FakeUia()
    text, why = U.row_preview(tree(fu), (0, 0, 10, 10))
    assert text is None and "room-preview in the row:0 hits" in why


def test_room_header_hit_miss_and_rows_do_not_count():
    rid = U.semantics_id("chatlist", "room-row")
    hdr = (400, 0, 1200, 80)
    fu = FakeUia()
    fu.add(rid, "scen-1", (0, 0, 400, 60))               # list row, left
    fu.add("", "Scen-1", (500, 20, 700, 50))
    names, hit = U.room_header(tree(fu), "scen-1", hdr)
    assert hit is True and names == ["Scen-1"]
    fu2 = FakeUia()
    fu2.add(rid, "scen-1", (500, 20, 700, 50))           # a row inside box
    fu2.add("", "other", (600, 20, 700, 50))
    names, hit = U.room_header(tree(fu2), "scen-1", hdr)
    assert hit is False and names == ["other"]


def test_menu_button_found_by_msaa_name_with_tooltip_appended():
    """A Flutter node with label and tooltip "Больше" has the MSAA name
    "Больше. Больше" and no AutomationId; the list menu button is found by
    that name, and an unrelated name that only contains the word is not."""
    fu = FakeUia()
    fu.add(name="Больше. Больше", box=(900, 10, 948, 58),
           type="ControlType.Button")
    fu.add(name="Ещё больше чатов", box=(10, 100, 300, 140),
           type="ControlType.Button")
    nodes = tree(fu)
    n, why = U.menu_button(nodes, "list")
    assert why is None
    assert n["box"] == (900, 10, 948, 58)


def test_menu_button_miss_when_only_a_longer_name_contains_the_word():
    fu = FakeUia()
    fu.add(name="Больше настроек", box=(900, 10, 948, 58),
           type="ControlType.Button")
    n, why = U.menu_button(tree(fu), "list")
    assert n is None and "0 hits" in why
