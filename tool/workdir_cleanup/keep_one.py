#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_KEEP_ONE
# purpose: Keep only the newest working tree per role under a root directory
#   and list (or, with --apply, delete) the older ones.
# intent: Stale checkouts pile up; deleting them must never reach outside the
#   role entries or the state directory, never touch protected paths, and never
#   lose uncommitted or unmerged work.
# context: A role is a full directory name; its group is <role> plus
#   <role><digits>. A role without numbered siblings is never a candidate.
#   In the state directory only task_* trees whose branch is gone from the
#   canonical repository are candidates. Git worktrees go
#   through `git worktree remove` + `git worktree prune`, plain directories
#   through shutil.rmtree after the boundary check.
#   --target NAME (repeatable): the candidate is exactly <root>/NAME; NAME is one
#   path component, its realpath lies directly in realpath(root), and
#   basename(root) is one of --roles. No role grouping in this mode.
#   Any mode: a candidate with a process whose cwd, exe or open fd lies inside
#   it, or with a file newer than --fresh-minutes, is kept.
#   Bundles mode (--bundles-root DIR --journal FILE --master-repo REPO): per platform (linux
#   <sha8> and <sha8>-pkg, windows-<sha8>-release, android-<sha8>-release) the
#   one build kept is the revision in the root with an OK verdict (any branch)
#   that is master or its ancestor, nearest to the master tip by history (not
#   by journal time; BASELINE is not OK); with no such revision nothing of that platform is
#   touched. Platform *-latest directories, release-1.0.1, *-store, devctl-*,
#   the protected list and names matching no pattern are never touched. The
#   `latest` link moves to the kept linux build, on --apply only. Links
#   latest-linux and latest-android are set the same way (atomically) to the
#   kept build directory of their platform; with no such build they stay as
#   they are. Directories of any platform whose sha8 is named in
#   PB_BUNDLES_CANDIDATES (sha8 or full sha, space or colon separated) are kept.
#   Trees mode (--trees-root DIR, subdirectories of each --roles entry): a
#   worktree is removed only when `git cherry master HEAD` is empty, the status
#   is clean, no process holds it and it is not protected; removal is plain
#   `git worktree remove` from the owner repository. --tree PATH (repeatable)
#   limits the candidates to those trees.
#   The protected list: --protect PATH (repeatable) plus KEEP_ONE_PROTECT
#   (colon or whitespace separated). Both new modes print one line per entry:
#   would remove|removed|kept NAME SIZE REASON, then a one-line total.
# usage: keep_one.py --root DIR --roles r1,r2 [--state DIR --live-from REPO] [--target NAME]... [--fresh-minutes N] [--apply]
#   keep_one.py --bundles-root DIR --journal FILE --master-repo REPO [--protect PATH]... [--apply]
#   keep_one.py --trees-root DIR --roles r1,r2 [--tree PATH]... [--protect PATH]... [--apply]
# publicApi:
#   - plan(root, roles, state, live) -> list of Entry
#   - apply_entry(entry, root, state) -> (ok, message)
#   - plan_bundles(root, journal, protect) -> (list of Line, linux keeper or None)
#   - plan_trees(root, roles, protect, only) -> list of Line
#   - main(argv) -> rc
# END_KEEP_ONE

import argparse
import os
import re
import shutil
import subprocess
import sys
import time

PROTECTED_MARK = "android-eb956ffa-release"
PROTECTED_PARTS = ("/mnt/storage",)
# An agent session's own scratch directory (claude-<uid>, e.g. claude-0 of root):
# a live session writes there, so nothing inside it is ever a stale checkout.
PROTECTED_SESSION_DIR = re.compile(r"(^|/)claude-\d+(/|$)")
DEFAULT_FRESH_MINUTES = 60
NO_RIGHTS = "держу: нет прав"


class Entry:
    def __init__(self, path, size, decision, kind, reason="", target=False, nested=None):
        self.nested = nested or []  # [(tree, owner or None, verdict)], plan per nested tree
        self.target = target
        self.path = path
        self.size = size
        self.decision = decision  # "delete", "keep", "active"
        self.kind = kind          # "git" or "dir"
        self.reason = reason


# purpose: Total size in bytes of a path without following symlinks.
# input: path: str.
# output: int.
def tree_size(path):
    if os.path.islink(path) or not os.path.isdir(path):
        try:
            return os.lstat(path).st_size
        except OSError:
            return 0
    total = 0
    for dp, dns, fns in os.walk(path, followlinks=False):
        for n in dns + fns:
            try:
                total += os.lstat(os.path.join(dp, n)).st_size
            except OSError:
                pass
    return total


# purpose: Decide whether a path (or anything inside a directory) is protected.
# input: path: str.
# output: str reason or "" when not protected.
def protected_reason(path):
    cands = [path, os.path.realpath(path)]
    for c in cands:
        if PROTECTED_MARK in c:
            return "protected"
        if c.endswith(".qcow2"):
            return "protected"
        for p in PROTECTED_PARTS:
            if p in c:
                return "protected"
        if PROTECTED_SESSION_DIR.search(c):
            return "protected"
    if os.path.isdir(path) and not os.path.islink(path):
        for dp, dns, fns in os.walk(path, followlinks=False):
            for n in dns + fns:
                full = os.path.join(dp, n)
                if n.endswith(".qcow2") or PROTECTED_MARK in full:
                    return "protected"
    return ""


