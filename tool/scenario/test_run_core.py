# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_RUN_CORE_MODULE
# MODULE: test_run_core.py
# purpose: Behaviour of tool/scenario/run_core.py, the run machinery of the three stand harnesses: skip on a
#   failed dependency, dirty reset, the steps.tsv format (as the harnesses write it and as autobuild reads
#   its summary line), and that Android and Windows really run through it.
# input: none. output: pass/fail. sideEffects: temp files only.
# usedBy: [pytest]
# END_TEST_RUN_CORE_MODULE
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(ROOT, "tool", "android_scenario"))
sys.path.insert(0, os.path.join(ROOT, "tool", "windows"))
import run_core as R  # noqa: E402


def drive(order, plan, fails=(), **kw):
    """Run steps `order` under `plan`; the names in `fails` fail. -> (outcome, calls, skips, resets)."""
    calls, skips, resets = [], [], []

    def call(name, fn):
        calls.append(name)
        return (name not in fails), ("boom " + name if name in fails else "")

    def reset(after, passed):
        resets.append((after, sorted(passed)))

    out = R.run_steps([(n, None) for n in order], plan, call, lambda n, why: skips.append((n, why)),
                      reset=reset, **kw)
    return out, calls, skips, resets


# -- skipping on a failed dependency ----------------------------------------------------------------
def test_dependent_step_is_skipped_and_names_the_root_of_the_chain():
    plan = {"a": R.entry(), "b": R.entry(("a",)), "c": R.entry(("b",))}
    out, calls, skips, _ = drive(["a", "b", "c"], plan, fails={"a"})
    assert calls == ["a"]
    assert skips == [("b", "needs a"), ("c", "needs a")]
    assert out.status["c"] == ("skip", "a") and out.fails == [("a", "boom a")] and out.done == 0


def test_independent_step_still_runs_after_a_failure():
    plan = {"a": R.entry(), "b": R.entry(), "c": R.entry(("a",))}
    _, calls, skips, _ = drive(["a", "b", "c"], plan, fails={"a"})
    assert calls == ["a", "b"] and skips == [("c", "needs a")]


def test_a_need_outside_the_schedule_is_no_failure_unless_asked():
    plan = {"b": R.entry(("never_scheduled",), dirty=False)}
    _, calls, skips, _ = drive(["b"], plan)
    assert calls == ["b"] and skips == []
    _, calls, skips, _ = drive(["b"], plan, ignore_unscheduled=False, skip_text="needs {root} failed")
    assert calls == [] and skips == [("b", "needs never_scheduled failed")]


def test_after_attempt_step_runs_after_a_failed_attempt_not_after_a_skip():
    plan = {"cut": R.entry(("x",)), "restore": R.entry(dirty=False, always=True, after_attempt=("cut",)),
            "x": R.entry()}
    _, calls, skips, _ = drive(["x", "cut", "restore"], plan, fails={"cut"})
    assert calls == ["x", "cut", "restore"]
    _, calls, skips, _ = drive(["x", "cut", "restore"], plan, fails={"x"})
    assert calls == ["x"] and [s[0] for s in skips] == ["cut", "restore"]


def test_recover_failure_skips_the_later_recover_steps_only():
    plan = {"m1": R.entry(recover=True), "m2": R.entry(recover=True), "other": R.entry()}
    calls, skips = [], []
    out = R.run_steps([(n, None) for n in ("m1", "m2", "other")], plan,
                      lambda n, f: (calls.append(n) or n != "m1", ""), lambda n, w: skips.append((n, w)),
                      recover=lambda name: False, reset_failure="ignore")
    assert calls == ["m1", "other"] and skips == [("m2", "chat not recoverable after m1")]
    assert out.tri() == {"m1": False, "m2": None, "other": True}


# -- the reset hook between independent steps -------------------------------------------------------
def test_dirty_failure_resets_once_before_the_next_step_clean_one_does_not():
    plan = {"login": R.entry(dirty=False), "a": R.entry(("login",)), "b": R.entry(("login",), dirty=False),
            "c": R.entry(("login",), dirty=False)}
    _, _, _, resets = drive(["login", "a", "b", "c"], plan, fails={"a"}, reset_needs=("login",))
    assert resets == [("a", ["login"])]
    _, _, _, resets = drive(["login", "a", "b", "c"], plan, fails={"b"}, reset_needs=("login",))
    assert resets == []


