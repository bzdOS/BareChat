#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_CHECK_NO_PRIVATE
# purpose: Tests of the generated-key-id exemption in scripts/check_no_private.py.
# intent: A key id in a generated file passes; a real password literal in a
#   normal file, and a non-key-id value in a generated file, are still flagged.
# END_TEST_CHECK_NO_PRIVATE

import os
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check_no_private.py")
GEN = "// GENERATED -- do not edit\n"


def run_on(files):
    with tempfile.TemporaryDirectory() as d:
        for name, text in files.items():
            os.makedirs(os.path.dirname(os.path.join(d, name)) or d, exist_ok=True)
            with open(os.path.join(d, name), "w") as fh:
                fh.write(text)
        subprocess.run(["git", "-C", d, "init", "-q"], check=True)
        subprocess.run(["git", "-C", d, "add", "-A"], check=True)
        p = subprocess.run([sys.executable, SCRIPT], capture_output=True, text=True, cwd=d)
        return p.returncode, p.stdout


class KeyIdExemption(unittest.TestCase):
    def test_generated_key_id_passes(self):
        rc, out = run_on({"k.g.dart": GEN + "static const password = 'login.password';\n"})
        self.assertEqual(rc, 0, out)

    def test_real_password_in_normal_file_flagged(self):
        rc, out = run_on({"a.dart": "final password = 'hunter2-sample';\n"})
        self.assertEqual(rc, 1)
        self.assertIn("a.dart:1", out)

    def test_key_id_shape_in_normal_file_flagged(self):
        rc, _ = run_on({"a.dart": "static const password = 'login.password';\n"})
        self.assertEqual(rc, 1)

    def test_non_key_id_value_in_generated_file_flagged(self):
        rc, out = run_on({"k.g.dart": GEN + "static const password = 'Hunter2-Sample!';\n"})
        self.assertEqual(rc, 1)
        self.assertIn("k.g.dart:2", out)


HOOK = os.path.join(os.path.dirname(SCRIPT), "private_latch_hook.sh")
PAT = r"\bsecretbox-[0-9]+\b" + "\n"
ENV = dict(os.environ, GIT_AUTHOR_NAME="Dev", GIT_AUTHOR_EMAIL="dev@x.org",
           GIT_COMMITTER_NAME="Dev", GIT_COMMITTER_EMAIL="dev@x.org")


def git(d, *a, env=None, check=True):
    p = subprocess.run(["git", "-C", d] + list(a), capture_output=True, text=True,
                       env=env or ENV)
    if check and p.returncode:
        raise AssertionError(p.stderr)
    return p


def commit(d, name="f.txt", text="hello\n", msg="clean", env=None):
    path = os.path.join(d, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "a") as fh:
        fh.write(text)
    git(d, "add", "-A")
    git(d, "commit", "-q", "-m", msg, env=env)
    return git(d, "rev-parse", "HEAD").stdout.strip()


def new_repo(tmp):
    d = os.path.join(tmp, "r")
    os.makedirs(d)
    git(d, "init", "-q", "-b", "master")
    return d


def check(d, rng, patfile):
    return subprocess.run([sys.executable, SCRIPT, "--patterns", patfile, "--commits", rng],
                          capture_output=True, text=True, cwd=d)


