# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_KEEP_ONE
# purpose: Unit tests for keep_one.py, one per rule, on temporary directories
#   and temporary git repositories.
# END_TEST_KEEP_ONE

import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import keep_one  # noqa: E402

# keep_one holds every path under the data disk, and a build slot puts TMPDIR there: the fixtures
# live in /tmp, or every "would remove" case reads "protected".
tempfile.tempdir = "/tmp"

ROLES = ["coder"]


def git(args, cwd):
    subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t"] + args,
                   cwd=cwd, check=True, capture_output=True)


def touch(path, mtime):
    os.utime(path, (mtime, mtime))


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp())
        self.root = os.path.join(self.tmp, "root")
        os.mkdir(self.root)
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        # the pre-existing tests build trees a moment ago; the freshness rule
        # has its own tests below and sets the window explicitly
        old = keep_one.DEFAULT_FRESH_MINUTES
        keep_one.DEFAULT_FRESH_MINUTES = 0
        self.addCleanup(setattr, keep_one, "DEFAULT_FRESH_MINUTES", old)

    def mk(self, name, mtime, content="x"):
        p = os.path.join(self.root, name)
        os.makedirs(p)
        with open(os.path.join(p, "f"), "w") as f:
            f.write(content)
        touch(p, mtime)
        return p

    def run_main(self, *extra):
        return keep_one.main(["--root", self.root, "--roles", "coder"] + list(extra))

    def decisions(self):
        return {os.path.basename(e.path): e for e in keep_one.plan(self.root, ROLES)}


class Plain(Base):
    def test_1_dry_run_deletes_nothing(self):
        a = self.mk("coder1", 1000)
        b = self.mk("coder2", 2000)
        self.assertEqual(self.run_main(), 0)
        self.assertTrue(os.path.isdir(a) and os.path.isdir(b))

    def test_2_apply_deletes_candidate(self):
        a = self.mk("coder1", 1000)
        self.mk("coder2", 2000)
        self.assertEqual(self.run_main("--apply"), 0)
        self.assertFalse(os.path.exists(a))

    def test_3_active_stays(self):
        self.mk("coder1", 1000)
        b = self.mk("coder2", 2000)
        self.run_main("--apply")
        self.assertTrue(os.path.isdir(b))
        self.assertEqual(self.decisions()["coder2"].decision, "active")

    def test_4_symlink_outside_refused(self):
        outside = os.path.join(self.tmp, "outside")
        os.makedirs(outside)
        with open(os.path.join(outside, "keep"), "w") as f:
            f.write("data")
        os.symlink(outside, os.path.join(self.root, "coder1"))
        touch(os.path.join(self.root, "coder1"), 1000)
        os.utime(os.path.join(self.root, "coder1"), (1000, 1000), follow_symlinks=False)
        self.mk("coder2", 2000)
        self.run_main("--apply")
        self.assertTrue(os.path.exists(os.path.join(outside, "keep")))
        self.assertIn("outside", self.decisions()["coder1"].reason)
        ent = self.decisions()["coder1"]
        ok, msg = keep_one.apply_entry(
            keep_one.Entry(ent.path, 0, "delete", "dir"), self.root, ROLES)
        self.assertFalse(ok)
        self.assertIn("refused", msg)
        self.assertTrue(os.path.exists(os.path.join(outside, "keep")))

    def test_4d_agent_session_dir_protected(self):
        # an agent session's scratch directory (claude-<uid>) is never a stale tree
        session = "claude-" + "%d"
        for p in (os.path.join(self.root, session % 0),
                  os.path.join(self.root, session % 1000, "coder1")):
            self.assertEqual(keep_one.protected_reason(p), "protected", p)
        self.assertEqual(keep_one.protected_reason(os.path.join(self.root, "claude-notes")), "")
        self.assertEqual(keep_one.protected_reason(os.path.join(self.root, "coder1")), "")

    def test_4c_no_rights_keeps(self):
        a = self.mk("coder1", 1000)
        self.mk("coder2", 2000)
        orig = shutil.rmtree

        def deny(path, *args, **kw):
            raise PermissionError(13, "Permission denied", path)
        shutil.rmtree = deny
        try:
            ent = self.decisions()["coder1"]
            ok, msg = keep_one.apply_entry(ent, self.root, ROLES)
            self.assertFalse(ok)
            self.assertEqual(msg, "держу: нет прав")
            self.assertEqual(self.run_main("--apply"), 0)
        finally:
            shutil.rmtree = orig
        self.assertTrue(os.path.isdir(a))

    def test_4b_root_refused(self):
        self.assertEqual(keep_one.main(["--root", "/", "--roles", "coder"]), 2)
        self.assertEqual(keep_one.main(["--root", "", "--roles", "coder"]), 2)

    def test_5_protected_kept(self):
        q = self.mk("coder1", 1000)
        open(os.path.join(q, "disk.qcow2"), "w").close()
        touch(q, 1000)
        r = self.mk("coder3", 1100)
        os.makedirs(os.path.join(r, "android-eb956ffa-release"))
        touch(r, 1100)
        self.mk("coder9", 2000)
        self.run_main("--apply")
        self.assertTrue(os.path.isdir(q) and os.path.isdir(r))
        d = self.decisions()
        self.assertIn("защищено", d["coder1"].reason)
        self.assertIn("защищено", d["coder3"].reason)