# purpose: Find a git checkout nested inside a plain directory (rmtree would
#   destroy a live worktree without telling git).
# input: path: str.
# output: bool.
def has_nested_git(path):
    for dp, dns, fns in os.walk(path, followlinks=False):
        if ".git" in dns or ".git" in fns:
            return True
    return False


# purpose: Find git checkouts nested inside a plain directory without
#   descending into them.
# input: path: str.
# output: (trees, repos): .git-file directories, and directories holding a .git directory.
def find_nested(path):
    trees, repos = [], []
    for dp, dns, fns in os.walk(path, followlinks=False):
        if ".git" in fns:
            trees.append(dp)
            dns[:] = []
        elif ".git" in dns:
            repos.append(dp)
            dns[:] = []
    return trees, repos


# purpose: The owner repository named by a worktree's .git file.
# input: tree: str.
# output: owner path or None when unreadable or absent.
def tree_owner(tree):
    try:
        with open(os.path.join(tree, ".git")) as f:
            line = f.read().strip()
    except OSError:
        return None
    if not line.startswith("gitdir:"):
        return None
    gd = line[len("gitdir:"):].strip()
    if not os.path.isabs(gd):
        gd = os.path.join(tree, gd)
    gd = os.path.normpath(gd)
    marker = os.sep + "worktrees" + os.sep
    if marker not in gd:
        return None
    common = gd.split(marker)[0]
    if not os.path.isdir(common):
        return None
    if _git(["rev-parse", "--git-dir"], common).returncode != 0:
        return None
    return common if os.path.basename(common) != ".git" else os.path.dirname(common)


# purpose: Verdict for one nested worktree.
# input: tree: str.
# output: (owner or None, keep reason or "" when it may be removed).
def judge_nested(tree):
    owner = tree_owner(tree)
    if not owner:
        return None, "владелец не читается " + tree
    st = _git(["status", "--porcelain"], tree)
    if st.returncode != 0:
        return owner, "владелец не читается " + tree
    if st.stdout.strip():
        return owner, "незакоммиченные изменения"
    head = _git(["rev-parse", "HEAD"], tree).stdout.strip()
    if not head or _git(["merge-base", "--is-ancestor", head, "origin/master"],
                        owner).returncode != 0:
        return owner, "невлитая ветка"
    return owner, ""


# purpose: Find a process that holds a path inside a candidate.
# input: path: str; proc: str (the /proc root, injectable).
# output: pid str or "" when none. Unreadable entries are skipped.
def busy_pid(path, proc="/proc"):
    bases = {path.rstrip(os.sep), os.path.realpath(path)}
    try:
        pids = [n for n in os.listdir(proc) if n.isdigit()]
    except OSError:
        return ""
    for pid in sorted(pids, key=int):
        links = []
        for n in ("cwd", "exe"):
            links.append(os.path.join(proc, pid, n))
        fdir = os.path.join(proc, pid, "fd")
        try:
            links += [os.path.join(fdir, n) for n in os.listdir(fdir)]
        except OSError:
            pass
        for lk in links:
            try:
                tgt = os.readlink(lk)
            except OSError:
                continue
            if tgt.endswith(" (deleted)"):
                tgt = tgt[:-len(" (deleted)")]
            tgt = os.path.normpath(tgt)
            if any(_inside(tgt, b) for b in bases):
                return pid
    return ""


# purpose: Find a file newer than the freshness window inside a candidate.
# input: path: str; minutes: number; clock: callable returning epoch seconds.
# output: bool.
def has_fresh_file(path, minutes, clock=time.time):
    limit = clock() - minutes * 60
    for dp, dns, fns in os.walk(path, followlinks=False):
        for n in fns:
            try:
                if os.lstat(os.path.join(dp, n)).st_mtime > limit:
                    return True
            except OSError:
                pass
    return False


# purpose: The --target boundary check.
# input: path, root, roles.
# output: str refusal message or "" when allowed.
def target_boundary_error(path, root, roles):
    rroot = os.path.realpath(root)
    name = os.path.basename(path.rstrip(os.sep))
    if os.path.basename(root.rstrip(os.sep)) not in roles:
        return "refused: root %s is not a role directory" % root
    if not name or name in (".", "..") or os.sep in name:
        return "refused: target %r is not a single path component" % name
    if os.path.dirname(os.path.realpath(path)) != rroot:
        return "refused: %s resolves to %s, not directly in %s" % (path, os.path.realpath(path), rroot)
    return ""


def role_match(name, role):
    return re.fullmatch(re.escape(role) + r"\d*", name) is not None


