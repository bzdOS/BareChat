#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_SEMA_CHECK
# purpose: Unit tests of tools/sema-check.sh: every violation class is caught
#   and a correct file passes. Each test runs the real script against temp
#   directories / temp git repositories.
# intent: A checker that has only ever said OK proves nothing; each test is
#   paired with the check it exercises and fails when that check is disabled.
# context: Anchor names are assembled from parts so this file does not
#   itself contain a literal anchor that the checker would count.
# END_TEST_SEMA_CHECK

import os
import subprocess
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "tools", "sema-check.sh")
S, E = "START" + "_", "END" + "_"


# purpose: One module header in the house style, closed.
# input: name: str — anchor name.
# output: str — header text with a purpose line.
# sideEffects: none.
def good_header(name="MOD"):
    return f"// {S}{name}\n/// purpose: demo.\n// {E}{name}\n"


# purpose: Run the checker and capture rc and stdout.
# input: args: list[str]; cwd: str.
# output: (rc, stdout).
# sideEffects: spawns the script.
def run(args, cwd):
    r = subprocess.run([SCRIPT] + args, cwd=cwd, capture_output=True, text=True)
    return r.returncode, r.stdout


# purpose: Write a file under a root, creating directories.
# input: root, rel, text: str.
# output: None.
# sideEffects: writes a file.
def put(root, rel, text):
    p = os.path.join(root, rel)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as fh:
        fh.write(text)


# purpose: Run git quietly in a repo.
# input: root: str; args: list[str].
# output: None.
# sideEffects: runs git (commit identity passed inline).
def git(root, *args):
    subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid"] + list(args),
                   cwd=root, check=True, capture_output=True)


class PairingTest(unittest.TestCase):
    # purpose: Make a scratch directory removed after the test.
    # sideEffects: creates a temp dir.
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        self.addCleanup(self.tmp.cleanup)

    def check(self, text, rel="a/x.dart"):
        put(self.root, rel, text)
        return run([self.root], self.root)

    def test_correct_file_passes(self):
        rc, out = self.check(good_header() + "class A {}\n")
        self.assertEqual((rc, out.split()[:2]), (0, ["sema-check:", "OK"]), out)
        self.assertEqual(out.strip(), "sema-check: OK 1 1")

    def test_nested_regions_pass(self):
        text = f"// {S}A\n// {S}B\n// {E}B\n// {E}A\n"
        self.assertEqual(self.check(text)[0], 0)

    def test_unpaired_start_is_caught(self):
        rc, out = self.check(f"// {S}A\nvoid f() {{}}\n")
        self.assertEqual(rc, 1)
        self.assertIn("x.dart:1: " + S + "A has no " + E + "A", out)

    def test_unpaired_end_is_caught(self):
        rc, out = self.check(f"void f() {{}}\n// {E}A\n")
        self.assertEqual(rc, 1)
        self.assertIn("x.dart:2: " + E + "A has no matching " + S + "A", out)

    def test_duplicate_name_is_caught(self):
        rc, out = self.check(good_header("A") + good_header("A"))
        self.assertEqual(rc, 1)
        self.assertIn("duplicate " + S + "A", out)

    def test_crossing_is_caught(self):
        rc, out = self.check(f"// {S}A\n// {S}B\n// {E}A\n// {E}B\n")
        self.assertEqual(rc, 1)
        self.assertIn("crossing", out)

    def test_anchor_in_string_literal_is_not_an_anchor(self):
        text = f"final m = '// {E}A';\n" + good_header("B")
        self.assertEqual(self.check(text)[0], 0)

    def test_identifier_containing_start_is_not_an_anchor(self):
        self.assertEqual(self.check("# MY_" + S + "FOO marker\n", "t.ps1")[0], 0)

    def test_vendor_and_build_dirs_are_skipped_even_when_tracked(self):
        git(self.root, "init", "-q")
        put(self.root, "build/y.dart", f"// {S}A\n")
        put(self.root, "third_party/z.rs", f"// {S}A\n")
        put(self.root, "lib/g.g.dart", f"// {S}A\n")
        put(self.root, "ok.dart", good_header())
        git(self.root, "add", "-A")
        self.assertEqual(run([self.root], self.root)[1].strip(), "sema-check: OK 1 1")

    def test_duplicate_end_is_caught(self):
        rc, out = self.check(f"// {S}A\n// {E}A\n// {E}A\n")
        self.assertEqual(rc, 1)
        self.assertIn("duplicate " + E + "A", out)

    def test_untracked_junk_is_not_scanned_in_a_git_repo(self):
        git(self.root, "init", "-q")
        put(self.root, "ok.dart", good_header())
        git(self.root, "add", "ok.dart")
        put(self.root, "junk.dart", f"// {S}A\n")
        rc, out = run([self.root], self.root)
        self.assertEqual((rc, out.strip()), (0, "sema-check: OK 1 1"))