def test_no_reset_before_the_reset_needs_passed():
    plan = {"login": R.entry(), "a": R.entry()}
    _, _, _, resets = drive(["login", "a"], plan, fails={"login"}, reset_needs=("login",))
    assert resets == []


def test_a_failed_reset_skips_every_later_step_but_the_always_ones():
    calls, skips = [], []

    def boom(after, passed):
        raise RuntimeError("no device")

    plan = {"login": R.entry(dirty=False), "a": R.entry(), "b": R.entry(), "end": R.entry(always=True)}
    out = R.run_steps([(n, None) for n in ("login", "a", "b", "end")], plan,
                      lambda n, f: (calls.append(n) or n != "a", ""), lambda n, w: skips.append((n, w)),
                      reset=boom, reset_needs=("login",))
    assert calls == ["login", "a", "end"]
    assert skips == [("b", "reset failed after a: no device")]
    assert out.fails == [("a", "")]


def test_ignore_mode_swallows_a_failed_reset_and_goes_on():
    def boom(after, passed):
        raise RuntimeError("x")

    calls = []
    plan = {"a": R.entry(), "b": R.entry()}
    R.run_steps([("a", None), ("b", None)], plan, lambda n, f: (calls.append(n) or n != "a", ""),
                lambda n, w: None, reset=boom, reset_failure="ignore")
    assert calls == ["a", "b"]


def test_room_step_resets_first_when_an_earlier_step_left_the_screen_unknown():
    plan = {"a": R.entry(dirty=False), "r": R.entry(dirty=False, room=True)}
    _, calls, _, resets = drive(["a", "r"], plan, fails={"a"})
    assert calls == ["a", "r"] and resets == [("a", [])]


# -- the steps.tsv format ---------------------------------------------------------------------------
def test_windows_table_text_is_the_format_autobuild_pulls():
    text = R.table_text("windows", [("login", "OK", "f.png", "12", "-"), ("a", "FAIL", "-", "", "bad\tthing\nhere")])
    assert text == ("step\tresult\tframe\tms\treason\n"
                    "login\tOK\tf.png\t12\t-\n"
                    "a\tFAIL\t-\t\tbad thing here\n")


def test_android_table_text_with_and_without_the_ms_column():
    rows = [["login", "OK", "capture", "a.png", "", "7", "execs uia=1 calls=1"]]
    assert R.table_text("android", rows, "# mode=m apk_sha256=s") == (
        "# mode=m apk_sha256=s\nstep\tresult\tmethod\tevidence\treason\tms\texecs\n"
        "login\tOK\tcapture\ta.png\t\t7\texecs uia=1 calls=1\n")
    assert R.table_text("android", [r[:-1] for r in rows], "# mode=m apk_sha256=s", drop=1) == (
        "# mode=m apk_sha256=s\nstep\tresult\tmethod\tevidence\treason\tms\nlogin\tOK\tcapture\ta.png\t\t7\n")
    assert R.table_text("android", [r[:-2] for r in rows], "# mode=m apk_sha256=s", drop=2) == (
        "# mode=m apk_sha256=s\nstep\tresult\tmethod\tevidence\treason\nlogin\tOK\tcapture\ta.png\t\n")


def test_a_row_of_the_wrong_width_is_refused():
    try:
        R.table_text("windows", [("a", "OK", "-")])
    except ValueError:
        return
    raise AssertionError("a short row was written")


def test_android_steps_table_goes_through_the_shared_writer_and_keeps_its_cells():
    import scenario_lib as lib
    rows = [("login", True, ["01.png", "01.xml"], ""), ("b", True, [], lib.SKIP_MARK + "no peer"),
            ("c", False, [], "needs b\tfailed\nx")]
    text = lib.steps_table(rows, "release", "abc", [5, None, 9])
    got = R.parse_table("android", text)
    assert [(r["step"], r["result"], r["evidence"], r["reason"], r["ms"]) for r in got] == [
        ("login", "OK", "01.png,01.xml", "", "5"), ("b", "SKIP", "-", "no peer", ""),
        ("c", "FAIL", "-", "needs b failed x", "9")]
    assert text.splitlines()[0] == "# mode=release apk_sha256=abc"
    assert lib.steps_table(rows, "release", "abc").splitlines()[1] == "step\tresult\tmethod\tevidence\treason"


