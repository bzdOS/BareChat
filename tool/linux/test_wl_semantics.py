#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Behaviour tests of wl_semantics.py on fake node lists (no bus needed)."""
import io
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wl_semantics as s

NODES = [
    {"role": "text", "name": "Имя пользователя", "description": "", "x": 10, "y": 20, "w": 200, "h": 30},
    {"role": "push button", "name": "Войти", "description": "Sign In button", "x": 50, "y": 300, "w": 100, "h": 40},
    {"role": "label", "name": "Видео wl-vid-1.mp4", "description": "", "x": 5, "y": 5, "w": 9, "h": 9},
]


def run(argv, nodes=NODES, performer=None):
    out = io.StringIO()
    rc = s.main(argv, reader=lambda pid, **kw: nodes, out=out, performer=performer)
    return rc, out.getvalue()


# nodes as collect(match=...) returns them for act / field: action names and the Text content
ANODES = [
    {"role": "label", "name": "Прикрепить файл", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
     "actions": [], "text": None},
    {"role": "push button", "name": "Прикрепить файл", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
     "actions": ["Focus", "Tap"], "text": None},
    {"role": "text", "name": "Сообщение...", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
     "actions": ["Tap", "DidGainAccessibilityFocus", "Focus"], "text": "Привет, мир"},
    {"role": "text", "name": "Только фокус", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
     "actions": ["LongPress", "Focus"], "text": ""},
    {"role": "push button", "name": "Нечто", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
     "actions": ["LongPress", "ScrollUp"], "text": None},
    {"role": "push button", "name": "Выключено", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
     "actions": [], "text": None},
]


class Recorder:
    def __init__(self, result=True):
        self.calls, self.result = [], result

    def __call__(self, node, index):
        self.calls.append((node["name"], index))
        return self.result


def boom(pid, **kw):
    raise s.Unavailable("no accessibility bus: boom")


