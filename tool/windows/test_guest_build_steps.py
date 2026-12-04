# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_BUILD_STEPS_MODULE
# MODULE: test_guest_build_steps.py
# purpose: Test which lines of build.ps1's guest output guest_build.py forwards
#   to the host journal as per-step timings.
# input: none (pytest, fake guest output)
# output: pass/fail
# sideEffects: []
# usedBy: [pytest]
# END_TEST_GUEST_BUILD_STEPS_MODULE
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_build as B  # noqa: E402

GUEST_OUTPUT = (
    "[10:00:00.0001] Working directory: C:\\tree\r\n"
    "step trust_git started_at=2026-12-03T20:04:14Z seconds=0.4\r\n"
    "[10:00:01.0000] Pinned flutter_tools.stamp to the SDK revision\r\n"
    "step pub_get started_at=2026-12-03T20:04:15Z seconds=12.3\r\n"
    "step flutter_build started_at=2026-12-03T20:04:30Z seconds=70.0\r\n"
    "[10:01:40.1234] flutter phase: Building Windows application...      68.9s\r\n"
    "[10:01:41.0000] Build successful!\r\n"
)


def test_step_and_phase_lines_are_forwarded_in_order_without_clock_prefix():
    assert B.parse_step_lines(GUEST_OUTPUT) == [
        "step trust_git started_at=2026-12-03T20:04:14Z seconds=0.4",
        "step pub_get started_at=2026-12-03T20:04:15Z seconds=12.3",
        "step flutter_build started_at=2026-12-03T20:04:30Z seconds=70.0",
        "flutter phase: Building Windows application...      68.9s",
    ]


def test_other_guest_output_is_dropped():
    assert B.parse_step_lines("Build successful!\nExit code: 0\n") == []
    assert B.parse_step_lines("") == []
    assert B.parse_step_lines(None) == []


def test_malformed_step_lines_are_not_forwarded():
    bad = (
        "step Pub_Get started_at=2026-12-03T20:04:15Z seconds=1.0\n"      # upper case
        "step pub_get started_at=2026-12-03 20:04:15 seconds=1.0\n"       # no ISO Z
        "step pub_get started_at=2026-12-03T20:04:15Z seconds=1\n"        # not one decimal
        "[10:00:00.0] step pub_get started_at=2026-12-03T20:04:15Z seconds=1.0\n"  # prefixed
    )
    assert B.parse_step_lines(bad) == []