class Roles(Base):
    def test_10_roles_are_full_names(self):
        for n, m in (("lead-a", 1000), ("lead-b", 2000), ("lead-a2", 500)):
            self.mk(n, m)
        d = {os.path.basename(e.path): e
             for e in keep_one.plan(self.root, ["lead-a", "lead-b"])}
        self.assertEqual(d["lead-a"].decision, "active")
        self.assertEqual(d["lead-a2"].decision, "delete")
        self.assertEqual(d["lead-b"].decision, "active")

    def test_10b_role_is_not_a_prefix(self):
        for n, m in (("lead-a", 1000), ("lead-b", 2000)):
            self.mk(n, m)
        self.assertEqual(keep_one.plan(self.root, ["lead"]), [])

    def test_11_lone_role_never_candidate(self):
        a = self.mk("lead-a", 1)
        self.mk("lead-b", 9)
        self.run_main_roles("lead-a,lead-b")
        self.assertTrue(os.path.isdir(a))

    def run_main_roles(self, roles):
        return keep_one.main(["--root", self.root, "--roles", roles, "--apply"])


class State(Base):
    def setUp(self):
        super().setUp()
        self.state = os.path.join(self.tmp, "state")
        os.mkdir(self.state)
        self.canon = os.path.join(self.tmp, "canon")
        os.mkdir(self.canon)
        git(["init", "-q", "-b", "master"], self.canon)
        git(["commit", "-q", "--allow-empty", "-m", "c"], self.canon)
        git(["checkout", "-q", "-b", "task/alive"], self.canon)
        git(["commit", "-q", "--allow-empty", "-m", "unmerged"], self.canon)
        git(["checkout", "-q", "master"], self.canon)

    def mks(self, n):
        p = os.path.join(self.state, n)
        os.makedirs(p)
        open(os.path.join(p, "f"), "w").write("x")
        return p

    def test_12_state_only_dead_task_dirs(self):
        dead = self.mks("task_dead")
        alive = self.mks("task_alive")
        svc = self.mks("build-tree")
        core = self.mks("core-store")
        rc = keep_one.main(["--root", self.root, "--roles", "coder", "--state", self.state,
                            "--live-from", self.canon, "--apply"])
        self.assertEqual(rc, 0)
        self.assertFalse(os.path.exists(dead))
        self.assertTrue(all(os.path.isdir(p) for p in (alive, svc, core)))

    def test_12b_merged_branch_store_goes_unmerged_and_candidate_stay(self):
        git(["branch", "task/merged"], self.canon)  # tip == master: merged
        git(["checkout", "-q", "-b", "task/cand"], self.canon)  # merged too, but a candidate
        git(["commit", "-q", "--allow-empty", "-m", "cand"], self.canon)
        git(["checkout", "-q", "master"], self.canon)
        git(["merge", "-q", "--ff-only", "task/cand"], self.canon)
        sha =subprocess.run(["git", "rev-parse", "task/cand"], cwd=self.canon,
                             capture_output=True, text=True, check=True).stdout.strip()
        merged = self.mks("task_merged")
        alive = self.mks("task_alive")
        cand = self.mks("task_cand")
        os.environ["PB_BUNDLES_CANDIDATES"] = sha[:8]
        self.addCleanup(os.environ.pop, "PB_BUNDLES_CANDIDATES", None)
        live = keep_one.live_dirs(self.canon)
        self.assertEqual(live, {"task_alive", "task_cand"})
        rc = keep_one.main(["--root", self.root, "--roles", "coder", "--state", self.state,
                            "--live-from", self.canon, "--apply"])
        self.assertEqual(rc, 0)
        self.assertFalse(os.path.exists(merged))
        self.assertTrue(os.path.isdir(alive))
        self.assertTrue(os.path.isdir(cand))

    def test_13b_live_dirs_does_not_use_ls_remote(self):
        # ls-remote goes through upload-pack, which refuses a linked worktree owned by
        # another user ("detected dubious ownership"); a git wrapper in PATH reproduces
        # that refusal for ls-remote only. Checked on a normal and on a bare repository.
        real = shutil.which("git")
        wrap = os.path.join(self.tmp, "bin")
        os.mkdir(wrap)
        with open(os.path.join(wrap, "git"), "w") as f:
            f.write('#!/bin/sh\nfor a in "$@"; do\n  if [ "$a" = ls-remote ]; then '
                    'echo "fatal: detected dubious ownership in repository" >&2; exit 128; fi\n'
                    'done\nexec %s "$@"\n' % real)
        os.chmod(os.path.join(wrap, "git"), 0o755)
        bare = os.path.join(self.tmp, "bare.git")
        subprocess.run([real, "clone", "-q", "--bare", self.canon, bare], check=True,
                       capture_output=True)
        old = os.environ["PATH"]
        os.environ["PATH"] = wrap + os.pathsep + old
        self.addCleanup(os.environ.__setitem__, "PATH", old)
        self.assertEqual(keep_one.live_dirs(self.canon), {"task_alive"})
        self.assertEqual(keep_one.live_dirs(bare), {"task_alive"})

    def test_13_ls_remote_failure_refuses(self):
        dead = self.mks("task_dead")
        rc = keep_one.main(["--root", self.root, "--roles", "coder", "--state", self.state,
                            "--live-from", os.path.join(self.tmp, "nope"), "--apply"])
        self.assertEqual(rc, 2)
        self.assertTrue(os.path.isdir(dead))


