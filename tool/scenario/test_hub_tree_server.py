# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Guard: the server-side hub tree producer against a local matrix-hs.

Raises the same matrix-hs the console gate uses (scripts/headless_gate.sh
--core console, HG_HS_BIN), lets its hub replicator publish a seeded hub into
rooms, reads the catalog back through bc_console `hub-tree` as a normal
logged-in client, and checks:

  * every row id is one of the schema-generated fleet-hub ids (one schema),
  * the seeded project, task card/status, thread line and board decision come
    through with the hub's own values,
  * write_tree writes tree-<K>.txt into an explicit out_dir and never into
    BC_HUB_DIR.

Skips on a node without the matrix-hs binary, the bc_console binary or the
`hub` CLI - the same parts the console gate skips there.
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import time
import urllib.request

import pytest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TOOL = os.path.join(ROOT, "tool", "scenario")
HS_BIN = os.environ.get("HG_HS_BIN") or "/var/lib/barechat-autobuild/bin/matrix-hs"
NODE = "testnode"
USER = "p2fix"
PASS = "p2fix-guard-pass"
ROOM = "!hubd-hub:hubd"


# START_CONSOLE_BIN
# contract:
#   input: BC_CONSOLE_BIN (optional), the build's target dir (CARGO_TARGET_DIR)
#     and this tree's cargo target dirs.
#   output: the path of an executable bc_console on stdout-side (returned), or
#     None. The build's own target dir comes first, as in
#     tool/scenario/hub_fixtures/common.sh: when the fleet sets
#     CARGO_TARGET_DIR, cargo puts the binary there, not under the tree, and
#     the tree's ignored target may hold a stale one.
# sideEffects: reads the filesystem only.
def _console_bin():
    given = os.environ.get("BC_CONSOLE_BIN")
    if given and os.access(given, os.X_OK):
        return given
    target = os.environ.get("CARGO_TARGET_DIR")
    roots = ([target] if target else []) + [os.path.join(ROOT, "native", "barechat_core", "target")]
    for root in roots:
        for build in ("release", "debug"):
            path = os.path.join(root, build, "bc_console")
            if os.access(path, os.X_OK):
                return path
    return None
# END_CONSOLE_BIN


def _hub_bin():
    return shutil.which("hub")


CONSOLE = _console_bin()
HUB = _hub_bin()

pytestmark = pytest.mark.skipif(
    not os.access(HS_BIN, os.X_OK) or CONSOLE is None or HUB is None,
    reason="needs matrix-hs (HG_HS_BIN), a bc_console build and the hub CLI",
)


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def console(hs, *args, env_extra=None):
    env = {**os.environ, "BARECHAT_HS": hs}
    env.pop("BC_HUB_DIR", None)
    env.update(env_extra or {})
    return subprocess.run([CONSOLE, *args], env=env, capture_output=True, text=True, timeout=120)


def hub_cli(hub_dir, *args):
    env = {**os.environ,
           "HUBD_DIR": hub_dir, "PROJECT_HUB_DIR": hub_dir, "HUBD_TEAM_DIR": hub_dir,
           "HUBD_QUEUE_DIR": os.path.join(hub_dir, "queues"),
           "HUBD_NODE": NODE, "HUBD_AGENT": "fixture"}
    return subprocess.run([HUB, *args], env=env, capture_output=True, text=True, timeout=120)


def wait_http(url, timeout=30):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(url, timeout=1) as resp:
                if resp.status == 200:
                    return
        except OSError:
            time.sleep(0.1)
    raise AssertionError("matrix-hs did not answer " + url)


def seed_hub(hub_dir):
    assert hub_cli(hub_dir, "init", hub_dir).returncode == 0
    assert hub_cli(hub_dir, "card", "proj", "-m", "guard project", "--by", "fixture").returncode == 0
    assert hub_cli(hub_dir, "task", "add", "baseline task", "-p", "proj",
                   "--assignee", "role", "--by", "role").returncode == 0
    assert hub_cli(hub_dir, "report", "-p", "proj", "--agent", "role", "-k", "note",
                   "-m", "seed-note for task #%s-1" % NODE).returncode == 0
    assert hub_cli(hub_dir, "report", "-p", "proj", "--agent", "role", "-k", "decision",
                   "-m", "approved: guard decision").returncode == 0