# purpose: Live task branches of the canonical repository as directory names.
# input: repo: str (path of a git repository, bare or not, linked worktree too).
# output: set of str (task/x becomes task_x); raises ValueError when the ref listing fails.
def live_dirs(repo):
    r = subprocess.run(["git", "-C", repo, "for-each-ref",
                        "--format=%(objectname) %(refname)", "refs/heads/task/"],
                       capture_output=True, text=True)
    if r.returncode != 0:
        raise ValueError("refused: listing task branches failed: " + r.stderr.strip())
    out = set()
    cands = candidate_shas()
    for line in r.stdout.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1].startswith("refs/heads/"):
            if parts[0][:8] not in cands and _merged_into_master(repo, parts[0]):
                continue
            out.add(parts[1][len("refs/heads/"):].replace("/", "_"))
    return out


# purpose: Whether a branch tip is an ancestor of the repository's master.
# input: repo path, tip sha.
# output: True only when git answers "ancestor"; unverifiable (no object, no master,
#   not a local repository) is False, i.e. the branch stays live.
def _merged_into_master(repo, sha):
    r = subprocess.run(["git", "-C", repo, "merge-base", "--is-ancestor", sha, "refs/heads/master"],
                       capture_output=True, text=True)
    return r.returncode == 0


def _inside(child, parent):
    return child == parent or child.startswith(parent.rstrip(os.sep) + os.sep)


# purpose: The deletion boundary check: realpath must lie inside the entry's own
#   place under the real root, or inside the real state directory.
# input: path, root, roles, state.
# output: str refusal message or "" when allowed.
def boundary_error(path, root, roles, state):
    real = os.path.realpath(path)
    rroot = os.path.realpath(root)
    name = os.path.basename(path.rstrip(os.sep))
    if state:
        rstate = os.path.realpath(state)
        if _inside(real, rstate) and rstate != rroot and name.startswith("task_"):
            return ""
    for role in roles:
        if role_match(name, role) and _inside(real, os.path.join(rroot, name)):
            return ""
    return "refused: %s resolves to %s, outside the role entries and the state directory" % (path, real)


def _git(args, cwd):
    return subprocess.run(["git"] + args, cwd=cwd, capture_output=True, text=True)


def _git_state(path):
    # returns (reason_to_keep, main_repo)
    st = _git(["status", "--porcelain"], path)
    if st.returncode != 0:
        return "git status failed", None
    if st.stdout.strip():
        return "незакоммиченные изменения", None
    common = _git(["rev-parse", "--path-format=absolute", "--git-common-dir"], path).stdout.strip()
    main = os.path.dirname(common) if common else None
    br = _git(["branch", "--show-current"], path).stdout.strip() or "(detached)"
    merged = _git(["merge-base", "--is-ancestor", "HEAD", "origin/master"], path)
    if merged.returncode != 0:
        return "невлитая ветка " + br, None
    return "", main


def _groups(root, roles):
    groups = []
    for role in roles:
        names = sorted(n for n in os.listdir(root) if role_match(n, role))
        paths = [os.path.join(root, n) for n in names
                 if os.path.isdir(os.path.join(root, n))]
        groups.append(paths)
    return groups


# purpose: Build the decision table.
# input: root, roles (list), state (str or None).
# output: list of Entry; raises ValueError on an unusable root.
def plan(root, roles, state=None, live=None, targets=None, proc="/proc",
         clock=time.time, fresh_minutes=None):
    if fresh_minutes is None:
        fresh_minutes = DEFAULT_FRESH_MINUTES
    ctx = (proc, clock, fresh_minutes)
    if not root or os.path.realpath(root) == "/":
        raise ValueError("refused: root is empty or /")
    if not os.path.isdir(root):
        raise ValueError("refused: root is not a directory")
    if state and live is None:
        raise ValueError("refused: --state needs --live-from")
    out = []
    if targets:
        for t in targets:
            if not t or t in (".", "..") or os.sep in t or (os.altsep and os.altsep in t):
                raise ValueError("refused: target %r is not a single path component" % t)
            p = os.path.join(root, t)
            err = target_boundary_error(p, root, roles)
            if err:
                raise ValueError(err)
            if not os.path.isdir(p) and not os.path.islink(p):
                raise ValueError("refused: target %s does not exist" % p)
            out.append(_judge(p, root, roles, state, ctx, target=True))
        return out
    seen = set()
    for paths in _groups(root, roles):
        paths = [p for p in paths if p not in seen]
        seen.update(paths)
        if len(paths) < 2:
            for p in paths:
                out.append(Entry(p, tree_size(p), "active", "dir", "действующее"))
            continue
        paths.sort(key=lambda p: os.lstat(p).st_mtime, reverse=True)
        for i, p in enumerate(paths):
            if i == 0:
                out.append(Entry(p, tree_size(p), "active", _kind(p), "действующее"))
            else:
                out.append(_judge(p, root, roles, state, ctx))
    if state and os.path.isdir(state):
        for n in sorted(os.listdir(state)):
            p = os.path.join(state, n)
            if not os.path.isdir(p):
                continue
            if not n.startswith("task_"):
                out.append(Entry(p, tree_size(p), "keep", _kind(p), "служебный"))
            elif n in live:
                out.append(Entry(p, tree_size(p), "keep", _kind(p), "ветка жива в каноне"))
            else:
                out.append(_judge(p, root, roles, state, ctx))
    return out


