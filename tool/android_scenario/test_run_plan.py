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


class ResetAfterFailureTests(unittest.TestCase):
    def test_dirty_failure_resets_once_before_next_step(self):
        events = []
        h = Harness({"a": False})
        h.run_orig = h.run
        h.run = lambda n, fn: (events.append("run " + n), h.run_orig(n, fn))[1]
        h.reset = lambda: events.append("reset")
        h.go([e("login"), e("a", ["login"], dirty=True), e("b", ["login"])])
        self.assertEqual(events, ["run login", "run a", "reset", "run b"])

    def test_non_dirty_failure_does_not_reset(self):
        h = Harness({"a": False})
        h.go([e("login"), e("a", ["login"]), e("b", ["login"])])
        self.assertEqual(h.resets, 0)

    def test_passing_step_does_not_reset(self):
        h = Harness({})
        h.go([e("a"), e("b")])
        self.assertEqual(h.resets, 0)

    def test_skipped_step_does_not_reset(self):
        h = Harness({"a": False})
        h.go([e("a"), e("b", ["a"], dirty=True)])
        self.assertEqual(h.resets, 0)  # b is skipped, not failed

    def test_recover_failure_calls_recover_not_reset(self):
        h = Harness({"m": False})
        got = []
        lib.run_plan([e("m", recover=True)], h.run, h.skip, h.reset,
                     recover=lambda n: got.append(n) or True)
        self.assertEqual((got, h.resets), (["m"], 0))

    def test_dirty_still_resets(self):
        h = Harness({"a": False})
        h.go([e("a", dirty=True)])
        self.assertEqual(h.resets, 1)

    def test_reset_exception_is_swallowed(self):
        h = Harness({"a": False})
        h.reset = lambda: 1 / 0
        self.assertEqual(h.go([e("a", dirty=True), e("b")]), {"a": False, "b": True})

    def test_real_plan_marks_filter_leaving_steps_dirty(self):
        import scenario
        st = type("Stub", (), {})()
        st.peer_env = {}
        for attr in dir(scenario.Runner):
            if attr.startswith("s_") or attr == "recover_media_chat":
                setattr(st, attr, lambda *a, **k: None)
        st.media_plan = lambda: []
        st.logcat_on_fail = lambda name, fn: fn
        plan = scenario.Runner.plan(st)
        dirty = {x["name"]: bool(x.get("dirty")) for x in plan}
        for n in ("accept_invite", "new_room_phone_accepts",
                  "new_room_creator_first_phone_decrypts", "new_room_creator_first_third_decrypts"):
            self.assertTrue(dirty[n], n)
        for n in ("encrypted_phone_to_peer", "reaction_wire_encrypted_only", "net_cut"):
            if n in dirty:
                self.assertFalse(dirty[n], n)
        self.assertIn("reaction_wire_encrypted_only", dirty)


class SHomeTests(unittest.TestCase):
    def test_s_home_clears_invites_filter_after_relaunch(self):
        import scenario
        from test_invite_accept import FakeDev, FILTERED, UNFILTERED
        here = os.path.dirname(os.path.abspath(__file__))
        with open(os.path.join(here, "testdata", "invites-filter-scrolled-real.xml"), encoding="utf-8") as f:
            scrolled = f.read()
        # first dump: s_home's chat-list check; then clear_invites_filter's own dumps
        dev = FakeDev(scrolled, scrolled, FILTERED, FILTERED, UNFILTERED)

        class Stub:
            pass
        st = Stub()
        st.dev = dev
        st.s_relaunch = lambda: (True, "after-relaunch", "")
        ok, name, note = scenario.Runner.s_home(st, "step_x", lambda s: None)
        self.assertEqual((ok, name), (True, "after-relaunch"))
        self.assertIn("cleared", note)
        self.assertEqual(dev.taps, ["Прокрутить наверх", "Все"])



if __name__ == "__main__":
    unittest.main()
