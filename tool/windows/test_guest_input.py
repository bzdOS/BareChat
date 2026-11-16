# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_INPUT_MODULE
# MODULE: test_guest_input.py
# purpose: Test guest_input.py without a guest: argument parsing, key tables,
#   the generated PowerShell, and the verdict line.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_INPUT_MODULE
import base64
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_input as I  # noqa: E402


def test_parse_click():
    a = I.parse_args(["click", "120", "340"])
    assert (a.cmd, a.x, a.y) == ("click", 120, 340)


def test_parse_click_rejects_negative_and_text():
    for bad in (["click", "-1", "5"], ["click", "a", "5"], ["click", "5"]):
        with pytest.raises(SystemExit):
            I.parse_args(bad)


def test_parse_type_and_file():
    assert I.parse_args(["type", "h\u00e9llo"]).text == "h\u00e9llo"
    assert I.parse_args(["text-file", "C:/x/p.txt"]).path == "C:/x/p.txt"


@pytest.mark.parametrize("name,expect", [
    ("Enter", [(0x0D, False)]),
    ("tab", [(0x09, False)]),
    ("Escape", [(0x1B, False)]),
    ("Backspace", [(0x08, False)]),
    ("Left", [(0x25, True)]),
    ("Down", [(0x28, True)]),
    ("Delete", [(0x2E, True)]),
    ("F4", [(0x73, False)]),
    ("Alt+F4", [(0x12, False), (0x73, False)]),
    ("Ctrl+A", [(0x11, False), (0x41, False)]),
    ("ctrl+shift+Left", [(0x11, False), (0x10, False), (0x25, True)]),
])
def test_key_table(name, expect):
    assert I.parse_key(name) == expect


def test_key_unknown():
    for bad in ("Frobnicate", "Ctrl+", "A+B", ""):
        with pytest.raises(I.G.GuestError):
            I.parse_key(bad)


def test_script_click_flags():
    s = I.build_script("click", x=10, y=20)
    assert "SetProcessDPIAware" in s
    assert "$x = 10" in s and "$y = 20" in s
    assert "Click($x, $y)" in s
    assert "0x8000" in s and "0x02" in s and "0x04" in s


def test_script_key_uses_vk_and_extended():
    s = I.build_script("key", keys=I.parse_key("Alt+F4"))
    assert "'18:0','115:0'" in s.replace(" ", "")
    s = I.build_script("key", keys=I.parse_key("Left"))
    assert "@('37:1')" in s.replace(" ", "")


def test_script_type_is_unicode_and_hides_text():
    text = "p\u00e4ss\u4e2d'\"$x"
    s = I.build_script("type", text=text)
    assert text not in s and "pass" not in s
    assert base64.b64encode(text.encode("utf-16-le")).decode() in s
    assert "0x04" in s  # KEYEVENTF_UNICODE


def test_script_text_file_deletes_file():
    s = I.build_script("text-file", path="C:/g/pw.txt")
    assert "C:/g/pw.txt" in s
    assert "Remove-Item" in s and "finally" in s


def test_verdict_has_length_not_text():
    secret = "hunter2-secret"
    line = I.verdict("type", {"sent": "28", "expected": "28"}, len(secret))
    assert secret not in line and "14" in line


def test_verdict_failure_when_short_send():
    ok, text = I.judge("type", {"session": "1", "sent": "10", "expected": "28"}, 14)
    assert not ok and "10" in text


def test_judge_ok_and_text_file_must_delete():
    ok, _ = I.judge("text-file", {"session": "1", "sent": "4",
                                  "expected": "4", "deleted": "1"}, 2)
    assert ok
    ok, text = I.judge("text-file", {"session": "1", "sent": "4",
                                     "expected": "4", "deleted": "0"}, 2)
    assert not ok and "delet" in text


def test_judge_wrong_session():
    ok, text = I.judge("click", {"session": "0", "sent": "2",
                                 "expected": "2"}, 0)
    assert not ok and "session" in text
