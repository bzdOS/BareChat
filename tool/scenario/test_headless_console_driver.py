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


@pytest.fixture(autouse=True)
def _one_feed_read(monkeypatch):
    # the fake answers the same page every time: a miss needs no waiting
    monkeypatch.setattr(hr, "FEED_BUDGET", 0)
    monkeypatch.setattr(hr, "OFFLINE_FEED_BUDGET", 0)
    monkeypatch.setattr(hr, "FEED_POLL", 0)

FAKE_CONSOLE = '''#!%(py)s
import json, os, sys
log = os.environ["FAKE_LOG"]
mode = os.environ.get("FAKE_MODE", "")
stdin = sys.stdin.read()
with open(log, "a") as f:
    f.write(json.dumps({"argv": sys.argv[1:], "stdin": stdin}) + "\\n")
verb = sys.argv[1]
if os.environ.get("BARECHAT_HS", "").startswith("http://127.0.0.1:"):
    # net-cut: A's calls point at a dead loopback port; nothing answers there
    print(json.dumps({"ok": False, "error": "Connection refused"}))
    sys.exit(1)
if mode == "exit1":
    print(json.dumps({"ok": False, "error": "boom " + stdin.strip()}))
    sys.exit(1)
if mode == "badjson":
    print("not json at all")
    sys.exit(0)
state_path = log + ".state"
state = json.load(open(state_path)) if os.path.exists(state_path) else {"events": [], "ignored": []}
evs = state["events"]
def add(ev):
    ev["event_id"] = "$ev" + str(len(evs) + 1)
    ev["origin_server_ts"] = 1000 + len(evs)
    evs.append(ev)
    return ev["event_id"]
if verb == "login":
    out = {"ok": True, "op": "login", "session": {"user_id": "@" + sys.argv[2] + ":x"}}
elif verb == "create-room":
    out = {"ok": True, "op": verb, "room_id": "!r1:x"}
elif verb == "rooms":
    shown = [e for e in reversed(evs) if e["type"] == "m.room.message" and not e["redacted"]
             and e["sender"] not in state.get("ignored", [])]
    preview = {"body": shown[0]["body"]} if shown else None
    unread = 0 if mode == "nounread" else len(shown)
    out = {"ok": True, "op": "rooms", "rooms": [{"room_id": "!r1:x", "preview": preview, "unread": unread}]}
elif verb in ("ignore", "unignore"):
    target, ignored = sys.argv[4], state.setdefault("ignored", [])
    if verb == "ignore" and target not in ignored:
        ignored.append(target)
    if verb == "unignore" and target in ignored:
        ignored.remove(target)
    out = {"ok": True, "op": verb, "user_id": target, "ignored": ignored}
elif verb == "send":
    out = {"ok": True, "op": "send", "event_id": add({"type": "m.room.message", "body": sys.argv[5], "redacted": False,
                                                      "sender": "@" + sys.argv[2] + ":x"})}
elif verb == "react":
    target, key = sys.argv[5], sys.argv[6]
    out = {"ok": True, "op": "react", "event_id": add({"type": "m.reaction", "body": "", "redacted": False,
                                                       "sender": "@" + (os.environ.get("FAKE_REACT_SENDER") or sys.argv[2]) + ":x",
                                                       "relates_to": {"event_id": target, "key": key}})}
elif verb == "redact":
    if mode != "noredact":
        for e in evs:
            if e["event_id"] == sys.argv[5]:
                e["redacted"] = True
    out = {"ok": True, "op": "redact", "event_id": "$rd"}
elif verb == "hub-view":
    # the catalog the client sees; FAKE_HUB_ROWS lets a test differ from the store
    out = {"ok": True, "op": "hub-view", "space": "Флот",
           "rows": json.loads(os.environ.get("FAKE_HUB_ROWS") or '[["fleet-hub.space", "Флот"]]')}
elif verb == "timeline":
    shown = []
    for e in reversed(evs):  # newest first, like the core
        if e.get("sender") in state.get("ignored", []):
            continue
        e = dict(e)
        e["reactions"] = [] if mode == "noreact" else [
            {"key": r["relates_to"]["key"], "count": 1} for r in evs
            if r["type"] == "m.reaction" and not r["redacted"] and r["relates_to"]["event_id"] == e["event_id"]]
        shown.append(e)
    out = {"ok": True, "op": "timeline", "events": shown}
else:
    out = {"ok": True, "op": verb}
json.dump(state, open(state_path, "w"))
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
    assert [r[1] for r in res] == [hr.PASS] * 7 + [hr.SKIP], res
    verbs = [c["argv"][0] for c in calls(tmp)]
    # expect-text, expect-backend-call send:, (wait-sync), expect-text again
    assert verbs == ["rooms", "open-room", "send", "timeline", "timeline", "sync", "timeline"]
    assert "driver-only, skipped for console" in res[-1][2]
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
    assert hr.CONSOLE_VERBS == frozenset(("login", "rooms", "open-room", "send", "send-as-b", "timeline",
                                              "sync", "react", "redact", "create-room", "invite", "join",
                                              "send-file", "fetch-media", "ignore", "unignore", "leave",
                                              "forget", "room-info", "edit", "thread", "hub-view", "hub-local",
                                              "offline-send", "saved-file-sha", "burst", "chat-list"))
    for verb in ("register", "logout", "anything-else"):
        with pytest.raises(RuntimeError, match="not allowed"):
            drv._call(verb)
    assert all(c["argv"][0] != "register" for c in calls(tmp))


def test_missing_env_exits_without_secret(monkeypatch):
    for v in ("BARECHAT_HS", "WL_USER_A", "WL_USER_B", "BC_CONSOLE_BIN"):
        monkeypatch.delenv(v, raising=False)
    with pytest.raises(SystemExit) as ei:
        hr.make_driver("console")
    assert "BARECHAT_HS" in str(ei.value)


def opened(env):
    drv = hr.ConsoleDriver(env=env)
    assert drv.do("tap", hr._IDS["chatlist"]["room-row"]) is True
    return drv


def test_wait_sync_runs_sync_verb(stand):
    env, tmp = stand
    drv = hr.ConsoleDriver(env=env)
    assert drv.do("wait-sync", None, {}) is True and drv.skip == ""
    assert [c["argv"][0] for c in calls(tmp)] == ["sync"]


def test_expect_backend_send_checks_room_timeline(stand):
    env, tmp = stand
    drv = opened(env)
    assert drv.do("expect-backend-call", None, {"value": "send:hi"}) is False
    assert "not in the room" in drv.why
    drv.composer = "hi"
    drv.do("tap", hr.SEND_BUTTON)
    assert drv.do("expect-backend-call", None, {"value": "send:hi"}) is True and drv.skip == ""
    assert calls(tmp)[-1]["argv"][0] == "timeline"


def test_expect_backend_send_without_room_fails(stand):
    env, _ = stand
    drv = hr.ConsoleDriver(env=env)
    assert drv.do("expect-backend-call", None, {"value": "send:hi"}) is False
    assert "no room is open" in drv.why


@pytest.mark.parametrize("name,sid,value", [
    ("expect-backend-call", None, "somethingelse:$x"),
    ("expect-count", "chat.message-bubble", "4"),
])
def test_unobservable_expectations_are_explicit_skip(stand, name, sid, value):
    env, tmp = stand
    drv = hr.ConsoleDriver(env=env)
    row = {"step": "s9", "action": name, "semantics-id": sid, "value": value, "wired": "yes"}
    res, why = hr.run_step(drv, row)
    assert res == hr.SKIP and "driver-only, skipped for console" in why
    assert calls(tmp) == []  # no verb ran, nothing was faked


def test_unknown_action_fails_with_step_id(stand):
    env, _ = stand
    rows = [{"step": "step-xyz", "action": "frobnicate", "semantics-id": "chat.x", "wired": "yes"}]
    res = hr.run_scenario(hr.ConsoleDriver(env=env), rows)
    assert res[0][0] == "step-xyz" and res[0][1] == hr.FAIL and "no verb for frobnicate" in res[0][2]


def test_ignore_unignore_change_feed_and_preview_for_real(stand):
    env, tmp = stand
    drv = hr.ConsoleDriver(env=env)
    assert drv.do("tap", hr._IDS["chatlist"]["room-row"]) is True
    assert drv.do("send-as-b", None, {"value": "marker from ignored sender"}) is True
    sent = [c for c in calls(tmp) if c["argv"][0] == "send"][-1]
    assert sent["argv"][1] == "bc_lin_fixb" and sent["argv"][4] == "marker from ignored sender"
    mark = {"value": "marker from ignored sender"}
    assert drv.do("expect-text", hr.MESSAGE_BUBBLE, mark) is True
    assert drv.do("expect-text", hr.ROOM_PREVIEW, mark) is True
    assert drv.do("tap", hr.IGNORE_USER) is True
    ig = [c for c in calls(tmp) if c["argv"][0] == "ignore"][-1]
    assert ig["argv"][1] == "bc_lin_fixa" and ig["argv"][3] == "@bc_lin_fixb:x"
    assert drv.do("expect-absent", hr.MESSAGE_BUBBLE, mark) is True
    assert drv.do("expect-absent", hr.ROOM_PREVIEW, mark) is True
    assert drv.do("tap", hr.UNIGNORE_USER) is True
    assert [c["argv"][0] for c in calls(tmp) if c["argv"][0] == "unignore"] == ["unignore"]
    assert drv.do("expect-text", hr.MESSAGE_BUBBLE, mark) is True
    assert drv.do("expect-text", hr.ROOM_PREVIEW, mark) is True


def test_send_as_b_without_room_fails_without_a_fake_call(stand):
    env, tmp = stand
    drv = hr.ConsoleDriver(env=env)
    assert drv.do("send-as-b", None, {"value": "x"}) is False
    assert "no room is open" in drv.why
    assert calls(tmp) == []  # no send, no pass


def sent_then(env, body="delete me"):
    drv = opened(env)
    drv.composer = body
    assert drv.do("tap", hr.SEND_BUTTON) is True
    return drv


def backend(drv, value):
    return drv.do("expect-backend-call", None, {"value": value})


def test_send_remembers_event_id_under_the_scenario_ref(stand):
    env, _ = stand
    drv = sent_then(env)
    assert drv.refs == {"$sent1": "$ev1"}
    drv.composer = "second"
    drv.do("tap", hr.SEND_BUTTON)
    assert drv.refs["$sent2"] == "$ev2"


def test_redact_check_passes_after_a_delete_and_fails_without_one(stand):
    env, tmp = stand
    drv = sent_then(env)
    assert backend(drv, "redact:$sent1") is False and "not redacted" in drv.why
    assert drv.do("long-press", hr.MESSAGE_BUBBLE, {"value": "delete me"}) is True
    assert drv.do("tap", hr.MENU_DELETE) is True
    assert drv.do("tap", hr.DELETE_CONFIRM) is True
    redact = next(c for c in calls(tmp) if c["argv"][0] == "redact")
    assert redact["argv"][1:] == ["bc_lin_fixa", "-", "!r1:x", "$ev1"]
    assert backend(drv, "redact:$sent1") is True and drv.skip == ""


def test_redact_check_fails_when_the_core_did_not_redact(stand):
    env, _ = stand
    env["FAKE_MODE"] = "noredact"
    drv = sent_then(env)
    drv.do("long-press", hr.MESSAGE_BUBBLE, {"value": "delete me"})
    drv.do("tap", hr.DELETE_CONFIRM)
    assert backend(drv, "redact:$sent1") is False and "not redacted" in drv.why


def test_react_check_on_e0_is_the_newest_message_and_passes_after_a_reaction(stand):
    env, tmp = stand
    drv = sent_then(env, "older")
    drv.composer = "newest"
    drv.do("tap", hr.SEND_BUTTON)
    assert backend(drv, "react:$e0 \U0001F44D") is False and "no reaction" in drv.why
    assert drv.do("long-press", hr.MESSAGE_BUBBLE, {"value": "body number 0"}) is True
    assert drv.target == "$ev2"  # stub text absent: the newest message
    assert drv.do("tap", hr.QUICK_REACTION, {"value": "\U0001F44D"}) is True
    react = next(c for c in calls(tmp) if c["argv"][0] == "react")
    assert react["argv"][1:] == ["bc_lin_fixa", "-", "!r1:x", "$ev2", "\U0001F44D"]
    assert drv.refs["$react1"] == "$ev3"
    assert backend(drv, "react:$e0 \U0001F44D") is True and drv.skip == ""
    assert backend(drv, "react:$e0 other") is False


def test_react_check_without_selection_uses_newest_message(stand):
    env, _ = stand
    drv = sent_then(env, "only")
    drv.target = None
    assert drv.do("tap", hr.QUICK_REACTION, {"value": "x"}) is False
    assert backend(drv, "react:$e0 x") is False


def test_react_check_fails_when_timeline_lacks_reactions(stand):
    env, _ = stand
    env["FAKE_MODE"] = "noreact"
    drv = sent_then(env)
    drv.do("long-press", hr.MESSAGE_BUBBLE, {"value": "delete me"})
    drv.do("tap", hr.QUICK_REACTION, {"value": "x"})
    assert backend(drv, "react:$e0 x") is False and "no reaction" in drv.why


def test_unreact_is_redact_of_the_reaction_ref(stand):
    env, _ = stand
    drv = sent_then(env)
    drv.do("long-press", hr.MESSAGE_BUBBLE, {"value": "delete me"})
    drv.do("tap", hr.QUICK_REACTION, {"value": "x"})
    assert backend(drv, "redact:$react1") is False
    drv._call("redact", drv.room_id, drv.refs["$react1"])
    assert backend(drv, "redact:$react1") is True
    assert backend(drv, "react:$e0 x") is False  # the redacted reaction no longer counts


def test_unresolvable_refs_fail_with_reason(stand):
    env, _ = stand
    drv = opened(env)
    assert backend(drv, "redact:$sent1") is False and "no such send" in drv.why
    assert backend(drv, "react:$e0 x") is False and "no message event" in drv.why
    assert drv.do("tap", hr.DELETE_CONFIRM) is False and "no event is selected" in drv.why


# ---- chips, expect-absent, un-react, read() ----
EMOJI = "\U0001F44D"


def reacted(env, key=EMOJI, body="body number 0"):
    drv = sent_then(env, body)
    assert drv.do("long-press", hr.MESSAGE_BUBBLE, {"value": body}) is True
    assert drv.do("tap", hr.QUICK_REACTION, {"value": key}) is True
    return drv


def test_expect_absent_bubble_passes_when_gone_and_fails_while_present(stand):
    env, _ = stand
    drv = sent_then(env, "delete me")
    gone = lambda: drv.do("expect-absent", hr.MESSAGE_BUBBLE, {"value": "delete me"})
    assert gone() is False and "still in the room" in drv.why
    drv.do("long-press", hr.MESSAGE_BUBBLE, {"value": "delete me"})
    drv.do("tap", hr.DELETE_CONFIRM)
    assert gone() is True


def test_expect_absent_chip_passes_without_and_fails_with_the_reaction(stand):
    env, _ = stand
    drv = sent_then(env, "m")
    assert drv.do("expect-absent", hr.REACTION_CHIP, {}) is True
    drv.do("long-press", hr.MESSAGE_BUBBLE, {"value": "m"})
    drv.do("tap", hr.QUICK_REACTION, {"value": EMOJI})
    assert drv.do("expect-absent", hr.REACTION_CHIP, {}) is False and "still shows" in drv.why
    assert drv.do("expect-absent", hr.REACTION_CHIP, {"value": EMOJI}) is False
    assert drv.do("expect-absent", hr.REACTION_CHIP, {"value": "other"}) is True


def test_expect_absent_other_id_fails_with_reason(stand):
    env, _ = stand
    drv = sent_then(env, "m")
    assert drv.do("expect-absent", "chat.something-else", {"value": "m"}) is False
    assert "no console check" in drv.why
    assert drv.do("expect-absent", hr.MESSAGE_BUBBLE, {}) is False  # no text: not guessed


def test_chip_present_passes_with_reaction_and_fails_without(stand):
    env, _ = stand
    drv = sent_then(env, "m")
    drv.do("long-press", hr.MESSAGE_BUBBLE, {"value": "m"})
    assert drv.do("expect-text", hr.REACTION_CHIP, {"value": EMOJI}) is False and "no reaction" in drv.why
    assert drv.do("expect-present", hr.REACTION_CHIP, {"value": EMOJI}) is False
    drv.do("tap", hr.QUICK_REACTION, {"value": EMOJI})
    assert drv.do("expect-text", hr.REACTION_CHIP, {"value": EMOJI}) is True
    assert drv.do("expect-present", hr.REACTION_CHIP, {"value": EMOJI}) is True
    assert drv.do("expect-text", hr.REACTION_CHIP, {"value": "1"}) is True   # count
    assert drv.do("expect-text", hr.REACTION_CHIP, {"value": "2"}) is False
    assert drv.do("expect-text", hr.REACTION_CHIP, {"value": "other"}) is False


def test_tap_chip_unreacts_the_own_reaction(stand):
    env, tmp = stand
    drv = reacted(env)
    assert drv.do("tap", hr.REACTION_CHIP, {}) is True
    rd = [c for c in calls(tmp) if c["argv"][0] == "redact"][-1]
    assert rd["argv"][1:] == ["bc_lin_fixa", "-", "!r1:x", "$ev2"]  # the reaction, not the message
    assert drv.do("expect-absent", hr.REACTION_CHIP, {"value": EMOJI}) is True


def test_tap_chip_without_own_reaction_fails(stand):
    env, tmp = stand
    env["FAKE_REACT_SENDER"] = "someone_else"
    drv = reacted(env)
    assert drv.do("tap", hr.REACTION_CHIP, {}) is False and "no own reaction" in drv.why
    assert all(c["argv"][0] != "redact" for c in calls(tmp))
    drv2 = sent_then({**env, "FAKE_REACT_SENDER": ""}, "n")
    drv2.do("long-press", hr.MESSAGE_BUBBLE, {"value": "n"})
    assert drv2.do("tap", hr.REACTION_CHIP, {"value": "x"}) is False  # nothing reacted at all


def test_read_returns_the_newest_message_not_the_oldest(stand):
    env, _ = stand
    drv = sent_then(env, "first")
    drv.composer = "second"
    drv.do("tap", hr.SEND_BUTTON)
    el = drv.read(hr.MESSAGE_BUBBLE)
    assert el["text"] == "second" and el["texts"] == ["second", "first"]
    assert hr.run_step(drv, {"step": "s", "action": "expect-text", "semantics-id": hr.MESSAGE_BUBBLE,
                             "value": "second", "wired": "yes"})[0] == hr.PASS


@pytest.mark.parametrize("name", ["reaction", "delete-own"])
def test_full_reaction_and_delete_scenarios_run_end_to_end(stand, name):
    env, tmp = stand
    # the scenarios act on a message the room already holds (the reaction one long-presses "body number 0")
    pre = hr.ConsoleDriver(env=env)
    pre.do("tap", hr._IDS["chatlist"]["room-row"])
    pre.composer = "body number 0"
    pre.do("tap", hr.SEND_BUTTON)
    res = run(env, name + ".headless.g.tsv")
    assert not [r for r in res if r[1] != hr.PASS], res
    assert not any("no verb" in r[2] for r in res)
    assert all(c["argv"][0] != "register" for c in calls(tmp))


# --- the hub catalog view: the client reads a hub folder offline -------------------

def hub_env(tmp_path, rows=None):
    """Env for a hub-only run: no BARECHAT_HS, no stand account, only the console."""
    p = tmp_path / "bc_console"
    p.write_text(FAKE_CONSOLE % {"py": sys.executable})
    p.chmod(0o755)
    env = {"PATH": os.environ.get("PATH", ""), "BC_CONSOLE_BIN": str(p),
           "FAKE_LOG": str(tmp_path / "calls.jsonl"), "BC_HUB_DIR": str(tmp_path / "hub")}
    (tmp_path / "hub").mkdir()
    if rows is not None:
        env["FAKE_HUB_ROWS"] = json.dumps(rows)
    return env


def hub_scenario():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "generated",
                        "hub_catalog_view.hub.g.tsv")
    return hr.load(path)


def test_hub_view_runs_without_homeserver_or_account(tmp_path):
    rows = [["fleet-hub.space", "Флот"], ["fleet-hub.project-room", "alpha"],
            ["fleet-hub.agent-contact", "dev"]]
    env = hub_env(tmp_path, rows)
    drv = hr.ConsoleDriver(env=env)
    res = hr.run_scenario(drv, hub_scenario())
    assert not [r for r in res if r[1] != hr.PASS], res
    # every read was recorded as an artefact row, and the hub was read the offline way
    assert (hr.HUB_SPACE, "Флот") in drv.hub_rows
    assert (hr.HUB_PROJECT_ROOM, "alpha") in drv.hub_rows
    assert (hr.HUB_AGENT_CONTACT, "dev") in drv.hub_rows
    cs = [json.loads(l) for l in (tmp_path / "calls.jsonl").read_text().splitlines()]
    assert cs and all(c["argv"] == ["hub-view"] for c in cs)
    assert all(c["stdin"] == "" for c in cs)


def test_hub_view_hiding_a_room_fails_the_step(tmp_path):
    # the client shows the space but no project room: expect-present must fail, not pass
    env = hub_env(tmp_path, [["fleet-hub.space", "Флот"], ["fleet-hub.agent-contact", "dev"]])
    drv = hr.ConsoleDriver(env=env)
    res = hr.run_scenario(drv, hub_scenario())
    failed = [r for r in res if r[1] == hr.FAIL]
    assert failed and "project-room" in failed[0][2], res


def test_hub_view_space_label_must_match(tmp_path):
    env = hub_env(tmp_path, [["fleet-hub.space", "Not the fleet"],
                             ["fleet-hub.project-room", "alpha"],
                             ["fleet-hub.agent-contact", "dev"]])
    drv = hr.ConsoleDriver(env=env)
    res = hr.run_scenario(drv, hub_scenario())
    assert [r[1] for r in res if "expect-space-name" == r[0]] == [hr.FAIL]


def test_hub_duplicate_room_is_caught(tmp_path):
    env = hub_env(tmp_path, [["fleet-hub.space", "Флот"],
                             ["fleet-hub.project-room", "alpha"],
                             ["fleet-hub.project-room", "alpha"],
                             ["fleet-hub.agent-contact", "dev"]])
    drv = hr.ConsoleDriver(env=env)
    res = hr.run_scenario(drv, hub_scenario())
    dup = [r for r in res if r[0] == "expect-no-duplicate-room"]
    assert dup and dup[0][1] == hr.FAIL and "duplicate" in dup[0][2]


def test_main_writes_tree_from_the_rows_the_client_read(tmp_path, monkeypatch):
    rows = [["fleet-hub.space", "Флот"], ["fleet-hub.project-room", "alpha"],
            ["fleet-hub.agent-contact", "dev"]]
    env = hub_env(tmp_path, rows)
    for k, v in env.items():
        monkeypatch.setenv(k, v)
    out_dir = tmp_path / "artefacts"
    out_dir.mkdir()
    monkeypatch.setenv("BC_TREE_OUT_DIR", str(out_dir))
    tsv = os.path.join(os.path.dirname(os.path.abspath(__file__)), "generated",
                       "hub_catalog_view.hub.g.tsv")
    assert hr.main(["--driver", "console", "--config", "k3", tsv]) == 0
    tree = (out_dir / "tree-k3.txt").read_text()
    # BC_HUB_DIR is not the artefacts folder: nothing is written into the catalog.
    assert not (tmp_path / "hub" / "tree-k3.txt").exists()
    assert tree == ("fleet-hub.agent-contact|dev\n"
                    "fleet-hub.project-room|alpha\n"
                    "fleet-hub.space|Флот\n")


def test_net_cut_family_cuts_only_a_and_restores(stand):
    # wave 2: A's calls go to a dead loopback port while cut (the fake refuses
    # there), B keeps the real server; after net-restore A sees B's text.
    env, tmp = stand
    for name in ("net-cut.headless.g.tsv", "b-send-offline.headless.g.tsv",
                 "net-restore.headless.g.tsv", "receive-after-restore.headless.g.tsv",
                 "send-after-restore.headless.g.tsv"):
        drv = hr.ConsoleDriver(env=env)
        drv.seed(name)
        res = hr.run_scenario(drv, hr.load(os.path.join(
            os.path.dirname(os.path.abspath(__file__)), "generated", name)))
        assert all(r[1] == hr.PASS for r in res), (name, res)
    # the B send really ran as B while A was cut
    sends = [c for c in calls(tmp) if c["argv"][0] == "send"]
    b_bodies = [c["argv"][4] for c in sends if "fixb" in c["argv"][1]]
    assert "peer while A cut net" in b_bodies and "B queued while A cut wave2" in b_bodies


def test_make_driver_hub_only_needs_the_console(tmp_path, monkeypatch):
    monkeypatch.setenv("BC_CONSOLE_BIN", str(tmp_path / "bc_console"))
    for v in ("BARECHAT_HS", "WL_USER_A", "WL_USER_B"):
        monkeypatch.delenv(v, raising=False)
    rows = hub_scenario()
    assert isinstance(hr.make_driver("console", rows), hr.ConsoleDriver)


def _join_twin_driver(stand, monkeypatch, joined):
    env, tmp = stand
    monkeypatch.setattr(hr.ConsoleDriver, "_token", lambda self, suffix=None: "tok")
    monkeypatch.setattr(hr._pc, "http_call",
                        lambda *a, **k: (200, {"joined": joined}))
    return hr.ConsoleDriver(env=env), tmp


def test_invite_join_membership_maps_create_invite_join_rooms(stand, monkeypatch):
    d, tmp = _join_twin_driver(stand, monkeypatch, {"@bc_lin_fixa:x": {}})
    assert d.do("invite-join-membership", "", {}) is True, d.why
    verbs = [c["argv"][0] for c in calls(tmp)]
    assert verbs == ["login", "create-room", "invite", "join", "rooms"]
    assert d.room_id == "!r1:x"


def test_invite_join_membership_fails_when_the_server_never_joins(stand, monkeypatch):
    d, tmp = _join_twin_driver(stand, monkeypatch, {})
    assert d.do("invite-join-membership", "", {}) is False
    assert "joined members" in d.why


def test_token_login_call_adapter_takes_a_login_without_a_token(stand, monkeypatch):
    # mx_login calls the adapter with no token; a required token parameter was the
    # console join-state crash the gate saw (TypeError: missing 't').
    env, _ = stand
    seen = {}

    def fake_http(base, method, path, token=None, body=None, timeout=20):
        seen.update(base=base, method=method, path=path, token=token, body=body)
        return 200, {"access_token": "tok-1", "user_id": "@bc_lin_fixa:x"}

    monkeypatch.setattr(hr._pc, "http_call", fake_http)
    d = hr.ConsoleDriver(env=env)
    assert d._token() == "tok-1"
    assert seen["base"] == "http://stand.invalid"
    assert seen["method"] == "POST" and seen["path"] == hr._pc.API + hr._pc.path("login")
    assert seen["token"] is None
    assert seen["body"]["password"] == PW


def test_join_encryption_state_fails_when_room_info_says_plain(stand, monkeypatch):
    # rooms lists the room without a flag and room-info says encrypted:false: the flag
    # must reach the check on that same row, or a server-encrypted room looks unchecked.
    env, _ = stand
    d = hr.ConsoleDriver(env=env)
    d.room_id = "!r1:x"

    def fake_call(verb, *a, **k):
        if verb == "rooms":
            return {"rooms": [{"room_id": "!r1:x"}]}
        if verb == "room-info":
            return {"room_id": "!r1:x", "encrypted": False}
        raise AssertionError("unexpected verb %r" % verb)

    monkeypatch.setattr(d, "_call", fake_call)
    monkeypatch.setattr(d, "_token", lambda suffix=None: "tok")
    monkeypatch.setattr(hr._pc, "http_call", lambda *a, **k: (200, [{"type": "m.room.encryption"}]))
    assert d.do("join-encryption-state", "", {}) is False
    assert "is_encrypted:false" in d.why
    # and the same row with the server's true flag passes
    monkeypatch.setattr(d, "_call", lambda verb, *a, **k: (
        {"rooms": [{"room_id": "!r1:x"}]} if verb == "rooms" else {"room_id": "!r1:x", "encrypted": True}))
    assert d.do("join-encryption-state", "", {}) is True, d.why



# --- the unread-before-restart twin: the core's room rows, before and after a restart --------------

def test_unread_before_restart_sends_probe_as_b_and_keeps_the_count(stand):
    env, tmp = stand
    drv = opened(env)
    assert drv.do("unread-before-restart", "", {}) is True, drv.why
    verbs = [c["argv"][0] for c in calls(tmp)]
    # opened(): rooms + open-room; the twin: baseline rows, B's probe, rows, rows after the restart
    assert verbs == ["rooms", "open-room", "rooms", "send", "rooms", "rooms"]
    sent = [c for c in calls(tmp) if c["argv"][0] == "send"][-1]
    assert sent["argv"][1] == "bc_lin_fixb" and sent["argv"][4] == hr.UNREAD_PROBE


def test_unread_before_restart_fails_when_the_probe_is_not_unread(stand, monkeypatch):
    env, tmp = stand
    env["FAKE_MODE"] = "nounread"
    clock = {"t": 0.0}
    real = hr.UR.check_unread_survives_restart
    monkeypatch.setattr(hr.UR, "check_unread_survives_restart",
                        lambda *a, **k: real(*a, sleep=lambda s: clock.__setitem__("t", clock["t"] + s),
                                             now=lambda: clock["t"], **k))
    drv = opened(env)
    assert drv.do("unread-before-restart", "", {}) is False
    assert "did not show as unread" in drv.why


def test_unread_before_restart_without_a_room_fails_without_a_call(stand):
    env, tmp = stand
    drv = hr.ConsoleDriver(env=env)
    assert drv.do("unread-before-restart", "", {}) is False
    assert "no room is open" in drv.why
    assert calls(tmp) == []