class T(unittest.TestCase):
    def test_has_hit(self):
        rc, out = run(["has", "войти", "имя пользователя"])
        self.assertEqual(rc, 0)
        self.assertEqual(len(out.strip().splitlines()), 2)

    def test_has_miss_when_one_needle_missing(self):
        self.assertEqual(run(["has", "войти", "нет такого"])[0], 1)

    def test_has_case_insensitive(self):
        self.assertEqual(run(["has", "ВИДЕО WL-VID-1"])[0], 0)

    def test_has_matches_description(self):
        self.assertEqual(run(["has", "sign in"])[0], 0)

    def test_has_regex(self):
        self.assertEqual(run(["has", "--regex", "вход|войти"])[0], 0)
        self.assertEqual(run(["has", "--regex", "^zzz|qqq"])[0], 1)

    def test_has_role_filters_nodes(self):
        # the portal chooser's check box "Open files read-only" must not satisfy an Open BUTTON needle
        nodes = [{"role": "check box", "name": "Open files read-only", "description": ""},
                 {"role": "push button", "name": "Cancel", "description": ""},
                 {"role": "file chooser", "name": "pick", "description": ""}]
        self.assertEqual(run(["has", "--regex", "^open"], nodes)[0], 0)
        self.assertEqual(run(["has", "--regex", "--role", "push button", "^open"], nodes)[0], 1)
        self.assertEqual(run(["has", "--regex", "--role", "push button", "^cancel"], nodes)[0], 0)
        self.assertEqual(run(["has", "--regex", "--role", "file chooser", "^"], nodes)[0], 0)
        self.assertEqual(run(["has", "--regex", "--role", "file chooser", "^"], nodes[:2])[0], 1)

    def test_has_on_captured_wayland_chooser_tree(self):
        # captured 05.12 from xdg-desktop-portal-gtk under headless and nested sway 1.9 (file_picker's OpenFile, no accept_label)
        n = lambda role, name: {"role": role, "name": name, "description": ""}
        tree = [n("file chooser", "pick"), n("push button", "Select"), n("push button", "Cancel"),
                n("file chooser", "File Chooser Widget"), n("check box", "Open files read-only")]
        btn = ["has", "--regex", "--role", "push button", "^(отмена|cancel)\\b", "^(открыть|open|выбрать|select)\\b"]
        self.assertEqual(run(btn, tree)[0], 0)
        self.assertEqual(run(btn, [t for t in tree if t["name"] != "Select"])[0], 1)
        self.assertEqual(run(["has", "--regex", "--role", "file chooser", "^"], tree)[0], 0)

    def test_find_coords(self):
        rc, out = run(["find", "Войти"])
        self.assertEqual((rc, out.strip()), (0, "50 300 100 40"))
        self.assertEqual(run(["find", "nothing"])[0], 1)

    def test_find_without_rect_is_rc3(self):
        nodes = [{"role": "text", "name": "x", "description": "", "x": -1, "y": -1, "w": -1, "h": -1}]
        rc, out = run(["find", "x"], nodes)
        self.assertEqual((rc, out.strip()), (3, "NORECT x"))

    def test_text_lists_names_and_descriptions(self):
        rc, out = run(["text"])
        self.assertEqual(rc, 0)
        self.assertIn("Sign In button", out.splitlines())
        self.assertIn("Войти", out.splitlines())

    def test_dump_one_json_line_per_node(self):
        rc, out = run(["dump"])
        lines = out.strip().splitlines()
        self.assertEqual((rc, len(lines)), (0, 3))
        self.assertEqual(json.loads(lines[1])["name"], "Войти")

    def test_unavailable_exit_2(self):
        for cmd in (["dump"], ["has", "x"], ["find", "x"]):
            out = io.StringIO()
            rc = s.main(cmd, reader=boom, out=out)
            self.assertEqual(rc, 2)
            self.assertTrue(out.getvalue().startswith("UNAVAILABLE "))
            self.assertEqual(len(out.getvalue().strip().splitlines()), 1)

    def test_collect_raises_unavailable_when_bus_call_raises(self):
        class Bad:
            def init(self):
                raise RuntimeError("no bus")
        with self.assertRaises(s.Unavailable):
            s.collect(atspi=Bad())

    # ---- act ----
    def test_act_runs_tap_skipping_a_matching_node_without_actions(self):
        rec = Recorder()
        rc, out = run(["act", "--regex", "^прикрепить"], ANODES, rec)
        # the first match is a label with no action: skipped; the button's Tap (index 1, after Focus) is run
        self.assertEqual((rc, rec.calls, out.strip()), (0, [("Прикрепить файл", 1)], "ACTED Tap"))

    def test_act_role_filter(self):
        rec = Recorder()
        self.assertEqual(run(["act", "--role", "label", "прикрепить"], ANODES, rec)[0], 1)  # label has no action
        self.assertEqual(rec.calls, [])
        self.assertEqual(run(["act", "--role", "text", "--regex", "^сообщение"], ANODES, rec)[0], 0)
        self.assertEqual(rec.calls, [("Сообщение...", 0)])

    def test_act_falls_back_to_focus_then_first_action(self):
        rec = Recorder()
        rc, out = run(["act", "только фокус"], ANODES, rec)
        self.assertEqual((rc, rec.calls, out.strip()), (0, [("Только фокус", 1)], "ACTED Focus"))
        rec = Recorder()
        rc, out = run(["act", "нечто"], ANODES, rec)
        self.assertEqual((rc, rec.calls, out.strip()), (0, [("Нечто", 0)], "ACTED LongPress"))

    def test_act_miss_is_rc1_and_runs_nothing(self):
        rec = Recorder()
        self.assertEqual(run(["act", "нет такого"], ANODES, rec)[0], 1)
        self.assertEqual(rec.calls, [])

    def test_act_node_without_action_is_rc1(self):
        rec = Recorder()
        self.assertEqual(run(["act", "выключено"], ANODES, rec)[0], 1)
        self.assertEqual(rec.calls, [])

    def test_act_refused_by_the_app_is_rc1(self):
        rc, out = run(["act", "прикрепить"], ANODES, Recorder(result=False))
        self.assertEqual((rc, out), (1, ""))

    def test_act_unavailable_on_bus_error_is_rc2(self):
        out = io.StringIO()
        rc = s.main(["act", "x"], reader=boom, out=out, performer=Recorder())
        self.assertEqual(rc, 2)
        self.assertTrue(out.getvalue().startswith("UNAVAILABLE "))

    def test_act_unavailable_when_the_action_call_raises(self):
        def gone(node, index):
            raise RuntimeError("app went away")
        rc, out = run(["act", "прикрепить"], ANODES, gone)
        self.assertEqual(rc, 2)
        self.assertTrue(out.startswith("UNAVAILABLE "))

    def test_act_without_needle_is_usage(self):
        self.assertEqual(run(["act"], ANODES, Recorder())[0], 64)

    def test_act_asks_the_reader_for_matching_nodes_only(self):
        seen = {}

        def reader(pid, **kw):
            seen["match"] = kw.get("match")
            return ANODES
        s.main(["act", "--regex", "--role", "text", "^сообщение"], reader=reader, out=io.StringIO(), performer=Recorder())
        m = seen["match"]
        self.assertTrue(m({"role": "text", "name": "Сообщение...", "description": ""}))
        self.assertFalse(m({"role": "push button", "name": "Сообщение...", "description": ""}))
        self.assertFalse(m({"role": "text", "name": "Имя", "description": ""}))

    def test_pick_action(self):
        self.assertIsNone(s.pick_action([]))
        self.assertIsNone(s.pick_action(None))
        self.assertEqual(s.pick_action(["Focus", "Click"]), 1)
        self.assertEqual(s.pick_action(["Focus", "Tap"]), 1)
        self.assertEqual(s.pick_action(["Zoom", "Focus"]), 1)
        self.assertEqual(s.pick_action(["Zoom", "Pan"]), 0)

    # ---- field ----
    def test_field_prints_the_text_of_the_matching_text_node(self):
        rc, out = run(["field", "--regex", "^сообщение"], ANODES)
        self.assertEqual((rc, out), (0, "Привет, мир\n"))

    def test_field_skips_a_matching_node_without_text_interface(self):
        # the button of the same name has no Text interface (text is None): not an answer
        self.assertEqual(run(["field", "прикрепить"], ANODES)[0], 1)

    def test_field_empty_text_is_rc0_and_empty_line(self):
        self.assertEqual(run(["field", "только фокус"], ANODES), (0, "\n"))

    def test_field_miss_and_role(self):
        self.assertEqual(run(["field", "нет такого"], ANODES)[0], 1)
        self.assertEqual(run(["field", "--role", "push button", "сообщение"], ANODES)[0], 1)

    def test_field_unavailable_exit_2(self):
        out = io.StringIO()
        self.assertEqual(s.main(["field", "x"], reader=boom, out=out), 2)
        self.assertTrue(out.getvalue().startswith("UNAVAILABLE "))

    def test_act_miss_prints_one_reason_line_with_the_role_seen(self):
        # the node exists with another role: the reason names that role, so a wrong --role is visible
        err = io.StringIO()
        old, sys.stderr = sys.stderr, err
        try:
            rc, _ = run(["act", "--regex", "--role", "radio button", "^прикрепить файл"], ANODES, performer=Recorder())
        finally:
            sys.stderr = old
        self.assertEqual(rc, 1)
        lines = err.getvalue().splitlines()
        self.assertEqual(len(lines), 1)
        self.assertIn("role='push button'", lines[0])
        self.assertIn("'Tap'", lines[0])

    def test_act_miss_without_any_match_says_so(self):
        err = io.StringIO()
        old, sys.stderr = sys.stderr, err
        try:
            rc, _ = run(["act", "--regex", "^нет такого"], ANODES, performer=Recorder())
        finally:
            sys.stderr = old
        self.assertEqual(rc, 1)
        self.assertIn("no node of 6 matches", err.getvalue())

    def test_session_bus_of_missing_pid_is_none(self):
        self.assertIsNone(s.session_bus_of_pid(999999999))


class FakeAcc:
    """An accessible of a fake registry: a name, a pid, children; every node is showing."""
    def __init__(self, name, pid=0, role="frame", kids=(), focused=False):
        self.name, self.pid, self.role, self.kids, self.focused = name, pid, role, list(kids), focused

    def get_name(self): return self.name
    def get_process_id(self): return self.pid
    def get_role_name(self): return self.role
    def get_description(self): return ""
    def get_child_count(self): return len(self.kids)
    def get_child_at_index(self, i): return self.kids[i]
    def get_component_iface(self): return None

    def get_state_set(self):
        focused = self.focused

        class SS:
            def contains(self, st): return st == 1 or (st == 2 and focused)
        return SS()