def _kind(p):
    return "git" if os.path.isfile(os.path.join(p, ".git")) else "dir"


def _judge(p, root, roles, state, ctx, target=False):
    proc, clock, fresh_minutes = ctx
    kind = _kind(p)
    size = tree_size(p)
    if protected_reason(p):
        return Entry(p, size, "keep", kind, "защищено", target)
    err = target_boundary_error(p, root, roles) if target else boundary_error(p, root, roles, state)
    if err:
        return Entry(p, size, "keep", kind, err, target)
    nested = []
    if kind == "dir" and has_nested_git(p):
        trees, repos = find_nested(p)
        if repos:
            return Entry(p, size, "keep", kind, "внутри есть git-дерево", target)
        why = ""
        for t in trees:
            owner, w = judge_nested(t)
            nested.append((t, owner, "убрать" if not w else "держу: " + w))
            why = why or w
        if why:
            return Entry(p, size, "keep", kind, why, target, nested)
    pid = busy_pid(p, proc)
    if pid:
        return Entry(p, size, "keep", kind, "занят pid " + pid, target, nested)
    if has_fresh_file(p, fresh_minutes, clock):
        return Entry(p, size, "keep", kind, "свежие файлы", target, nested)
    if kind == "git":
        why, _ = _git_state(p)
        if why:
            return Entry(p, size, "keep", kind, why, target)
    return Entry(p, size, "delete", kind, "", target, nested)


# purpose: Delete one planned candidate, re-checking the boundary first.
# input: entry, root, roles, state.
# output: (ok, message).
def apply_entry(entry, root, roles, state=None, fresh_minutes=None):
    err = (target_boundary_error(entry.path, root, roles) if entry.target
           else boundary_error(entry.path, root, roles, state))
    if err:
        return False, err
    if protected_reason(entry.path):
        return False, "refused: protected"
    pid = busy_pid(entry.path)
    if pid:
        return False, "kept: busy pid " + pid
    try:
        if entry.kind == "dir" and has_nested_git(entry.path):
            trees, repos = find_nested(entry.path)
            if repos:
                return False, "kept: внутри есть git-дерево"
            if has_fresh_file(entry.path, DEFAULT_FRESH_MINUTES
                              if fresh_minutes is None else fresh_minutes):
                return False, "kept: свежие файлы"
            checked = [(t,) + judge_nested(t) for t in trees]
            for t, owner, w in checked:
                if w:
                    return False, "kept: " + w
            for t, owner, w in checked:
                r = _git(["worktree", "remove", t], owner)
                if r.returncode != 0:
                    return False, "git worktree remove failed: " + r.stderr.strip()
                _git(["worktree", "prune"], owner)
            if has_nested_git(entry.path):
                return False, "kept: внутри есть git-дерево"
        return _remove(entry)
    except PermissionError:
        return False, NO_RIGHTS


def _remove(entry):
    if entry.kind == "git":
        why, main = _git_state(entry.path)
        if why or not main:
            return False, "kept: " + (why or "main repository unknown")
        r = _git(["worktree", "remove", entry.path], main)
        if r.returncode != 0:
            if "permission denied" in r.stderr.lower():
                return False, NO_RIGHTS
            return False, "git worktree remove failed: " + r.stderr.strip()
        _git(["worktree", "prune"], main)
        return True, "removed via git"
    if os.path.islink(entry.path):
        os.unlink(entry.path)
    else:
        shutil.rmtree(entry.path)
    return True, "removed"


BUNDLE_KEEP_NAMES = ("release-1.0.1",)
BUNDLE_LATEST_NAMES = ("android-latest", "android-release-latest", "windows-release-latest")
BUNDLE_PLATFORMS = (
    ("linux", re.compile(r"([0-9a-f]{8})(-pkg)?")),
    ("windows", re.compile(r"windows-([0-9a-f]{8})-release")),
    ("android", re.compile(r"android-([0-9a-f]{8})-release")),
)


PLATFORM_LINKS = {"latest-linux": ("linux", "%s"), "latest-android": ("android", "android-%s-release")}


# purpose: sha8 prefixes of the candidate revisions named in PB_BUNDLES_CANDIDATES.
# input: environment, values separated by spaces or colons, sha8 or full sha.
# output: set of str.
def candidate_shas():
    vals = re.split(r"[:\s]+", os.environ.get("PB_BUNDLES_CANDIDATES", ""))
    return {v[:8] for v in vals if re.fullmatch(r"[0-9a-f]{8,}", v)}


class Line:
    def __init__(self, verb, name, size, reason, path=None, orphan=False, target=None):
        self.target = target  # new value of a per-platform latest link
        self.orphan = orphan  # tree whose gitdir is gone: only its own directory is removed
        self.verb = verb      # "remove" or "kept"
        self.name = name
        self.size = size
        self.reason = reason
        self.path = path      # real path to act on for "remove"


# purpose: Human readable size.
# input: n: int bytes.
# output: str such as 12.3M.
def human(n):
    v = float(n)
    for u in ("B", "K", "M", "G", "T"):
        if v < 1024 or u == "T":
            return "%d%s" % (v, u) if u == "B" else "%.1f%s" % (v, u)
        v /= 1024.0


