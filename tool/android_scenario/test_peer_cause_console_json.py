# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_PEER_CAUSE_CONSOLE_JSON
# purpose: peer_cause prefers the console tool's JSON verdict (also inside stderr console notes), then the
#   helper's FAIL line, then library stderr lines.
# input: none (constructed stdout/stderr). output: pytest result. sideEffects: none.
# END_TEST_PEER_CAUSE_CONSOLE_JSON

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as L  # noqa: E402

_TRACING = (
    "\x1b[2m2026-12-08T15:29:23.1Z\x1b[0m \x1b[33m WARN\x1b[0m matrix_sdk::crypto: withheld\n"
    "2026-12-08T15:29:23.960899Z ERROR matrix_sdk::http_client: Error while sending request: "
    "Api(Server(MatrixError(404 NotFound\n"
)
_FAIL = "peer reply FAIL room=new event_id=-"


def _note(js):
    return ("--- (stderr below)\nconsole send rc=1\n--- stdout\n%s\n\n--- stderr\n" % js) + _TRACING


def test_console_json_in_stderr_note_wins_over_library_noise():
    js = '{"error":"room_key_withheld_no_olm: the room key could not be sent","ok":false}'
    out = L.peer_cause(1, _FAIL + "\n", _note(js))
    assert out.startswith("rc=1: room_key_withheld_no_olm"), out


def test_fail_line_beats_library_error_line():
    out = L.peer_cause(1, _FAIL + "\n", _TRACING)
    assert out == "rc=1: " + _FAIL, out


def test_stdout_json_still_wins():
    out = L.peer_cause(1, '{"error":"from_stdout","ok":false}\n', _note('{"error":"from_note"}'))
    assert out == "rc=1: from_stdout", out


def test_panic_line_only_stderr():
    out = L.peer_cause(101, "", "thread 'main' panicked at src/x.rs:1:1\n" + "2026-12-08T15:29:23.1Z INFO a: b\n")
    assert out == "rc=101: thread 'main' panicked at src/x.rs:1:1", out


def test_secret_in_json_error_redacted():
    js = '{"error":"login failed for pw hunter2x and syt_abc123","ok":false}'
    out = L.peer_cause(1, _FAIL, _note(js), secrets=["hunter2x"])
    assert "hunter2x" not in out and "syt_abc123" not in out, out
    assert "<secret>" in out and "<T>" in out, out


def test_last_console_note_json_wins():
    out = L.peer_cause(1, _FAIL, _note('{"error":"first"}') + _note('{"error":"second"}'))
    assert out == "rc=1: second", out
