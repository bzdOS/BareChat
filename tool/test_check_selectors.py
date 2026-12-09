# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Behaviour tests of tool/check_selectors.py on small fixture trees, plus one run on the real tree.
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import check_selectors as cs  # noqa: E402

PY_BASE = '''
def step_a(r):
    r.b_has("what", "Send")
'''
SH_BASE = '''
helper() { sem_has "plain"; }
sem_has "Accept"
step join_a "joined"
'''


class Tree:
    """A temp root with tool/<sub>/<file> and a baseline file."""

    def __init__(self, tc):
        self.tmp = tempfile.TemporaryDirectory()
        tc.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        self.baseline = os.path.join(self.root, "baseline.json")

    def put(self, rel, text):
        p = os.path.join(self.root, "tool", rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w", encoding="utf-8") as fh:
            fh.write(text)

    def run(self, *extra):
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = cs.main(["--root", self.root, "--baseline", self.baseline, *extra])
        return rc, buf.getvalue()

    def freeze(self):
        rc, out = self.run("--write-baseline")
        assert rc == 0, out


class CheckSelectors(unittest.TestCase):
    def tree(self, rel="windows/stand_scenario.py", text=PY_BASE):
        t = Tree(self)
        t.put(rel, text)
        t.freeze()
        return t

    def test_frozen_tree_is_green_and_counts(self):
        t = self.tree()
        rc, out = t.run()
        self.assertEqual(rc, 0, out)
        self.assertIn("text selectors: 1 frozen, key selectors: 0", out)

    def test_new_text_selector_is_red(self):
        t = self.tree()
        t.put("windows/stand_scenario.py", PY_BASE + '\ndef step_b(r):\n    r.b_act("x", "Save")\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("new text selector: tool/windows/stand_scenario.py:", out)
        self.assertIn("b_act Save", out)
        self.assertIn("Semantics identifier", out)

    def test_key_selector_is_green(self):
        t = self.tree()
        t.put("windows/stand_scenario.py", PY_BASE + '\ndef step_b(nodes):\n    return uia_reader.node_by_id(nodes, "chatlist.inactive-section-header")\n')
        rc, out = t.run()
        self.assertEqual(rc, 0, out)
        self.assertIn("key selectors: 1", out)

    def test_helper_told_ident_is_key_and_with_needle_is_text(self):
        t = self.tree()
        t.put("android_scenario/scenario.py",
              'class Runner:\n    def step(self):\n        return self.menu_item(ident="chat.chat-menu-delete")\n')
        rc, out = t.run()
        self.assertEqual(rc, 0, out)
        self.assertIn("key selectors: 1", out)
        t.put("android_scenario/scenario.py",
              'class Runner:\n    def step(self):\n        return self.menu_item(["Delete"], ident="x")\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("new text selector: tool/android_scenario/scenario.py:", out)
        t.put("android_scenario/scenario.py",
              'class Runner:\n    def step(self):\n        return self.menu_item(None, pick=lambda n: n)\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)

    def test_moved_line_of_frozen_selector_is_green(self):
        t = self.tree()
        t.put("windows/stand_scenario.py", "# a new comment\n\nX = 1\n" + PY_BASE)
        rc, out = t.run()
        self.assertEqual(rc, 0, out)

    def test_removed_baseline_entry_is_red_with_hint(self):
        t = self.tree()
        t.put("windows/stand_scenario.py", "def step_a(r):\n    pass\n")
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("no longer exists", out)
        self.assertIn("--write-baseline", out)
        t.freeze()
        self.assertEqual(t.run()[0], 0)

    def test_changed_needle_is_new_and_gone(self):
        t = self.tree()
        t.put("windows/stand_scenario.py", PY_BASE.replace('"Send"', '"Send message"'))
        rc, out = t.run()
        self.assertEqual(rc, 1)
        self.assertIn("new text selector", out)
        self.assertIn("no longer exists", out)

    def test_duplicate_call_counts(self):
        t = self.tree()
        t.put("windows/stand_scenario.py", PY_BASE + '    r.b_has("what", "Send")\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("new text selector", out)

    def test_blind_scroll_android_is_red(self):
        base = 'def s(d):\n    d.adb("shell", "input", "tap", "1", "2")\n'
        t = self.tree("android_scenario/scenario.py", base)
        t.put("android_scenario/scenario.py", base + '    d.adb("shell", "input", "swipe", "200", "700", "200", "250", "300")\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("new blind scroll", out)

    def test_android_long_press_is_not_a_scroll(self):
        t = self.tree("android_scenario/scenario.py", 'def lp(self, x, y):\n    self.adb("shell", "input", "swipe", str(x), str(y), str(x), str(y), "900")\n')
        rc, out = t.run()
        self.assertEqual(rc, 0, out)
        self.assertIn("text selectors: 0 frozen", out)

    def test_windows_wheel_scroll_is_red(self):
        t = self.tree()
        t.put("windows/stand_scenario.py", PY_BASE + '    self.gi("scroll", 640, 400, 25)\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("new blind scroll", out)

    def test_android_inline_text_compare_is_red(self):
        base = 'def f(ns):\n    return [n for n in ns if n["rid"] == "x"]\n'
        t = self.tree("android_scenario/scenario.py", base)
        rc, out = t.run()
        self.assertEqual((rc, "key selectors: 1" in out), (0, True), out)
        t.put("android_scenario/scenario.py", base + 'def g(ns, w):\n    return [n for n in ns if w in n["desc"]]\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("node-text compare", out)

    def test_android_find_receiver_matters(self):
        t = self.tree("android_scenario/scenario.py", "def f(lib, data):\n    return data.find(b'Exif')\n")
        rc, out = t.run()
        self.assertIn("text selectors: 0 frozen", out)

    def test_shell_new_helper_call_is_red(self):
        t = self.tree("linux/wl_scenario.sh", SH_BASE)
        rc, out = t.run()
        self.assertEqual(rc, 0, out)
        # the call inside the helper function body, the call at top level: one frozen text selector
        self.assertIn("text selectors: 2 frozen", out)
        t.put("linux/wl_scenario.sh", SH_BASE + 'if ! with_b wait_text f1 step "$(l10n_re ok) && Done" 30; then :; fi\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("wait_text", out)
        self.assertIn("Done", out)

    def test_shell_ignores_comments_heredocs_strings(self):
        t = self.tree("linux/wl_scenario.sh", SH_BASE)
        t.put("linux/wl_scenario.sh", SH_BASE + '# sem_has "commented"\nsay "sem_has not a call"\ncat <<EOF\nsem_has "in heredoc"\nEOF\n')
        rc, out = t.run()
        self.assertEqual(rc, 0, out)

    def test_shell_direct_reader_call_is_a_selector(self):
        t = self.tree("linux/wl_gates.sh", "x=1\n")
        t.put("linux/wl_gates.sh", 'x=1\nall="$(timeout 6 python3 "$here/wl_semantics.py" focused --regex --role text "$(composer_needle)" 2>&1)"\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("wl_semantics focused", out)
        t.put("linux/wl_gates.sh", 'x=1\nall="$(timeout 6 python3 "$here/wl_semantics.py" text 2>&1)"\n')
        self.assertEqual(t.run()[0], 0)

    def test_shell_id_call_is_a_key_not_text(self):
        t = self.tree("linux/wl_scenario.sh", "x=1\n")
        t.put("linux/wl_scenario.sh", 'x=1\nsearch_field_act() { SEM_ID="$(search_field_id)" media_sem_act "search field"; }\n')
        rc, out = t.run()
        self.assertEqual(rc, 0, out)
        self.assertNotIn("new text selector", out)
        self.assertIn("key", out)
        # direct reader call by id: also a key
        t.put("linux/wl_gates.sh", 'x=1\nall="$(python3 "$here/wl_semantics.py" act --id chatlist.search-field --pid 1 2>&1)"\n')
        self.assertEqual(t.run()[0], 0)
        # the same helper with a text needle is a new text selector (falsification of the id route)
        t.put("linux/wl_scenario.sh", 'x=1\nsearch_field_act() { media_sem_act "search field" "$(l10n_re hint)"; }\n')
        rc, out = t.run()
        self.assertEqual(rc, 1, out)
        self.assertIn("new text selector", out)

    def test_test_files_and_other_dirs_are_not_scanned(self):
        t = self.tree()
        t.put("windows/test_stand_scenario.py", 'def t(r):\n    r.b_act("x", "Save")\n')
        t.put("other/x.py", 'def t(r):\n    r.b_act("x", "Save")\n')
        self.assertEqual(t.run()[0], 0)

    def test_real_tree_is_green_against_committed_baseline(self):
        r = subprocess.run([sys.executable, os.path.join(HERE, "check_selectors.py")], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("text selectors:", r.stdout)


if __name__ == "__main__":
    unittest.main()