def test_windows_scenario_writes_its_table_through_the_shared_writer(tmp_path):
    import stand_scenario as S
    sc = S.Scenario.__new__(S.Scenario)
    sc.out = str(tmp_path)
    sc.rows = [("login", "OK", "f.png"), ("a", "FAIL", "-")]
    sc.row_ms, sc.row_reason = {"login": "12"}, {"login": "-", "a": "no\tway"}
    path = sc.write_table()
    got = R.parse_table("windows", open(path, encoding="utf-8").read())
    assert [(r["step"], r["result"], r["ms"], r["reason"]) for r in got] == [
        ("login", "OK", "12", "-"), ("a", "FAIL", "", "no way")]


def test_linux_steps_row_writes_the_columns_of_the_shared_schema(tmp_path):
    tsv = tmp_path / "t.tsv"
    sh = ('. "$1/tool/linux/stand_lib.sh"; steps_row "$2" a_to_b OK /x/f.png "note\ttwo"; '
          'steps_row "$2" b_to_a FAIL "" "why"')
    subprocess.run(["bash", "-c", sh, "x", ROOT, str(tsv)], check=True, capture_output=True)
    got = R.parse_table("linux", tsv.read_text(encoding="utf-8"))
    assert got == [{"step": "a_to_b", "result": "OK", "frame": "/x/f.png", "reason": "note two"},
                   {"step": "b_to_a", "result": "FAIL", "frame": "", "reason": "why"}]
    assert tsv.read_text(encoding="utf-8") == R.table_text("linux", [
        ("a_to_b", "OK", "/x/f.png", "note two"), ("b_to_a", "FAIL", "", "why")])


# -- the summary line against the parsers of push_build ---------------------------------------------
# The two sed expressions below are the ones push_build.sh runs on the line of a stand run: the failed
# step (`step="$(printf '%s' "$sline" | sed -nE 's/.* step=([^ ]+).*/\1/p')"`) and, from the GATE line, the run
# directory of the table (`sed -n 's#.*table=.*/\(scn-[A-Za-z0-9_.-]*\)/steps\.tsv.*#\1#p'`).
def _sed(args, text):
    return subprocess.run(["sed"] + args, input=text, capture_output=True, text=True, check=True).stdout.strip()


def test_summary_line_is_read_by_the_push_build_parsers():
    line = R.summary_line(False, 3, "send_ab", "no bubble\twith tab", skipped=2, other_failed=1)
    line += " table=/var/tmp/wl-runs/scn-20260101-101010/steps.tsv"
    assert line.startswith("SCENARIO: FAIL step=send_ab no bubble with tab skipped=2 other_failed=1 table=")
    assert _sed(["-nE", r"s/.* step=([^ ]+).*/\1/p"], line) == "send_ab"
    assert _sed(["-n", r"s#.*table=.*/\(scn-[A-Za-z0-9_.-]*\)/steps\.tsv.*#\1#p"], line) == "scn-20260101-101010"
    assert not any(t.startswith("failed=") for t in line.split())   # push_build reads a failed= token as a step name
    ok = R.summary_line(True, 9)
    assert ok == "SCENARIO: OK steps=9"


def test_android_summary_line_forms_are_unchanged():
    kw = dict(extra="mode=release apk=abc")
    assert R.summary_line(True, 4, "", ran=4, **kw) == "SCENARIO: OK steps=4/4 mode=release apk=abc"
    assert R.summary_line(False, 2, "", ran=4, failed_names=["x", "y"], **kw) == \
        "SCENARIO: FAIL step=x steps=2/4 mode=release apk=abc failed=x,y"
    assert R.summary_line(False, 0, "", skipped=2, ran=0, **kw) == \
        "SCENARIO: FAIL step=none-ran steps=0/0 mode=release apk=abc skipped=2 failed=none-ran"


# -- the harnesses run through it, and the tables read as data --------------------------------------
def test_windows_run_steps_is_the_shared_engine():
    import stand_scenario as S
    seen = []
    orig = R.run_steps
    R.run_steps = lambda *a, **k: seen.append(1) or orig(*a, **k)
    try:
        res = S.run_steps([("keep_awake", lambda: None)])
    finally:
        R.run_steps = orig
    assert seen == [1] and tuple(res) == (True, 1, "", "")


