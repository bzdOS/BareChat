# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_REP_MODULE
# MODULE: test_guest_rep.py
# purpose: The guest report writer `Rep` never drops a line silently (***REMOVED***):
#   one shared text in all three session-1 scripts, a REP-DROPPED marker after a
#   failed write, and a host verdict that fails on that marker.
# input: none (pytest)
# output: pass/fail
# sideEffects: runs local pwsh in a temp dir when pwsh exists; never a guest
# usedBy: [pytest]
# END_TEST_GUEST_REP_MODULE
import os
import shutil
import subprocess
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_input as I  # noqa: E402
import guest_launch as L  # noqa: E402
import guest_reset_app as R  # noqa: E402


def _launch_text():
    return L.LAUNCH.replace("@REP@", G.REP_PS)


def test_all_three_scripts_carry_the_one_shared_rep():
    scripts = [_launch_text(), I.build_script("click", x=1, y=2),
               R.build_script()]
    for s in scripts:
        assert s.count(G.REP_PS) == 1
        assert "@REP@" not in s
        assert s.count("function Rep(") == 1


def test_rep_marks_a_drop_instead_of_returning_silently():
    assert "REP-DROPPED" in G.REP_PS


def test_host_fails_on_the_marker():
    rep = "session=1\nREP-DROPPED n=2\nEND\n"
    assert G.report_drops(rep) == 2
    with pytest.raises(G.GuestError, match="REP-DROPPED"):
        G.check_no_drops(rep)
    G.check_no_drops("session=1\nEND\n")
    ok, text = I.judge("click", {"session": "1", "sent": "2", "expected": "2",
                                 "REP-DROPPED n": "1"}, 0)
    assert not ok and "REP-DROPPED" in text
    ok, text = R.judge("session=1\nREP-DROPPED n=1\nEND\n")
    assert not ok and "REP-DROPPED" in text
    assert R.judge("session=1\nEND\n")[0]


def test_launch_host_reader_calls_the_check():
    src = open(os.path.join(os.path.dirname(__file__), "guest_launch.py")).read()
    assert "G.check_no_drops(report)" in src


@pytest.mark.skipif(shutil.which("pwsh") is None, reason="no local pwsh")
def test_rep_in_real_powershell_writes_the_marker_after_a_locked_write(tmp_path):
    rf = tmp_path / "report.txt"
    script = (f"$rf = '{rf}'\n" + G.REP_PS + "\n"
              "$fs = [IO.File]::Open($rf, 'OpenOrCreate', 'ReadWrite', 'None')\n"
              "Rep 'lost'\n"
              "$fs.Close()\n"
              "Rep 'kept'\nRep 'END'\n")
    p = tmp_path / "t.ps1"
    p.write_text(script)
    subprocess.run(["pwsh", "-NoProfile", "-File", str(p)], check=True,
                   timeout=60)
    text = rf.read_text(encoding="utf-8-sig")
    assert "lost" not in text
    assert text.splitlines() == ["REP-DROPPED n=1", "kept", "END"]
    assert G.report_drops(text) == 1