class Nested(Base):
    def setUp(self):
        super().setUp()
        self.main = os.path.join(self.tmp, "main")
        os.mkdir(self.main)
        git(["init", "-q", "-b", "master"], self.main)
        git(["commit", "-q", "--allow-empty", "-m", "c1"], self.main)
        git(["update-ref", "refs/remotes/origin/master", "HEAD"], self.main)

    def executor(self):
        a = self.mk("coder1", 1000)
        tree = os.path.join(a, "wt")
        git(["worktree", "add", "-q", "-b", "nb", tree, "master"], self.main)
        touch(a, 1000)
        self.mk("coder2", 2000)
        return a, tree

    def listing(self):
        return subprocess.run(["git", "worktree", "list"], cwd=self.main,
                              capture_output=True, text=True).stdout

    def test_9_nested_git_dir_kept(self):
        a = self.mk("coder1", 1000)
        os.makedirs(os.path.join(a, "wt", ".git"))
        touch(a, 1000)
        self.mk("coder2", 2000)
        self.run_main("--apply")
        self.assertTrue(os.path.isdir(a))
        self.assertIn("git-дерево", self.decisions()["coder1"].reason)

    def test_9a_merged_clean_nested_removed(self):
        a, tree = self.executor()
        self.assertEqual(self.run_main("--apply"), 0)
        self.assertFalse(os.path.exists(a))
        self.assertNotIn("wt", self.listing())

    def test_9b_dirty_nested_kept(self):
        a, tree = self.executor()
        open(os.path.join(tree, "new"), "w").write("u")
        touch(a, 1000)
        self.run_main("--apply")
        self.assertTrue(os.path.isdir(a))
        self.assertEqual(self.decisions()["coder1"].reason, "незакоммиченные изменения")
        self.assertIn("wt", self.listing())

    def test_9c_unmerged_nested_kept(self):
        a, tree = self.executor()
        git(["commit", "-q", "--allow-empty", "-m", "w"], tree)
        touch(a, 1000)
        self.run_main("--apply")
        self.assertTrue(os.path.isdir(a))
        self.assertEqual(self.decisions()["coder1"].reason, "невлитая ветка")

    def test_9d_missing_owner_kept(self):
        a = self.mk("coder1", 1000)
        tree = os.path.join(a, "wt")
        os.makedirs(tree)
        open(os.path.join(tree, ".git"), "w").write(
            "gitdir: " + os.path.join(self.tmp, "gone", ".git", "worktrees", "wt"))
        touch(a, 1000)
        self.mk("coder2", 2000)
        self.run_main("--apply")
        self.assertTrue(os.path.isdir(a))
        self.assertEqual(self.decisions()["coder1"].reason, "владелец не читается " + tree)

    def test_9e_dry_run_touches_nothing(self):
        a, tree = self.executor()
        self.assertEqual(self.run_main(), 0)
        self.assertTrue(os.path.isdir(tree))
        self.assertIn("wt", self.listing())
        e = self.decisions()["coder1"]
        self.assertEqual(e.decision, "delete")
        self.assertEqual(e.nested[0][2], "убрать")


class Git(Base):
    def setUp(self):
        super().setUp()
        self.main = os.path.join(self.tmp, "main")
        os.mkdir(self.main)
        git(["init", "-q", "-b", "master"], self.main)
        git(["commit", "-q", "--allow-empty", "-m", "c1"], self.main)
        git(["update-ref", "refs/remotes/origin/master", "HEAD"], self.main)

    def wt(self, name, mtime, branch=None):
        p = os.path.join(self.root, name)
        git(["worktree", "add", "-q", "-b", branch or name, p, "master"], self.main)
        touch(p, mtime)
        return p

    def test_6_dirty_worktree_kept(self):
        a = self.wt("coder1", 1000)
        with open(os.path.join(a, "new"), "w") as f:
            f.write("u")
        touch(a, 1000)
        self.wt("coder2", 2000)
        self.run_main("--apply")
        self.assertTrue(os.path.isdir(a))
        self.assertIn("незакоммиченные", self.decisions()["coder1"].reason)

    def test_7_unmerged_branch_kept(self):
        a = self.wt("coder1", 1000)
        git(["commit", "-q", "--allow-empty", "-m", "work"], a)
        touch(a, 1000)
        self.wt("coder2", 2000)
        self.run_main("--apply")
        self.assertTrue(os.path.isdir(a))
        self.assertIn("невлитая ветка coder1", self.decisions()["coder1"].reason)

    def test_8_clean_merged_removed_via_git(self):
        a = self.wt("coder1", 1000)
        self.wt("coder2", 2000)
        self.run_main("--apply")
        self.assertFalse(os.path.exists(a))
        out = subprocess.run(["git", "worktree", "list"], cwd=self.main,
                             capture_output=True, text=True).stdout
        self.assertNotIn("coder1", out)
        self.assertIn("coder2", out)


