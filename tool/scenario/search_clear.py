#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_SEARCH_CLEAR
# MODULE: search_clear.py
# purpose: The one way every stand harness clears the chat list's search field and proves it is empty. The platform
#   supplies only its input primitive (clear: focus the field, then select all and delete / delete by keyevent) and a
#   semantics read of the field (read: the text the field holds now, from a fresh read, "" when empty). The helper
#   runs the clear ONCE, reads the field back and fails with the reason "still holds '<text>'" when it is not empty:
#   a clear that did nothing is a defect to report, never something to repeat, and the chat list is never
#   judged while the field still holds the query (the 09.12 agent_search failure said "the agent row is not back"
#   for a field that was never cleared).
# API: clear_search(label, clear, read)
# usedBy: tool/windows/stand_agent.py (agent_search), tool/android_scenario/agent_steps.py (s_search)
# END_SEARCH_CLEAR
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from typing_core import TypingFail  # noqa: E402


def clear_search(label, clear, read):
    """clear() once, then read() -> the field's text from a fresh semantics read; a non-empty text fails."""
    clear()
    left = read()
    if left and left.strip():
        raise TypingFail("%s still holds '%s' after the clear: the clear had no effect on the field" % (label, left.strip()))