class CommitsMode(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.pat = os.path.join(self.tmp.name, "pat.txt")
        with open(self.pat, "w") as fh:
            fh.write("# comment\n\n" + PAT)
        self.d = new_repo(self.tmp.name)
        self.base = commit(self.d)

    def refused(self, sha):
        p = check(self.d, f"{self.base}..{sha}", self.pat)
        self.assertEqual(p.returncode, 1, p.stdout + p.stderr)
        self.assertIn("pattern #3", p.stdout)
        self.assertNotIn("secretbox", p.stdout + p.stderr)
        return p

    def test_message(self):
        self.refused(commit(self.d, msg="fix secretbox-12"))

    def test_added_line(self):
        p = self.refused(commit(self.d, text="x = SecretBox-7\n"))
        self.assertIn("f.txt:2:", p.stdout)

    def test_author_email(self):
        env = dict(ENV, GIT_AUTHOR_EMAIL="secretbox-9@x.org")
        p = self.refused(commit(self.d, env=env))
        self.assertIn("author", p.stdout)

    def test_clean(self):
        sha = commit(self.d, text="fine\n")
        p = check(self.d, f"{self.base}..{sha}", self.pat)
        self.assertEqual(p.returncode, 0, p.stdout)

    def test_zero_old_means_all(self):
        sha = commit(self.d, msg="secretbox-1")
        p = check(self.d, "0" * 40 + f"..{sha}", self.pat)
        self.assertEqual(p.returncode, 1)

    def test_coauthored_by(self):
        sha = commit(self.d, msg="x\n\nco-authored-by: A <a@b.c>")
        p = check(self.d, f"{self.base}..{sha}", self.pat)
        self.assertEqual(p.returncode, 1)
        self.assertIn("Co-Authored-By", p.stdout)

    def test_skip_prefix_not_reported(self):
        sha = commit(self.d, name="native/vendor/a.txt", text="secretbox-5\n")
        p = check(self.d, f"{self.base}..{sha}", self.pat)
        self.assertEqual(p.returncode, 0, p.stdout)

    def test_missing_patterns_file(self):
        p = check(self.d, f"{self.base}..HEAD", os.path.join(self.tmp.name, "nope"))
        self.assertEqual(p.returncode, 2)


class LatchHook(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d = new_repo(self.tmp.name)
        self.clean0 = commit(self.d)
        self.private = commit(self.d, msg="fix secretbox-12")
        git(self.d, "reset", "-q", "--hard", self.clean0)
        self.clean1 = commit(self.d, text="more\n", msg="fine")
        git(self.d, "checkout", "-q", "--detach")  # master must not be checked out
        gd = os.path.join(self.d, ".git")
        os.makedirs(os.path.join(gd, "latch"))
        shutil.copy(SCRIPT, os.path.join(gd, "latch", "check_no_private.py"))
        self.pats = os.path.join(gd, "latch", "patterns.txt")
        with open(self.pats, "w") as fh:
            fh.write(PAT)
        hook = os.path.join(gd, "hooks", "reference-transaction")
        os.makedirs(os.path.dirname(hook), exist_ok=True)
        shutil.copy(HOOK, hook)
        os.chmod(hook, 0o755)
        self.hook = hook
        git(self.d, "branch", "-f", "master", self.clean0)  # hook installed: clean move ok

    def master(self):
        return git(self.d, "rev-parse", "master").stdout.strip()

    def test_private_refused(self):
        p = git(self.d, "branch", "-f", "master", self.private, check=False)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("private latch refused", p.stderr)
        self.assertEqual(self.master(), self.clean0)

    def test_clean_allowed(self):
        git(self.d, "branch", "-f", "master", self.clean1)
        self.assertEqual(self.master(), self.clean1)

    def test_other_branch_allowed(self):
        git(self.d, "branch", "other", self.private)
        git(self.d, "branch", "-f", "other", self.private)
        self.assertEqual(git(self.d, "rev-parse", "other").stdout.strip(), self.private)

    def test_old_history_not_rescanned(self):
        # master already sits on a private commit from before the latch;
        # `git branch -f` hands the hook a zero old value, and only the new
        # clean commit on top may be judged.
        os.rename(self.hook, self.hook + ".off")
        git(self.d, "branch", "-f", "master", self.private)
        os.rename(self.hook + ".off", self.hook)
        git(self.d, "checkout", "-q", "--detach", self.private)
        child = commit(self.d, text="child\n", msg="clean child")
        git(self.d, "branch", "-f", "master", child)
        self.assertEqual(self.master(), child)

    def test_fail_closed(self):
        os.remove(self.pats)
        p = git(self.d, "branch", "-f", "master", self.clean1, check=False)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("checker or patterns missing", p.stderr)
        self.assertEqual(self.master(), self.clean0)


if __name__ == "__main__":
    unittest.main()