class FakeAtspi:
    class StateType:
        SHOWING = 1
        FOCUSED = 2

    def __init__(self, apps): self.apps = apps
    def init(self): pass
    def set_timeout(self, a, b): pass
    def get_desktop(self, i): return FakeAcc("desktop", kids=self.apps)


def registry():
    app = FakeAcc("barechat", 100, kids=[FakeAcc("Cancel upload", 100, "push button")])
    portal = FakeAcc("xdg-desktop-portal-gtk", 200, kids=[
        FakeAcc("Cancel", 200, "push button"), FakeAcc("Open", 200, "push button")])
    return FakeAtspi([app, portal])


class FlakyAtspi(FakeAtspi):
    """A registry that lists the app only from the n-th get_desktop call on (n=0: never)."""
    def __init__(self, apps, appear_at):
        super().__init__(apps); self.appear_at, self.calls = appear_at, 0

    def get_desktop(self, i):
        self.calls += 1
        listed = self.appear_at and self.calls >= self.appear_at
        return FakeAcc("desktop", kids=self.apps if listed else [])


class RegistryWaitTests(unittest.TestCase):
    def setUp(self):
        self.slept, self.now = [], [0.0]

    def sleep(self, d):
        self.slept.append(d); self.now[0] += d

    def collect(self, atspi, **kw):
        return s.collect(atspi=atspi, sleep=self.sleep, clock=lambda: self.now[0], **kw)

    def test_registry_briefly_missing_the_app_is_retried_then_read(self):
        reg = FlakyAtspi([FakeAcc("barechat", os.getpid(), kids=[FakeAcc("Hi", os.getpid())])], appear_at=3)
        got = [n["name"] for n in self.collect(reg, pid=os.getpid(), wait=5)]
        self.assertEqual(got, ["barechat", "Hi"])
        self.assertEqual(len(self.slept), 2)

    def test_permanently_missing_live_process_fails_after_the_bound_with_reason(self):
        reg = FlakyAtspi([FakeAcc("barechat", os.getpid())], appear_at=0)
        with self.assertRaises(s.Unavailable) as cm:
            self.collect(reg, pid=os.getpid(), wait=2)
        msg = str(cm.exception)
        self.assertIn("no accessibility application pid %d" % os.getpid(), msg)
        self.assertIn("process runs but the registry does not list it", msg)
        self.assertGreaterEqual(sum(self.slept), 2)

    def test_missing_app_message_carries_a_registry_snapshot(self):
        pid = os.getpid()
        reg = FakeAtspi([FakeAcc("portal", 200), FakeAcc("", 300), FakeAcc("noPid", -1)])
        with self.assertRaises(s.Unavailable) as cm:
            self.collect(reg, pid=pid, wait=1)
        msg = str(cm.exception)
        state, threads = s.proc_state(pid)
        self.assertTrue(msg.endswith(
            "; registry listed 3 apps: portal(200), ?(300), noPid(?); pid state=%s threads=%s; reads=3"
            % (state, threads)), msg)
        self.assertNotIn("unreadable", msg)
        self.assertLess(len(msg), 400)

    def test_empty_registry_snapshot_and_cap_of_twelve(self):
        pid = os.getpid()
        with self.assertRaises(s.Unavailable) as cm:
            self.collect(FakeAtspi([]), pid=pid, wait=0)
        self.assertIn("; registry listed 0 apps; pid state=", str(cm.exception))
        self.assertTrue(str(cm.exception).endswith("; reads=1"))
        many = FakeAtspi([FakeAcc("a%d" % i, 10 + i) for i in range(15)])
        with self.assertRaises(s.Unavailable) as cm:
            self.collect(many, pid=pid, wait=0)
        msg = str(cm.exception)
        self.assertIn("registry listed 15 apps: a0(10), ", msg)
        self.assertIn("a11(21) +3 more;", msg)
        self.assertNotIn("a12(", msg)

    def test_unreadable_proc_status_is_named(self):
        self.assertEqual(s.proc_state(2 ** 22 + 12345), ("unreadable", "unreadable"))

    def test_dead_process_fails_at_once_naming_the_dead_process(self):
        reg = FlakyAtspi([FakeAcc("barechat", 2 ** 22 + 12345)], appear_at=0)
        with self.assertRaises(s.Unavailable) as cm:
            self.collect(reg, pid=2 ** 22 + 12345, wait=30)
        self.assertIn("process is not running", str(cm.exception))
        self.assertEqual(self.slept, [])

    def test_pid_picks_the_current_instance_not_a_stale_one(self):
        old = FakeAcc("barechat", 111, kids=[FakeAcc("old", 111)])
        new = FakeAcc("barechat", os.getpid(), kids=[FakeAcc("new", os.getpid())])
        got = [n["name"] for n in self.collect(FakeAtspi([old, new]), pid=os.getpid(), wait=0)]
        self.assertEqual(got, ["barechat", "new"])


class HiddenAcc(FakeAcc):
    """A node that is neither SHOWING nor VISIBLE (an offscreen bubble); every child-count ask is counted."""
    asked = 0

    def get_child_count(self):
        HiddenAcc.asked += 1
        return len(self.kids)

    def get_state_set(self):
        class SS:
            def contains(self, st): return False
        return SS()


class PruneTests(unittest.TestCase):
    def read(self, n_hidden, prune=True):
        HiddenAcc.asked = 0
        deep = lambda: HiddenAcc("bubble", 100, kids=[HiddenAcc("inner", 100, kids=[HiddenAcc("leaf", 100)])])
        app = FakeAcc("barechat", 100, kids=[FakeAcc("composer", 100, "text")] + [deep() for _ in range(n_hidden)])
        old = os.environ.get("WL_SEMANTICS_PRUNE")
        os.environ["WL_SEMANTICS_PRUNE"] = "1" if prune else "0"
        try:
            names = [n["name"] for n in s.collect(atspi=FakeAtspi([app]), wait=0)]
        finally:
            if old is None: os.environ.pop("WL_SEMANTICS_PRUNE", None)
            else: os.environ["WL_SEMANTICS_PRUNE"] = old
        return names, HiddenAcc.asked

    def test_growing_hidden_tree_costs_one_ask_per_hidden_branch_not_per_node(self):
        for n in (5, 50, 500):
            names, asked = self.read(n)
            self.assertEqual(names, ["barechat", "composer"])
            self.assertEqual(asked, 0, "a hidden branch must not even be asked for its children (n=%d)" % n)

    def test_unpruned_read_grows_with_every_hidden_node(self):
        _, asked = self.read(50, prune=False)
        self.assertEqual(asked, 50 * 3)

    def test_application_root_without_showing_state_is_still_walked(self):
        HiddenAcc.asked = 0
        app = HiddenAcc("barechat", 100, kids=[FakeAcc("composer", 100, "text")])
        names = [n["name"] for n in s.collect(atspi=FakeAtspi([app]), wait=0)]
        self.assertIn("composer", names)

    def test_showing_nodes_under_a_showing_parent_are_all_read(self):
        app = FakeAcc("barechat", 100, kids=[FakeAcc("a", 100, kids=[FakeAcc("b", 100)])])
        self.assertEqual([n["name"] for n in s.collect(atspi=FakeAtspi([app]), wait=0)], ["barechat", "a", "b"])


