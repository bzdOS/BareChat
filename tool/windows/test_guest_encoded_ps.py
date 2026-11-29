# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_ENCODED_PS_MODULE
# MODULE: test_guest_encoded_ps.py
# purpose: Test the shared -EncodedCommand helper of guest_agent: UTF-16LE
#   base64 round-trip, the exact guest-exec command line, the poll loop and
#   the timeout error. No guest is contacted: agent is a stub.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_ENCODED_PS_MODULE
import base64
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

PSX = "C:\\ps.exe"
TEXT = "Write-Output 'héllo ✓ 日本'\n"


def test_encoding_round_trip_is_utf16le_base64():
    enc = G.encode_ps(TEXT)
    assert base64.b64decode(enc).decode("utf-16-le") == TEXT
    assert enc == base64.b64encode(TEXT.encode("utf-16-le")).decode()


def test_exact_command_line_with_bypass_and_capture():
    p = G.encoded_ps_payload(TEXT, PSX)
    assert p == {"execute": "guest-exec", "arguments": {
        "path": PSX, "capture-output": True,
        "arg": ["-NoProfile", "-NonInteractive", "-ExecutionPolicy",
                "Bypass", "-EncodedCommand", G.encode_ps(TEXT)]}}


def test_exact_command_line_without_bypass_or_capture():
    p = G.encoded_ps_payload(TEXT, PSX, bypass=False, capture=False)
    assert p == {"execute": "guest-exec", "arguments": {
        "path": PSX, "arg": ["-NoProfile", "-NonInteractive",
                             "-EncodedCommand", G.encode_ps(TEXT)]}}


def test_run_polls_and_decodes_output(monkeypatch):
    monkeypatch.setattr(G.time, "sleep", lambda s: None)
    calls = []
    answers = iter([{"exited": False},
                    {"exited": True, "exitcode": 3,
                     "out-data": base64.b64encode("ok é".encode()).decode()}])

    def fake(cmd):
        calls.append(cmd)
        return {"pid": 9} if cmd["execute"] == "guest-exec" else next(answers)

    assert G.run_encoded_ps(TEXT, PSX, 30, agent_fn=fake) == (3, "ok é")
    assert calls[0]["arguments"]["arg"][-1] == G.encode_ps(TEXT)
    assert calls[1] == {"execute": "guest-exec-status",
                        "arguments": {"pid": 9}}


def test_run_timeout_raises_given_error(monkeypatch):
    monkeypatch.setattr(G.time, "sleep", lambda s: None)
    fake = lambda cmd: {"pid": 1} if cmd["execute"] == "guest-exec" \
        else {"exited": False}
    with pytest.raises(RuntimeError, match="boom"):
        G.run_encoded_ps(TEXT, PSX, 0.05, agent_fn=fake, error=RuntimeError,
                         timeout_msg="boom")
    with pytest.raises(G.GuestError, match="did not finish"):
        G.run_encoded_ps(TEXT, PSX, 0.05, agent_fn=fake)