class Target(Base):
    ROLES = ["lead-product"]

    def setUp(self):
        super().setUp()
        self.root = os.path.join(self.tmp, "lead-product")
        os.mkdir(self.root)

    def tmain(self, *extra):
        return keep_one.main(["--root", self.root, "--roles", "lead-product"] + list(extra))

    def test_20_target_takes_only_named(self):
        a = self.mk("cargo-target", 1000)
        b = self.mk("other", 1000)
        self.assertEqual(self.tmain("--target", "cargo-target", "--apply"), 0)
        self.assertFalse(os.path.exists(a))
        self.assertTrue(os.path.isdir(b))

    def test_21_dotdot_and_slash_refused(self):
        a = self.mk("cargo-target", 1000)
        for bad in ("..", "../x", "a/b", "/etc", ".", "./cargo-target", "x/../cargo-target"):
            self.assertEqual(self.tmain("--target", bad, "--apply"), 2, bad)
        self.assertTrue(os.path.isdir(a))

    def test_22_root_not_a_role_refused(self):
        other = os.path.join(self.tmp, "elsewhere")
        os.mkdir(other)
        os.makedirs(os.path.join(other, "t"))
        rc = keep_one.main(["--root", other, "--roles", "lead-product",
                            "--target", "t", "--apply"])
        self.assertEqual(rc, 2)
        self.assertTrue(os.path.isdir(os.path.join(other, "t")))

    def test_23_symlink_target_outside_refused(self):
        outside = os.path.join(self.tmp, "outside")
        os.makedirs(outside)
        open(os.path.join(outside, "keep"), "w").write("d")
        os.symlink(outside, os.path.join(self.root, "cargo-target"))
        self.assertEqual(self.tmain("--target", "cargo-target", "--apply"), 2)
        self.assertTrue(os.path.exists(os.path.join(outside, "keep")))

    def test_24_busy_process_keeps(self):
        a = self.mk("cargo-target", 1000)
        proc = os.path.join(self.tmp, "proc")
        os.makedirs(os.path.join(proc, "4242"))
        os.symlink(os.path.join(a, "sub"), os.path.join(proc, "4242", "cwd"))
        os.makedirs(os.path.join(proc, "17"))
        os.symlink("/usr/bin/x", os.path.join(proc, "17", "cwd"))
        e = keep_one.plan(self.root, ["lead-product"], targets=["cargo-target"], proc=proc)[0]
        self.assertEqual(e.decision, "keep")
        self.assertEqual(e.reason, "занят pid 4242")
        # exe and fd are looked at too
        os.unlink(os.path.join(proc, "4242", "cwd"))
        os.makedirs(os.path.join(proc, "4242", "fd"))
        os.symlink(os.path.join(a, "f"), os.path.join(proc, "4242", "fd", "3"))
        e = keep_one.plan(self.root, ["lead-product"], targets=["cargo-target"], proc=proc)[0]
        self.assertEqual(e.reason, "занят pid 4242")
        os.unlink(os.path.join(proc, "4242", "fd", "3"))
        e = keep_one.plan(self.root, ["lead-product"], targets=["cargo-target"], proc=proc)[0]
        self.assertEqual(e.decision, "delete")

    def test_25_busy_applies_to_group_mode(self):
        self.root = os.path.join(self.tmp, "coder")
        os.mkdir(self.root)
        a = self.mk("coder1", 1000)
        self.mk("coder2", 2000)
        proc = os.path.join(self.tmp, "proc")
        os.makedirs(os.path.join(proc, "9"))
        os.symlink(a, os.path.join(proc, "9", "cwd"))
        d = {os.path.basename(e.path): e for e in keep_one.plan(self.root, ["coder"], proc=proc)}
        self.assertEqual(d["coder1"].reason, "занят pid 9")

    def test_26_fresh_file_keeps(self):
        a = self.mk("cargo-target", 1000)
        os.utime(os.path.join(a, "f"), (5000, 5000))
        kw = dict(targets=["cargo-target"], proc=os.path.join(self.tmp, "noproc"))
        e = keep_one.plan(self.root, ["lead-product"], clock=lambda: 5000 + 59 * 60,
                          fresh_minutes=60, **kw)[0]
        self.assertEqual((e.decision, e.reason), ("keep", "свежие файлы"))
        e = keep_one.plan(self.root, ["lead-product"], clock=lambda: 5000 + 61 * 60,
                          fresh_minutes=60, **kw)[0]
        self.assertEqual(e.decision, "delete")

    def test_27_dry_run_deletes_nothing(self):
        a = self.mk("cargo-target", 1000)
        self.assertEqual(self.tmain("--target", "cargo-target"), 0)
        self.assertTrue(os.path.isdir(a))

    def test_28_default_window_is_sixty_minutes(self):
        a = self.mk("cargo-target", 1000)
        self.assertEqual(self.tmain("--target", "cargo-target", "--fresh-minutes", "60", "--apply"), 0)
        self.assertTrue(os.path.isdir(a))  # f was written just now


SHAS = {}


def sha8(c):
    return SHAS[c][:8]


def out_of(fn, *a):
    import contextlib
    import io
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = fn(*a)
    return rc, buf.getvalue()