class StateFailAcc(FakeAcc):
    """A node whose state set cannot be read (a D-Bus call that never answers)."""
    def get_state_set(self):
        raise RuntimeError("dbind timeout")


class PruneSafetyTests(unittest.TestCase):
    def test_node_whose_state_ask_fails_is_walked_not_pruned(self):
        app = FakeAcc("barechat", 100, kids=[StateFailAcc("socket", 100, kids=[FakeAcc("Sign in", 100)])])
        names = [n["name"] for n in s.collect(atspi=FakeAtspi([app]), wait=0)]
        self.assertIn("Sign in", names)

    def test_hidden_container_above_all_content_is_read_again_unpruned(self):
        # the GTK window reports neither SHOWING nor VISIBLE, the semantics tree under it does
        app = FakeAcc("barechat", 100, kids=[HiddenAcc("", 100, kids=[FakeAcc("Homeserver", 100, "text")])])
        names = [n["name"] for n in s.collect(atspi=FakeAtspi([app]), wait=0)]
        self.assertIn("Homeserver", names)

    def setUp(self):
        self._old = os.environ.get("WL_SEMANTICS_PRUNE")
        os.environ["WL_SEMANTICS_PRUNE"] = "1"

    def tearDown(self):
        if self._old is None: os.environ.pop("WL_SEMANTICS_PRUNE", None)
        else: os.environ["WL_SEMANTICS_PRUNE"] = self._old

    def test_pruning_still_drops_hidden_bubbles_when_content_is_found(self):
        HiddenAcc.asked = 0
        app = FakeAcc("barechat", 100, kids=[FakeAcc("composer", 100, "text"), HiddenAcc("bubble", 100, kids=[HiddenAcc("leaf", 100)])])
        names = [n["name"] for n in s.collect(atspi=FakeAtspi([app]), wait=0)]
        self.assertEqual(names, ["barechat", "composer"])
        self.assertEqual(HiddenAcc.asked, 0)


class PruneDefaultTests(unittest.TestCase):
    """The default read never prunes: a named window above a hidden panel that holds the login form."""
    def tree(self):
        return FakeAcc("barechat", 100, kids=[FakeAcc("BareChat", 100, kids=[
            HiddenAcc("", 100, kids=[FakeAcc("Вход в BareChat", 100), FakeAcc("Имя пользователя", 100, "text")])])])

    def test_default_read_keeps_content_under_a_hidden_panel(self):
        old = os.environ.pop("WL_SEMANTICS_PRUNE", None)
        try:
            names = [n["name"] for n in s.collect(atspi=FakeAtspi([self.tree()]), wait=0)]
        finally:
            if old is not None: os.environ["WL_SEMANTICS_PRUNE"] = old
        self.assertIn("Вход в BareChat", names)
        self.assertIn("Имя пользователя", names)

    def test_opt_in_pruning_loses_it_which_is_why_it_is_off(self):
        old = os.environ.get("WL_SEMANTICS_PRUNE")
        os.environ["WL_SEMANTICS_PRUNE"] = "1"
        try:
            names = [n["name"] for n in s.collect(atspi=FakeAtspi([self.tree()]), wait=0)]
        finally:
            if old is None: os.environ.pop("WL_SEMANTICS_PRUNE", None)
            else: os.environ["WL_SEMANTICS_PRUNE"] = old
        self.assertNotIn("Вход в BareChat", names)


class AppNameTests(unittest.TestCase):
    def names(self, **kw):
        return [n["name"] for n in s.collect(atspi=registry(), **kw)]

    def test_default_reads_only_barechat(self):
        self.assertEqual(self.names(), ["barechat", "Cancel upload"])

    def test_pid_reads_only_that_process(self):
        self.assertEqual(self.names(pid=200), ["xdg-desktop-portal-gtk", "Cancel", "Open"])

    def test_app_name_reads_the_matching_application_not_the_pid_one(self):
        # pid is only the bus: the app of pid 100 is NOT read when app_name picks the portal
        self.assertEqual(self.names(pid=100, app_name="portal"), ["xdg-desktop-portal-gtk", "Cancel", "Open"])

    def test_every_application_but_the_app_itself(self):
        got = self.names(app_name="^(?!barechat$)")
        self.assertNotIn("Cancel upload", got)
        self.assertEqual(got, ["xdg-desktop-portal-gtk", "Cancel", "Open"])

    def test_app_name_is_case_insensitive_and_merges_applications(self):
        self.assertEqual(self.names(app_name="BARECHAT|PORTAL"), ["barechat", "Cancel upload", "xdg-desktop-portal-gtk", "Cancel", "Open"])

    def test_no_application_matches_is_unavailable_with_the_name(self):
        with self.assertRaises(s.Unavailable) as cm:
            s.collect(atspi=registry(), app_name="^nothing$")
        self.assertIn("named /^nothing$/", str(cm.exception))

    def test_main_passes_app_name_to_the_reader_and_has_finds_the_portal_buttons(self):
        seen = {}

        def reader(pid, **kw):
            seen.update(kw, pid=pid)
            return s.collect(pid=None, atspi=registry(), app_name=kw.get("app_name"))
        out = io.StringIO()
        rc = s.main(["has", "--regex", "--pid", "100", "--app-name", "^(?!barechat$)", "^cancel\\b", "^open\\b"], reader=reader, out=out)
        self.assertEqual(rc, 0)
        self.assertEqual((seen["pid"], seen["app_name"]), ("100", "^(?!barechat$)"))

    def test_main_without_app_name_passes_none_of_it(self):
        seen = {}

        def reader(pid, **kw):
            seen.update(kw)
            return NODES
        s.main(["has", "Войти"], reader=reader, out=io.StringIO())
        self.assertNotIn("app_name", seen)

    def test_the_app_alone_has_no_chooser_buttons(self):
        # falsifies the read above: the app's own tree must NOT satisfy the chooser needles
        rc = s.main(["has", "--regex", "^cancel\\b", "^open\\b"], reader=lambda pid, **kw: s.collect(atspi=registry(), **kw), out=io.StringIO())
        self.assertEqual(rc, 1)


