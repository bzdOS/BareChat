# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The agent chat steps of the Linux, Windows and Android harnesses come from one file: tool/scenario/agent_steps.json.

Behavioural: every list is what the harness itself builds (Linux: the agent block of wl_scenario.sh is executed in bash
with every UI helper stubbed, `step` records the name; Windows: Scenario.steps; Android: Runner.plan). No source file is
searched as text.
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_agent_steps_shared.py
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
import stand_scenario  # noqa: E402
import scenario  # noqa: E402

with open(os.path.join(HERE, "agent_steps.json"), encoding="utf-8") as _f:
    SHARED = json.load(_f)
PLATFORMS = ("linux", "windows", "android")
CANON = [s["name"] for s in SHARED["steps"]]
TEMPLATE = "agent_free_{provider}"
PROVIDER = "probe"


def excluded(platform):
    return {e["step"] for e in SHARED["exceptions"] if e["platform"] == platform}


def expected(platform, with_free=False):
    """The shared list minus the platform's exceptions, in the platform's declared order; the template becomes
    agent_free_<provider> for the providers given."""
    ex = excluded(platform)
    out = []
    for n in SHARED["platform_order"][platform]:
        if n in ex:
            continue
        if n == TEMPLATE:
            out += ["agent_free_" + PROVIDER] if with_free else []
        else:
            out.append(n)
    return out


# ---- what each harness really builds ------------------------------------------------------------------------
# The agent block of wl_scenario.sh (from its first `if [ "$agent_on" = 1 ]` to the next section) runs with an unknown
# command answering 0 (command_not_found_handle), so every UI helper is a stub; `step` records, `fail` only notes.
LINUX_DRIVER = r'''
SCN="$1"
blk="$(mktemp)"
grep -m1 '^agent_on=1;' "$SCN" >"$blk"
sed -n '/^if \[ "\$agent_on" = 1 \]; then$/,/^# ---- 8 server/p' "$SCN" >>"$blk"
rec="$(mktemp)"; out="$(mktemp -d)"; run=R1; here="$(dirname "$SCN")"
command_not_found_handle() { return 0; }
say() { :; }
sleep() { :; }
fail() { echo "FAILNOTED $*" >>"$rec"; }
step() { echo "STEP $1" >>"$rec"; }
shot() { :; }
. "$blk"
cat "$rec"
rm -rf "$blk" "$rec" "$out"
'''


def linux_steps(env=None, free=None, tmp=None):
    e = {k: v for k, v in os.environ.items() if not k.startswith("WL_")}
    if free:
        keys, spec = tmp / "keys", tmp / "free.json"
        keys.write_text("PROBE_ENV=not-a-key\n")
        spec.write_text(json.dumps([{"provider": free, "title": "Probe", "model": "m", "env": "PROBE_ENV"}]))
        e.update(WL_AGENT_KEYS_FILE=str(keys), WL_AGENT_FREE_SPEC=str(spec))
    e.update(env or {})
    r = subprocess.run(["bash", "-c", LINUX_DRIVER, "x", os.path.join(TOOL, "linux", "wl_scenario.sh")],
                       capture_output=True, text=True, env=e, timeout=120)
    assert r.returncode == 0, r.stderr
    return [l.split(" ", 1)[1] for l in r.stdout.splitlines() if l.startswith("STEP ")]


def windows_steps(env=None):
    old = os.environ.get("STAND_AGENT")
    try:
        os.environ.pop("STAND_AGENT", None)
        os.environ.update(env or {})
        sc = stand_scenario.Scenario.__new__(stand_scenario.Scenario)
        sc.rows = []
        return [n for n, _ in sc.steps() if n.startswith("agent_")]
    finally:
        os.environ.pop("STAND_AGENT", None)
        if old is not None:
            os.environ["STAND_AGENT"] = old


def android_steps(env=None):
    s = scenario.Runner.__new__(scenario.Runner)
    s.peer_env = dict(env or {})
    s.rooms = {}
    return [p["name"] for p in scenario.Runner.plan(s) if p["name"].startswith("agent_")]


def harness_steps(platform):
    return {"linux": linux_steps, "windows": windows_steps, "android": android_steps}[platform]()


# ---- the shared file itself -----------------------------------------------------------------------------------
def test_every_exception_has_a_reason_and_names_a_real_platform_and_step():
    assert SHARED["exceptions"]
    for e in SHARED["exceptions"]:
        assert e["platform"] in PLATFORMS, e
        assert e["step"] in CANON, e
        assert isinstance(e["reason"], str) and e["reason"].strip(), e
    keys = [(e["platform"], e["step"]) for e in SHARED["exceptions"]]
    assert len(keys) == len(set(keys))


def test_shared_steps_are_unique_and_template_is_present():
    assert len(CANON) == len(set(CANON))
    assert TEMPLATE in CANON


@pytest.mark.parametrize("platform", PLATFORMS)
def test_declared_order_is_the_shared_list_minus_exceptions(platform):
    order = SHARED["platform_order"][platform]
    assert len(order) == len(set(order))
    assert sorted(order + sorted(excluded(platform))) == sorted(CANON)


# ---- each harness gives exactly the shared list minus its exceptions ---------------------------------------------
@pytest.mark.parametrize("platform", PLATFORMS)
def test_harness_builds_exactly_the_shared_list_minus_its_exceptions(platform):
    got = harness_steps(platform)
    assert got == expected(platform)
    assert set(got) == {n for n in CANON if n != TEMPLATE} - excluded(platform)


def test_linux_free_template_emits_one_step_per_spec_entry(tmp_path):
    assert linux_steps(free=PROVIDER, tmp=tmp_path) == expected("linux", with_free=True)


def test_agent_off_switches_remove_every_agent_step():
    assert linux_steps({"WL_AGENT": "0"}) == []
    assert windows_steps({"STAND_AGENT": "0"}) == []
    assert android_steps({"STAND_AGENT": "0"}) == []