# purpose: Merge protected paths from the parameter list and KEEP_ONE_PROTECT.
# input: extra: list of str.
# output: list of non-empty str.
def protect_list(extra):
    vals = list(extra or []) + re.split(r"[:\s]+", os.environ.get("KEEP_ONE_PROTECT", ""))
    return [v for v in vals if v]


# purpose: Refuse an empty, missing or / root.
# input: root: str.
# output: realpath of root; raises ValueError.
def check_root(root):
    if not root or os.path.realpath(root) == "/":
        raise ValueError("refused: root is empty or /")
    if not os.path.isdir(root):
        raise ValueError("refused: root is not a directory")
    return os.path.realpath(root)


# purpose: Is a path one of the protected paths or inside one.
# input: path, protect (list of str).
# output: bool.
def in_protect(path, protect):
    real = os.path.realpath(path)
    for p in protect:
        rp = os.path.realpath(p)
        if _inside(real, rp) or _inside(os.path.normpath(path), os.path.normpath(p)):
            return True
    return False


# purpose: OK verdicts of the push_build journal by revision.
# input: journal: path of tab-separated lines (time, sha, branch, verdict, ...).
# output: dict sha8 -> newest time string of an OK line; raises ValueError when unreadable.
def read_journal(journal):
    if not journal or not os.path.isfile(journal):
        raise ValueError("refused: journal is not a file")
    ok = {}
    with open(journal, encoding="utf-8", errors="replace") as f:
        for line in f:
            p = line.rstrip("\n").split("\t")
            if len(p) >= 4 and p[3] == "OK" and re.fullmatch(r"[0-9a-f]{8,}", p[1]):
                ok.setdefault(p[1][:8], set()).add(p[1])
    return ok


# purpose: Position of every revision in the history of master, tip first.
# input: repo: str (git repository holding master).
# output: dict full sha -> index (0 is the tip); raises ValueError when master cannot be listed.
def master_order(repo):
    if not repo:
        raise ValueError("refused: no repository for master")
    r = _git(["rev-list", "--topo-order", "master"], repo)
    if r.returncode != 0:
        raise ValueError("refused: cannot list master: " + r.stderr.strip())
    return {s: i for i, s in enumerate(r.stdout.split())}


# purpose: Decide, per platform, which bundle builds go and which stay. The build
#   kept is the revision with an OK verdict (any branch) that is master or an
#   ancestor of it, nearest to the master tip by history, not by journal time.
# input: root, journal, protect (list), proc (the /proc root), master_repo.
# output: (list of Line, linux keeper sha8 or None); raises ValueError on a bad root, journal or repository.
def plan_bundles(root, journal, protect=None, proc="/proc", master_repo=None):
    rroot = check_root(root)
    ok = read_journal(journal)
    order = master_order(master_repo)
    ok = {k: min(order[s] for s in v if s in order) for k, v in ok.items()
          if any(s in order for s in v)}
    protect = protect_list(protect)
    present = {}
    items = []
    lines = []
    for n in sorted(os.listdir(root)):
        path = os.path.join(root, n)
        size = tree_size(path)
        if n == "latest" or n in BUNDLE_LATEST_NAMES or n in PLATFORM_LINKS:
            items.append((n, None, None, size))
            continue
        if n in BUNDLE_KEEP_NAMES or n.endswith("-store") or n.startswith("devctl-") \
                or in_protect(path, protect):
            lines.append(Line("kept", n, size, "never touched"))
            continue
        for plat, rx in BUNDLE_PLATFORMS:
            m = rx.fullmatch(n)
            if m:
                items.append((n, plat, m.group(1), size))
                if not (plat == "linux" and m.group(2)) and os.path.isdir(path) \
                        and not os.path.islink(path) and m.group(1) in ok:
                    present.setdefault(plat, {})[m.group(1)] = ok[m.group(1)]
                break
        else:
            lines.append(Line("kept", n, size, "unknown, kept"))
    keeper = {p: min(v.items(), key=lambda kv: (kv[1], kv[0]))[0] for p, v in present.items()}
    cands = candidate_shas()
    for n in PLATFORM_LINKS:
        if not any(i[0] == n for i in items):
            items.append((n, None, None, 0))
    for n, plat, sha, size in items:
        path = os.path.join(root, n)
        if plat is None:
            if n in PLATFORM_LINKS:
                lp, fmt = PLATFORM_LINKS[n]
                want = fmt % keeper[lp] if lp in keeper else None
                if want is None:
                    lines.append(Line("kept", n, size, "no OK build of %s on master in the journal, link untouched" % lp))
                elif os.path.lexists(path) and not os.path.islink(path):
                    lines.append(Line("kept", n, size, "not a link, untouched"))
                elif os.path.islink(path) and os.readlink(path) == want:
                    lines.append(Line("kept", n, size, "link already at " + want))
                else:
                    lines.append(Line("kept", n, size, "link moves to %s on apply" % want, path, target=want))
            elif n != "latest":
                lines.append(Line("kept", n, size, "platform latest, never touched"))
            elif not os.path.islink(path):
                lines.append(Line("kept", n, size, "not a link, untouched"))
            elif "linux" not in keeper:
                lines.append(Line("kept", n, size, "no OK linux build, link untouched"))
            elif os.readlink(path) == keeper["linux"]:
                lines.append(Line("kept", n, size, "link already at " + keeper["linux"]))
            else:
                lines.append(Line("kept", n, size, "link moves to %s on apply" % keeper["linux"], path))
            continue
        if sha in cands:
            lines.append(Line("kept", n, size, "candidate"))
        elif plat not in keeper:
            lines.append(Line("kept", n, size, "no OK build of %s on master in the journal, nothing removed" % plat))
        elif sha == keeper[plat]:
            lines.append(Line("kept", n, size, "newest OK build of " + plat))
        elif os.path.islink(path) or os.path.realpath(path) != os.path.join(rroot, n):
            lines.append(Line("kept", n, size, "refused: resolves outside the root"))
        elif protected_reason(path):
            lines.append(Line("kept", n, size, "protected"))
        elif busy_pid(path, proc):
            lines.append(Line("kept", n, size, "busy pid " + busy_pid(path, proc)))
        else:
            lines.append(Line("remove", n, size, "older than the newest OK build %s of %s" % (keeper[plat], plat), path))
    lines.sort(key=lambda l: l.name)
    return lines, keeper.get("linux")


