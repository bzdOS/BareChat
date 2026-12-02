# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_EXISTING_ACCOUNTS
# purpose: Offline tests of the existing-accounts mode and the optional chat-list frames.
# input: none (stubs only; no device, no network).
# output: pytest result.
# sideEffects: writes a temporary credentials file.
# END_TEST_EXISTING_ACCOUNTS

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import scenario as scn  # noqa: E402
import scenario_lib as lib  # noqa: E402

SECRET = "s3cretPassw0rdXYZ"


def accounts_file(tmp_path, rid="123456", names=("phone", "peer", "third")):
    p = tmp_path / "a.env"
    p.write_text("".join("bc_and_%s%s=%s\n" % (n, rid, SECRET) for n in names))
    return str(p)


def env_for(path, **kw):
    e = {"STAND_ACCOUNTS_FILE": path, "SCENARIO_EXISTING_ACCOUNTS": "1", "SCENARIO_ACCOUNT_SUFFIX": "123456"}
    e.update(kw)
    return e


def count_register(monkeypatch):
    calls = []
    monkeypatch.setattr(lib, "stand", lambda args: calls.append(list(args)) or "")
    return calls


def test_existing_mode_never_registers(monkeypatch, tmp_path):
    calls = count_register(monkeypatch)
    ok, failed = scn.prepare_accounts("123456", env_for(accounts_file(tmp_path)))
    assert (ok, failed) == (3, [])
    assert calls == []


def test_missing_account_refused(monkeypatch, tmp_path):
    calls = count_register(monkeypatch)
    ok, failed = scn.prepare_accounts("123456", env_for(accounts_file(tmp_path, names=("phone", "peer"))))
    assert ok == 2 and len(failed) == 1 and "third123456" in failed[0]
    assert calls == []


def test_missing_suffix_refused(monkeypatch, tmp_path):
    calls = count_register(monkeypatch)
    ok, failed = scn.prepare_accounts("", env_for(accounts_file(tmp_path)))
    assert ok == 0 and failed and calls == []


def test_passwords_not_in_output(monkeypatch, tmp_path, capsys):
    count_register(monkeypatch)
    ok, failed = scn.prepare_accounts("123456", env_for(accounts_file(tmp_path, names=("phone",))))
    rows = [("register_accounts", True, [], lib.SKIP_MARK + "existing accounts")]
    out = capsys.readouterr().out + " ".join(failed) + lib.steps_table(rows, "release", "x") + \
        lib.final_line(rows + [("a", True, [], "")], "release", "x")
    assert SECRET not in out


def test_default_refuses_and_never_registers(monkeypatch, tmp_path):
    calls = count_register(monkeypatch)
    ok, failed = scn.prepare_accounts("123456", {"STAND_ACCOUNTS_FILE": accounts_file(tmp_path)})
    assert (ok, failed) == (0, ["SCENARIO_PHONE/SCENARIO_PEER/SCENARIO_THIRD(not set; this scenario never registers accounts)"])
    assert calls == []


def test_skip_row_in_table_and_final_line():
    rows = [("register_accounts", True, [], lib.SKIP_MARK + "why"), ("login", True, [], "")]
    t = lib.steps_table(rows, "release", "x").splitlines()
    assert t[2].split("\t")[1] == "SKIP" and t[3].split("\t")[1] == "OK"
    assert lib.final_line(rows, "release", "x") == "SCENARIO: OK steps=1/1 mode=release apk=x skipped=1"
    assert "skipped" not in lib.final_line([("login", True, [], "")], "release", "x")


class StubDev:
    def __init__(self, nodes_list):
        self.nodes_list, self.frames, self.taps, self.made, self.flat = nodes_list, [], [], [], []

    def nodes(self):
        return self.nodes_list

    def evidence(self, label):
        self.frames.append(label)
        self.made.append(label + ".xml")
        return label + ".xml", self.nodes_list

    def tap_node(self, node):
        self.taps.append(node["desc"])

    def adb(self, *a, **k):
        return ""


def node(desc):
    return {"cls": "Button", "text": "", "desc": desc, "rid": "", "pkg": "", "bounds": (0, 0, 10, 10),
            "focused": False, "checked": False}


def runner(dev, env):
    r = scn.Runner(dev, env)
    r.peer = lambda *a: (True, "")
    return r


def test_optional_frames_off_by_default():
    assert not lib.optional_on({}, "SCENARIO_FRAME_LIST_MENU")
    assert not lib.optional_on({}, "SCENARIO_FRAME_LIST_SEARCH")


def test_frames_taken_when_found(monkeypatch):
    monkeypatch.setattr(scn.time, "sleep", lambda s: None)
    dev = StubDev([node("Filters"), node("Search")])
    r = runner(dev, {})
    assert r.step("frame_list_menu", r.s_frame_list_menu)
    assert r.step("frame_list_search", r.s_frame_list_search)
    assert dev.frames == ["list-menu-open", "list-search-open"]
    assert [row[0] for row in r.rows] == ["frame_list_menu", "frame_list_search"]


def test_frame_missing_control_fails_without_crash(monkeypatch):
    monkeypatch.setattr(scn.time, "sleep", lambda s: None)
    r = runner(StubDev([node("nothing")]), {})
    assert not r.step("frame_list_menu", r.s_frame_list_menu)
    assert not r.rows[0][1] and "no filter" in r.rows[0][3]


def test_register_failure_carries_cause_not_login(monkeypatch, tmp_path):
    fake = tmp_path / "fake.sh"
    fake.write_text("echo 'stand_accounts: register bc_x_y123: HTTP 429 M_LIMIT_EXCEEDED' >&2\nexit 1\n")
    monkeypatch.setattr(lib, "STAND_SCRIPT", str(fake))
    ok, failed = lib.ensure(["y123"])
    assert ok == 0 and len(failed) == 1
    assert "429" in failed[0] and "M_LIMIT_EXCEEDED" in failed[0]
    assert "bc_x_y123" not in failed[0]
