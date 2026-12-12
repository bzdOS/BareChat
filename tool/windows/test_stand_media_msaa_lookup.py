# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_MEDIA_MSAA_LOOKUP_MODULE
# MODULE: test_stand_media_msaa_lookup.py
# purpose: Under MSAA every AutomationId is empty. stand_media.named_node (used
#   by send_voice and send_sticker) must then find the record button, the
#   sticker control, the Stickers entry, import-photos and the tile by their
#   real en/ru names; an id-only lookup with two equal names is a miss; a node
#   that carries the id still wins over names.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_STAND_MEDIA_MSAA_LOOKUP_MODULE
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import stand_media as M  # noqa: E402
import uia_reader as U  # noqa: E402
from uia_fake import FakeUia  # noqa: E402

BTN = "ControlType.Button"
SEND = "chat.chat-send-button"
ID_ONLY = [
    ("chat.chat-composer-emoji-stickers",
     ["Emoji and stickers", "Эмодзи и стикеры"]),
    ("chat.chat-composer-sticker-entry", ["Stickers", "Стикеры"]),
    ("sticker-manager.import-photos",
     ["Make stickers from your photos (JPEG, PNG)",
      "Сделать стикеры из ваших фото (JPEG, PNG)"]),
]


def _nodes(fu):
    return U.parse_tree(fu.render())


@pytest.mark.parametrize("semid,names", ID_ONLY)
def test_id_only_lookup_finds_real_name_under_msaa(semid, names):
    for nm in names:
        fu = FakeUia()
        fu.add("", "Other", (0, 0, 10, 10), type=BTN, msaa=True)
        fu.add("", nm, (100, 200, 140, 240), type=BTN, msaa=True)
        n = M.named_node(_nodes(fu), [""], semid)
        assert n is not None and n["box"] == (100, 200, 140, 240), nm


@pytest.mark.parametrize("semid,names", ID_ONLY)
def test_id_only_two_equal_names_is_a_miss(semid, names):
    fu = FakeUia()
    for i in range(2):
        fu.add("", names[0], (100 + i * 50, 200, 140 + i * 50, 240),
               type=BTN, msaa=True)
    assert M.named_node(_nodes(fu), [""], semid) is None


def test_stickers_entry_does_not_hit_emoji_and_stickers():
    fu = FakeUia()
    fu.add("", "Emoji and stickers", (0, 0, 40, 40), type=BTN, msaa=True)
    assert M.named_node(_nodes(fu), [""], "chat.chat-composer-sticker-entry") \
        is None


@pytest.mark.parametrize("labels", [["Record voice message"],
                                    ["Записать голосовое сообщение"]])
def test_record_button_found_by_label_under_msaa(labels):
    fu = FakeUia()
    fu.add("", "Attach a file", (0, 0, 10, 10), type=BTN, msaa=True)
    fu.add("", labels[0], (100, 200, 140, 240), type=BTN, msaa=True)
    n = M.named_node(_nodes(fu), labels, SEND)
    assert n is not None and n["box"] == (100, 200, 140, 240)


def test_sticker_tile_found_by_pack_name_under_msaa():
    fu = FakeUia()
    fu.add("", "mypack", (100, 200, 140, 240), type=BTN, msaa=True)
    n = M.named_node(_nodes(fu), ["mypack"], "sticker-manager.sticker-tile")
    assert n is not None and n["box"] == (100, 200, 140, 240)


def test_node_with_the_id_wins_over_a_same_name_node_without_it():
    sid = "chat.chat-composer-emoji-stickers"
    fu = FakeUia()
    fu.add("", "Emoji and stickers", (0, 0, 40, 40), type=BTN)
    fu.add(sid, "Emoji and stickers", (100, 200, 140, 240), type=BTN)
    n = M.named_node(_nodes(fu), [""], sid)
    assert n["box"] == (100, 200, 140, 240)
    # id present: a label lookup stays restricted to that id
    fu = FakeUia()
    fu.add("", "Record voice message", (0, 0, 40, 40), type=BTN)
    fu.add(SEND, "Stop recording", (100, 200, 140, 240), type=BTN)
    assert M.named_node(_nodes(fu), ["Record voice message"], SEND) is None


class _ClickSc:
    def __init__(self):
        self.clicks = []

    def click(self, xy):
        self.clicks.append(xy)


def test_import_photos_miss_names_the_lookup_verdict_and_nodes():
    # The sheet is open but its button's name appears twice (an ambiguous
    # name lookup): the step reason must carry the lookup's hit count and the
    # named nodes with their types, not a bare "sheet did not open".
    import stand_scenario as S
    fu = FakeUia()
    fu.add("chat.chat-composer-emoji-stickers", "Emoji and stickers",
           (0, 0, 40, 40), type=BTN)
    fu.add("chat.chat-composer-sticker-entry", "Stickers", (0, 50, 40, 90),
           type=BTN)
    for i in range(2):
        fu.add("", "Сделать стикеры из ваших фото (JPEG, PNG)",
               (100 + i * 50, 200, 140 + i * 50, 240), type=BTN, msaa=True)
    sc = _ClickSc()
    with pytest.raises(S.StepFail) as e:
        M.send_sticker(sc, lambda: _nodes(fu), lambda f, t: f(),
                       lambda s: None, "C:/x.png", "pack")
    why = str(e.value)
    assert "import-photos control not found" in why
    assert "name /" in why and ": 2 hits" in why
    assert "Button:Сделать стикеры из ваших фото (JPEG, PNG)" in why
    assert len(sc.clicks) == 2  # sticker control and menu entry only


class _StickerSc(_ClickSc):
    def type_a(self, text):
        pass

    def gi(self, *a):
        pass


@pytest.mark.parametrize("ok_label", ["Ok", "Ок"])
def test_send_sticker_clicks_pack_name_ok_in_en_and_ru(ok_label):
    # The pack name dialog's button is the app's own "ok" string: «Ок»
    # (Cyrillic) under the Russian UI, "Ok" under English; the step must
    # click it in both, not only a hard-coded English label.
    fu = FakeUia()
    fu.add("chat.chat-composer-emoji-stickers", "Emoji and stickers",
           (0, 0, 40, 40), type=BTN)
    fu.add("chat.chat-composer-sticker-entry", "Stickers", (0, 50, 40, 90),
           type=BTN)
    fu.add("sticker-manager.import-photos", "Import", (0, 100, 40, 140),
           type=BTN)
    fu.add("", "Имя файла", (0, 150, 40, 190), type="ControlType.Edit")
    fu.add("", "Назовите этот набор стикеров", (0, 200, 40, 240))
    fu.add("", "Отмена", (50, 300, 90, 340), type=BTN)
    fu.add("", ok_label, (500, 300, 540, 340), type=BTN)
    fu.add("", "Skip", (0, 400, 40, 440), type=BTN)
    fu.add("sticker-manager.sticker-tile", "pack", (0, 500, 40, 540),
           type=BTN)
    sc = _StickerSc()
    M.send_sticker(sc, lambda: _nodes(fu), lambda f, t: f(),
                   lambda s: None, "C:/x.png", "pack")
    assert (520, 320) in sc.clicks, sc.clicks
