# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Guard: the Linux AT-SPI tree carries NO accessible ids (the Flutter Linux embedder does not export Semantics identifiers
to ATK: real dump "with_id=0 of 55", autobuild 842f661c step invite_a missed 'chatlist.search-field'). The real
search_field_act of wl_scenario.sh (extracted by name and run in bash) must still act on the search field, by its name.
The reader is the real wl_semantics.main over a fake tree whose nodes have no id, the way the real tree has none.
Run: python3 -m pytest -q -p no:cacheprovider tool/linux/test_search_field_no_ids.py
"""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
WL_SCENARIO = os.path.join(HERE, "wl_scenario.sh")

# the real field of the 842f661c dump: role text, editable/focusable, merged name, no id at all
FIELD = {"role": "text", "name": "Поиск чатов\nПоиск комнат…", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
         "actions": ["Tap", "Focus"], "text": ""}
OTHER = {"role": "push button", "name": "Принять", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
         "actions": ["Tap"], "text": None}

READER = r'''
import sys, json
sys.path.insert(0, sys.argv[1])
import wl_semantics as s
nodes = json.loads(sys.argv[2])          # no node has an "id" key, as in the real tree
acted = []
def reader(pid, **kw):
    m = kw.get("match")
    return [n for n in nodes if m is None or m(n)]
rc = s.main(sys.argv[3:], reader=reader, performer=lambda n, i: acted.append(n["name"]) or True)
sys.exit(rc)
'''

DRIVER = r'''
set -u
SCN="$1"; here="$2"; reader="$3"; tree="$4"
. "$here/l10n_re.sh"
fns="$(mktemp)"
for f in search_field_id search_field_locator search_needle search_field_act media_sem_act; do sed -n "/^$f() {/,/^}/p" "$SCN"; done >"$fns"
d="$(mktemp -d)"; STAND_WL_RUN="$d"; echo 4242 >"$d/app.pid"
say() { :; }; stall_dump() { :; }; sleep() { :; }
. "$fns"
# the reader script takes (here, tree-json, argv...): wrap it so the helper calls it like wl_semantics.py
printf '#!/bin/sh\nexec python3 "%s" "%s" "$TREE" "$@"\n' "$reader" "$here" >"$d/sem"; chmod +x "$d/sem"
WL_SEMANTICS_CMD="$d/sem"; export TREE="$tree"
search_field_act; echo "RC=$?"
echo "WHY=${sem_why:-}"
rm -rf "$fns" "$d"
'''


def run(nodes):
    import json
    with tempfile.NamedTemporaryFile("w", suffix=".py", delete=False) as fh:
        fh.write(READER)
        reader = fh.name
    try:
        r = subprocess.run(["bash", "-c", DRIVER, "x", WL_SCENARIO, HERE, reader, json.dumps(nodes)],
                           capture_output=True, text=True, timeout=120)
    finally:
        os.unlink(reader)
    assert r.returncode == 0, r.stderr
    return r.stdout.splitlines()


def test_search_field_is_found_by_name_in_a_tree_without_any_id():
    out = run([OTHER, FIELD])
    assert "RC=0" in out, out


def test_a_tree_without_the_field_name_is_still_a_miss():
    # the guard is not vacuous: no name match is a real miss, with the reader's reason
    out = run([OTHER])
    assert "RC=1" in out, out
    assert any(ln.startswith("WHY=search field: semantics missed (rc 1)") for ln in out), out
