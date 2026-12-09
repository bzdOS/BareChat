#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_HISTORY_CHECK_MODULE
# MODULE: history_check.py
# purpose: Release rule check for a rebuilt linear history: on every commit the
#   Rust core passes cargo check and the Flutter app passes flutter analyze.
#   Walks the first-parent chain, checks out each commit in a scratch clone and
#   records per commit and check a verdict. A verdict is reused when the
#   relevant subtree ids (cargo dir plus native/vendor; lib, pubspec.yaml,
#   pubspec.lock, analysis_options.yaml, test) equal those of an earlier commit
#   of this run or of a row already in the results file.
# input: --clone <non-bare working clone, checked out by the tool> --tip <sha>
#   [--base <sha, default root of the chain, included>] --results <tsv file>
#   [--cargo-dir native/barechat_core] [--cargo-cmd "cargo check --locked
#   --offline"] [--analyze-cmd "flutter analyze --no-pub"] [--pub-cmd "flutter
#   pub get --offline"] [--only cargo|analyze] [--limit N] [--timeout 1800].
# output: results TSV (sha, index, check, verdict ok|fail, source
#   ran|reused:<sha12>, seconds, key), appended and flushed per check, so a run
#   is resumable; a summary table with the failing commits (up to 30) and their
#   subjects. Exit 0 when nothing failed, 1 when a check failed, 2 on a usage
#   or git error.
# sideEffects: detached checkouts inside --clone; writes --results and the
#   directory <results>.d/ with the last 30 lines of every executed command.
#   Commands run under nice -n19 ionice -c3 with CARGO_BUILD_JOBS=6 if unset.
# usedBy: [release procedure, test_history_check.py]
# END_HISTORY_CHECK_MODULE
"""Per-commit cargo check / flutter analyze walker; see the module header."""
import argparse
import os
import shlex
import signal
import subprocess
import sys
import time

ANALYZE_PATHS = ["lib", "pubspec.yaml", "pubspec.lock", "analysis_options.yaml", "test"]


class GitError(Exception):
    pass


def git(clone, *args):
    p = subprocess.run(["git", "-C", clone, *args], capture_output=True, text=True)
    if p.returncode != 0:
        raise GitError("git %s: %s" % (" ".join(args), p.stderr.strip()))
    return p.stdout.strip()


def tree_id(clone, sha, path):
    p = subprocess.run(["git", "-C", clone, "rev-parse", "-q", "--verify", "%s:%s" % (sha, path)],
                       capture_output=True, text=True)
    return p.stdout.strip() if p.returncode == 0 else None


def run_cmd(cmd, cwd, timeout):
    """Return (ok, reason, output). Runs under nice/ionice in its own process group."""
    argv = shlex.split(cmd)
    prefix = ["nice", "-n19", "ionice", "-c3"]
    env = dict(os.environ)
    env.setdefault("CARGO_BUILD_JOBS", "6")
    try:
        proc = subprocess.Popen(prefix + argv, cwd=cwd, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, errors="replace",
                                start_new_session=True)
    except OSError as e:
        return False, "spawn", str(e)
    try:
        out, _ = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        out, _ = proc.communicate()
        return False, "timeout", out or ""
    return proc.returncode == 0, "" if proc.returncode == 0 else "exit %d" % proc.returncode, out or ""


def tail(text, n=30):
    return "\n".join(text.splitlines()[-n:])


