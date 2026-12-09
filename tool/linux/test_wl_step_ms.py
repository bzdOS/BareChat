# SPDX-License-Identifier: AGPL-3.0-or-later
"""The steps.tsv ms column of the Linux scenario: wl_timed_row (wl_gates_lib.sh) with an injected clock, the total line
from the one shared format (run_core.py total), and the old 4-column rows through every reader of the table."""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SCEN = os.path.join(HERE, "..", "scenario")
sys.path.insert(0, SCEN)
import run_core  # noqa: E402


def bash(script, env_extra=None):
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1", here=HERE)
    env.update(env_extra or {})
    return subprocess.run(["bash", "-c", script], capture_output=True, text=True, env=env, timeout=60)


def clock(tmp_path, values):
    """A command printing the next value of a list on each call: the controlled clock."""
    seq = tmp_path / "seq"
    seq.write_text("\n".join(str(v) for v in values) + "\n")
    cmd = tmp_path / "clock.sh"
    cmd.write_text(f'#!/bin/bash\nf={seq}\nv="$(head -n1 "$f")"; tail -n +2 "$f" >"$f.n"; mv "$f.n" "$f"; echo "$v"\n')
    cmd.chmod(0o755)
    return str(cmd)


def test_two_steps_get_the_exact_ms_in_column_5(tmp_path):
    # calls: begin=1000, row1 now=1700 (then mark 1700), row2 now=4200 (then mark 4200)
    c = clock(tmp_path, [1000, 1700, 1700, 4200, 4200])
    t = tmp_path / "steps.tsv"
    r = bash(f'. "$here/wl_gates_lib.sh"; export WL_STEP_MARK={tmp_path}/mark; wl_step_begin "$WL_STEP_MARK"; '
             f'wl_timed_row {t} one OK f1.png "a\tb"; wl_timed_row {t} two FAIL "" why',
             {"WL_NOW_MS_CMD": str(c)})
    assert r.returncode == 0, r.stderr
    rows = [l.split("\t") for l in t.read_text().splitlines()]
    assert rows == [["one", "OK", "f1.png", "a b", "700"], ["two", "FAIL", "", "why", "2500"]]
    assert run_core.table_total_line(str(t)) == "total wall_ms=3200"


def test_total_line_is_the_run_core_format_from_bash(tmp_path):
    t = tmp_path / "steps.tsv"
    t.write_text("a\tOK\tf\tn\t40\nb\tOK\tf\tn\t2\n")
    r = bash(f'. "$here/wl_gates_lib.sh"; wl_total_line {t} {os.path.join(HERE, "..", "..")}')
    m = run_core.StepMeter()
    m.total_ms = 42
    assert r.stdout.strip() == m.total_line() == "total wall_ms=42"


def test_old_four_column_rows_still_parse_in_every_reader(tmp_path):
    old = "leftover_start\tOK\t\tbaseline: x\nserver_secret\tFAIL\tf.png\tbad\n"
    t = tmp_path / "steps.tsv"
    t.write_text(old)
    # reader 1: honest_verdict of wl_scenario.sh (last row's step name through cut -f1)
    r = bash(f'tail -n 1 {t} | cut -f1')
    assert r.stdout.strip() == "server_secret"
    # reader 2: test_wl_scenario.sh style prefix greps (name TAB status) are indifferent to a trailing column
    r = bash(f'grep -q "^server_secret\tFAIL" {t} && echo hit')
    assert r.stdout.strip() == "hit"
    # reader 3: the shared total line (old rows count 0 ms, no crash)
    assert run_core.table_total_line(str(t)) == "total wall_ms=0"
    # new rows: the same readers on a 5-column row
    t.write_text(old + "restart_a\tFAIL\tf\twhy\t77\n")
    assert bash(f'tail -n 1 {t} | cut -f1').stdout.strip() == "restart_a"
    assert bash(f'grep -q "^restart_a\tFAIL.*why" {t} && echo hit').stdout.strip() == "hit"
    assert run_core.table_total_line(str(t)) == "total wall_ms=77"


def test_no_mark_means_zero_ms_not_a_crash(tmp_path):
    t = tmp_path / "steps.tsv"
    r = bash(f'. "$here/wl_gates_lib.sh"; unset WL_STEP_MARK; wl_timed_row {t} s OK "" ok')
    assert r.returncode == 0
    assert t.read_text() == "s\tOK\t\tok\t0\n"
