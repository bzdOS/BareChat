# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# purpose: Give every tool/windows test a clean guest_agent handle bookkeeping.
# context: guest_agent._open_lost is set whenever a guest-file-open raises (the
#   tests of busy/unreadable output files do that on purpose) and is only
#   cleared by reclaim_handles. Left set, it made a later test's
#   reclaim_handles sweep extra handles and break its exact call-log check
#   (test_guest_agent_retry.py::test_transient_read_restarts_from_a_fresh_handle
#   failed only when run after those tests in one process).
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402


@pytest.fixture(autouse=True)
def _reset_guest_agent_state():
    G._open_lost = False
    G._max_handle = None
    G._unclosed.clear()
    G._MKDIRS_DONE.clear()
    yield