def main(argv=None):
    ap = argparse.ArgumentParser(description="cargo check / flutter analyze on every commit of a chain")
    ap.add_argument("--clone", required=True)
    ap.add_argument("--tip", required=True)
    ap.add_argument("--base")
    ap.add_argument("--results", required=True)
    ap.add_argument("--cargo-dir", default="native/barechat_core")
    ap.add_argument("--cargo-cmd", default="cargo check --locked --offline")
    ap.add_argument("--analyze-cmd", default="flutter analyze --no-pub")
    ap.add_argument("--pub-cmd", default="flutter pub get --offline")
    ap.add_argument("--only", choices=["cargo", "analyze"])
    ap.add_argument("--limit", type=int)
    ap.add_argument("--timeout", type=int, default=1800, help=argparse.SUPPRESS)
    try:
        a = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    clone = os.path.abspath(a.clone)
    try:
        tip = git(clone, "rev-parse", "--verify", a.tip + "^{commit}")
        if a.base:
            base = git(clone, "rev-parse", "--verify", a.base + "^{commit}")
            rest = git(clone, "rev-list", "--reverse", "--first-parent", "%s..%s" % (base, tip)).split()
            chain = [base] + rest
        else:
            chain = git(clone, "rev-list", "--reverse", "--first-parent", tip).split()
    except GitError as e:
        print("error: %s" % e, file=sys.stderr)
        return 2
    if a.limit is not None:
        chain = chain[:a.limit]

    checks = [a.only] if a.only else ["cargo", "analyze"]
    rows = {}      # (sha, check) -> (verdict, source, key)
    keymap = {}    # (check, key) -> (verdict, sha)
    index_of = {}
    if os.path.exists(a.results):
        with open(a.results) as f:
            for line in f:
                p = line.rstrip("\n").split("\t")
                if len(p) < 7 or p[0] == "sha":
                    continue
                rows[(p[0], p[2])] = (p[3], p[4], p[6])
                keymap.setdefault((p[2], p[6]), (p[3], p[0]))
    logdir = a.results + ".d"
    os.makedirs(logdir, exist_ok=True)
    new_file = not os.path.exists(a.results) or os.path.getsize(a.results) == 0
    out = open(a.results, "a")
    if new_file:
        out.write("sha\tindex\tcheck\tverdict\tsource\tseconds\tkey\n")
        out.flush()

    def keyfor(check, sha):
        if check == "cargo":
            t = tree_id(clone, sha, a.cargo_dir) or "-"
            v = tree_id(clone, sha, "native/vendor")
            return t + ("+" + v if v else "")
        return ",".join(tree_id(clone, sha, p) or "-" for p in ANALYZE_PATHS)

    try:
        for idx, sha in enumerate(chain):
            index_of[sha] = idx
            for check in checks:
                if (sha, check) in rows:
                    continue
                key = keyfor(check, sha)
                prev = keymap.get((check, key))
                if prev:
                    verdict, source, secs = prev[0], "reused:" + prev[1][:12], 0.0
                else:
                    git(clone, "checkout", "-q", "-f", "--detach", sha)
                    t0 = time.time()
                    if check == "cargo":
                        cwd = os.path.join(clone, a.cargo_dir)
                        if not os.path.isdir(cwd):
                            ok, reason, text = False, "no-cargo-dir", ""
                        else:
                            ok, reason, text = run_cmd(a.cargo_cmd, cwd, a.timeout)
                    else:
                        ok, reason, text = run_cmd(a.pub_cmd, clone, a.timeout)
                        if ok:
                            ok, reason, text = run_cmd(a.analyze_cmd, clone, a.timeout)
                        else:
                            reason = "pub" if reason != "timeout" else "timeout"
                    secs = time.time() - t0
                    verdict, source = ("ok" if ok else "fail"), "ran"
                    with open(os.path.join(logdir, "%s-%s.log" % (sha[:12], check)), "w") as lf:
                        lf.write("verdict: %s\nreason: %s\n%s\n" % (verdict, reason or "-", tail(text)))
                rows[(sha, check)] = (verdict, source, key)
                keymap.setdefault((check, key), (verdict, sha))
                out.write("%s\t%d\t%s\t%s\t%s\t%.1f\t%s\n" % (sha, idx, check, verdict, source, secs, key))
                out.flush()
        out.close()

        stats = {c: [0, 0, 0] for c in ("cargo", "analyze")}
        fails = []
        for sha in chain:
            for c in checks:
                r = rows.get((sha, c))
                if not r:
                    continue
                if r[1] == "ran":
                    stats[c][0] += 1
                else:
                    stats[c][1] += 1
                if r[0] == "fail":
                    stats[c][2] += 1
                    fails.append((index_of[sha], sha, c))
        print("commits: %d" % len(chain))
        for c in checks:
            print("%s: ran %d, reused %d, fail %d" % (c, *stats[c]))
        if fails:
            print("failing commits (%d, up to 30 shown):" % len(fails))
            for idx, sha, c in fails[:30]:
                subj = git(clone, "log", "-1", "--format=%s", sha)
                reason = "-"
                lp = os.path.join(logdir, "%s-%s.log" % (sha[:12], c))
                if os.path.exists(lp):
                    with open(lp) as lf:
                        lines = lf.read().splitlines()
                    if len(lines) > 1 and lines[1].startswith("reason: "):
                        reason = lines[1][8:]
                print("  %d\t%s\t%s\t%s\t%s" % (idx, sha[:12], c, reason, subj))
        return 1 if fails else 0
    except GitError as e:
        print("error: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
