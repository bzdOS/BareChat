# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_CAPTURE_BOUNDED_MODULE
# MODULE: test_guest_capture_bounded.py
# purpose: the guest screen capture is bounded and a capture timeout is an
#   environment failure on the host, not an app (login) failure.
# intent: stub of the guest layer; the generated session-1 script is captured
#   and inspected, and a report with frame_error but no frame_* is fed to main().
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_CAPTURE_BOUNDED_MODULE
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_launch as L  # noqa: E402

REPORT_TIMEOUT = ("pid=4242\nalive=1\nsession=1\nresponding=True\nhwnd=66000\n"
                  "rect=0,0,800,600 visible=True\nframe_error=timeout\n"
                  "evidence: scrubbed_lines=0\nEND\n")


def _run(monkeypatch, capsys, report):
    written = {}
    monkeypatch.setattr(L.time, "sleep", lambda s: None)

    def guest_ps(script, timeout=1800):
        return 0, "SUCCESS\n"

    def guest_read(path):
        if path.endswith("report.txt"):
            return report.encode()
        raise G.GuestError("no such file")

    def guest_write(path, data):
        written[path] = data

    monkeypatch.setattr(G, "guest_ps", guest_ps)
    monkeypatch.setattr(G, "guest_read", guest_read)
    monkeypatch.setattr(G, "guest_write", guest_write)
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe",
                        "C:\\a\\x.exe", "--frame", "/dev/null",
                        "--run-as", "D\\u"])
    with pytest.raises(SystemExit) as e:
        L.main()
    return e.value.code, capsys.readouterr().out, written


def _script(written):
    texts = [d.decode("utf-8", "replace") if isinstance(d, bytes) else d
             for d in written.values()]
    return [t for t in texts if "CopyFromScreen" in t][0]


def test_generated_script_bounds_the_capture(monkeypatch, capsys):
    _, _, written = _run(monkeypatch, capsys, REPORT_TIMEOUT)
    script = _script(written)
    i = script.index("$g.CopyFromScreen")
    head = script[:i]
    # the capture sits inside an Invoke-Bounded job with the configured bound,
    # and a timeout is reported as frame_error=timeout before END
    assert head.rindex("Invoke-Bounded {") > head.rindex('Rep ("rect=')
    assert f"}} {L.CAPTURE_TIMEOUT} @(" in script
    assert "Rep 'frame_error=timeout'" in script
    assert script.index("frame_error=timeout") < script.rindex("Rep 'END'")
    assert "@CAPTURE_SEC@" not in script


def test_capture_timeout_is_environment_not_app(monkeypatch, capsys):
    code, out, _ = _run(monkeypatch, capsys, REPORT_TIMEOUT)
    assert code == 1
    assert "ENVIRONMENT" in out and "frame_error=timeout" in out
    assert "no frame was captured" not in out
    assert "did not finish" not in out


def test_missing_frame_without_error_stays_an_app_failure(monkeypatch, capsys):
    rep = REPORT_TIMEOUT.replace("frame_error=timeout\n", "")
    code, out, _ = _run(monkeypatch, capsys, rep)
    assert code == 1
    assert "no frame was captured" in out and "ENVIRONMENT" not in out