class Bundles(Base):
    def setUp(self):
        super().setUp()
        self.old_env = os.environ.pop("KEEP_ONE_PROTECT", None)
        self.addCleanup(lambda: os.environ.update({"KEEP_ONE_PROTECT": self.old_env}) if self.old_env else None)
        self.bundles = os.path.join(self.tmp, "bundles")
        os.mkdir(self.bundles)
        self.journal = os.path.join(self.tmp, "journal.tsv")
        self.jl = []
        # master history a <- b <- c; x is a commit on a side branch, not in master
        self.repo = os.path.join(self.tmp, "repo")
        os.mkdir(self.repo)
        git(["init", "-q", "-b", "master"], self.repo)
        for c in "abc":
            git(["commit", "-q", "--allow-empty", "-m", c], self.repo)
            SHAS[c] = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.repo, capture_output=True,
                                     text=True).stdout.strip()
        git(["checkout", "-q", "-b", "side", "HEAD~1"], self.repo)
        git(["commit", "-q", "--allow-empty", "-m", "x"], self.repo)
        SHAS["x"] = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.repo, capture_output=True,
                                   text=True).stdout.strip()
        git(["checkout", "-q", "master"], self.repo)

    def d(self, name, size=10):
        p = os.path.join(self.bundles, name)
        os.makedirs(p)
        with open(os.path.join(p, "f"), "w") as f:
            f.write("x" * size)
        return p

    def ok(self, c, ts, verdict="OK", br="task/x"):
        self.jl.append("\t".join(["2026-01-01T%sZ" % ts, SHAS[c], br, verdict, "1", "t", "rc=0"]))

    def run_b(self, *extra):
        with open(self.journal, "w") as f:
            f.write("\n".join(self.jl) + "\n")
        return out_of(keep_one.main, ["--bundles-root", self.bundles, "--journal", self.journal,
                                         "--master-repo", self.repo] + list(extra))

    def exists(self, name):
        return os.path.lexists(os.path.join(self.bundles, name))

    def linux_and_windows(self):
        for c in "abc":
            self.d(sha8(c))
            self.d(sha8(c) + "-pkg")
            self.d("windows-%s-release" % sha8(c))
        self.ok("a", "01:00:00")
        self.ok("b", "02:00:00")
        self.ok("c", "03:00:00", verdict="FAIL")

    def test_1_keeps_newest_ok_per_platform_and_removes_older_on_apply(self):
        self.linux_and_windows()
        rc, out = self.run_b()
        self.assertEqual(rc, 0)
        self.assertIn("would remove %s " % sha8("a"), out)
        self.assertIn("would remove %s-pkg " % sha8("a"), out)
        self.assertIn("would remove windows-%s-release " % sha8("a"), out)
        self.assertIn("would remove %s " % sha8("c"), out)  # newer but FAIL: not the keeper
        self.assertIn("kept %s " % sha8("b"), out)
        self.assertIn("kept %s-pkg " % sha8("b"), out)
        self.assertIn("kept windows-%s-release " % sha8("b"), out)
        self.assertRegex(out, r"dry run: would free \d")
        self.assertTrue(self.exists(sha8("a")))
        rc, out = self.run_b("--apply")
        self.assertEqual(rc, 0)
        self.assertIn("removed %s " % sha8("a"), out)
        for n in (sha8("a"), sha8("a") + "-pkg", "windows-%s-release" % sha8("a"), sha8("c")):
            self.assertFalse(self.exists(n), n)
        for n in (sha8("b"), sha8("b") + "-pkg", "windows-%s-release" % sha8("b")):
            self.assertTrue(self.exists(n), n)

    def test_2_never_touches_store_release_devctl_unknown_latest(self):
        self.linux_and_windows()
        keepers = ["check-store", "debug-store", "release-1.0.1", "devctl-a022fe46", "mystery",
                   "android-latest", "android-release-latest", "windows-release-latest",
                   sha8("a") + "-store"]
        for n in keepers:
            self.d(n)
        rc, out = self.run_b("--apply")
        self.assertEqual(rc, 0)
        for n in keepers:
            self.assertTrue(self.exists(n), n)
            self.assertIn("kept %s " % n, out)
            if n.endswith("-store") or n.startswith(("release-", "devctl-")):
                self.assertRegex(out, r"kept %s \S+ never touched" % re.escape(n))  # by its own rule, not as unknown
        self.assertIn("kept mystery 10B unknown, kept", out)

    def test_3_platform_without_green_build_loses_nothing(self):
        self.d("android-%s-release" % sha8("a"))
        self.d("android-%s-release" % sha8("b"))
        self.d("android-latest")
        self.ok("a", "01:00:00", verdict="BASELINE")
        self.ok("b", "02:00:00", verdict="FAIL")
        rc, out = self.run_b("--apply")
        self.assertEqual(rc, 0)
        for n in ("android-%s-release" % sha8("a"), "android-%s-release" % sha8("b"), "android-latest"):
            self.assertTrue(self.exists(n))
        self.assertIn("no OK build of android", out)

    def test_4_ok_for_a_revision_not_in_the_root_does_not_make_a_keeper(self):
        self.d(sha8("a"))
        self.d(sha8("b"))
        self.ok("c", "09:00:00")  # newest OK, but not in the root
        rc, out = self.run_b("--apply")
        self.assertTrue(self.exists(sha8("a")) and self.exists(sha8("b")))
        self.assertNotRegex(out, r"(?m)^removed ")

    def test_5_latest_link_moves_only_on_apply_and_only_if_present(self):
        self.linux_and_windows()
        os.symlink(sha8("a"), os.path.join(self.bundles, "latest"))
        self.run_b()
        self.assertEqual(os.readlink(os.path.join(self.bundles, "latest")), sha8("a"))
        self.run_b("--apply")
        self.assertEqual(os.readlink(os.path.join(self.bundles, "latest")), sha8("b"))
        # no link: none created
        os.unlink(os.path.join(self.bundles, "latest"))
        self.run_b("--apply")
        self.assertFalse(self.exists("latest"))

    def test_6_latest_untouched_without_a_green_linux_build(self):
        self.d(sha8("a"))
        os.symlink(sha8("a"), os.path.join(self.bundles, "latest"))
        self.ok("a", "01:00:00", verdict="FAIL")
        self.run_b("--apply")
        self.assertEqual(os.readlink(os.path.join(self.bundles, "latest")), sha8("a"))
        self.assertTrue(self.exists(sha8("a")))

    def test_7_symlink_out_is_not_followed(self):
        self.linux_and_windows()
        outside = os.path.join(self.tmp, "outside")
        os.makedirs(outside)
        with open(os.path.join(outside, "precious"), "w") as f:
            f.write("p")
        os.symlink(outside, os.path.join(self.bundles, sha8("x")))
        self.ok("x", "00:30:00")
        rc, out = self.run_b("--apply")
        self.assertTrue(os.path.exists(os.path.join(outside, "precious")))
        self.assertTrue(os.path.islink(os.path.join(self.bundles, sha8("x"))))

    def test_11_ok_outside_master_is_not_chosen(self):
        self.d(sha8("a"))
        self.d(sha8("x"))
        self.ok("a", "01:00:00")
        self.ok("x", "09:00:00")  # newest OK, but not in master
        rc, out = self.run_b("--apply")
        self.assertTrue(self.exists(sha8("a")))
        self.assertFalse(self.exists(sha8("x")))

    def test_12_only_ok_outside_master_touches_nothing(self):
        self.d(sha8("a"))
        self.d(sha8("x"))
        self.ok("x", "09:00:00")
        self.d("windows-%s-release" % sha8("x"))
        os.symlink(sha8("a"), os.path.join(self.bundles, "latest"))
        self.run_b("--apply")
        self.assertTrue(self.exists(sha8("a")) and self.exists(sha8("x")))
        self.assertTrue(self.exists("windows-%s-release" % sha8("x")))
        self.assertEqual(os.readlink(os.path.join(self.bundles, "latest")), sha8("a"))

    def test_13_choice_follows_history_not_journal_time(self):
        self.d(sha8("a"))
        self.d(sha8("b"))
        self.ok("b", "01:00:00")
        self.ok("a", "09:00:00")  # recorded later, but older in history
        self.run_b("--apply")
        self.assertTrue(self.exists(sha8("b")))
        self.assertFalse(self.exists(sha8("a")))

    def test_14_mixed_seven_and_nine_column_journal(self):
        self.d(sha8("a"))
        self.d(sha8("b"))
        self.d(sha8("c"))
        os.symlink(sha8("a"), os.path.join(self.bundles, "latest"))
        t = "2026-01-01T%sZ"
        # old 7-column OK for a; new 9-column OK for b; new 9-column FAIL for c with a step and delays
        self.jl.append("\t".join([t % "01:00:00", SHAS["a"], "task/x", "OK", "1", "t", "rc=0"]))
        self.jl.append("\t".join([t % "02:00:00", SHAS["b"], "task/x", "OK", "1", "t", "rc=0", "step=-", "delays=-"]))
        self.jl.append("\t".join([t % "03:00:00", SHAS["c"], "task/x", "FAIL", "1", "t", "rc=1", "step=send_message",
                                  "delays=send_message:900/500,sync:10/60"]))
        self.run_b("--apply")
        self.assertTrue(self.exists(sha8("b")))
        self.assertFalse(self.exists(sha8("a")))
        self.assertEqual(os.readlink(os.path.join(self.bundles, "latest")), sha8("b"))
        # the old shape alone chooses the same way
        self.jl[:] = [self.jl[0]]
        self.d(sha8("a"))
        self.run_b("--apply")
        self.assertTrue(self.exists(sha8("a")))

    def test_8_bad_roots_refused(self):
        with open(self.journal, "w") as f:
            f.write("")
        for root in ("", "/", os.path.join(self.tmp, "missing")):
            rc, out = out_of(keep_one.main, ["--bundles-root", root, "--journal", self.journal, "--apply"])
            self.assertEqual(rc, 2, root)
            self.assertIn("refused", out)
        rc, out = out_of(keep_one.main, ["--bundles-root", self.bundles, "--journal", os.path.join(self.tmp, "none")])
        self.assertEqual(rc, 2)

    def test_9_protect_list_param_and_env(self):
        self.linux_and_windows()
        os.environ["KEEP_ONE_PROTECT"] = os.path.join(self.bundles, sha8("a"))
        try:
            rc, out = self.run_b("--protect", os.path.join(self.bundles, "windows-%s-release" % sha8("a")), "--apply")
        finally:
            del os.environ["KEEP_ONE_PROTECT"]
        self.assertTrue(self.exists(sha8("a")))
        self.assertTrue(self.exists("windows-%s-release" % sha8("a")))
        self.assertFalse(self.exists(sha8("a") + "-pkg"))

    def test_10_dry_run_removes_nothing(self):
        self.linux_and_windows()
        before = sorted(os.listdir(self.bundles))
        self.run_b()
        self.assertEqual(sorted(os.listdir(self.bundles)), before)

    def link(self, name):
        p = os.path.join(self.bundles, name)
        return os.readlink(p) if os.path.islink(p) else None

    def test_11_platform_links_each_to_own_newest(self):
        self.d(sha8("a"))
        self.d(sha8("b"))
        self.d("android-%s-release" % sha8("b"))
        self.d("android-%s-release" % sha8("c"))
        self.ok("a", "01:00:00")
        self.ok("b", "02:00:00")
        self.ok("c", "03:00:00")
        os.symlink(sha8("a"), os.path.join(self.bundles, "latest-linux"))
        self.run_b()
        self.assertEqual(self.link("latest-linux"), sha8("a"))  # dry run changes nothing
        self.assertIsNone(self.link("latest-android"))
        rc, out = self.run_b("--apply")
        self.assertEqual(rc, 0)
        self.assertEqual(self.link("latest-linux"), sha8("b"))
        self.assertEqual(self.link("latest-android"), "android-%s-release" % sha8("c"))
        self.assertTrue(self.exists(sha8("b")) and self.exists("android-%s-release" % sha8("c")))

    def test_12_platform_without_ok_leaves_its_link(self):
        self.d(sha8("b"))
        self.d("android-%s-release" % sha8("b"))
        self.ok("b", "02:00:00")
        self.jl[0] = self.jl[0].replace("\tOK\t", "\tFAIL\t")
        self.d(sha8("c"))
        self.ok("c", "03:00:00")
        os.symlink("android-gone-release", os.path.join(self.bundles, "latest-android"))
        rc, out = self.run_b("--apply")
        self.assertEqual(self.link("latest-android"), "android-gone-release")
        self.assertIn("no OK build of android", out)
        self.assertEqual(self.link("latest-linux"), sha8("c"))

    def test_13_candidate_is_not_removed_even_if_old(self):
        self.linux_and_windows()
        self.d("android-%s-release" % sha8("a"))
        self.d("android-%s-release" % sha8("b"))
        self.ok("b", "04:00:00")
        os.environ["PB_BUNDLES_CANDIDATES"] = "%s:%s" % ("zz", SHAS["a"])
        try:
            rc, out = self.run_b("--apply")
        finally:
            del os.environ["PB_BUNDLES_CANDIDATES"]
        for n in (sha8("a"), sha8("a") + "-pkg", "windows-%s-release" % sha8("a"),
                  "android-%s-release" % sha8("a")):
            self.assertTrue(self.exists(n), n)
        self.assertRegex(out, r"kept %s \S+ candidate" % sha8("a"))
        self.assertTrue(self.exists("android-%s-release" % sha8("b")))


