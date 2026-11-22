"""Offline tests of the dependency-driven step runner (scenario_lib.run_plan)."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402


class Harness:
    def __init__(self, results):
        self.results, self.ran, self.rows, self.resets = results, [], [], 0

    def run(self, name, fn):
        self.ran.append(name)
        ok = self.results.get(name, True)
        self.rows.append((name, ok, [], "" if ok else "boom"))
        return ok

    def skip(self, name, why):
        self.rows.append((name, False, [], "skipped: " + why))

    def reset(self):
        self.resets += 1

    def go(self, plan):
        return lib.run_plan(plan, self.run, self.skip, self.reset)


def e(name, needs=(), **kw):
    return dict(name=name, fn=None, needs=list(needs), **kw)


class RunPlanTests(unittest.TestCase):
    def test_independent_step_runs_after_failure(self):
        h = Harness({"a": False})
        h.go([e("login"), e("a", ["login"]), e("b", ["login"])])
        self.assertEqual(h.ran, ["login", "a", "b"])

    def test_dependent_step_skipped_with_reason(self):
        h = Harness({"a": False})
        h.go([e("login"), e("a", ["login"]), e("c", ["a"])])
        self.assertEqual(h.ran, ["login", "a"])
        self.assertEqual(h.rows[-1], ("c", False, [], "skipped: needs a failed"))

    def test_transitive_skip_names_root(self):
        h = Harness({"a": False})
        h.go([e("a"), e("c", ["a"]), e("d", ["c"])])
        self.assertEqual(h.rows[-1][3], "skipped: needs a failed")

    def test_login_failure_skips_all_session_steps(self):
        h = Harness({"login": False})
        h.go([e("login"), e("x", ["login"]), e("y", ["login"])])
        self.assertEqual(h.ran, ["login"])

    def test_cleanup_runs_when_attempted_even_if_failed(self):
        h = Harness({"cut": False})
        h.go([e("cut"), e("restore", cleanup_for="cut")])
        self.assertEqual(h.ran, ["cut", "restore"])
        h2 = Harness({"login": False})
        h2.go([e("login"), e("cut", ["login"]), e("restore", cleanup_for="cut")])
        self.assertEqual(h2.ran, ["login"])

    def test_dirty_failure_resets_before_next_step(self):
        h = Harness({"crash": False})
        h.go([e("crash", dirty=True), e("other")])
        self.assertEqual(h.resets, 1)
        h = Harness({"plain": False})
        h.go([e("plain"), e("other")])
        self.assertEqual(h.resets, 0)

    def test_summary_line_counts(self):
        h = Harness({"a": False})
        h.go([e("login"), e("a", ["login"]), e("b", ["login"]), e("c", ["a"])])
        line = lib.final_line(h.rows, "release", "sha")
        self.assertEqual(
            line, "SCENARIO: FAIL step=a steps=2/4 mode=release apk=sha failed=a,c")


if __name__ == "__main__":
    unittest.main()
