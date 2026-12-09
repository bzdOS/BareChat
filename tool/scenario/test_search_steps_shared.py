# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The chat-list search step of the Linux, Windows and Android harnesses comes from one file:
tool/scenario/search_steps.json (the search field's accessible id and the search flows).

Behavioural: what each harness's own loader returns is compared with the parsed json, and the Linux search_field_act is
RUN (bash, stub reader) and the command line it builds is read back. No source file is searched as text.
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_search_steps_shared.py
"""
import json
import os
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
for sub in ("linux", "windows", "android_scenario"):
    sys.path.insert(0, os.path.join(TOOL, sub))
import agent_steps  # noqa: E402  (Android)
import stand_agent  # noqa: E402  (Windows agent block)
import stand_scenario  # noqa: E402  (Windows side B)

with open(os.path.join(HERE, "search_steps.json"), encoding="utf-8") as _f:
    SHARED = json.load(_f)
WL_SCENARIO = os.path.join(TOOL, "linux", "wl_scenario.sh")
KEYS_G = os.path.join(TOOL, "..", "lib", "barechat", "ui", "generated", "keys.g.dart")


def expected(platform):
    return [{"name": f["name"], "needle_source": f["needle_source"], "expected": f["expected"],
             "step": f["platform_names"][platform]} for f in SHARED["flows"] if platform in f["platform_names"]]


# Linux: the real helpers of wl_scenario.sh, extracted by name and run in bash; the reader is a stub that records argv.
LINUX_DRIVER = r'''
set -u
SCN="$1"; here="$2"
fns="$(mktemp)"
. "$here/l10n_re.sh"
for f in search_field_id search_field_locator search_needle search_flow_list search_field_act media_sem_act; do sed -n "/^$f() {/,/^}/p" "$SCN"; done >"$fns"
d="$(mktemp -d)"; STAND_WL_RUN="$d"; echo 4242 >"$d/app.pid"
say() { :; }; stall_dump() { :; }; sleep() { :; }
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/calls"\nexit 0\n' "$d" >"$d/sem"; chmod +x "$d/sem"
WL_SEMANTICS_CMD="$d/sem"
. "$fns"
echo "ID=$(search_field_id)"
echo "BY=$(search_field_locator)"
echo "NEEDLE=$(search_needle)"
search_flow_list | sed 's/^/FLOW /'
search_field_act; echo "RC=$?"
cat "$d/calls" | sed 's/^/CALL /'
rm -rf "$fns" "$d"
'''


def linux_run():
    r = subprocess.run(["bash", "-c", LINUX_DRIVER, "x", WL_SCENARIO, os.path.join(TOOL, "linux")],
                       capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr
    return r.stdout.splitlines()


def test_the_shared_file_is_well_formed():
    assert SHARED["field_id"]
    names = [f["name"] for f in SHARED["flows"]]
    assert len(names) == len(set(names)) and names
    for f in SHARED["flows"]:
        assert f["needle_source"] and f["expected"] and f["platform_names"]
        assert set(f["platform_names"]) <= {"linux", "windows", "android"}


def test_linux_locator_does_not_demand_an_id():
    # the Flutter Linux embedder exports no Semantics identifiers to ATK: a linux entry that located the field by id
    # could never match (autobuild 842f661c, step invite_a). Windows and Android keep the id.
    loc = SHARED["field_locator"]
    assert loc["linux"]["by"] == "name" and loc["linux"]["l10n_key"]
    assert "id" not in loc["linux"] and "field_id" not in loc["linux"]
    assert loc["windows"]["by"] == "id" and loc["android"]["by"] == "id"
    assert set(loc) == {"linux", "windows", "android"}


def test_the_id_is_the_one_the_app_sets():
    # the app's generated key table (lib) is the other end of the id: the shared id must be one of its values
    with open(KEYS_G, encoding="utf-8") as fh:
        keys = fh.read()
    assert "'%s'" % SHARED["field_id"] in keys


def test_windows_agent_and_side_b_return_the_shared_id_and_flows():
    assert stand_agent.ID_SEARCH_FIELD == SHARED["field_id"]
    assert stand_scenario.B_SEARCH_ID == SHARED["field_id"]
    assert stand_agent.search_flows() == expected("windows")
    assert stand_scenario.search_flows() == expected("windows")


def test_android_returns_the_shared_id_and_flows():
    assert agent_steps.ID_SEARCH_FIELD == SHARED["field_id"]
    assert agent_steps.search_flows() == expected("android")


def test_linux_returns_the_shared_flows_and_acts_by_name_never_by_id():
    out = linux_run()
    assert "ID=" + SHARED["field_id"] in out
    assert "BY=name" in out
    flows = [ln[len("FLOW "):].split(" ", 1) for ln in out if ln.startswith("FLOW ")]
    assert flows == [[f["name"], f["step"]] for f in expected("linux")]
    assert "RC=0" in out
    calls = [ln[len("CALL "):] for ln in out if ln.startswith("CALL ")]
    assert len(calls) == 1
    argv = calls[0].split(" ", 4)                               # act --regex --pid N <needle>
    assert argv[0] == "act" and "--id" not in calls[0].split()
    needle = [ln[len("NEEDLE="):] for ln in out if ln.startswith("NEEDLE=")][0]
    assert needle and not needle.startswith("L10N-NEEDLE-FAILED")
    assert calls[0].endswith(needle) and "--regex" in argv
    assert "поиск комнат" in needle and "search rooms" in needle     # from the l10n key, en and ru


def test_linux_follows_the_shared_file_not_a_copy(tmp_path):
    # falsification of "reads the file": the same helpers run against a file with another locator must follow THAT file
    alt = tmp_path / "scenario"
    alt.mkdir()
    changed = json.loads(json.dumps(SHARED))
    changed["field_id"] = "chatlist.other-field"
    changed["field_locator"]["linux"] = {"by": "id"}
    (alt / "search_steps.json").write_text(json.dumps(changed))
    (tmp_path / "linux").mkdir()
    (tmp_path / "linux" / "l10n_re.sh").write_text(open(os.path.join(TOOL, "linux", "l10n_re.sh")).read())
    r = subprocess.run(["bash", "-c", LINUX_DRIVER.replace('echo "NEEDLE=$(search_needle)"\n', ""), "x", WL_SCENARIO,
                        str(tmp_path / "linux")], capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr
    assert "ID=chatlist.other-field" in r.stdout and "BY=id" in r.stdout
    assert "--id chatlist.other-field" in r.stdout


def test_windows_side_b_builds_an_id_call_never_a_needle(monkeypatch):
    from uia_fake import FakeAtspi
    at = FakeAtspi(pid="9")
    sc = stand_scenario.Scenario.__new__(stand_scenario.Scenario)
    sc.env, sc.say = {}, (lambda *_: None)
    at.attach(monkeypatch, sc, stand_scenario)
    at.add("whatever name", "text", ident=SHARED["field_id"])
    assert sc.b_has_id("list", SHARED["field_id"]) is True
    cmd = at.calls[-1][0]
    assert cmd[cmd.index("--id") + 1] == SHARED["field_id"] and "--regex" not in cmd