# purpose: Apply a bundles plan: move the latest link, then delete older builds.
# input: root, lines, linux keeper.
# output: list of (Line, ok, message).
def apply_bundles(root, lines, keeper):
    rroot = os.path.realpath(root)
    res = []
    for l in lines:
        if l.name == "latest" and l.verb == "kept" and l.path and keeper:
            tmp = os.path.join(root, ".latest.tmp")
            if os.path.lexists(tmp):
                os.unlink(tmp)
            os.symlink(keeper, tmp)
            os.replace(tmp, l.path)
            res.append((l, True, "link moved to " + keeper))
    for l in lines:
        if l.name in PLATFORM_LINKS and l.verb == "kept" and l.path and l.target:
            tmp = os.path.join(root, "." + l.name + ".tmp")
            if os.path.lexists(tmp):
                os.unlink(tmp)
            os.symlink(l.target, tmp)
            os.replace(tmp, l.path)
            res.append((l, True, "link moved to " + l.target))
    for l in lines:
        if l.verb != "remove":
            continue
        p = os.path.join(root, l.name)
        if os.path.islink(p) or os.path.realpath(p) != os.path.join(rroot, l.name) \
                or protected_reason(p) or busy_pid(p):
            res.append((l, False, "refused at delete time"))
            continue
        try:
            shutil.rmtree(p)
            res.append((l, True, "removed"))
        except OSError as ex:
            res.append((l, False, "remove failed: %s" % ex))
    return res


# purpose: Is a worktree orphaned: its .git file names a gitdir inside
#   <repo>/.git/worktrees/ that no longer exists.
# input: tree: str.
# output: bool.
def orphaned_tree(tree):
    try:
        with open(os.path.join(tree, ".git")) as f:
            line = f.read().strip()
    except OSError:
        return False
    if not line.startswith("gitdir:") or "\n" in line:
        return False
    gd = line[len("gitdir:"):].strip()
    if not gd:
        return False
    if not os.path.isabs(gd):
        gd = os.path.join(tree, gd)
    gd = os.path.normpath(gd)
    wts = os.path.dirname(gd)
    if os.path.basename(wts) != "worktrees" or os.path.basename(os.path.dirname(wts)) != ".git":
        return False
    return not os.path.lexists(gd)


# purpose: Check before any removal that every entry of a tree can be deleted
#   by the current user: its parent directory must allow write and search.
# input: tree: str, access: callable like os.access (replaceable in tests).
# output: "" when all can be removed, else the keep reason.
def not_removable(tree, access=os.access):
    bad = []
    if not access(os.path.dirname(tree), os.W_OK | os.X_OK):
        bad.append(os.path.basename(tree))
    for d, dirs, files in os.walk(tree, followlinks=False):
        names = dirs + files
        if names and not access(d, os.W_OK | os.X_OK):
            bad.extend(os.path.relpath(os.path.join(d, n), tree) for n in sorted(names))
        elif dirs and not access(d, os.R_OK | os.X_OK):
            bad.extend(os.path.relpath(os.path.join(d, n), tree) for n in sorted(dirs))
    if not bad:
        return ""
    try:
        import pwd
        user = pwd.getpwuid(os.geteuid()).pw_name
    except (ImportError, KeyError):
        user = str(os.geteuid())
    return "not removable by %s: %d entries, e.g. %s" % (user, len(bad), bad[0])