# ---- act --action NAME and the focused verb (the AT-SPI answers that replaced frame reads) ----
BUBBLES = [
    {"role": "label", "name": "hello-from-b-1", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
     "actions": ["Tap"], "text": None},
    {"role": "label", "name": "hello-from-b-1 12:00", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
     "actions": ["LongPress", "Tap"], "text": None},
]


class ActionNameTests(unittest.TestCase):
    def test_action_name_picks_that_action_not_tap_and_skips_nodes_without_it(self):
        rec = Recorder()
        rc, out = run(["act", "--regex", "--action", "longpress", "hello-from-b"], nodes=BUBBLES, performer=rec)
        self.assertEqual(rc, 0)
        self.assertEqual(rec.calls, [("hello-from-b-1 12:00", 0)])  # the second node, LongPress is its index 0
        self.assertEqual(out.strip(), "ACTED LongPress")

    def test_without_action_name_tap_still_wins(self):
        rec = Recorder()
        rc, out = run(["act", "--regex", "hello-from-b"], nodes=BUBBLES, performer=rec)
        self.assertEqual((rc, rec.calls), (0, [("hello-from-b-1", 0)]))

    def test_named_action_missing_is_a_miss_with_the_reason_and_nothing_is_run(self):
        rec = Recorder()
        old, err = sys.stderr, io.StringIO()
        sys.stderr = err
        try:
            rc, _ = run(["act", "--action", "LongPress", "Прикрепить файл"], nodes=ANODES, performer=rec)
        finally:
            sys.stderr = old
        self.assertEqual((rc, rec.calls), (1, []))  # no Tap/Focus fallback
        self.assertIn("the action 'LongPress'", err.getvalue())

    def test_pick_action_want(self):
        self.assertEqual(s.pick_action(["Tap", "LongPress"], "LONGPRESS"), 1)
        self.assertIsNone(s.pick_action(["Tap", "Focus"], "LongPress"))


FOCUS_NODES = [
    {"role": "text", "name": "Сообщение...", "description": "", "focused": True},
    {"role": "text", "name": "Поиск комнат", "description": "", "focused": False},
]


class FocusedTests(unittest.TestCase):
    def test_focused_node_rc0(self):
        rc, out = run(["focused", "--regex", "^сообщение"], nodes=FOCUS_NODES)
        self.assertEqual((rc, out.strip()), (0, "FOCUSED"))

    def test_unfocused_node_rc1(self):
        rc, out = run(["focused", "--regex", "поиск комнат"], nodes=FOCUS_NODES)
        self.assertEqual((rc, out.strip()), (1, "NOT FOCUSED"))

    def test_no_such_node_rc4_with_the_miss_reason(self):
        old, err = sys.stderr, io.StringIO()
        sys.stderr = err
        try:
            rc, out = run(["focused", "нет такого"], nodes=FOCUS_NODES)
        finally:
            sys.stderr = old
        self.assertEqual((rc, out), (4, ""))
        self.assertIn("MISS no node of 2 matches", err.getvalue())

    def test_tree_unavailable_rc2(self):
        out = io.StringIO()
        rc = s.main(["focused", "x"], reader=boom, out=out)
        self.assertEqual(rc, 2)
        self.assertIn("UNAVAILABLE", out.getvalue())

    def test_collect_reads_the_atspi_focused_state_of_each_node(self):
        reg = FakeAtspi([FakeAcc("barechat", 100, kids=[
            FakeAcc("Сообщение...", 100, "text", focused=True), FakeAcc("Поиск комнат", 100, "text")])])
        got = {n["name"]: n["focused"] for n in s.collect(atspi=reg)}
        self.assertEqual(got, {"barechat": False, "Сообщение...": True, "Поиск комнат": False})




class HiddenStateAcc(FakeAcc):
    """A node that is not showing, with a readable list of states."""
    def get_state_set(self):
        class St:
            value_nick = "enabled"
        class SS:
            def contains(self, st): return False
            def get_states(self): return [St()]
        return SS()


class TreeCommandTests(unittest.TestCase):
    def reader(self):
        app = FakeAcc("barechat", 100, kids=[HiddenStateAcc("hidden pane", 100, "panel", kids=[HiddenStateAcc("Chat\tpane", 100)])])

        def read(pid, rects=False, **kw):
            return s.collect(pid, atspi=FakeAtspi([app]), rects=rects, wait=0, **kw)
        return read

    def test_tree_lists_non_showing_nodes_with_depth_and_states(self):
        old = os.environ.pop("WL_SEMANTICS_PRUNE", None)
        os.environ["WL_SEMANTICS_PRUNE"] = "1"  # even an opted-in prune must not cut the evidence tree
        try:
            buf = io.StringIO()
            rc = s.main(["tree"], reader=self.reader(), out=buf)
        finally:
            os.environ.pop("WL_SEMANTICS_PRUNE", None)
            if old is not None: os.environ["WL_SEMANTICS_PRUNE"] = old
        lines = buf.getvalue().splitlines()
        self.assertEqual(rc, 0)
        self.assertEqual(len(lines), 3)
        self.assertEqual(lines[1].split("\t")[:3], ["1", "panel", "enabled"])
        self.assertEqual(lines[2].split("\t")[0], "2")
        self.assertEqual(lines[2].split("\t")[4], "Chat pane")

    def test_tree_asks_no_screen_rectangles_unless_rects_is_given(self):
        seen = []

        def read(pid, **kw):
            seen.append(kw.get("rects"))
            return self.reader()(pid, **kw)
        s.main(["tree"], reader=read, out=io.StringIO())
        s.main(["tree", "--rects"], reader=read, out=io.StringIO())
        self.assertEqual(seen, [False, True])

    def test_tree_without_rects_never_calls_get_extents(self):
        calls = []

        class Comp:
            def get_extents(self, _ct):
                calls.append(1)
                raise AssertionError("get_extents asked")

        class CompAcc(FakeAcc):
            def get_component_iface(self):
                return Comp()
        class CoordAtspi(FakeAtspi):
            class CoordType:
                SCREEN = 0
        app = CompAcc("barechat", 100, kids=[CompAcc("Chat pane", 100)])
        buf = io.StringIO()
        rc = s.main(["tree"], reader=lambda pid, **kw: s.collect(pid, atspi=CoordAtspi([app]), wait=0, **kw), out=buf)
        self.assertEqual(rc, 0)
        self.assertEqual(calls, [])
        self.assertIn("-1,-1,-1,-1", buf.getvalue().splitlines()[-1])

    def test_dump_still_omits_non_showing_nodes(self):
        buf = io.StringIO()
        s.main(["dump"], reader=self.reader(), out=buf)
        self.assertEqual([json.loads(l)["name"] for l in buf.getvalue().splitlines()], ["barechat"])