class Trees(Base):
    def setUp(self):
        super().setUp()
        self.trees = os.path.join(self.tmp, "trees")
        self.role = os.path.join(self.trees, "lead-x")
        os.makedirs(self.role)
        seed = os.path.join(self.tmp, "seed")
        os.mkdir(seed)
        git(["init", "-q", "-b", "master"], seed)
        git(["commit", "-q", "--allow-empty", "-m", "base"], seed)
        self.canon = os.path.join(self.tmp, "canon.git")
        subprocess.run(["git", "clone", "-q", "--bare", seed, self.canon], check=True, capture_output=True)

    def wt(self, name, br):
        p = os.path.join(self.role, name)
        git(["worktree", "add", "-q", "-b", br, p, "master"], self.canon)
        return p

    def run_t(self, *extra):
        return out_of(keep_one.main, ["--trees-root", self.trees, "--roles", "lead-x"] + list(extra))

    def test_1_merged_clean_idle_tree_is_removed_only_on_apply(self):
        p = self.wt("wt-a", "a")
        rc, out = self.run_t()
        self.assertIn("would remove %s " % p, out)
        self.assertTrue(os.path.isdir(p))
        rc, out = self.run_t("--apply")
        self.assertEqual(rc, 0)
        self.assertIn("removed %s " % p, out)
        self.assertFalse(os.path.exists(p))
        self.assertTrue(os.path.isdir(self.canon))

    def test_2_unmerged_commit_holds(self):
        p = self.wt("wt-a", "a")
        git(["commit", "-q", "--allow-empty", "-m", "work"], p)
        rc, out = self.run_t("--apply")
        self.assertTrue(os.path.isdir(p))
        self.assertIn("commits not in master", out)

    def test_3_dirty_status_holds(self):
        p = self.wt("wt-a", "a")
        with open(os.path.join(p, "new"), "w") as f:
            f.write("x")
        rc, out = self.run_t("--apply")
        self.assertTrue(os.path.isdir(p))
        self.assertIn("uncommitted changes", out)

    def test_4_busy_process_holds(self):
        p = self.wt("wt-a", "a")
        proc = os.path.join(self.tmp, "proc")
        os.makedirs(os.path.join(proc, "7"))
        os.symlink(p, os.path.join(proc, "7", "cwd"))
        lines = keep_one.plan_trees(self.trees, ["lead-x"], proc=proc)
        self.assertEqual((lines[0].verb, lines[0].reason), ("kept", "busy pid 7"))

    def test_5_protected_holds_by_param_and_env(self):
        p = self.wt("wt-a", "a")
        q = self.wt("wt-b", "b")
        os.environ["KEEP_ONE_PROTECT"] = q
        try:
            rc, out = self.run_t("--protect", p, "--apply")
        finally:
            del os.environ["KEEP_ONE_PROTECT"]
        self.assertTrue(os.path.isdir(p) and os.path.isdir(q))
        self.assertEqual(out.count("protected"), 2)

    def test_6_dry_run_removes_nothing(self):
        p = self.wt("wt-a", "a")
        self.run_t()
        self.assertTrue(os.path.isdir(p))

    def test_7_removal_is_not_forced(self):
        # a locked worktree: plain `git worktree remove` refuses, the tree stays
        p = self.wt("wt-a", "a")
        git(["worktree", "lock", p], self.canon)
        rc, out = self.run_t("--apply")
        self.assertEqual(rc, 1)
        self.assertTrue(os.path.isdir(p))

    def test_8_only_limits_candidates(self):
        p = self.wt("wt-a", "a")
        q = self.wt("wt-b", "b")
        rc, out = self.run_t("--tree", p, "--apply")
        self.assertFalse(os.path.exists(p))
        self.assertTrue(os.path.isdir(q))
        outside = os.path.join(self.tmp, "elsewhere")
        os.mkdir(outside)
        rc, out = self.run_t("--tree", outside, "--apply")
        self.assertIn("not under a role of the root", out)
        self.assertTrue(os.path.isdir(outside))

    def test_9_bad_roots_refused_and_symlink_out(self):
        for root in ("", "/", os.path.join(self.tmp, "missing")):
            rc, out = out_of(keep_one.main, ["--trees-root", root, "--roles", "lead-x", "--apply"])
            self.assertEqual(rc, 2, root)
        outside = os.path.join(self.tmp, "outside-role")
        os.makedirs(os.path.join(outside, "wt-z"))
        os.symlink(outside, os.path.join(self.trees, "lead-y"))
        rc, out = out_of(keep_one.main, ["--trees-root", self.trees, "--roles", "lead-y", "--apply"])
        self.assertTrue(os.path.isdir(os.path.join(outside, "wt-z")))

    def test_10_non_worktree_dir_kept(self):
        d = os.path.join(self.role, "scratch")
        os.mkdir(d)
        rc, out = self.run_t("--apply")
        self.assertTrue(os.path.isdir(d))
        self.assertIn("not a worktree", out)

    def orphan(self, name, br):
        seed = os.path.join(self.tmp, "seed")
        p = os.path.join(self.role, name)
        git(["worktree", "add", "-q", "-b", br, p, "master"], seed)
        shutil.rmtree(os.path.join(seed, ".git", "worktrees", name))
        return p

    def test_11_orphaned_tree_removed_only_on_apply(self):
        p = self.orphan("wt-o", "o")
        rc, out = self.run_t()
        self.assertRegex(out, r"would remove %s .*orphaned" % re.escape(p))
        self.assertTrue(os.path.isdir(p))
        rc, out = self.run_t("--apply")
        self.assertEqual(rc, 0)
        self.assertIn("removed %s " % p, out)
        self.assertFalse(os.path.exists(p))
        self.assertTrue(os.path.isdir(self.canon))

    def test_12_orphaned_but_protected_kept(self):
        p = self.orphan("wt-o", "o")
        rc, out = self.run_t("--protect", p, "--apply")
        self.assertTrue(os.path.isdir(p))
        self.assertIn("kept %s " % p, out)
        self.assertIn("protected", out)

    def test_13_existing_gitdir_with_changes_kept_as_before(self):
        p = self.wt("wt-a", "a")
        with open(os.path.join(p, "new"), "w") as f:
            f.write("x")
        rc, out = self.run_t("--apply")
        self.assertTrue(os.path.isdir(p))
        self.assertIn("uncommitted changes", out)
        self.assertNotIn("orphaned", out)

    def test_14_gitdir_outside_worktrees_dir_kept(self):
        d = os.path.join(self.role, "wt-x")
        os.mkdir(d)
        with open(os.path.join(d, ".git"), "w") as f:
            f.write("gitdir: %s\n" % os.path.join(self.tmp, "elsewhere", "gone"))
        rc, out = self.run_t("--apply")
        self.assertTrue(os.path.isdir(d))
        self.assertNotIn("orphaned", out)

    def test_15_git_directory_kept(self):
        d = os.path.join(self.role, "wt-d")
        os.makedirs(os.path.join(d, ".git"))
        rc, out = self.run_t("--apply")
        self.assertTrue(os.path.isdir(d))
        self.assertNotIn("orphaned", out)

    def test_16_unremovable_entry_keeps_whole_tree(self):
        # os.access is always true for root, so the check is injected
        p = self.orphan("wt-o", "o")
        sub = os.path.join(p, "sub")
        os.makedirs(sub)
        with open(os.path.join(sub, "f"), "w") as f:
            f.write("x")
        acc = lambda path, mode: os.path.realpath(path) != os.path.realpath(sub)  # noqa: E731
        lines = keep_one.plan_trees(self.trees, ["lead-x"], only=[p], access=acc)
        self.assertEqual([(l.verb, l.name) for l in lines], [("kept", p)])
        self.assertRegex(lines[0].reason, r"^not removable by .+: 1 entries, e\.g\. sub/f$")
        self.assertTrue(os.path.isfile(os.path.join(sub, "f")))
        # a regular merged tree is judged the same way: its parent is not writable
        q = self.wt("wt-n", "n")
        acc = lambda path, mode: os.path.realpath(path) != os.path.realpath(self.role)  # noqa: E731
        lines = keep_one.plan_trees(self.trees, ["lead-x"], only=[q], access=acc)
        self.assertEqual(lines[0].verb, "kept")
        self.assertIn("not removable by", lines[0].reason)
        lines = keep_one.plan_trees(self.trees, ["lead-x"], only=[p, q])
        self.assertEqual([l.verb for l in lines], ["remove", "remove"])