# purpose: Decide which worktrees under the role directories may be removed.
# input: root, roles, protect (list), only (list of tree paths or None), proc.
# output: list of Line (path is the owner repository for "remove" lines).
def plan_trees(root, roles, protect=None, only=None, proc="/proc", access=os.access):
    rroot = check_root(root)
    protect = protect_list(protect)
    onlyr = {os.path.realpath(o) for o in only} if only else None
    lines, seen = [], set()
    for role in roles:
        rd = os.path.join(root, role)
        if os.path.islink(rd) or not os.path.isdir(rd) or os.path.realpath(rd) != os.path.join(rroot, role):
            continue
        for n in sorted(os.listdir(rd)):
            p = os.path.join(rd, n)
            if onlyr is not None and os.path.realpath(p) not in onlyr:
                continue
            seen.add(os.path.realpath(p))
            size = tree_size(p)
            if os.path.islink(p) or not os.path.isdir(p):
                continue  # files and links are not trees and are not listed
            elif not os.path.isfile(os.path.join(p, ".git")):
                lines.append(Line("kept", p, size, "not a worktree"))
            elif os.path.realpath(p) != os.path.join(rroot, role, n):
                lines.append(Line("kept", p, size, "refused: resolves outside the root"))
            elif in_protect(p, protect):
                lines.append(Line("kept", p, size, "protected"))
            elif orphaned_tree(p):
                pid = busy_pid(p, proc)
                if pid:
                    lines.append(Line("kept", p, size, "busy pid " + pid))
                else:
                    lines.append(Line("remove", p, size, "orphaned worktree, gitdir gone", orphan=True))
            else:
                owner = tree_owner(p)
                st = _git(["status", "--short"], p)
                ch = _git(["cherry", "master", "HEAD"], p)
                pid = busy_pid(p, proc)
                if not owner:
                    lines.append(Line("kept", p, size, "owner repository unreadable"))
                elif st.returncode != 0 or st.stdout.strip():
                    lines.append(Line("kept", p, size, "uncommitted changes"))
                elif ch.returncode != 0:
                    lines.append(Line("kept", p, size, "git cherry failed"))
                elif ch.stdout.strip():
                    lines.append(Line("kept", p, size, "%d commits not in master" % len(ch.stdout.splitlines())))
                elif pid:
                    lines.append(Line("kept", p, size, "busy pid " + pid))
                else:
                    lines.append(Line("remove", p, size, "merged, clean, idle", owner))
    for o in sorted(onlyr or ()):
        if o not in seen:
            lines.append(Line("kept", o, 0, "not under a role of the root"))
    for i, l in enumerate(lines):
        nr = not_removable(l.name, access) if l.verb == "remove" else ""
        if nr:
            lines[i] = Line("kept", l.name, l.size, nr)
    return lines


# purpose: Remove one planned tree with plain `git worktree remove`.
# input: line (path = owner repository).
# output: (ok, message).
def apply_tree(line):
    if line.orphan:
        if os.path.islink(line.name) or not orphaned_tree(line.name):
            return False, "kept: no longer an orphaned worktree"
        shutil.rmtree(line.name)
        return True, "removed"
    r = _git(["worktree", "remove", line.name], line.path)
    if r.returncode != 0:
        return False, "git worktree remove failed: " + r.stderr.strip()
    _git(["worktree", "prune"], line.path)
    return True, "removed"


# purpose: Print a Line plan and apply it on request, one line per entry.
# input: lines, apply (bool), do (callable Line -> (ok, msg)) or None.
# output: rc (0 or 1).
def report_lines(lines, apply, results=None):
    total, rc = 0, 0
    res = {id(l): (ok, msg) for l, ok, msg in (results or [])}
    for l in lines:
        if l.verb == "remove":
            if apply:
                ok, msg = res.get(id(l), (False, "not applied"))
                if ok:
                    print("removed %s %s %s" % (l.name, human(l.size), l.reason))
                    total += l.size
                else:
                    print("kept %s %s %s" % (l.name, human(l.size), msg))
                    rc = 1
            else:
                print("would remove %s %s %s" % (l.name, human(l.size), l.reason))
                total += l.size
        else:
            print("kept %s %s %s" % (l.name, human(l.size), l.reason))
            if apply and id(l) in res and res[id(l)][0]:
                print("kept %s %s %s" % (l.name, human(l.size), res[id(l)][1]))
    print("%s %s" % ("freed" if apply else "dry run: would free", human(total)))
    return rc


# purpose: Lead-session run directories. Scenario runs <runs-root>/<owner>/scn-*:
#   the newest SCN_KEEP per owner are kept, the rest listed. Frame pairs
#   <frames-root>/<pair>: a pair whose name contains a candidate sha8 (the same
#   PB_BUNDLES_CANDIDATES notion as bundles) is never listed; the layout of
#   frame pair directories is not discoverable from the repo, so the root is an
#   explicit --frames-root argument and, with no candidate set, nothing is listed.
# input: roots (absolute paths), candidate set.
# output: list of Line.
SCN_KEEP = 5
DEFAULT_RUNS_ROOT = os.environ.get("PB_WL_RUNS_ROOT", "/var/tmp/wl-runs")


def _subdirs(root):
    out = []
    for n in sorted(os.listdir(root)):
        p = os.path.join(root, n)
        if os.path.isdir(p) and not os.path.islink(p):
            out.append((n, p))
    return out