class SelectAllTests(unittest.TestCase):
    """selectall: every row of the first matching node that has a Table interface (the portal chooser's file list)."""
    TABLES = [
        {"role": "table", "name": "Files", "description": "", "x": -1, "y": -1, "w": -1, "h": -1, "selectable": True},
        {"role": "table", "name": "Files", "description": "", "x": -1, "y": -1, "w": -1, "h": -1, "selectable": False},
        {"role": "push button", "name": "Open", "description": "", "x": -1, "y": -1, "w": -1, "h": -1, "selectable": False},
    ]

    class Sel:
        def __init__(self, result=3, boom=None):
            self.nodes, self.result, self.boom = [], result, boom

        def __call__(self, node):
            self.nodes.append(node["name"])
            if self.boom:
                raise self.boom
            return self.result

    def go(self, argv, nodes=None, sel=None):
        out, err = io.StringIO(), io.StringIO()
        sel = sel or self.Sel()
        real, sys.stderr = sys.stderr, err
        try:
            rc = s.main(argv, reader=lambda pid, **kw: self.TABLES if nodes is None else nodes, out=out, selector=sel)
        finally:
            sys.stderr = real
        return rc, out.getvalue().strip(), err.getvalue().strip(), sel

    def test_selects_the_rows_of_the_first_node_with_a_table_and_prints_the_count(self):
        rc, out, _, sel = self.go(["selectall", "--regex", "--role", "table", "^files"])
        self.assertEqual((rc, out, sel.nodes), (0, "SELECTED 3", ["Files"]))

    def test_the_count_is_what_the_selector_reports_not_a_constant(self):
        self.assertEqual(self.go(["selectall", "--regex", "^files"], sel=self.Sel(result=7))[1], "SELECTED 7")

    def test_a_node_without_a_table_interface_is_a_miss_with_the_reason(self):
        nodes = [dict(self.TABLES[2], name="Open")]
        rc, out, err, sel = self.go(["selectall", "--regex", "^open"], nodes=nodes)
        self.assertEqual((rc, out, sel.nodes), (1, "", []))
        self.assertIn("no node with a Table interface", err)

    def test_no_matching_node_is_rc1_and_selects_nothing(self):
        rc, _, err, sel = self.go(["selectall", "--regex", "^nothing"])
        self.assertEqual((rc, sel.nodes), (1, []))
        self.assertTrue(err)

    def test_role_filter_applies(self):
        rc, _, _, sel = self.go(["selectall", "--regex", "--role", "list", "^files"])
        self.assertEqual((rc, sel.nodes), (1, []))

    def test_no_row_ended_up_selected_is_rc1(self):
        rc, out, err, _ = self.go(["selectall", "--regex", "^files"], sel=self.Sel(result=None))
        self.assertEqual((rc, out), (1, ""))
        self.assertIn("no row of the node ended up selected", err)

    def test_selector_error_is_unavailable_rc2(self):
        rc, out, _, _ = self.go(["selectall", "--regex", "^files"], sel=self.Sel(boom=RuntimeError("bus gone")))
        self.assertEqual(rc, 2)
        self.assertTrue(out.startswith("UNAVAILABLE") and "bus gone" in out)

    def test_selectall_without_needle_is_usage(self):
        self.assertEqual(self.go(["selectall"])[0], 64)

    @staticmethod
    def scenario_files_needle():
        """The needle wl_scenario.sh passes for the chooser's file list, from running its chooser_files_needle."""
        import subprocess
        here = os.path.dirname(os.path.abspath(__file__))
        fn = subprocess.run(["sed", "-n", "/^chooser_files_needle() {/p", os.path.join(here, "wl_scenario.sh")],
                            capture_output=True, text=True, check=True).stdout
        return subprocess.run(["bash", "-c", fn + "\nchooser_files_needle"], capture_output=True, text=True, check=True).stdout

    # the 06.12 chooser tree (ru_RU node session): the file list is the table "Файлы", next to its column headers
    RU_CHOOSER = [
        {"role": "file chooser", "name": "flutter picker", "description": "", "x": 0, "y": 0, "w": 729, "h": 1062, "selectable": False},
        {"role": "table", "name": "Файлы", "description": "", "x": 198, "y": 114, "w": 417, "h": 892, "selectable": True},
        {"role": "table column header", "name": "Имя", "description": "", "x": 198, "y": 114, "w": 116, "h": 25, "selectable": False},
        {"role": "table cell", "name": "wl-multi1-080451.jpg", "description": "", "x": 228, "y": 140, "w": 88, "h": 23, "selectable": False},
    ]

    def test_scenario_needle_finds_the_russian_file_list(self):
        rc, out, _, sel = self.go(["selectall", "--regex", "--role", "table", self.scenario_files_needle()], nodes=self.RU_CHOOSER)
        self.assertEqual((rc, out, sel.nodes), (0, "SELECTED 3", ["Файлы"]))

    def test_scenario_needle_finds_the_english_file_list(self):
        rc, out, _, sel = self.go(["selectall", "--regex", "--role", "table", self.scenario_files_needle()])
        self.assertEqual((rc, out, sel.nodes), (0, "SELECTED 3", ["Files"]))

    def test_scenario_needle_does_not_take_a_file_named_like_the_list(self):
        nodes = [dict(self.RU_CHOOSER[1], name="файлы-отчёт.pdf")]
        rc, _, _, sel = self.go(["selectall", "--regex", "--role", "table", self.scenario_files_needle()], nodes=nodes)
        self.assertEqual((rc, sel.nodes), (1, []))


    def test_field_role_text_reaches_the_chooser_location_entry(self):
        # the GTK file chooser: its window node comes first in tree order and has a Text interface too;
        # only --role text (the wl_scenario.sh location check) reaches the entry, empty text included
        nodes = [
            {"role": "file chooser", "name": "flutter picker", "text": "flutter picker"},
            {"role": "push button", "name": "Открыть", "text": None},
            {"role": "text", "name": "", "text": "/x/wl-doc-1.pdf"},
        ]
        self.assertEqual(s.select_field(nodes, ".", regex=True)["name"], "flutter picker")
        self.assertEqual(s.select_field(nodes, "^", regex=True, role="text")["text"], "/x/wl-doc-1.pdf")
        nodes[2]["text"] = ""
        self.assertEqual(s.select_field(nodes, "^", regex=True, role="text")["text"], "")