class RunDirs(unittest.TestCase):
    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.runs = os.path.join(self.tmp, "runs")
        self.frames = os.path.join(self.tmp, "frames")
        for i in range(7):
            p = os.path.join(self.runs, "lead-a", "scn-%d" % i)
            os.makedirs(p)
            open(os.path.join(p, "f"), "w").write("x")
            touch(p, 1000 + i)
        for n in ("aaaaaaaa-pair", "bbbbbbbb-pair", "cccccccc-pair"):
            os.makedirs(os.path.join(self.frames, n))
            open(os.path.join(self.frames, n, "f"), "w").write("x")
        old = os.environ.get("PB_BUNDLES_CANDIDATES")
        os.environ["PB_BUNDLES_CANDIDATES"] = "aaaaaaaa"
        self.addCleanup(lambda: os.environ.pop("PB_BUNDLES_CANDIDATES", None) if old is None
                        else os.environ.__setitem__("PB_BUNDLES_CANDIDATES", old))

    def removed(self, lines):
        return sorted(l.name for l in lines if l.verb == "remove")

    def test_scn_dry_run_lists_two_deletes_nothing(self):
        self.assertEqual(self.removed(keep_one.plan_runs(self.runs)), ["lead-a/scn-0", "lead-a/scn-1"])
        self.assertEqual(keep_one.main(["--runs-root", self.runs]), 0)
        self.assertEqual(len(os.listdir(os.path.join(self.runs, "lead-a"))), 7)

    def test_flat_root_scn_dry_run(self):
        flat = os.path.join(self.tmp, "flat")
        for i in range(7):
            p = os.path.join(flat, "scn-2026%d" % i)
            os.makedirs(p)
            touch(p, 1000 + i)
        self.assertEqual(self.removed(keep_one.plan_runs(flat)), ["scn-20260", "scn-20261"])
        self.assertEqual(keep_one.main(["--runs-root", flat]), 0)
        self.assertEqual(len(os.listdir(flat)), 7)
        self.assertEqual(keep_one.main(["--runs-root", flat, "--apply"]), 0)
        self.assertEqual(len(os.listdir(flat)), 5)

    def test_candidate_pairs_never_listed(self):
        self.assertEqual(self.removed(keep_one.plan_frames(self.frames)), ["bbbbbbbb-pair", "cccccccc-pair"])
        os.environ["PB_BUNDLES_CANDIDATES"] = ""
        self.assertEqual(self.removed(keep_one.plan_frames(self.frames)), [])

    def test_apply_removes_exactly_listed(self):
        rc = keep_one.main(["--runs-root", self.runs, "--frames-root", self.frames, "--apply"])
        self.assertEqual(rc, 0)
        self.assertEqual(sorted(os.listdir(os.path.join(self.runs, "lead-a"))),
                         ["scn-%d" % i for i in range(2, 7)])
        self.assertEqual(sorted(os.listdir(self.frames)), ["aaaaaaaa-pair"])


if __name__ == "__main__":
    unittest.main()