def plan_runs(runs_root, keep=SCN_KEEP):
    if not os.path.isdir(runs_root):
        raise ValueError("refused: runs root is not a directory: %s" % runs_root)
    lines = []
    # scn-* directly in the root form one group; other subdirs are owner groups
    groups = [("", runs_root)] + [(o, p) for o, p in _subdirs(runs_root) if not o.startswith("scn-")]
    for owner, op in groups:
        scn = [(os.path.getmtime(p), n, p) for n, p in _subdirs(op) if n.startswith("scn-")]
        scn.sort(key=lambda t: (t[0], t[1]), reverse=True)
        for i, (_, n, p) in enumerate(scn):
            name = "%s/%s" % (owner, n) if owner else n
            who = owner or "root"
            if i < keep:
                lines.append(Line("kept", name, 0, "newest %d of %s" % (keep, who), path=p))
            else:
                lines.append(Line("remove", name, tree_size(p), "older than newest %d of %s" % (keep, who), path=p))
    return lines


def plan_frames(frames_root, candidates=None):
    if not os.path.isdir(frames_root):
        raise ValueError("refused: frames root is not a directory: %s" % frames_root)
    cands = candidate_shas() if candidates is None else set(candidates)
    lines = []
    for n, p in _subdirs(frames_root):
        if not cands:
            lines.append(Line("kept", n, 0, "no candidate set: nothing is removed", path=p))
        elif any(c in n for c in cands):
            lines.append(Line("kept", n, 0, "candidate frame pair", path=p))
        else:
            lines.append(Line("remove", n, tree_size(p), "not a current candidate pair", path=p))
    return lines


def apply_run(line, root):
    real, rr = os.path.realpath(line.path), os.path.realpath(root)
    if os.path.islink(line.path) or os.path.dirname(real) not in (rr, *[os.path.join(rr, d) for d in os.listdir(rr)]):
        return False, "refused: outside root"
    shutil.rmtree(real)
    return True, ""


def _verdict(e):
    if e.decision == "delete":
        return "удалю"
    if e.decision == "active":
        return "действующее"
    return "держу: " + e.reason


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--root")
    ap.add_argument("--roles", default="")
    ap.add_argument("--bundles-root")
    ap.add_argument("--journal")
    ap.add_argument("--master-repo")
    ap.add_argument("--trees-root")
    ap.add_argument("--tree", action="append", default=[])
    ap.add_argument("--protect", action="append", default=[])
    ap.add_argument("--state")
    ap.add_argument("--live-from")
    ap.add_argument("--target", action="append", default=[])
    ap.add_argument("--fresh-minutes", type=float, default=DEFAULT_FRESH_MINUTES)
    ap.add_argument("--runs-root", nargs="?", const=DEFAULT_RUNS_ROOT)
    ap.add_argument("--frames-root")
    ap.add_argument("--apply", action="store_true")
    a = ap.parse_args(argv)
    if a.runs_root is not None or a.frames_root is not None:
        rc = 0
        try:
            for root, fn in ((a.runs_root, plan_runs), (a.frames_root, plan_frames)):
                if root is None:
                    continue
                lines = fn(root)
                res = [(l,) + apply_run(l, root) for l in lines if l.verb == "remove"] if a.apply else None
                rc = max(rc, report_lines(lines, a.apply, res))
        except ValueError as ex:
            print(ex)
            return 2
        return rc
    roles = [r for r in a.roles.split(",") if r]
    if a.bundles_root is not None or a.trees_root is not None:
        rc = 0
        try:
            if a.bundles_root is not None:
                lines, keeper = plan_bundles(a.bundles_root, a.journal, a.protect,
                                             master_repo=a.master_repo)
                res = apply_bundles(a.bundles_root, lines, keeper) if a.apply else None
                rc = report_lines(lines, a.apply, res)
            if a.trees_root is not None:
                if not roles:
                    print("refused: no roles")
                    return 2
                lines = plan_trees(a.trees_root, roles, a.protect, a.tree or None)
                res = [(l, ) + apply_tree(l) for l in lines if l.verb == "remove"] if a.apply else None
                rc = max(rc, report_lines(lines, a.apply, res))
        except ValueError as ex:
            print(ex)
            return 2
        return rc
    if not a.root:
        print("refused: no root")
        return 2
    if not roles:
        print("refused: no roles")
        return 2
    try:
        live = live_dirs(a.live_from) if a.live_from else None
        entries = plan(a.root, roles, a.state, live, targets=a.target,
                       fresh_minutes=a.fresh_minutes)
    except ValueError as ex:
        print(ex)
        return 2
    total = 0
    print("%-60s %14s  %s" % ("path", "bytes", "decision"))
    for e in entries:
        print("%-60s %14d  %s" % (e.path, e.size, _verdict(e)))
        for t, owner, v in e.nested:
            print("    вложенное %s: %s" % (t, v))
        if e.decision == "delete":
            total += e.size
    rc = 0
    if a.apply:
        for e in entries:
            if e.decision == "delete":
                ok, msg = apply_entry(e, a.root, roles, a.state, a.fresh_minutes)
                print("%s: %s" % (e.path, msg))
                if not ok and msg != NO_RIGHTS:
                    rc = 1
        print("freed up to %d bytes" % total)
    else:
        print("dry run: would free %d bytes" % total)
    return rc


if __name__ == "__main__":
    sys.exit(main())
