# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_NO_REGISTER
# purpose: The Android scenario never registers a stand account, under any env.
# input: none (stand_accounts.sh is stubbed; no device, no network).
# output: pytest result.
# sideEffects: writes a temporary credentials file.
# END_TEST_NO_REGISTER

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import scenario as scn  # noqa: E402
import scenario_lib as lib  # noqa: E402


def stub(monkeypatch, tmp_path):
    calls = []
    monkeypatch.setattr(lib, "stand", lambda args: calls.append(list(args)) or "")
    fake = tmp_path / "stand.sh"
    fake.write_text("echo run >> %s\n" % (tmp_path / "ran"))
    monkeypatch.setattr(lib, "STAND_SCRIPT", str(fake))
    return calls


def accounts(tmp_path, names):
    p = tmp_path / "a.env"
    p.write_text("".join("bc_and_%s=x\n" % n for n in names))
    return str(p)


ENVS = [
    {},
    {"SCENARIO_EXISTING_ACCOUNTS": "1"},
    {"SCENARIO_EXISTING_ACCOUNTS": "0", "SCENARIO_ACCOUNT_SUFFIX": "123456"},
    {"SCENARIO_PHONE": "fa", "SCENARIO_PEER": "fb", "SCENARIO_THIRD": "fc"},
]


def test_never_registers_under_any_env(monkeypatch, tmp_path):
    calls = stub(monkeypatch, tmp_path)
    for env in ENVS:
        e = dict(env, STAND_ACCOUNTS_FILE=accounts(tmp_path, ["fa", "fb", "fc"]))
        scn.prepare_accounts("123456", e)
        scn.prepare_accounts("", e)
    assert calls == []
    assert not (tmp_path / "ran").exists()


def test_fixed_pair_from_env_is_used(monkeypatch, tmp_path):
    calls = stub(monkeypatch, tmp_path)
    e = {"SCENARIO_PHONE": "fa", "SCENARIO_PEER": "fb", "SCENARIO_THIRD": "fc",
         "STAND_ACCOUNTS_FILE": accounts(tmp_path, ["fa", "fb", "fc"])}
    assert scn.prepare_accounts("", e) == (3, [])
    assert calls == []


def test_no_pair_fails_loudly_without_register(monkeypatch, tmp_path):
    calls = stub(monkeypatch, tmp_path)
    ok, failed = scn.prepare_accounts("", {"STAND_ACCOUNTS_FILE": accounts(tmp_path, [])})
    assert ok == 0 and failed and "never registers" in failed[0]
    assert calls == []