def hub_tree(hs):
    res = console(hs, "hub-tree", USER, PASS)
    assert res.returncode == 0, res.stdout + res.stderr
    return json.loads(res.stdout.strip().splitlines()[-1])


def test_server_hub_tree_matches_the_schema_and_writes_to_an_explicit_out_dir(tmp_path, monkeypatch):
    sys.path.insert(0, TOOL)
    import headless_runner as hr
    sys.path.insert(0, os.path.join(TOOL, "generated"))
    from ids_g import SEMANTICS_IDS

    schema_ids = set(SEMANTICS_IDS["fleet-hub"].values())
    hub_dir = str(tmp_path / "hub")
    data_dir = str(tmp_path / "hs")
    os.makedirs(hub_dir)
    os.makedirs(data_dir)
    port = free_port()
    hs = "http://127.0.0.1:%d" % port

    env = {**os.environ,
           "MATRIX_HS_LISTEN": "127.0.0.1:%d" % port,
           "MATRIX_HS_DATA_DIR": data_dir,
           "MATRIX_HS_SERVER_NAME": "localhost",
           "MATRIX_HS_HUBD_HUB_DIR": hub_dir,
           "MATRIX_HS_HUBD_OPERATORS": "@%s:localhost" % USER,
           "MATRIX_HS_HUBD_NODE": NODE,
           "MATRIX_HS_HUBD_POLL_MS": "150"}
    log = open(os.path.join(data_dir, "hs.log"), "wb")
    proc = subprocess.Popen([HS_BIN], env=env, stdout=log, stderr=log, start_new_session=True)
    try:
        wait_http(hs + "/_matrix/client/versions")
        res = console(hs, "register", USER, PASS)
        assert res.returncode == 0, res.stdout + res.stderr
        # The hub room is invite-only: join it once the replicator's ensure pass
        # has invited the operator, BEFORE seeding, so the whole seeded history
        # is visible to this member (history visibility is "joined").
        deadline = time.time() + 60
        joined = False
        while time.time() < deadline:
            if console(hs, "join", USER, PASS, ROOM).returncode == 0:
                joined = True
                break
            time.sleep(0.5)
        assert joined, "operator was never let into the hub room"
        seed_hub(hub_dir)
        deadline = time.time() + 90
        data = {}
        while time.time() < deadline:
            data = hub_tree(hs)
            keys = {row[0] for row in data.get("rows", [])}
            if {"fleet-hub.project-room", "fleet-hub.task-card", "fleet-hub.task-status",
                    "fleet-hub.task-thread", "fleet-hub.hub-board"} <= keys:
                break
            time.sleep(0.5)
        rows = data.get("rows", [])
        by_id = {}
        for key, value in rows:
            by_id.setdefault(key, []).append(value)

        assert data["ok"] is True and data["op"] == "hub-tree"
        assert data["space"] == "Флот" and data["sync"] == "synced"
        assert {row[0] for row in rows} <= schema_ids, "a row id outside the schema tree"
        assert by_id["fleet-hub.project-room"] == ["proj"]
        assert "%s-1 baseline task" % NODE in by_id["fleet-hub.task-card"]
        assert "%s-1 normal" % NODE in by_id["fleet-hub.task-status"]
        assert any(v.startswith(NODE + "-") and "seed-note" in v for v in by_id["fleet-hub.task-thread"])
        assert "approved: guard decision" in by_id["fleet-hub.hub-board"]

        # write_tree: an explicit out_dir is the only artefacts folder.
        out_dir = tmp_path / "artefacts"
        out_dir.mkdir()
        monkeypatch.delenv("BC_HUB_DIR", raising=False)
        path = hr.write_tree("k2", [("fleet-hub.space", "Флот")], str(out_dir))
        assert path == str(out_dir / "tree-k2.txt")
        assert (out_dir / "tree-k2.txt").read_text() == "fleet-hub.space|Флот\n"
        # With a hub folder but no explicit out_dir, nothing is written there.
        monkeypatch.setenv("BC_HUB_DIR", hub_dir)
        monkeypatch.delenv("BC_TREE_OUT_DIR", raising=False)
        assert hr.write_tree("k2", [("fleet-hub.space", "Флот")]) is None
        assert not os.path.exists(os.path.join(hub_dir, "tree-k2.txt"))
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=10)
        log.close()
