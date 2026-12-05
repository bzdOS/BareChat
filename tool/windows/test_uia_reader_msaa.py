# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_UIA_READER_MSAA_MODULE
# MODULE: test_uia_reader_msaa.py
# purpose: Under the MSAA-to-UIA proxy every AutomationId is empty
#   (with_id=0): each helper must still find its element by the accessible
#   name its widget draws (en and ru), and a miss names both tries.
# input: none (pytest)
# output: pass/fail
# END_TEST_UIA_READER_MSAA_MODULE
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import uia_reader as U  # noqa: E402
from uia_fake import FakeUia  # noqa: E402


def world(*named):
    """Parsed nodes of a tree whose ids are ALL empty: (type, name, box)."""
    fu = FakeUia()
    for typ, name, box in named:
        if typ == EDIT:
            fu.edit("", name, box, value="typed")
        else:
            fu.add("", name, box, type=typ)
    nodes = U.parse_tree(fu.render())
    assert nodes and all(n["id"] == "" for n in nodes)
    assert "with_id=0" in U.read_stats(nodes, 1)
    return nodes


BOX = (10, 10, 110, 50)
BTN, EDIT, TXT = "ControlType.Button", "ControlType.Edit", "ControlType.Text"


@pytest.mark.parametrize("loc", [0, 1])
def test_login_fields_by_label_in_both_locales(loc):
    hs, us, pw = (U.arb_names(k)[loc if loc < len(U.arb_names(k)) else 0]
                  for k in ("loginHomeserverFieldLabel",
                            "loginUsernameFieldLabel", "password"))
    nodes = world((EDIT, hs, (10, 10, 100, 40)), (EDIT, us, (10, 50, 100, 80)),
                  (EDIT, pw, (10, 90, 100, 120)))
    found, missing = U.login_boxes(nodes)
    assert missing == [] and found["password"] == (10, 90, 100, 120)
    assert U.login_form_open(nodes)
    ids = U.login_ids()
    assert U.value_of(nodes, ids["server"])[0] is not None
    assert U.focus_of(nodes, ids["user"])[0] is False


def test_composer_by_hint_message_or_caption():
    for key in ("chatInputMessageHint", "chatInputAddCaptionHint"):
        nodes = world((EDIT, U.arb_names(key)[0], BOX))
        assert U.chat_open(nodes), key
        assert U.node_by_id(nodes, U.composer_id())[0] is not None


def test_list_menu_button_by_name_more():
    nodes = world((BTN, U.arb_names("more")[0], BOX))
    assert U.menu_button(nodes, "list")[0] is not None


def test_menu_items_by_name():
    nodes = world((BTN, U.arb_names("chatListNewGroupMenuItem")[0], BOX),
                  (BTN, U.arb_names("logout")[0], (200, 200, 300, 250)))
    assert U.menu_item(nodes, "new_group")[0] == BOX
    assert U.menu_item(nodes, "logout")[0] == (200, 200, 300, 250)


def test_enable_confirm_back_by_name_and_encryption_state():
    nodes = world((BTN, U.arb_names("enableEncryption")[0] + " tooltip", BOX),
                  (BTN, U.arb_names("roomSettingsEnable")[0],
                   (200, 200, 300, 250)),
                  (BTN, U.arb_names("back")[0], (0, 0, 40, 40)))
    assert U.enable_encryption_button(nodes)[0]["box"] == BOX
    assert U.confirm_button(nodes)[0]["box"] == (200, 200, 300, 250)
    assert U.back_button(nodes)[0]["box"] == (0, 0, 40, 40)
    st = U.encryption_state(nodes)
    assert st["off_button"] and st["dialog"] and not st["on"]


def test_confirm_prefers_the_button_over_the_dialog_title_of_one_name():
    word = U.arb_names("logout")[0]
    nodes = world((TXT, word, (0, 0, 60, 20)), (BTN, word, (0, 100, 300, 150)))
    assert U.confirm_button(nodes)[0]["type"] == BTN


def test_chat_view_back_label_still_found():
    nodes = world((BTN, U.arb_names("chatViewShortcutBackToRooms")[0], BOX))
    assert U.back_button(nodes)[0] is not None


