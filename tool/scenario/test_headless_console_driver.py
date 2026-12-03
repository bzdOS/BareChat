# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""ConsoleDriver against a fake bc_console (offline, no stand, no real secret).

The fake logs argv and stdin of every call; the tests check where the password
goes, which verb each step runs, and how failures surface as step FAIL.
"""
import json
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import headless_runner as hr  # noqa: E402

PW = "pw-SENTINEL-4711"

FAKE_CONSOLE = '''#!%(py)s
import json, os, sys
log = os.environ["FAKE_LOG"]
mode = os.environ.get("FAKE_MODE", "")
stdin = sys.stdin.read()
with open(log, "a") as f:
    f.write(json.dumps({"argv": sys.argv[1:], "stdin": stdin}) + "\\n")
verb = sys.argv[1]
if mode == "exit1":
    print(json.dumps({"ok": False, "error": "boom " + stdin.strip()}))
    sys.exit(1)
if mode == "badjson":
    print("not json at all")
    sys.exit(0)
if verb == "rooms":
    out = {"ok": True, "op": "rooms", "rooms": [{"room_id": "!r1:x"}]}
elif verb == "timeline":
    bodies = [json.loads(l)["argv"][4] for l in open(log) if json.loads(l)["argv"][0] == "send"]
    out = {"ok": True, "op": "timeline", "events": [{"body": b, "redacted": False} for b in bodies]}
else:
    out = {"ok": True, "op": verb}
print("log noise")
print(json.dumps(out))
'''

FAKE_ACCOUNTS = '''#!%(py)s
import os, sys
with open(os.environ["FAKE_ACC_LOG"], "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\\n")
print("%(pw)s" if "--password" in sys.argv else "bc_lin_" + sys.argv[2])
'''


@pytest.fixture
def stand(tmp_path):
    for name, body in (("bc_console", FAKE_CONSOLE), ("accounts", FAKE_ACCOUNTS)):
        p = tmp_path / name
        p.write_text(body % {"py": sys.executable, "pw": PW})
        p.chmod(0o755)
    env = {"PATH": os.environ.get("PATH", ""), "BARECHAT_HS": "http://stand.invalid",
           "WL_USER_A": "fixa", "WL_USER_B": "fixb", "BC_CONSOLE_BIN": str(tmp_path / "bc_console"),
           "WL_ACCOUNTS_CMD": str(tmp_path / "accounts"), "WL_ACCOUNTS": str(tmp_path / "acc-file"),
           "FAKE_LOG": str(tmp_path / "calls.jsonl"), "FAKE_ACC_LOG": str(tmp_path / "acc.log")}
    return env, tmp_path


def calls(tmp):
    p = tmp / "calls.jsonl"
    return [json.loads(l) for l in p.read_text().splitlines()] if p.exists() else []


def run(env, name):
    rows = hr.load(os.path.join(os.path.dirname(os.path.abspath(__file__)), "generated", name))
    return hr.run_scenario(hr.ConsoleDriver(env=env), rows)


def test_send_message_maps_verbs_and_passes(stand):
    env, tmp = stand
    res = run(env, "send-message.headless.g.tsv")
    assert [r[1] for r in res] == [hr.PASS] * 4, res
    verbs = [c["argv"][0] for c in calls(tmp)]
    assert verbs == ["rooms", "open-room", "send", "timeline"]
    send = next(c for c in calls(tmp) if c["argv"][0] == "send")
    assert send["argv"][1:] == ["bc_lin_fixa", "-", "!r1:x", "hello headless"]


def test_password_on_stdin_never_argv(stand):
    env, tmp = stand
    run(env, "send-message.headless.g.tsv")
    cs = calls(tmp)
    assert cs
    for c in cs:
        assert PW not in " ".join(c["argv"]), c["argv"]
        assert c["argv"][2] == "-"
        assert c["stdin"] == PW + "\n"


def test_login_step_runs_login_verb(stand):
    env, tmp = stand
    drv = hr.ConsoleDriver(env=env)
    assert drv.do("tap", hr._IDS["login"]["sign-in"]) is True
    assert [c["argv"][0] for c in calls(tmp)] == ["login"]


def test_nonzero_exit_is_step_fail_with_reason_and_no_secret(stand):
    env, tmp = stand
    env["FAKE_MODE"] = "exit1"
    res = run(env, "send-message.headless.g.tsv")
    assert res[0][1] == hr.FAIL
    assert "rooms exit 1" in res[0][2] and "boom" in res[0][2]
    assert PW not in " ".join(str(x) for r in res for x in r)  # echoed secret is scrubbed


def test_bad_json_is_step_fail(stand):
    env, _ = stand
    env["FAKE_MODE"] = "badjson"
    res = run(env, "send-message.headless.g.tsv")
    assert res[0][1] == hr.FAIL and "no JSON" in res[0][2]


def test_unmapped_action_fails_with_reason(stand):
    env, _ = stand
    res = run(env, "logout.headless.g.tsv")
    assert res[0][1] == hr.FAIL and "no verb" in res[0][2]


def test_no_register(stand):
    env, tmp = stand
    run(env, "send-message.headless.g.tsv")
    run(env, "login.headless.g.tsv")
    assert all(c["argv"][0] != "register" for c in calls(tmp))
    assert "register" not in (tmp / "acc.log").read_text()
    drv = hr.ConsoleDriver(env=env)
    with pytest.raises(RuntimeError):
        drv._call("register")
    src = open(hr.__file__, encoding="utf-8").read()
    assert 'CONSOLE_VERBS = frozenset(("login", "rooms", "open-room", "send", "timeline"))' in src
    assert '"register"' not in src.replace('is deliberately absent', '').split("class ConsoleDriver")[1].replace(
        '"verb %r is not allowed (no register, no unmapped verb)"', "")


def test_missing_env_exits_without_secret(monkeypatch):
    for v in ("BARECHAT_HS", "WL_USER_A", "WL_USER_B", "BC_CONSOLE_BIN"):
        monkeypatch.delenv(v, raising=False)
    with pytest.raises(SystemExit) as ei:
        hr.make_driver("console")
    assert "BARECHAT_HS" in str(ei.value)
