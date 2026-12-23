# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_VERIFY_KCONFIG_MODULE
# MODULE: test_verify_kconfig.py
# purpose: the configuration verdict is never green without artefacts: a named
#   configuration needs BOTH tree and hub, an empty directory is red, a
#   half-present set is red, an agreeing pair is green and a diverging one red.
# input: none. output: pass/fail. sideEffects: temp files only.
# usedBy: [pytest]
# END_TEST_VERIFY_KCONFIG_MODULE
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import verify_kconfig as V  # noqa: E402


def write(d, name, text):
    path = os.path.join(str(d), name)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)
    return path


def test_named_config_missing_is_red(tmp_path, capsys):
    assert V.verify_config("k3", str(tmp_path)) != 0
    out = capsys.readouterr().out
    assert "missing artefact tree-k3.txt" in out
    assert "missing artefact hub-k3.tsv" in out


def test_named_config_agree_is_green(tmp_path, capsys):
    write(tmp_path, "tree-k3.txt", "a|b\n")
    write(tmp_path, "hub-k3.tsv", "a\tb\n")
    assert V.verify_config("k3", str(tmp_path)) == 0
    assert "agree" in capsys.readouterr().out


def test_named_config_half_present_is_red(tmp_path):
    write(tmp_path, "tree-k3.txt", "a|b\n")
    assert V.verify_config("k3", str(tmp_path)) != 0


def test_named_config_divergence_is_red(tmp_path, capsys):
    write(tmp_path, "tree-k3.txt", "a|b\n")
    write(tmp_path, "hub-k3.tsv", "a\tc\n")
    assert V.verify_config("k3", str(tmp_path)) != 0
    out = capsys.readouterr().out
    assert "divergence at line 1" in out
    assert "'a', 'b'" in out and "'a', 'c'" in out


def test_dir_without_artefacts_is_red(tmp_path, capsys):
    assert V.compare(str(tmp_path)) != 0
    assert "nothing to verify" in capsys.readouterr().out


def test_dir_with_agreeing_pair_is_green(tmp_path, capsys):
    write(tmp_path, "tree-k3.txt", "a|b\n")
    write(tmp_path, "hub-k3.tsv", "a\tb\n")
    assert V.compare(str(tmp_path)) == 0
    out = capsys.readouterr().out
    assert "N/A k1" in out
    assert "verify_kconfig: OK" in out


def test_dir_incomplete_pair_is_red(tmp_path):
    write(tmp_path, "tree-k3.txt", "a|b\n")
    assert V.compare(str(tmp_path)) != 0


def test_dir_cross_config_divergence_is_red(tmp_path):
    write(tmp_path, "tree-k1.txt", "a|b\n")
    write(tmp_path, "hub-k1.tsv", "a\tb\n")
    write(tmp_path, "tree-k3.txt", "x|y\n")
    write(tmp_path, "hub-k3.tsv", "x\ty\n")
    assert V.compare(str(tmp_path)) != 0


def test_dir_cross_config_sync_face_may_differ(tmp_path, capsys):
    sync = V.HUB_IDS["sync"]
    write(tmp_path, "tree-k1.txt", f"{sync}|synced\nfleet-hub.space|Флот\n")
    write(tmp_path, "hub-k1.tsv", f"{sync}\tsynced\nfleet-hub.space\tФлот\n")
    write(tmp_path, "tree-k3.txt", f"{sync}|offline\nfleet-hub.space|Флот\n")
    write(tmp_path, "hub-k3.tsv", f"{sync}\toffline\nfleet-hub.space\tФлот\n")
    assert V.compare(str(tmp_path)) == 0
    assert "verify_kconfig: OK" in capsys.readouterr().out


def test_dir_cross_config_divergence_outside_sync_is_red(tmp_path, capsys):
    sync = V.HUB_IDS["sync"]
    write(tmp_path, "tree-k1.txt", f"{sync}|synced\nfleet-hub.space|Флот\n")
    write(tmp_path, "hub-k1.tsv", f"{sync}\tsynced\nfleet-hub.space\tФлот\n")
    write(tmp_path, "tree-k3.txt", f"{sync}|offline\nfleet-hub.space|другое\n")
    write(tmp_path, "hub-k3.tsv", f"{sync}\toffline\nfleet-hub.space\tдругое\n")
    assert V.compare(str(tmp_path)) != 0
    assert "outside the sync face" in capsys.readouterr().out


def test_matrix_k3_sync_offline_is_green(tmp_path, capsys):
    sync = V.HUB_IDS["sync"]
    path = write(tmp_path, "tree-k3.txt", f"{sync}|offline\n")
    assert V.matrix_check("k3", path) == 0
    assert "red:" not in capsys.readouterr().out


