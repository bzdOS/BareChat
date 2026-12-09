# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The message-operation steps (edit, reply, reactions, delete) of the Linux, Windows and Android harnesses come from
one file: tool/scenario/message_steps.json.

Behavioural: every list below is what the harness itself builds (Linux: the real step functions of wl_scenario.sh run
in bash with stubs; Windows: Scenario.steps; Android: Runner.plan). No source file is searched as text.
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_message_steps_shared.py
"""
import json
import os
import re
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
for sub in ("linux", "windows", "android_scenario"):
    sys.path.insert(0, os.path.join(TOOL, sub))
import stand_scenario  # noqa: E402
import scenario  # noqa: E402

with open(os.path.join(HERE, "message_steps.json"), encoding="utf-8") as _f:
    SHARED = json.load(_f)
PLATFORMS = ("linux", "windows", "android")
CANON = [s["name"] for s in SHARED["steps"]]
NAMES = {s["name"]: s["platform_names"] for s in SHARED["steps"]}
# What makes a step a message operation, judged from its name alone, independent of the shared file: a step of a
# harness matching this that the shared list does not name is a step run outside the list.
FAMILY = re.compile(r"edit|react|reply|delet|redact|quote")


def is_family(name):
    return bool(FAMILY.search(name)) and not name.startswith(("agent_", "media_"))


def excluded(platform):
    return {e["step"] for e in SHARED["exceptions"] if e["platform"] == platform}


def expected(platform):
    """The platform's step names for the shared list minus its declared exceptions, in its declared order."""
    ex = excluded(platform)
    return [NAMES[n][platform] for n in SHARED["platform_order"][platform] if n not in ex]


# ---- what each harness really builds ------------------------------------------------------------------------
LINUX_DRIVER = r'''
set -u
SCN="$1"; here="$2"
fns="$(mktemp)"
for f in message_step_list message_edit_step message_edit_next_event_step message_steps; do
  sed -n "/^$f() {/,/^}/p" "$SCN"
done >"$fns"
out="$(mktemp -d)"; log="$out/log"; run=R1; ua=ua; ub=ub; rid='!r:x'; tokB=/t/b
me="to-edit-$run"; mx="after-edit-$run"
eval "$(python3 "$here/../scenario/expect_core.py" dump linux "run=$run")"   # the edit suffix, as wl_scenario.sh does
: >"$out/rec"
peer() { case "$1" in ids) n=$(cat "$out/n" 2>/dev/null || echo 0); echo $((n + 1)) >"$out/n"; echo "ids=e$n" ;; *) echo ok ;; esac; }
composer_read() { composer_txt="to-edit-$run v1"; }
wl_input() { cat >/dev/null 2>&1 </dev/null || true; }
wait_text() { return 0; }
shot() { :; }
sleep() { :; }
send_a() { :; }
fail() { echo "FAILCALLED $*" >>"$out/rec"; exit 1; }
step() { echo "STEP $1" >>"$out/rec"; }
. "$fns"
message_steps >/dev/null 2>&1
cat "$out/rec"
rm -rf "$fns" "$out"
'''


def linux_steps():
    r = subprocess.run(["bash", "-c", LINUX_DRIVER, "x", os.path.join(TOOL, "linux", "wl_scenario.sh"),
                        os.path.join(TOOL, "linux")], capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr
    assert "FAILCALLED" not in r.stdout, r.stdout
    return [l.split(" ", 1)[1] for l in r.stdout.splitlines() if l.startswith("STEP ")]


def windows_steps():
    old = os.environ.get("STAND_AGENT")
    os.environ["STAND_AGENT"] = "0"
    try:
        sc = stand_scenario.Scenario.__new__(stand_scenario.Scenario)
        sc.rows = []
        names = [n for n, _ in sc.steps()]
    finally:
        os.environ.pop("STAND_AGENT", None)
        if old is not None:
            os.environ["STAND_AGENT"] = old
    return [n for n in names if is_family(n)]


def android_steps():
    s = scenario.Runner.__new__(scenario.Runner)
    s.peer_env = {}
    s.rooms = {}
    return [p["name"] for p in scenario.Runner.plan(s) if is_family(p["name"])]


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


def test_shared_steps_are_unique_and_every_name_is_a_message_operation():
    assert len(CANON) == len(set(CANON))
    for n in CANON:
        assert is_family(n), n
        assert NAMES[n], n
    for p in PLATFORMS:
        mine = [NAMES[n][p] for n in CANON if p in NAMES[n]]
        assert len(mine) == len(set(mine)), p


@pytest.mark.parametrize("platform", PLATFORMS)
def test_declared_order_is_the_shared_list_minus_exceptions(platform):
    order = SHARED["platform_order"][platform]
    assert len(order) == len(set(order))
    assert sorted(order) == sorted(set(CANON) - excluded(platform))
    for n in order:
        assert platform in NAMES[n], n          # a step with an exception has no name here, and conversely
    for n in excluded(platform):
        assert platform not in NAMES[n], n


def test_windows_blocks_cover_exactly_the_windows_steps():
    blocks = SHARED["windows_blocks"]
    flat = [n for b in blocks.values() for n in b]
    assert sorted(flat) == sorted(SHARED["platform_order"]["windows"])


# ---- each harness gives exactly the shared list minus its exceptions ---------------------------------------------
@pytest.mark.parametrize("platform", PLATFORMS)
def test_harness_builds_exactly_the_shared_list_minus_its_exceptions(platform):
    got = harness_steps(platform)
    assert got == expected(platform)
    assert set(got) == {NAMES[n][platform] for n in set(CANON) - excluded(platform)}


@pytest.mark.parametrize("platform", PLATFORMS)
def test_harness_runs_no_message_step_outside_the_shared_list(platform):
    known = {NAMES[n][platform] for n in CANON if platform in NAMES[n]}
    assert [n for n in harness_steps(platform) if n not in known] == []


def test_windows_message_steps_sit_in_their_declared_blocks_in_order():
    for block, canon in SHARED["windows_blocks"].items():
        names = dict(stand_scenario.BLOCKS)[block]
        assert [n for n in names if is_family(n)] == [NAMES[c]["windows"] for c in canon]


def test_android_dependencies_point_at_steps_of_the_plan():
    s = scenario.Runner.__new__(scenario.Runner)
    s.peer_env = {}
    s.rooms = {}
    plan = scenario.Runner.plan(s)
    names = [p["name"] for p in plan]
    for p in plan:
        if is_family(p["name"]):
            assert all(n in names[:names.index(p["name"])] for n in p["needs"]), p
