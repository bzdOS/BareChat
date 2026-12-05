# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_OPEN_ROOM_SETTINGS_HEADER_MODULE
# MODULE: test_open_room_settings_header.py
# purpose: The encrypt step opens room settings through the chat header node,
#   found by id or, under MSAA (no ids), by its accessible name.
# input: none (pytest)
# output: pass/fail
# END_TEST_OPEN_ROOM_SETTINGS_HEADER_MODULE
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import uia_reader as U  # noqa: E402

HID = "chat.chat-header-room-name"


def N(name="", id="", box=(100, 10, 300, 60)):
    return {"id": id, "type": "ControlType.Custom", "name": name, "box": box,
            "offscreen": False, "value": "", "focus": False}


def test_a_msaa_russian_header_found_and_centre():
    nodes = [N("Скопировать название комнаты", box=(0, 100, 50, 120)),
             N("Настройки комнаты: bc room 1", box=(100, 10, 300, 60))]
    n, why = U.room_settings_header(nodes)
    assert why is None
    assert U.centre(n["box"]) == (200, 35)


def test_b_msaa_english_header():
    n, why = U.room_settings_header([N("Room settings: x")])
    assert why is None and n["name"] == "Room settings: x"


def test_c_popup_item_without_colon_not_matched_and_miss_lists_names():
    n, why = U.room_settings_header([N("Настройки комнаты"),
                                     N("Покинуть комнату")])
    assert n is None
    assert "Настройки комнаты" in why and "Покинуть комнату" in why
    assert "named nodes seen" in why


def test_d_id_wins_over_name():
    by_id = N("whatever", id=HID, box=(1, 1, 21, 21))
    by_name = N("Настройки комнаты: z", box=(500, 500, 900, 900))
    n, why = U.room_settings_header([by_name, by_id])
    assert why is None and n is by_id