class RoleAliasTest(unittest.TestCase):
    """05.12 Linux run: the chooser's Open button had role 'button' (at-spi2-core 2.52) while the step asked
    for 'push button'; the act missed and the file dialog stayed open."""

    BTN = [{"role": "button", "name": "Открыть", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
            "actions": ["click"], "text": None}]

    def test_push_button_asked_finds_a_button_node(self):
        got = s.select_actionable(self.BTN, "^(открыть|open)", regex=True, role="push button")
        self.assertIsNotNone(got)
        self.assertEqual(got[0]["name"], "Открыть")

    def test_button_asked_finds_a_push_button_node(self):
        nodes = [dict(self.BTN[0], role="push button")]
        self.assertIsNotNone(s.select_actionable(nodes, "^(открыть|open)", regex=True, role="button"))

    def test_other_roles_still_differ(self):
        nodes = [dict(self.BTN[0], role="check box")]
        self.assertIsNone(s.select_actionable(nodes, "^(открыть|open)", regex=True, role="push button"))

    def test_act_through_main_runs_the_button_action(self):
        done = []
        rc, out = run(["act", "--regex", "--role", "push button", "^открыть"], nodes=self.BTN,
                      performer=lambda node, idx: done.append((node["name"], idx)) or True)
        self.assertEqual(rc, 0, out)
        self.assertEqual(done, [("Открыть", 0)])


class SetTextTest(unittest.TestCase):
    """settext: set the text of a node with EditableText, read it back (the portal chooser's location entry)."""

    PATH = "/var/tmp/wl-runs/scn-1/media/app-send/wl-doc-1.pdf"
    ENTRY = [{"role": "text", "name": "Location", "description": "", "x": -1, "y": -1, "w": -1, "h": -1,
              "actions": [], "text": "", "editable": True}]
    ARGV = ["settext", "--regex", "--role", "text", "^", "--text", PATH]

    def go(self, nodes=None, setter=None, reader=None):
        out, err, calls = io.StringIO(), io.StringIO(), []

        def default_setter(node, text):
            calls.append(text)
            return text
        sys_err, sys.stderr = sys.stderr, err
        try:
            rc = s.main(self.ARGV, reader=reader or (lambda pid, **kw: self.ENTRY if nodes is None else nodes), out=out,
                        setter=setter or default_setter)
        finally:
            sys.stderr = sys_err
        return rc, out.getvalue().strip(), err.getvalue(), calls

    def test_set_and_read_back_equal_is_rc0(self):
        rc, out, _, calls = self.go()
        self.assertEqual((rc, out, calls), (0, "SET " + self.PATH, [self.PATH]))

    def test_node_without_editabletext_is_rc1_and_nothing_is_set(self):
        rc, out, err, calls = self.go(nodes=[dict(self.ENTRY[0], editable=False)])
        self.assertEqual((rc, out, calls), (1, "", []))
        self.assertIn("EditableText", err)

    def test_no_matching_node_is_rc1(self):
        rc, _, err, calls = self.go(nodes=[dict(self.ENTRY[0], role="push button")])
        self.assertEqual((rc, calls), (1, []))
        self.assertTrue(err.strip())

    def test_readback_that_differs_is_rc3_mismatch(self):
        rc, out, _, _ = self.go(setter=lambda node, text: text[4:])
        self.assertEqual((rc, out), (3, "MISMATCH " + self.PATH[4:]))

    def test_reader_unavailable_is_rc2(self):
        def boom(pid, **kw):
            raise s.Unavailable("no accessibility bus")
        rc, out, _, _ = self.go(reader=boom)
        self.assertEqual((rc, out), (2, "UNAVAILABLE no accessibility bus"))

    def test_setter_error_is_rc2(self):
        def boom(node, text):
            raise RuntimeError("refused")
        rc, out, _, _ = self.go(setter=boom)
        self.assertEqual(rc, 2)
        self.assertTrue(out.startswith("UNAVAILABLE"))

    def test_text_argument_is_required(self):
        rc = s.main(["settext", "--regex", "^"], reader=lambda pid, **kw: self.ENTRY, out=io.StringIO())
        self.assertEqual(rc, 64)


class IdFakeAcc(FakeAcc):
    """FakeAcc with an accessible id: ident is a string, an Exception to raise, or None for 'answers None'."""
    def __init__(self, name, ident, role="push button", kids=(), actions=None):
        super().__init__(name, 0, role, kids)
        self.ident = ident

    def get_accessible_id(self):
        if isinstance(self.ident, Exception):
            raise self.ident
        return self.ident


