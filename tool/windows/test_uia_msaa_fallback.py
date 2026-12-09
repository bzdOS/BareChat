# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_UIA_MSAA_FALLBACK_MODULE
# MODULE: test_uia_msaa_fallback.py
# purpose: Under MSAA every AutomationId is empty. The file-attach widgets
#   (attach button, sheet "Files", "Browse files...", the send button of a
#   staged file) are found by their real
#   accessible name in en and ru through the real stand_media.find_widget; two
#   equal-name nodes are a miss; reaction_chip's miss text lists each hit.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_UIA_MSAA_FALLBACK_MODULE
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import stand_media as M  # noqa: E402
import uia_reader as U  # noqa: E402
from uia_fake import FakeUia  # noqa: E402


class _Sc:
    def __init__(self):
        self.logged = []

    def say(self, t):
        self.logged.append(t)


def _find(fu, name, semid):
    nodes = lambda: U.parse_tree(fu.render())  # noqa: E731
    return M.find_widget(_Sc(), nodes, None, lambda f, t: f(), name, semid, ())


CASES = [
    ("chat-composer-attach-file", "chat.chat-composer-attach-file",
     ["Attach a file", "Прикрепить файл"]),
    ("attach-sheet-files", "chat.attach-sheet-files", ["Files", "Файлы"]),
    ("recent-files-browse", "chat.recent-files-browse",
     ["Browse files…", "Обзор файлов…"]),
    # the staged-file send button: label "Send", tooltip "Send later" (or
    # "Send" again), joined by ". " in the MSAA name
    ("chat-send-button", "chat.chat-send-button",
     ["Send. Send later", "Отправить. Отправить позже", "Send. Send",
      "Send"]),
]


@pytest.mark.parametrize("name,semid,labels", CASES)
def test_empty_id_found_by_real_name(name, semid, labels):
    for label in labels:
        fu = FakeUia()
        fu.add("", "Other", (0, 0, 10, 10), type="ControlType.Button",
               msaa=True)
        fu.add("", label, (100, 200, 140, 240), type="ControlType.Button",
               msaa=True)
        assert _find(fu, name, semid) == (120, 220), label


@pytest.mark.parametrize("name,semid,labels", CASES)
def test_two_equal_name_nodes_are_a_miss(name, semid, labels):
    fu = FakeUia()
    for i in range(2):
        fu.add("", labels[0], (100 + i * 50, 200, 140 + i * 50, 240),
               type="ControlType.Button", msaa=True)
    assert _find(fu, name, semid) is None


def test_send_later_alone_is_not_the_send_button():
    fu = FakeUia()
    fu.add("", "Send later", (100, 200, 140, 240), type="ControlType.Button",
           msaa=True)
    assert _find(fu, "chat-send-button", "chat.chat-send-button") is None


def test_no_matching_name_is_a_miss():
    fu = FakeUia()
    fu.add("", "Send", (100, 200, 140, 240), type="ControlType.Button",
           msaa=True)
    assert _find(fu, "attach-sheet-files", "chat.attach-sheet-files") is None


def test_reaction_chip_miss_lists_each_hit():
    cid = U.semantics_id("chat", "reaction-chip")
    fu = FakeUia()
    fu.add(cid, "A" * 80, (1, 2, 30, 40), type="ControlType.Button")
    fu.add(cid, "heart", (50, 2, 90, 40), type="ControlType.Text")
    box, why = U.reaction_chip(U.parse_tree(fu.render()))
    assert box is None and why == "chat.reaction-chip:2 hits"
    detail = U.LAST_MISS_DETAIL
    assert "type=ControlType.Button box=(1, 2, 30, 40) name='" + "A" * 60 \
        + "'" in detail
    assert "A" * 61 not in detail
    assert "type=ControlType.Text box=(50, 2, 90, 40) name='heart'" in detail


def test_no_literal_name_is_a_localized_string():
    # A "literal:" name is matched as-is in every locale. Once the widget's
    # label comes from l10n, the literal is only its English text and the
    # widget is not found on a Russian stand: the entry must name the l10n key.
    import json
    with open(os.path.join(U.ARB_DIR, "intl_en.arb"), encoding="utf-8") as fh:
        english = {v.strip().lower() for k, v in json.load(fh).items()
                   if not k.startswith("@") and isinstance(v, str)}
    stale = [(ids, k) for ids, spec in U.NAME_SPECS.items() for k in spec[0]
             if k.startswith("literal:")
             and k[len("literal:"):].strip().lower() in english]
    assert stale == []