class ChangedTest(unittest.TestCase):
    # purpose: Temp repo with an adopted dir holding one marked file, committed as base.
    # sideEffects: creates and commits in a temp git repo.
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        self.addCleanup(self.tmp.cleanup)
        git(self.root, "init", "-q", "-b", "main")
        put(self.root, "adopted/old.dart", good_header("OLD"))
        put(self.root, "other/free.dart", "void f() {}\n")
        git(self.root, "add", "-A")
        git(self.root, "commit", "-q", "-m", "base")
        git(self.root, "checkout", "-q", "-b", "work")

    def changed(self):
        return run(["--changed", "main", "--adopted-dirs", "adopted"], self.root)

    def test_new_marked_file_in_adopted_dir_passes(self):
        put(self.root, "adopted/new.dart", good_header("NEW") + "/// purpose: p.\nclass K {}\n")
        rc, out = self.changed()
        self.assertEqual(rc, 0, out)

    def test_new_unmarked_file_in_adopted_dir_is_caught(self):
        put(self.root, "adopted/new.dart", "void f() {}\n")
        rc, out = self.changed()
        self.assertEqual(rc, 1)
        self.assertIn("adopted/new.dart:1: adopted directory", out)

    def test_new_unmarked_file_outside_adopted_dir_passes(self):
        put(self.root, "other/new.dart", "void f() {}\n")
        self.assertEqual(self.changed()[0], 0)

    def test_committed_unmarked_file_is_caught(self):
        put(self.root, "adopted/new.dart", "void f() {}\n")
        git(self.root, "add", "-A")
        git(self.root, "commit", "-q", "-m", "x")
        self.assertEqual(self.changed()[0], 1)

    def test_module_anchor_without_purpose_is_caught(self):
        put(self.root, "adopted/new.dart", f"// {S}N\n// {E}N\n")
        rc, out = self.changed()
        self.assertEqual(rc, 1)
        self.assertIn("no `purpose:`", out)

    def test_new_public_dart_class_without_contract_is_caught(self):
        put(self.root, "adopted/new.dart", good_header("NEW") + "class Pub {}\n")
        rc, out = self.changed()
        self.assertEqual(rc, 1)
        self.assertIn("new public `Pub` has no contract", out)

    def test_new_public_dart_function_without_contract_is_caught(self):
        put(self.root, "adopted/new.dart", good_header("NEW") + "int twice(int x) => x * 2;\n")
        rc, out = self.changed()
        self.assertEqual(rc, 1)
        self.assertIn("new public `twice`", out)

    def test_private_dart_function_needs_no_contract(self):
        put(self.root, "adopted/new.dart", good_header("NEW") + "int _twice(int x) => x * 2;\n")
        self.assertEqual(self.changed()[0], 0)

    def test_new_public_rust_fn_without_contract_is_caught(self):
        put(self.root, "adopted/n.rs", f"// {S}N\n/// purpose: p.\n// {E}N\npub fn go() {{}}\n")
        rc, out = self.changed()
        self.assertEqual(rc, 1)
        self.assertIn("new public `go`", out)

    def test_new_public_rust_fn_with_contract_passes(self):
        put(self.root, "adopted/n.rs",
            f"// {S}N\n/// purpose: p.\n// {E}N\n/// purpose: go.\n/// sideEffects: none.\npub fn go() {{}}\n")
        self.assertEqual(self.changed()[0], 0)

    def test_untouched_public_symbol_in_changed_file_is_not_flagged(self):
        put(self.root, "adopted/old.dart", good_header("OLD") + "class Legacy {}\n")
        git(self.root, "add", "-A")
        git(self.root, "commit", "-q", "-m", "legacy")
        git(self.root, "branch", "mid")
        with open(os.path.join(self.root, "adopted/old.dart"), "a") as fh:
            fh.write("// trailing note\n")
        rc, out = run(["--changed", "mid", "--adopted-dirs", "adopted"], self.root)
        self.assertEqual(rc, 0, out)

    def test_changed_file_with_unpaired_anchor_is_caught_anywhere(self):
        put(self.root, "other/new.dart", f"// {S}Z\n")
        self.assertEqual(self.changed()[0], 1)


class NaiveScanTest(unittest.TestCase):
    # purpose: Mimic a regex-per-line anchor scan (as other checkers do) and
    #   return its complaints about one text.
    # input: text: str.
    # output: list[str].
    # sideEffects: none.
    @staticmethod
    def naive(text):
        import re
        starts, ends, bad = {}, {}, []
        for line in text.splitlines():
            m = re.search(S + r"([A-Za-z0-9_]+)", line)
            if m:
                starts[m.group(1)] = starts.get(m.group(1), 0) + 1
            m = re.search(E + r"([A-Za-z0-9_]+)", line)
            if m:
                ends[m.group(1)] = ends.get(m.group(1), 0) + 1
        for n, c in starts.items():
            if c > 1 or ends.get(n, 0) != c:
                bad.append(n)
        return bad

    def test_scan_catches_unpaired_text(self):
        self.assertEqual(self.naive("x = 'A_" + S + "RE'\n"), ["RE"])
        self.assertEqual(self.naive(good_header()), [])

    def test_checker_source_has_no_naive_unpaired_anchor(self):
        with open(os.path.join(ROOT, "tools", "sema_check.py")) as fh:
            self.assertEqual(self.naive(fh.read()), [])


if __name__ == "__main__":
    unittest.main()
