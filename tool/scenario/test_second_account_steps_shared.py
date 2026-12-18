# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_SECOND_ACCOUNT_STEPS_SHARED
# purpose: The Linux and Windows stand harnesses take the second-account scenario's ids and markers from one file; a step
#   finds its element by the semantics id from the schema, never by a caption (owner 18.12), and the two stands
#   must differ (REQ-AUTH-032). Checks the committed generated table against that single source.
# input: none (files under tool/scenario and the app's generated keys).
# output: assertions; exits non-zero on pytest/unittest failure.
# sideEffects: none.
# END_TEST_SECOND_ACCOUNT_STEPS_SHARED
"""Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_second_account_steps_shared.py"""
import csv
import importlib.util
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
KEYS_G = os.path.join(TOOL, "..", "lib", "barechat", "ui", "generated", "keys.g.dart")
TABLE = os.path.join(HERE, "generated", "add-second-account.linux.g.tsv")

with open(os.path.join(HERE, "second_account_steps.json"), encoding="utf-8") as fh:
    SHARED = json.load(fh)

_spec = importlib.util.spec_from_file_location("second_account_core", os.path.join(HERE, "second_account_core.py"))
core = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(core)


def _rows():
    with open(TABLE, encoding="utf-8") as fh:
        return [r for r in csv.DictReader((l for l in fh if not l.startswith("#")), delimiter="\t")]


def test_wire_ids_are_schema_identifiers_not_captions():
    with open(KEYS_G, encoding="utf-8") as fh:
        keys = fh.read()
    for sid in core.wire_ids():
        assert "'%s'" % sid in keys, sid
    table_ids = {r["semantics-id"] for r in _rows() if r["semantics-id"] != "-"}
    assert set(core.wire_ids()) <= table_ids


def test_step_order_comes_from_the_generated_table():
    assert [r["step"] for r in _rows()] == core.step_names()


def test_no_credential_or_address_in_the_committed_table():
    allowed = core.tokens() | {"-"}
    for row in _rows():
        assert row["value"] in allowed, (row["step"], row["value"])
    for sid in ("signin_homeserver", "signin_username", "signin_password"):
        value = next(r["value"] for r in _rows() if r["semantics-id"] == SHARED[sid])
        assert value in allowed


def test_message_markers_match_both_directions():
    b_to_a, a_to_b = core.messages()
    seen = {r["value"] for r in _rows() if r["action"] == "expect-text"}
    assert {b_to_a, a_to_b} == seen


def test_second_account_requires_a_different_server():
    a, b = SHARED["server_a_env"], SHARED["server_b_env"]
    assert core.assert_distinct_servers({a: "http://one", b: "http://two"}) == ("http://one", "http://two")
    for bad in ({a: "http://one", b: "http://one"}, {a: "http://one"}, {}):
        try:
            core.assert_distinct_servers(bad)
        except core.Fail:
            continue
        raise AssertionError("same or missing stand must fail: %r" % bad)