def test_matrix_k3_sync_synced_is_red(tmp_path, capsys):
    sync = V.HUB_IDS["sync"]
    path = write(tmp_path, "tree-k3.txt", f"{sync}|synced\n")
    assert V.matrix_check("k3", path) != 0
    assert "the matrix expects" in capsys.readouterr().out


def test_matrix_k1_sync_synced_is_green(tmp_path):
    sync = V.HUB_IDS["sync"]
    path = write(tmp_path, "tree-k1.txt", f"{sync}|synced\n")
    assert V.matrix_check("k1", path) == 0


def test_matrix_missing_sync_row_is_red(tmp_path, capsys):
    path = write(tmp_path, "tree-k3.txt", "fleet-hub.space|Флот\n")
    assert V.matrix_check("k3", path) != 0
    assert "sync scenario produced no artefact" in capsys.readouterr().out


def with_na(monkeypatch):
    monkeypatch.setitem(V.N_A_BY_CONFIG, "k3", [(name, "write scenario is N/A on K3") for name in
                                               ("task_card_status", "reaction_decision", "role_reply")])


def test_matrix_na_lines_are_explicit_with_reason(tmp_path, capsys, monkeypatch):
    with_na(monkeypatch)
    sync = V.HUB_IDS["sync"]
    path = write(tmp_path, "tree-k3.txt", f"{sync}|offline\n")
    assert V.matrix_check("k3", path) == 0
    out = capsys.readouterr().out
    for name in ("task_card_status", "reaction_decision", "role_reply"):
        assert f"N/A k3 {name}:" in out
    assert out.count("N/A on K3") == 3


def test_matrix_is_not_applied_without_a_hub_row(tmp_path, capsys):
    path = write(tmp_path, "tree-k3.txt", "chatlist.room-row|a room\n")
    assert V.matrix_check("k3", path) == 0
    assert capsys.readouterr().out == ""


# --- the cross-config comparison and the documented N/A write rows ----------------

def test_na_semantics_names_the_widgets_of_the_write_scenarios(monkeypatch):
    with_na(monkeypatch)
    ids = V.na_semantics("k3")
    # the three N/A scenarios' generated steps touch exactly these hub widgets
    for key in ("fleet-hub.task-status", "fleet-hub.hub-board", "fleet-hub.agent-step"):
        assert key in ids, key
    assert V.na_semantics("k1") == {} and V.na_semantics("k4") == {}


def test_cross_config_na_rows_are_explicit_not_red(tmp_path, capsys, monkeypatch):
    with_na(monkeypatch)
    sync = V.HUB_IDS["sync"]
    # A configuration with N/A write scenarios leaves the baseline value.
    write(tmp_path, "tree-k1.txt",
          f"{sync}|synced\nfleet-hub.task-status|card-1 high\nfleet-hub.space|Флот\n")
    write(tmp_path, "hub-k1.tsv",
          f"{sync}\tsynced\nfleet-hub.task-status\tcard-1 high\nfleet-hub.space\tФлот\n")
    write(tmp_path, "tree-k3.txt",
          f"{sync}|offline\nfleet-hub.task-status|card-1 normal\nfleet-hub.space|Флот\n")
    write(tmp_path, "hub-k3.tsv",
          f"{sync}\toffline\nfleet-hub.task-status\tcard-1 normal\nfleet-hub.space\tФлот\n")
    assert V.compare(str(tmp_path)) == 0
    out = capsys.readouterr().out
    assert "N/A tree k1-k3 fleet-hub.task-status" in out
    assert "task_card_status" in out and "reaction_decision" in out
    assert "verify_kconfig: OK" in out


def test_cross_config_non_na_divergence_stays_red(tmp_path, capsys):
    sync = V.HUB_IDS["sync"]
    write(tmp_path, "tree-k1.txt", f"{sync}|synced\nfleet-hub.space|Флот\n")
    write(tmp_path, "hub-k1.tsv", f"{sync}\tsynced\nfleet-hub.space\tФлот\n")
    write(tmp_path, "tree-k4.txt", f"{sync}|synced\nfleet-hub.space|другое\n")
    write(tmp_path, "hub-k4.tsv", f"{sync}\tsynced\nfleet-hub.space\tдругое\n")
    assert V.compare(str(tmp_path)) != 0
    out = capsys.readouterr().out
    assert "FAIL: tree-k1.txt != tree-k4.txt" in out
    assert "fleet-hub.space" in out


def test_k2_must_show_the_synced_face(tmp_path):
    # K2 takes the hub through a repository: a view that never exchanged is red.
    sync = "fleet-hub.sync"
    path = write(tmp_path, "tree-k2.txt", f"{sync}|offline\n")
    assert V.matrix_check("k2", path) != 0
