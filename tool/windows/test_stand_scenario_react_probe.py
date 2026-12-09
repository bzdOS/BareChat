# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""The reaction step measures what lies over the emoji button (evidence)."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402
import uia_reader  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}


def _node(name, box, typ="Text"):
    return {"name": name, "type": typ, "box": box, "offscreen": False,
            "id": ""}


def _sc(tmp_path, lines):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.say = lambda t: lines.append(t)
    sc.frame_a = lambda n: n
    return sc


def _emoji():
    prefix = uia_reader.arb_names("chatViewReactWithLabel")[0]
    return _node(prefix + " \U0001F44D", (100, 100, 140, 140), "Button")


def test_overlapping_picks_snackbar_skips_container_and_far_node():
    emoji = _emoji()
    snack = _node("snackbar text", (90, 120, 300, 160))
    window = _node("window", (0, 0, 2000, 2000), "Pane")
    far = _node("far", (500, 500, 600, 600))
    got = uia_reader.overlapping([emoji, snack, window, far], emoji["box"])
    names = [g[0] for g in got]
    assert "snackbar text" in names
    assert "window" not in names and "far" not in names


def test_probe_with_failing_read_logs_and_does_not_raise(tmp_path):
    lines = []
    sc = _sc(tmp_path, lines)

    def boom(why):
        raise RuntimeError("no uia")
    sc.uia_nodes = boom
    sc._react_probe(200)
    assert any(t.startswith("react probe:") for t in lines)


def test_probe_names_the_snackbar_over_the_emoji(tmp_path):
    lines = []
    sc = _sc(tmp_path, lines)
    nodes = [_emoji(), _node("SnackbarOverlay", (90, 120, 300, 160))]
    sc.uia_nodes = lambda why: nodes
    sc._react_probe(200)
    got = [t for t in lines if t.startswith("react probe:")]
    assert len(got) == 1 and "SnackbarOverlay" in got[0], lines
