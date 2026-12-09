# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The ids the Linux, Windows and Android harnesses tap to open the agent's chat come from one file,
tool/scenario/agent_entry_steps.json. Behavioural: each harness's own value is compared with the parsed json, and the
Linux agent_open_chat is RUN in bash with a stub reader whose argv is read back (never a title regex).
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_agent_entry_steps_shared.py
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
for sub in ("windows", "android_scenario"):
    sys.path.insert(0, os.path.join(TOOL, sub))
import agent_steps  # noqa: E402  (Android)
import stand_agent  # noqa: E402  (Windows)

with open(os.path.join(HERE, "agent_entry_steps.json"), encoding="utf-8") as _f:
    SHARED = json.load(_f)
WL_SCENARIO = os.path.join(TOOL, "linux", "wl_scenario.sh")
KEYS_G = os.path.join(TOOL, "..", "lib", "barechat", "ui", "generated", "keys.g.dart")


def test_the_ids_are_the_ones_the_app_sets():
    with open(KEYS_G, encoding="utf-8") as fh:
        keys = fh.read()
    for k in ("conversation", "new_chat"):
        assert "'%s'" % SHARED[k] in keys, k


def test_windows_and_android_read_the_shared_ids():
    assert stand_agent.ID_ENTRY_CHAT == SHARED["conversation"] and stand_agent.ID_ENTRY == SHARED["new_chat"]
    assert agent_steps.ID_ENTRY_CHAT == SHARED["conversation"] and agent_steps.ID_ENTRY == SHARED["new_chat"]


# Linux: the real helpers extracted by name and run; the reader stub records argv and misses (rc 1) on the ids in $MISS.
LINUX_DRIVER = r'''
set -u
SCN="$1"; here="$2"; MISS="${3:-}"
fns="$(mktemp)"
for f in agent_entry_ids agent_open_chat media_sem_act; do sed -n "/^$f() {/,/^}/p" "$SCN"; done >"$fns"
d="$(mktemp -d)"; STAND_WL_RUN="$d"; echo 4242 >"$d/app.pid"
say() { :; }; stall_dump() { :; }; sleep() { :; }; fail() { echo "FAIL $1 $2"; exit 3; }
wait_text() { echo "WAIT $*"; return 0; }; chip_any_needle() { echo chip; }
cat >"$d/sem" <<EOS
#!/bin/sh
printf '%s\n' "\$*" >>"$d/calls"
case "\$*" in *"$MISS"*) [ -n "$MISS" ] && { echo none; exit 1; };; esac
exit 0
EOS
chmod +x "$d/sem"
WL_SEMANTICS_CMD="$d/sem"
. "$fns"
agent_open_chat step frame; echo "RC=$?"
sed 's/^/CALL /' "$d/calls"
rm -rf "$fns" "$d"
'''


def linux(miss=""):
    r = subprocess.run(["bash", "-c", LINUX_DRIVER, "x", WL_SCENARIO, os.path.join(TOOL, "linux"), miss],
                       capture_output=True, text=True, timeout=120)
    return r.stdout.splitlines()


def test_linux_taps_the_conversation_row_by_its_shared_id_and_nothing_else():
    out = linux()
    calls = [x for x in out if x.startswith("CALL ")]
    assert len(calls) == 1 and "--id %s" % SHARED["conversation"] in calls[0]
    assert "--regex" not in calls[0]
    assert "RC=0" in out


def test_linux_falls_back_to_the_entry_row_id_when_there_is_no_conversation():
    out = linux(SHARED["conversation"])
    calls = [x for x in out if x.startswith("CALL ")]
    assert any("--id %s" % SHARED["conversation"] in c for c in calls)
    assert any("--id %s" % SHARED["new_chat"] in c for c in calls)
    assert not any("--regex" in c for c in calls)
    assert not [x for x in out if x.startswith("FAIL")]


def test_linux_fails_when_neither_id_is_found():
    out = linux("agent-list-entry")  # matches both ids
    assert [x for x in out if x.startswith("FAIL step agent entry in the chat list")]
