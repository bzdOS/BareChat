# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_UIA_READER_MSAA_WALK_MODULE
# MODULE: test_uia_reader_msaa_walk.py
# purpose: The guest script has an MSAA walk (BcMsaa, oleacc) for the Flutter
#   subtree, because the managed UIA client saw only the FLUTTERVIEW Pane.
#   Its output (UIAM header plus UIA1 lines, ids empty) must parse into nodes,
#   the login form must be found by name from those lines alone, a password
#   value must never reach the parsed nodes or the logs, and the counts line
#   must carry msaa=<n>.
# input: none (pytest)
# output: pass/fail
# END_TEST_UIA_READER_MSAA_WALK_MODULE
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import uia_reader as U  # noqa: E402
from uia_fake import FakeUia  # noqa: E402

EDIT = "ControlType.Edit"
SECRET = "hunter2-very-secret"


def login_fake(msaa=True):
    fu = FakeUia()
    fu.add("", "BareChat", (0, 0, 900, 700), type="ControlType.Pane", msaa=False)
    hs, us, pw = (U.arb_names(k)[0] for k in (
        "loginHomeserverFieldLabel", "loginUsernameFieldLabel", "password"))
    fu.edit("", hs, (10, 10, 100, 40), value="https://hs.example", msaa=msaa)
    fu.edit("", us, (10, 50, 100, 80), value="alice", msaa=msaa)
    fu.add("", pw, (10, 90, 100, 120), type=EDIT, secret=len(SECRET), msaa=msaa)
    return fu


def test_msaa_lines_parse_into_nodes_and_login_found_by_name():
    fu = login_fake()
    text = fu.render()
    assert "UIAM\tviews=1 nodes=3\n" in text
    nodes = U.parse_tree(text)
    assert len(nodes) == 4 and all(n["id"] == "" for n in nodes)
    found, missing = U.login_boxes(nodes)
    assert missing == [] and U.login_form_open(nodes)
    assert U.msaa_count(text) == 3
    assert U.msaa_count("UIAW\t1\n") is None
    assert U.msaa_count("UIAM\tviews=0 nodes=0 error=X\n") == 0


def test_password_value_never_in_nodes_or_logs():
    fu = login_fake()
    logs = []
    nodes = U.read_tree(fu.ps1, logs.append)
    blob = repr(nodes) + "\n".join(logs) + fu.render()
    assert SECRET not in blob
    pw = [n for n in nodes if n["secret_len"] is not None]
    assert len(pw) == 1 and pw[0]["value"] is None
    assert pw[0]["secret_len"] == len(SECRET)


def test_stats_line_carries_msaa_count():
    fu = login_fake()
    logs = []
    U.read_tree(fu.ps1, logs.append)
    reads = [m for m in logs if m.startswith("UIA read:")]
    assert reads and reads[0].endswith(" msaa=3 rc=0"), reads
    fu = FakeUia()
    fu.add("", "BareChat", (0, 0, 9, 9), type="ControlType.Pane")
    nodes = U.parse_tree(fu.render())
    assert "msaa=" not in U.read_stats(nodes, 1, U.msaa_count(fu.render()))


def test_root_pane_seen_by_both_walks_is_one_node():
    text = ("UIAW\t1\nUIA1\t\tControlType.Pane\t0\t0\t900\t700\t0\tBareChat\t0\t\n"
            "UIAM\tviews=1 nodes=1\n"
            "UIA1\t\tControlType.Pane\t0\t0\t900\t700\t0\tBareChat\t0\t\n")
    assert len(U.parse_tree(text)) == 1
    assert U.stray_lines(text) == ""


def test_script_ships_the_msaa_walk_with_filled_placeholders():
    s = U.script()
    assert "BcMsaa" in s and "AccessibleObjectFromWindow" in s
    assert "@NAME@" not in s and "@PWNAME@" not in s and "@PWID@" not in s
    assert len(s) < 20000          # -EncodedCommand: UTF-16 base64 <= 32 KB


def test_without_msaa_lines_the_login_form_is_not_found():
    # the real guest's defect: the managed walk sees the Pane alone
    fu = login_fake(msaa=False)
    fu.nodes[:] = [n for n in fu.nodes if not n["name"] or n["name"] == "BareChat"]
    nodes = U.parse_tree(fu.render())
    assert not U.login_form_open(nodes)


DIAG = ("MSAADIAG depth=-1 role=0 childCount=3 got=0 vt=- hr=0 waited=500\n"
        "MSAADIAG depth=0 role=A childCount=3 got=3 vt=DISP,I4 hr=0\n")


def test_diag_lines_are_logged_not_stray_and_not_nodes(monkeypatch):
    fu = login_fake()
    base = fu.render()
    text = base.replace("UIAM\tviews=1 nodes=3\n", "UIAM\tviews=1 nodes=3\n" + DIAG)
    assert U.stray_lines(text) == ""
    assert len(U.parse_tree(text)) == 4
    logs = []
    monkeypatch.setattr(fu, "render", lambda: text)
    U.read_tree(fu.ps1, logs.append)
    diag = [m for m in logs if m.startswith("MSAADIAG ")]
    assert diag[:2] == DIAG.splitlines()
    assert SECRET not in "\n".join(logs)


def test_root_whose_tree_grows_after_the_wake_is_reread(monkeypatch):
    # first reads: the skeleton (root Pane, no content); then the full tree
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    fu = login_fake()
    full = fu.render()
    skeleton = ("UIAW\t1\nUIA1\t\tControlType.Pane\t0\t0\t9\t9\t0\tBareChat\t0\t\n"
                "UIAM\tviews=1 nodes=1\nMSAADIAG depth=0 role=10 childCount=0 got=0 vt=- hr=0\n"
                "UIA1\t\tControlType.Group\t0\t0\t9\t9\t0\t\t0\t\n")
    reads = []

    def render():
        reads.append(1)
        return skeleton if len(reads) < 3 else full
    monkeypatch.setattr(fu, "render", render)
    logs = []
    nodes = U.read_tree(fu.ps1, logs.append)
    assert len(reads) == 3 and U.login_form_open(nodes)
    assert any("msaa=1 " in m for m in logs) and any("msaa=3 " in m for m in logs)


def test_walk_that_stays_a_skeleton_reports_where_it_stopped(monkeypatch):
    monkeypatch.setattr(U.time, "sleep", lambda s: None)
    fu = login_fake()
    skeleton = ("UIAW\t1\nUIAM\tviews=1 nodes=0\n"
                "MSAADIAG depth=-1 role=0 childCount=0 got=0 vt=- hr=0 waited=3000\n")
    monkeypatch.setattr(fu, "render", lambda: skeleton)
    logs = []
    nodes = U.read_tree(fu.ps1, logs.append)
    assert not U.login_form_open(nodes)
    assert any("waited=3000" in m for m in logs)
    assert any("msaa=0" in m for m in logs)
