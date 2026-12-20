#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_HUB_FIXTURE_SCENARIOS
# purpose: The hub fixtures run exactly the schema-generated hub scenario set,
#   never a hand list: adding or removing a *.hub.g.tsv changes what every K
#   fixture runs, so the K set cannot drift from schema/barechat.xml. The K
#   matrix (sync face, N/A scenarios) is checked against its two sources too:
#   what each fixture declares about its topology, and which generated
#   scenarios write through the client.
# intent: Show --list follows the generated directory (a new table enters, a
#   removed one leaves) and that it is non-empty; the fixture body uses the same
#   function for its run list; the connect transition is the fixture's hook, not
#   a K name in the runner; the verdict matrix is what the fixtures declare.
# context: run with python3 -m pytest tool/scenario/test_hub_fixture_scenarios.py.
# END_TEST_HUB_FIXTURE_SCENARIOS
import glob
import os
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
FIXTURES = os.path.join(ROOT, "tool", "scenario", "hub_fixtures")
COMMON = os.path.join(FIXTURES, "common.sh")
CONNECT_HOOK = os.path.join(FIXTURES, "connect_server.sh")
GENERATED = os.path.join(ROOT, "tool", "scenario", "generated")

sys.path.insert(0, HERE)
import headless_runner as hr  # noqa: E402
import verify_kconfig as V  # noqa: E402


def hub_tables(directory):
    return sorted(glob.glob(os.path.join(directory, "*.hub.g.tsv")))


def list_scenarios(scenario_dir=None):
    env = dict(os.environ)
    if scenario_dir is not None:
        env["HUB_FIXTURE_SCENARIO_DIR"] = scenario_dir
    r = subprocess.run(["bash", COMMON, "--list"], capture_output=True, text=True, env=env)
    assert r.returncode == 0, r.stderr
    return r.stdout.splitlines()


def test_list_is_the_generated_hub_set():
    assert list_scenarios() == hub_tables(GENERATED)


def test_the_set_is_not_empty():
    assert list_scenarios()


def test_a_new_table_enters_and_a_removed_one_leaves(tmp_path):
    steps = tmp_path / "scenario"
    shutil.copytree(GENERATED, steps / "generated")
    first = hub_tables(str(steps / "generated"))[0]
    os.remove(first)
    added = steps / "generated" / "zz_slice_probe.hub.g.tsv"
    added.write_text("step\taction\n", encoding="utf-8")
    got = list_scenarios(str(steps))
    assert os.path.join(str(steps), "generated", os.path.basename(first)) not in got
    assert str(added) in got


# --- the connect transition belongs to the fixture, not to the runner -------------

def test_connect_runs_the_fixtures_hook(tmp_path, monkeypatch):
    hub = tmp_path / "hub"
    hub.mkdir()
    monkeypatch.setenv("BC_CONSOLE_BIN", "/bin/true")
    monkeypatch.setenv("BC_HUB_DIR", str(hub))
    monkeypatch.setenv("HUB_CONNECT_CMD", "bash %s" % CONNECT_HOOK)
    drv = hr.ConsoleDriver(env=dict(os.environ))
    assert drv.do("connect", None) is True
    assert (hub / ".sync-status").read_text().strip() == "synced"


def test_connect_without_a_hook_changes_nothing(tmp_path, monkeypatch):
    # The runner must not know K4: without the fixture's hook, connect is a no-op
    # even when the configuration names itself k4.
    hub = tmp_path / "hub"
    hub.mkdir()
    monkeypatch.setenv("BC_CONSOLE_BIN", "/bin/true")
    monkeypatch.setenv("BC_HUB_DIR", str(hub))
    monkeypatch.setenv("BC_HUB_CONFIG", "k4")
    monkeypatch.delenv("HUB_CONNECT_CMD", raising=False)
    drv = hr.ConsoleDriver(env=dict(os.environ))
    assert drv.do("connect", None) is True
    assert not (hub / ".sync-status").exists()


# --- the K matrix is what the fixtures declare -----------------------------------

def declared_sync(config):
    """The sync face(s) a fixture declares: HUB_FIXTURE_SYNC (absent = offline), plus
    the post-connect face when the fixture names a connect hook."""
    with open(os.path.join(FIXTURES, "%s.sh" % config), encoding="utf-8") as fh:
        text = fh.read()
    m = re.search(r"^HUB_FIXTURE_SYNC=([^#\n]*)", text, re.M)
    face = m.group(1).strip().strip('"') if m else ""
    faces = [face or "offline"]
    if "HUB_CONNECT_CMD" in text:
        faces.append("synced")
    return tuple(faces)


def test_the_k_matrix_is_the_fixtures_own_declaration():
    for config in V.CONFIGS:
        assert V.SYNC_BY_CONFIG[config] == declared_sync(config), config