def test_reaction_chip_by_its_hint_not_by_an_emoji_word():
    chip = "👍 — 1 reaction — %s · long-press to copy" % \
        "Tap a reaction to toggle"
    nodes = world((BTN, chip, BOX), (TXT, "I reacted yesterday", (0, 0, 9, 9)))
    assert len(U.reaction_chips(nodes)) == 1
    assert U.reaction_chips(world((TXT, "1 reaction", BOX))) == []


def test_room_row_by_name_but_not_the_header_text():
    row = world((BTN, "scen-1, 2 unread", BOX))
    assert U.room_row(row, "scen-1")[0] is not None
    header = world((TXT, "scen-1", BOX))
    n, why = U.room_row(header, "scen-1")
    assert n is None and "id chatlist.room-row: 0 hits" in why


def test_own_bubble_meta_names_are_not_text_and_no_label_is_said():
    assert U._meta_name("12:34") and U._meta_name(U.arb_names(
        "chatViewTickSentLabel")[0])
    assert not U._meta_name("hello")
    nodes = world((TXT, "hi", (700, 100, 800, 130)))
    assert U.own_bubbles_seen(nodes) == 0     # no label: not findable by name
    assert "no label" in U.node_by_id(nodes, U.semantics_id(
        "chat", "message-bubble"))[1]


def test_miss_names_both_tries():
    n, why = U.node_by_id(world((TXT, "unrelated", BOX)),
                          U.semantics_id("room-settings", "back"))
    assert n is None
    assert why.startswith("id room-settings.back: 0 hits; name /back|")
    assert ": 0 hits; buttons seen: [" in why


def test_password_script_matches_the_name_with_ascii_only_regex():
    script = U.read_script() if hasattr(U, "read_script") else None
    rx = U.pw_name_regex()
    assert rx.isascii() and rx.startswith("^(password|")
    assert "\\u043f" in rx            # the Russian name, escaped


# -- own bubbles without ids: the footer rows (message_bubble.dart:2262-2325,
# 9469-9512) mark them
SENT = U.arb_names("chatViewSentTimestampDetailsLabel")[0].title() + \
    " 2026-12-05 10:00"
TICK = U.arb_names("chatViewTickDeliveredLabel")[0]
RECEIVED = U.arb_names("chatViewReceivedTimestampDetailsLabel")[0].title() + \
    " 2026-12-05 09:59"


def _msg(y, text=True):
    """One own message: its text (optional) above its footer row (time
    button and tick on one line)."""
    out = []
    if text:
        out.append((TXT, "hello %d" % y, (700, y, 900, y + 20)))
    out.append((BTN, SENT, (700, y + 30, 800, y + 78)))
    out.append((TXT, TICK, (850, y + 45, 866, y + 61)))
    return out


def test_two_own_messages_with_text_are_two_seen_and_none_empty():
    nodes = world(*_msg(100), *_msg(300))
    assert U.own_bubbles_seen(nodes) == 2
    assert U.empty_own_bubbles(nodes) == 0


def test_a_footer_with_no_text_between_it_and_the_previous_one_is_empty():
    nodes = world(*_msg(100), *_msg(300, text=False))
    assert U.own_bubbles_seen(nodes) == 2
    assert U.empty_own_bubbles(nodes) == 1


def test_an_incoming_footer_is_a_boundary_not_an_own_bubble():
    nodes = world((TXT, "from b", (10, 100, 200, 120)),
                  (BTN, RECEIVED, (10, 130, 110, 178)),
                  *_msg(300, text=False))
    assert U.own_bubbles_seen(nodes) == 1
    assert U.empty_own_bubbles(nodes) == 1       # B's text is not ours


def test_nothing_seen_without_ids_or_footers():
    nodes = world((TXT, "hello", (700, 100, 900, 120)))
    assert U.own_bubbles_seen(nodes) == 0


def test_a_message_that_merely_starts_with_sent_is_not_a_footer():
    nodes = world((TXT, "Sent from my phone", (700, 100, 900, 120)))
    assert U.own_bubbles_seen(nodes) == 0


def test_ticks_alone_mark_own_bubbles_when_the_time_is_not_exposed():
    nodes = world((TXT, "one", (700, 100, 900, 120)),
                  (TXT, TICK, (850, 140, 866, 156)),
                  (TXT, U.arb_names("chatViewTickReadLabel")[0],
                   (850, 340, 866, 356)))        # second tick, no text
    assert U.own_bubbles_seen(nodes) == 2
    assert U.empty_own_bubbles(nodes) == 1
