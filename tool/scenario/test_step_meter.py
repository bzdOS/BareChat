# SPDX-License-Identifier: AGPL-3.0-or-later
"""run_core.StepMeter: the wall ms of a step (the steps.tsv ms column) and its guest calls by kind."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run_core  # noqa: E402


class Clock:
    t = 50.0

    def __call__(self):
        return self.t


def test_ms_is_the_wall_time_of_the_step():
    c = Clock()
    m = run_core.StepMeter(c)
    m.begin()
    c.t += 2.5
    assert m.end() == 2500


def test_a_step_never_begun_has_zero_ms():
    assert run_core.StepMeter(Clock()).end() == 0


def test_execs_split_by_kind_and_sum_over_the_steps():
    c = Clock()
    m = run_core.StepMeter(c)
    m.begin()
    m.add({"input": 2}, 40)
    m.add({"uia": 1, "input": 1}, 10)
    c.t += 1
    m.end()
    assert m.line() == "execs input=3 uia=1 calls=50"
    m.begin()
    m.add({"uia": 2}, 5)
    c.t += 2
    m.end()
    assert m.line() == "execs uia=2 calls=5"
    assert m.total_line() == "total wall_ms=3000 execs input=3 uia=3 calls=55"


def test_no_guest_call_gives_no_execs_text():
    m = run_core.StepMeter(Clock())
    m.begin()
    m.end()
    assert m.line() == ""


def test_the_windows_table_takes_the_ms_cell():
    text = run_core.table_text("windows", [("login", "OK", "f.png", 1234, "-")])
    assert text.splitlines()[1].split("\t")[3] == "1234"


def test_table_total_line_sums_the_5th_column_and_ignores_old_rows(tmp_path):
    t = tmp_path / "steps.tsv"
    t.write_text("a\tOK\tf.png\tnote\t1250\nold\tOK\tf.png\tnote\nb\tFAIL\t\twhy\t30\nc\tOK\t\tx\tnotms\n")
    assert run_core.table_total_line(str(t)) == "total wall_ms=1280"
    c = Clock()
    m = run_core.StepMeter(c)
    m.begin()
    c.t += 1.28
    m.end()
    assert m.total_ms == 1280 and run_core.table_total_line(str(t)) == m.total_line()   # the one format