CLIENT_WRITE_STEPS = {("tap", "fleet-hub.task-status"), ("enter-text", "fleet-hub.hub-board")}


def client_write_scenarios():
    """Generated hub scenarios that write through the client's own hub path."""
    names = set()
    for path in hub_tables(GENERATED):
        for row in hr.load(path):
            if (row.get("action"), row.get("semantics-id")) in CLIENT_WRITE_STEPS:
                names.add(os.path.basename(path)[: -len(".hub.g.tsv")])
    return names


def test_k2_na_lines_are_exactly_the_client_write_scenarios():
    # K2 has no local hub, so a client write would go to whatever hub the CLI
    # falls back to. Every such scenario must be an explicit N/A, with a reason.
    na = V.N_A_BY_CONFIG.get("k2", [])
    assert {name for name, _ in na} == client_write_scenarios()
    assert all(reason for _, reason in na)
    assert {name for name, _ in na} <= {os.path.basename(p)[: -len(".hub.g.tsv")]
                                       for p in hub_tables(GENERATED)}


# --- the generated set covers the hub screen, and stays on it --------------------

SCHEMA = os.path.join(ROOT, "schema", "barechat.xml")


def hub_screen_semantics():
    """The semantics-ids the fleet-hub screen declares in the schema."""
    screen = next(s for s in ET.parse(SCHEMA).getroot().iter("screen")
                  if s.get("id") == "fleet-hub")
    return {w.get("semantics-id") for w in screen.iter("widget") if w.get("semantics-id")}


def hub_scenario_semantics():
    """The semantics-ids the generated hub step tables address."""
    used = set()
    for path in hub_tables(GENERATED):
        for row in hr.load(path):
            sid = row.get("semantics-id") or ""
            if sid and sid != "-":
                used.add(sid)
    return used


def test_every_hub_widget_has_a_scenario():
    # The hub is its scenarios, not a page: a widget on the screen that no
    # scenario addresses is a surface nobody checks. Both sides are read from
    # the schema and the generated tables, never from a hand list here.
    missing = hub_screen_semantics() - hub_scenario_semantics()
    assert not missing, "no generated hub scenario uses: %s" % sorted(missing)


def test_hub_scenarios_stay_on_the_hub_screen():
    # The view is the hubd plugin's: a hub scenario step naming another
    # screen's semantics would be a second view of the hub outside the schema.
    stray = hub_scenario_semantics() - hub_screen_semantics()
    assert not stray, "hub scenarios name semantics outside the hub screen: %s" % sorted(stray)


# --- the scenario x K grid: generated from the set and the verdict's N/A lines ---

import hub_matrix as HM  # noqa: E402


def test_the_grid_has_a_cell_for_every_generated_scenario_and_config():
    g = HM.grid()
    assert set(g) == {os.path.basename(p)[: -len(".hub.g.tsv")] for p in hub_tables(GENERATED)}
    for name, cells in g.items():
        assert set(cells) == set(V.CONFIGS), name
        for k, value in cells.items():
            assert value == "run" or value.startswith("N/A: "), (name, k, value)
            if value.startswith("N/A: "):
                assert value[len("N/A: "):].strip(), (name, k)


def test_the_grid_na_cells_are_exactly_the_verdict_na_lines():
    got = {(name, k) for name, cells in HM.grid().items()
           for k, value in cells.items() if value.startswith("N/A: ")}
    want = {(name, k) for k in V.CONFIGS for name, _ in V.N_A_BY_CONFIG.get(k, [])}
    assert got == want
    assert HM.missing() == [] and HM.unrun() == []


def test_the_coverage_doc_matrix_is_the_generated_one():
    path = os.path.join(ROOT, "tool", "scenario", "hub-coverage.md")
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    m = re.search(r"<!-- hub-matrix:start -->\n(.*?)<!-- hub-matrix:end -->", text, re.S)
    assert m, "the coverage doc has no hub-matrix block"
    assert m.group(1).strip("\n") == HM.render_markdown().strip("\n")


def test_a_new_table_enters_the_grid(tmp_path):
    steps = tmp_path / "generated"
    steps.mkdir()
    (steps / "zz_slice_probe.hub.g.tsv").write_text("step\taction\n", encoding="utf-8")
    g = HM.grid(str(steps))
    assert list(g) == ["zz_slice_probe"]
    assert g["zz_slice_probe"]["k2"] == "run"


def test_a_na_line_without_a_table_is_missing(tmp_path, monkeypatch):
    steps = tmp_path / "generated"
    steps.mkdir()
    (steps / "real.hub.g.tsv").write_text("step\taction\n", encoding="utf-8")
    monkeypatch.setitem(V.N_A_BY_CONFIG, "k2", [("ghost", "write scenario is N/A on K2")])
    assert HM.missing(str(steps)) == [("k2", "ghost")]
    assert HM.render_markdown(str(steps)).count("ghost") == 0
