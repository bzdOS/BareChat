# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_UIA_READER_MODULE
# MODULE: test_uia_reader.py
# purpose: Test uia_reader.py and the UIA-first lookup of Scenario.fields_a
#   against UIA tree fixtures in testdata/ (the line format of
#   uia_reader.UIA_SCRIPT; synthetic, not yet recorded from a real guest).
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_UIA_READER_MODULE
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import uia_reader as U  # noqa: E402
import stand_scenario as S  # noqa: E402

sys.path.insert(0, os.path.join(HERE, "..", "scenario", "generated"))
from ids_g import SEMANTICS_IDS  # noqa: E402


def fixture(name):
    with open(os.path.join(HERE, "testdata", name), encoding="utf-8") as fh:
        return fh.read()


def test_ids_come_from_generated_file():
    login = SEMANTICS_IDS["login"]
    assert U.login_ids() == {"server": login["homeserver"],
                             "user": login["username"],
                             "password": login["password"]}


def test_boxes_by_id():
    found, missing = U.login_boxes(U.parse_tree(fixture("uia_login_tree.tsv")))
    assert missing == []
    assert found == {"server": (701, 187, 1090, 235),
                     "user": (701, 300, 1090, 346),
                     "password": (701, 360, 1090, 413)}


def test_missing_id_reported_not_guessed():
    found, missing = U.login_boxes(
        U.parse_tree(fixture("uia_login_tree_no_password_id.tsv")))
    assert "password" not in found and len(missing) == 1
    assert missing[0].startswith("password(login.password:0")


def test_duplicate_and_offscreen_not_accepted():
    text = fixture("uia_login_tree.tsv")
    dup = text + "UIA1\tlogin.username\tControlType.Edit\t1\t1\t5\t5\t0\tx\n"
    assert U.login_boxes(U.parse_tree(dup))[1][0].startswith("user(")
    off = text.replace("login.password\tControlType.Edit\t701\t360\t389\t53\t0",
                       "login.password\tControlType.Edit\t701\t360\t389\t53\t1")
    assert U.login_boxes(U.parse_tree(off))[1][0].startswith("password(")


def test_noise_lines_ignored():
    nodes = U.parse_tree("banner\nUIA1\tbad\n"
                         + fixture("uia_login_tree.tsv"))
    assert len(nodes) == 6


class Fake:
    """Just the parts of Scenario that fields_a touches."""
    fields_a = S.Scenario.fields_a

    def __init__(self, rc, text):
        self.rc, self.text, self.logged = rc, text, []

    def ps(self, script):
        return self.rc, self.text

    def say(self, t):
        self.logged.append(t)


def test_fields_a_uses_uia_and_never_ocr(monkeypatch):
    def boom(*a):
        raise AssertionError("OCR used")
    monkeypatch.setattr(S, "find_login_fields", boom)
    f = Fake(0, fixture("uia_login_tree.tsv"))
    got = f.fields_a("frame.png", ("server", "user"))
    assert got == {"server": (701, 187, 1090, 235),
                   "user": (701, 300, 1090, 346)}
    assert not any("falling back" in t for t in f.logged)


@pytest.mark.parametrize("rc,name", [(0, "uia_login_tree_no_password_id.tsv"),
                                     (1, "uia_login_tree.tsv")])
def test_fields_a_falls_back_to_ocr_and_logs(monkeypatch, rc, name):
    monkeypatch.setattr(S, "find_login_fields",
                        lambda p, n: {"ocr": p})
    f = Fake(rc, fixture(name))
    assert f.fields_a("frame.png") == {"ocr": "frame.png"}
    assert any("falling back to OCR" in t for t in f.logged)


def test_script_targets_process_and_prints_mark():
    s = U.script()
    assert "'barechat'" in s and "UIA1`t" in s and "@NAME@" not in s
