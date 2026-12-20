#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_HUB_FIXTURE_SCENARIOS
# purpose: The hub fixtures run exactly the schema-generated hub scenario set,
#   never a hand list: adding or removing a *.hub.g.tsv changes what every K
#   fixture runs, so the K set cannot drift from schema/barechat.xml.
# intent: Show --list follows the generated directory (a new table enters, a
#   removed one leaves) and that it is non-empty; the fixture body uses the same
#   function for its run list.
# context: run with python3 -m pytest tool/scenario/test_hub_fixture_scenarios.py.
# END_TEST_HUB_FIXTURE_SCENARIOS
import glob
import os
import shutil
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
COMMON = os.path.join(ROOT, "tool", "scenario", "hub_fixtures", "common.sh")
GENERATED = os.path.join(ROOT, "tool", "scenario", "generated")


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