def test_android_run_plan_is_the_shared_engine():
    import scenario_lib as lib
    seen = []
    orig = R.run_steps
    R.run_steps = lambda *a, **k: seen.append(1) or orig(*a, **k)
    try:
        got = lib.run_plan([dict(name="a", fn=None, needs=[])], lambda n, f: True, lambda n, w: None)
    finally:
        R.run_steps = orig
    assert seen == [1] and got == {"a": True}


def test_dependency_tables_are_printed_as_data_by_the_cli():
    for platform, probe in (("windows", "login"), ("android", "accept_invite")):
        out = subprocess.run([sys.executable, os.path.join(HERE, "run_core.py"), "deps", platform],
                             capture_output=True, text=True, check=True).stdout
        rows = {ln.split("\t")[0]: ln.split("\t") for ln in out.splitlines()}
        assert probe in rows and len(rows[probe]) == 3 and rows[probe][1] != "", platform
    win = {ln.split("\t")[0]: ln.split("\t") for ln in subprocess.run(
        [sys.executable, os.path.join(HERE, "run_core.py"), "deps", "windows"],
        capture_output=True, text=True, check=True).stdout.splitlines()}
    assert win["login"][1] == "reset_app,stand_reach" and win["b_join"][2] == "0"
    lin = subprocess.run([sys.executable, os.path.join(HERE, "run_core.py"), "deps", "linux"],
                         capture_output=True, text=True)
    assert lin.returncode != 0 and "fail-fast" in lin.stderr


# -- the shared name list ---------------------------------------------------------------------------
def test_core_step_names_exist_in_the_windows_and_android_tables():
    import json
    import stand_scenario as S
    sys.path.insert(0, os.path.join(ROOT, "tool", "android_scenario"))
    import scenario
    shared = json.load(open(os.path.join(HERE, "core_steps.json"), encoding="utf-8"))
    st = type("Stub", (), {})()
    st.peer_env = {}
    for attr in dir(scenario.Runner):
        if attr.startswith("s_") or attr == "recover_media_chat":
            setattr(st, attr, lambda *a, **k: None)
    st.media_plan = lambda: []
    st.logcat_on_fail = lambda name, fn: fn
    android = {x["name"] for x in scenario.Runner.plan(st)}
    seen = set()
    for step in shared["steps"]:
        assert step["name"] not in seen
        seen.add(step["name"])
        pn = step["platform_names"]
        if "windows" in pn:
            assert pn["windows"] in S.STEPS, step
        if "android" in pn:
            assert pn["android"] in android, step
        assert set(pn) <= {"linux", "windows", "android"}


# -- pacing budget guard (autobuild band) --------------------------------------------
def test_table_total_ms_reads_named_ms_column_android_layout():
    # Android/Windows layout: header with ms column, rows may carry extra columns (execs) after it.
    t = "# mode=release apk_sha256=abc\nstep\tresult\tmethod\tevidence\treason\tms\texecs\n"
    t += "a\tOK\tm\t-\t-\t100\t-\n"
    t += "b\tFAIL\tm\t-\t-\t250\texecs input=1 calls=1\n"
    t += "c\tSKIP\tm\t-\t-\t0\t-\n"
    path = os.path.join(os.path.dirname(__file__), "_tmp_pacing.tsv")
    try:
        with open(path, "w", encoding="utf-8") as f:
            f.write(t)
        assert R.table_total_ms(path) == 350
        assert R.table_total_line(path) == "total wall_ms=350"
    finally:
        try: os.remove(path)
        except OSError: pass


def test_pacing_budget_red_on_over_budget_and_green_under():
    t = "step\tresult\tmethod\tevidence\treason\tms\nx\tOK\tm\t-\t-\t2361075\n"
    path = os.path.join(os.path.dirname(__file__), "_tmp_pace2.tsv")
    try:
        with open(path, "w", encoding="utf-8") as f:
            f.write(t)
        ok, total, budget = R.pacing_budget(path, 2_100_000)
        assert (ok, total, budget) == (False, 2361075, 2_100_000)
        ok2, total2, budget2 = R.pacing_budget(path, 2_400_000)
        assert ok2 is True and total2 == 2361075
    finally:
        try: os.remove(path)
        except OSError: pass