class AccessibleIdTests(unittest.TestCase):
    def read(self, acc):
        return s.collect(atspi=FakeAtspi([FakeAcc("barechat", 0, kids=[acc])]), wait=0, full=False)

    def test_fake_with_id_method_gives_node_id(self):
        nodes = self.read(IdFakeAcc("Search", "chatlist.search-field"))
        self.assertEqual([n["id"] for n in nodes], ["", "chatlist.search-field"])

    def test_fake_without_the_method_gives_empty_id(self):
        self.assertEqual(self.read(FakeAcc("Search"))[1]["id"], "")

    def test_method_that_raises_or_answers_none_gives_empty_id(self):
        self.assertEqual(self.read(IdFakeAcc("Search", RuntimeError("dbus")))[1]["id"], "")
        self.assertEqual(self.read(IdFakeAcc("Search", None))[1]["id"], "")

    def test_tree_read_carries_id_and_tree_line_shows_it(self):
        reg = FakeAtspi([FakeAcc("barechat", 0, kids=[IdFakeAcc("Search", "chatlist.search-field")])])
        nodes = s.collect(atspi=reg, wait=0, full=True)
        self.assertEqual(nodes[1]["id"], "chatlist.search-field")
        self.assertTrue(s.tree_line(nodes[1]).endswith("\tid=chatlist.search-field"))
        self.assertNotIn("id=", s.tree_line(nodes[0]))

    def _stderr_of(self, argv, nodes):
        old, err = sys.stderr, io.StringIO()
        sys.stderr = err
        try:
            s.main(argv, reader=lambda pid, **kw: nodes, out=io.StringIO())
        finally:
            sys.stderr = old
        return err.getvalue()

    def test_tree_and_dump_count_ids_on_stderr_for_three_nodes_with_one_id(self):
        reg = FakeAtspi([FakeAcc("barechat", 0, kids=[IdFakeAcc("Search", "chatlist.search-field"), FakeAcc("Other")])])
        nodes = s.collect(atspi=reg, wait=0, full=True)
        self.assertEqual(len(nodes), 3)
        self.assertEqual(self._stderr_of(["tree"], nodes).strip(), "ids: with_id=1 of 3")
        self.assertEqual(self._stderr_of(["dump"], nodes).strip(), "ids: with_id=1 of 3")

    def test_field_and_text_answers_carry_no_count_line(self):
        # the scenario merges stderr into the composer text it reads through `field`
        nodes = [{"depth": 0, "role": "text", "name": "Message", "description": "", "x": 0, "y": 0, "w": 1, "h": 1,
                  "states": [], "editable": True, "text": "hi", "id": "composer"}]
        self.assertEqual(self._stderr_of(["field", "Message"], nodes), "")
        self.assertEqual(self._stderr_of(["text"], nodes), "")


IDNODES = [
    {"role": "text", "name": "chatlist.search-field help text", "description": "", "id": "", "actions": ["Tap"], "text": None},
    {"role": "text", "name": "Search", "description": "", "id": "chatlist.search-field", "actions": ["Focus"], "text": "q"},
    {"role": "push button", "name": "Row", "description": "", "id": "root/list/chatlist.row", "actions": ["Tap"], "text": None},
]


class SelectByIdTests(unittest.TestCase):
    def go(self, argv):
        rec = Recorder()
        old, err = sys.stderr, io.StringIO()
        sys.stderr = err
        try:
            rc, out = run(argv, nodes=IDNODES, performer=rec)
        finally:
            sys.stderr = old
        return rc, out, err.getvalue(), rec.calls

    def test_act_id_picks_the_id_node_not_the_name_match(self):
        rc, out, _, calls = self.go(["act", "--id", "chatlist.search-field"])
        self.assertEqual((rc, calls), (0, [("Search", 0)]))

    def test_id_path_ending_in_the_id_matches(self):
        rc, _, _, calls = self.go(["act", "--id", "chatlist.row"])
        self.assertEqual((rc, calls), (0, [("Row", 0)]))

    def test_partial_segment_does_not_match_and_reason_names_the_id(self):
        rc, _, err, calls = self.go(["act", "--id", "list.row"])
        self.assertEqual((rc, calls), (1, []))
        self.assertIn("accessible id 'list.row'", err)

    def test_field_with_id(self):
        rc, out, _, _ = self.go(["field", "--id", "chatlist.search-field"])
        self.assertEqual((rc, out.strip()), (0, "q"))

    def test_without_id_the_needle_still_matches_by_name(self):
        rc, _, _, calls = self.go(["act", "chatlist.search-field"])
        self.assertEqual((rc, calls), (0, [("chatlist.search-field help text", 0)]))


class AncestryTests(unittest.TestCase):
    """`ancestry`: the matched node with its ancestor chain, over the FULL tree (hidden branches included)."""
    def reader(self, menu_inside_sheet=True):
        item = HiddenStateAcc("React", 100, "push button")
        other = FakeAcc("Reply", 100, "push button")
        sheet = FakeAcc("sheet", 100, "panel", kids=[other, item] if menu_inside_sheet else [other])
        ghost = HiddenStateAcc("hidden route", 100, "panel", kids=[HiddenStateAcc("React", 100, "push button")])
        bubble = FakeAcc("hello bubble", 100, "text")
        kids = [bubble, sheet] if menu_inside_sheet else [bubble, ghost]
        app = FakeAcc("barechat", 100, kids=[FakeAcc("window", 100, "window", kids=kids)])

        def read(pid, rects=False, **kw):
            return s.collect(pid, atspi=FakeAtspi([app]), rects=rects, wait=0, **kw)
        return read

    def ancestry(self, reader, needle="^React$"):
        buf = io.StringIO()
        rc = s.main(["ancestry", "--regex", needle], reader=reader, out=buf)
        return rc, buf.getvalue().splitlines()

    def test_prints_chain_root_first_for_the_match(self):
        rc, lines = self.ancestry(self.reader())
        self.assertEqual(rc, 0)
        self.assertEqual(lines[0], "MATCH 1 of 1")
        chain = [l.strip().split("\t")[1] for l in lines[1:]]   # roles root first
        names = [l.strip().split("\t")[4] for l in lines[1:]]
        self.assertEqual(names, ["barechat", "window", "sheet", "React"])
        self.assertEqual(chain[-1], "push button")

    def test_siblings_are_not_in_the_chain(self):
        _, lines = self.ancestry(self.reader())
        self.assertFalse([l for l in lines if "Reply" in l or "hello bubble" in l])

    def test_match_under_a_hidden_branch_is_found_with_its_states(self):
        rc, lines = self.ancestry(self.reader(menu_inside_sheet=False))
        self.assertEqual(rc, 0)
        self.assertIn("hidden route", lines[3])
        self.assertIn("enabled", lines[-1])

    def test_no_match_is_rc1_and_prints_nothing(self):
        rc, lines = self.ancestry(self.reader(), "^Nothing$")
        self.assertEqual((rc, lines), (1, []))

    def test_needle_is_required(self):
        self.assertEqual(s.main(["ancestry"], reader=self.reader(), out=io.StringIO()), 64)

    def test_tree_command_still_lists_every_node(self):
        buf = io.StringIO()
        self.assertEqual(s.main(["tree"], reader=self.reader(), out=buf), 0)
        self.assertEqual(len(buf.getvalue().splitlines()), 6)


if __name__ == "__main__":
    unittest.main()
