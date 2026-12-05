# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_BUILD_FAILURE_MODULE
# MODULE: test_guest_build_failure.py
# purpose: Test that a failed guest build keeps the real cause (FAIL: lines
#   and a 60-line dump) in the host log and the GuestError text.
# input: none (pytest, fake guest output)
# output: pass/fail
# sideEffects: []
# usedBy: [pytest]
# END_TEST_GUEST_BUILD_FAILURE_MODULE
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_build as B  # noqa: E402


def _text(n_after, fail=True):
    lines = ["[18:00:00.0] start"]
    if fail:
        lines.append("[18:00:01.0] FAIL: flutter build windows exited 1")
    lines += [f"[18:00:02.0] noise {i}" for i in range(n_after)]
    return "\r\n".join(lines) + "\r\n"


def test_fail_line_20_lines_above_end_is_in_message():
    msg = B.build_failure(1, _text(20))
    assert "FAIL: flutter build windows exited 1" in msg
    assert "noise 19" in msg


def test_dump_is_prefixed_and_at_most_60_lines(capsys):
    B.build_failure(1, _text(100))
    out = capsys.readouterr().out.splitlines()
    assert len(out) == 60
    assert all(l.startswith("build.ps1| ") for l in out)
    assert out[-1].endswith("noise 99")


def test_no_fail_line_keeps_last_three():
    msg = B.build_failure(1, _text(10, fail=False))
    assert msg == ("build.ps1 exit 1: [18:00:02.0] noise 7 | "
                   "[18:00:02.0] noise 8 | [18:00:02.0] noise 9")


def test_fail_lines_capped_at_three_and_400_chars():
    text = "\n".join(f"FAIL: {'x' * 200} {i}" for i in range(5))
    msg = B.build_failure(2, text)
    assert msg.count("FAIL:") <= 3
    assert len(msg.split(": ", 1)[1]) <= 400


def test_success_prints_no_dump(capsys):
    assert B.build_failure(0, _text(20)) is None
    assert capsys.readouterr().out == ""