def test_pacing_budget_pinned_fixtures():
    pin = "/var/tmp/scenario/spare-runs/pin-2304-pacing"
    a = os.path.join(pin, "steps-pinned-173941.tsv")
    b = os.path.join(pin, "steps-pinned-165958.tsv")
    if not (os.path.exists(a) and os.path.exists(b)):
        return  # fixture only on the dev box
    ok_a, total_a, _ = R.pacing_budget(a, 2_100_000)
    ok_b, total_b, _ = R.pacing_budget(b, 2_100_000)
    assert ok_a is True and total_a == 1_120_025
    assert ok_b is True and total_b == 695_546


# -- pacing budget guard (autobuild band wall-ms sum) ------------------------------------------
def test_table_total_ms_reads_named_ms_column_android_layout():
    # Android/Windows layout: header with ms column, rows may carry extra columns (execs) after it.
    t = "# mode=release apk_sha256=abc\nstep\tresult\tmethod\tevidence\treason\tms\texecs\n"
    t += "a\tOK\tm\t-\t-\t100\t-\n"
    t += "b\tFAIL\tm\t-\t-\t250\texecs input=1 calls=1\n"
    t += "c\tSKIP\tm\t-\t-\t0\t-\n"
    path = os.path.join(os.path.dirname(__file__), "_tmp_pacing.tsv")
    try:
        with open(path, "w", encoding="utf-8") as f:
            f.write(t)
        assert R.table_total_ms(path) == 350
        assert R.table_total_line(path) == "total wall_ms=350"
    finally:
        try: os.remove(path)
        except OSError: pass


def test_pacing_budget_red_on_over_budget_and_green_under():
    t = "step\tresult\tmethod\tevidence\treason\tms\nx\tOK\tm\t-\t-\t2361075\n"
    path = os.path.join(os.path.dirname(__file__), "_tmp_pace2.tsv")
    try:
        with open(path, "w", encoding="utf-8") as f:
            f.write(t)
        ok, total, budget = R.pacing_budget(path, 2_100_000)
        assert (ok, total, budget) == (False, 2361075, 2_100_000)
        ok2, total2, budget2 = R.pacing_budget(path, 2_400_000)
        assert ok2 is True and total2 == 2361075
    finally:
        try: os.remove(path)
        except OSError: pass


def test_pacing_budget_pinned_fixtures():
    pin = os.environ.get("BC_PACING_PIN_DIR", "")
    if not pin:
        return  # pinned fixture check: set BC_PACING_PIN_DIR to a dir with the two steps.tsv files
    a = os.path.join(pin, "steps-pinned-173941.tsv")
    b = os.path.join(pin, "steps-pinned-165958.tsv")
    if not (os.path.exists(a) and os.path.exists(b)):
        return
    ok_a, total_a, _ = R.pacing_budget(a, 2_100_000)
    ok_b, total_b, _ = R.pacing_budget(b, 2_100_000)
    assert ok_a is True and total_a == 1_120_025
    assert ok_b is True and total_b == 695_546


# -- settle tail of a screen wait ------------------------------------------------------------------
def test_settle_tail_cut_after_two_clean_polls():
    # The goal was reached at t=100 and the tail runs to 110: two dialog-free reads stop it early
    # instead of burning the whole tail, which is the fixed cost the cold start paid every run.
    assert R.settle_tail(0, False, 100, 110) is True
    assert R.settle_tail(1, False, 102, 110) is True
    assert R.settle_tail(2, False, 104, 110) is False
    # Falsification: with the same clock the uncut rule (clean_needed above the polls seen) keeps
    # polling, so the assertion above really reads the counter and not the clock.
    assert R.settle_tail(2, False, 104, 110, clean_needed=3) is True


def test_settle_tail_kept_while_a_dialog_is_due():
    # A push-unavailable dialog or a permission prompt seen at any poll keeps the tail to its end:
    # it is exactly the late dialog the tail exists for, so a clean count must not cut it.
    assert R.settle_tail(5, True, 104, 110) is True
    # Falsification: the same counters without the dialog flag are cut, so the flag is what keeps it.
    assert R.settle_tail(5, False, 104, 110) is False


def test_settle_tail_over_or_never_set():
    assert R.settle_tail(0, False, 110, 110) is False  # the tail's own end
    assert R.settle_tail(0, False, 111, 110) is False  # past it
    assert R.settle_tail(0, False, 100, None) is False  # no tail: the goal wait is over
    assert R.settle_tail(0, False, 100, 0) is False
