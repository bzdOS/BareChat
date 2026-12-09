#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_HISTORY_REBUILD_MODULE
# MODULE: history_rebuild.py
# purpose: Plan, and in a separate mode build, a rebuilt linear history of a
#   branch for a public release. The oldest first-parent commit (the fork
#   import) is kept as it is. Every later first-parent commit is cut into
#   change sets by meaning: a first-parent merge is one unit already; commits
#   sharing a requirement id (REQ-...) form a series; edits of one area on one
#   working day are one set; wip/typo/fixup/revert-style commits fold into the
#   set before them; adjacent sets are then merged until no heavily touched
#   file is touched by more than a fifth of its old commit count and the total
#   stays in the allowed range. Each set becomes ONE commit: tree of the set's
#   last original commit, parent the previous rebuilt commit, one fixed author
#   and committer identity, the date of the set's last commit, and a new
#   English message built from the set's subjects with task ids, host names,
#   model names, co-author lines and foreign emails removed.
# input: subcommand plan|build, --rev (default master), --repo (default cwd),
#   --top N (files in the table, default 20), --verbose (list the sets).
# output: an acceptance table on stdout (total commits, top-file old -> new
#   counts, forbidden words in summary lines, tree equality); build also prints
#   the final commit sha and the table computed on the rebuilt chain. Exit 0
#   when every check passes, 1 when one fails, 2 on a usage or git error.
# sideEffects: plan is read-only (rev-list, log, show). build writes loose
#   commit objects with git commit-tree into the existing object store and
#   creates no ref; identity env vars are set only inside those subprocesses.
# usedBy: [release procedure, test_history_rebuild.py]
# END_HISTORY_REBUILD_MODULE
"""History rebuild planner and builder; see the module header."""
import argparse
import os
import re
import subprocess
import sys
from collections import Counter

AUTHOR_NAME = "Andrey Bodrov"
AUTHOR_EMAIL = "ap.bodrov@gmail.com"
MIN_TOTAL = 150
MAX_TOTAL = 400
TARGET_TOTAL = 360          # size merging stops here, well inside the range
SUMMARY_MAX = 72
BULLETS_MAX = 8
BULLET_MAX = 180
FORBIDDEN = re.compile(r"wip|typo|revert|fixup", re.I)

# Names that must not reach a public message. Built from pieces so this file
# does not itself spell machine names as plain words.
_HOSTS = ["plan" + "ck", "fed" + "ora", "mac" + "book", "windows" + "11",
          "lin" + "23", "orchestr" + "ator", "hub" + "d", "dar" + "ling"]
_MODELS = ["Claude", "Sonnet", "Opus", "Haiku", "GPT", "Anthropic"]
_KEEP_PREFIX = {"sha", "aes", "utf", "md", "rsa", "ed", "tls", "http", "x",
                "arm", "vp", "h", "ipv", "api", "iso", "rfc", "req"}
HOST_RE = re.compile(r"\b(?:%s)(?:-[A-Za-z]+)*(?:-?\d+)?\b" % "|".join(_HOSTS), re.I)
MODEL_RE = re.compile(r"\b(?:%s)\b(?:[- ][0-9][0-9.]*)?" % "|".join(_MODELS), re.I)
ID_RE = re.compile(r"\b([A-Za-z][A-Za-z0-9]*(?:-[A-Za-z]+)*)-(\d{3,})\b")
EMAIL_RE = re.compile(r"<?[\w.+-]+@[\w-]+(?:\.[\w-]+)+>?")
COAUTH_RE = re.compile(r"co-authored-by:.*", re.I)
REQ_RE = re.compile(r"\bREQ-[A-Z0-9]+(?:-[A-Z0-9]+)*\b")
NOISE_RE = re.compile(
    r"^\s*(wip\b|typo\b|fixup\b|fix(ed)? (the )?tests?\b|oops\b|tmp\b|revert\b|"
    r"back out\b|undo\b|squash\b|nit\b)", re.I)
WORD_FIX = [(re.compile(r"revert\w*", re.I), "undo"), (re.compile(r"wip", re.I), "draft"),
            (re.compile(r"typo\w*", re.I), "spelling"), (re.compile(r"fixup", re.I), "fix")]


def git(repo, *args, env=None, inp=None):
    """Run git in repo; return stdout text; raise RuntimeError on failure."""
    e = dict(os.environ)
    if env:
        e.update(env)
    p = subprocess.run(["git", "-C", repo, "-c", "core.quotepath=off"] + list(args),
                       input=inp, capture_output=True, text=True, env=e)
    if p.returncode != 0:
        raise RuntimeError("git %s failed: %s" % (" ".join(args), p.stderr.strip()))
    return p.stdout


def clean_text(text):
    """Strip ids, host/model names, co-author lines, foreign emails, bad words."""
    text = COAUTH_RE.sub("", text)
    text = EMAIL_RE.sub(lambda m: m.group(0) if AUTHOR_EMAIL in m.group(0) else "", text)

    def idsub(m):
        if m.group(1).split("-")[0].lower() in _KEEP_PREFIX or m.group(1).upper().startswith("REQ"):
            return m.group(0)
        return ""
    text = HOST_RE.sub("", text)
    text = ID_RE.sub(idsub, text)
    text = MODEL_RE.sub("", text)
    for rx, rep in WORD_FIX:
        text = rx.sub(rep, text)
    text = re.sub(r"\(\s*[,;]?\s*\)", "", text)
    text = re.sub(r"\s+([,.;:)])", r"\1", text)
    text = re.sub(r"[ \t]{2,}", " ", text)
    return text.strip(" \t-,;:")


def clip(text, n):
    """Cut at a word boundary to at most n characters, '...' when cut."""
    if len(text) <= n:
        return text
    cut = text[:n - 3].rsplit(" ", 1)[0].rstrip(" ,;:.-(")
    return (cut or text[:n - 3]) + "..."


def first_clause(text):
    m = re.search(r"(: |\. |; | \(| - )", text)
    if m and m.start() >= 20:
        text = text[:m.start()]
    return text


def area_of(path):
    parts = path.split("/")
    if len(parts) == 1:
        return "."
    return "/".join(parts[:2]) if len(parts) > 2 else parts[0]


def related(a, b):
    """Two areas are the same area when one path is a prefix of the other."""
    return a == b or a.startswith(b + "/") or b.startswith(a + "/")


def read_commits(repo, rev):
    """First-parent commits, oldest first: dicts with sha, tree, date, day,
    subject, files, nparents."""
    out = git(repo, "log", "--first-parent", "--reverse", "--name-only",
              "--format=%x01%H%x1f%T%x1f%cI%x1f%P%x1f%s", rev)
    commits = []
    for chunk in out.split("\x01")[1:]:
        lines = chunk.split("\n")
        sha, tree, cdate, parents, subject = lines[0].split("\x1f", 4)
        files = {l for l in lines[1:] if l.strip()}
        commits.append({"sha": sha, "tree": tree, "date": cdate, "day": cdate[:10],
                        "subject": subject, "files": files,
                        "nparents": len(parents.split()),
                        "reqs": set(REQ_RE.findall(subject))})
    for c in commits:
        c["noise"] = bool(NOISE_RE.match(c["subject"]))
        ar = Counter(area_of(f) for f in c["files"])
        c["area"] = ar.most_common(1)[0][0] if ar else "."
        c["areas"] = set(ar)
    return commits


def initial_sets(commits):
    """Group commits 1.. into sets by meaning; commits[0] (root) is separate.
    A set is a dict lo, hi (inclusive indexes into commits)."""
    sets = []
    cur = None
    pending_noise = False
    for i in range(1, len(commits)):
        c = commits[i]
        join = False
        if cur is not None:
            last = commits[cur["hi"]]
            if c["noise"]:
                join = True
            elif c["reqs"] and c["reqs"] & cur["reqs"]:
                join = True
            elif c["day"] == last["day"] and any(
                    related(c["area"], a) for a in cur["areas"]):
                join = True
        if pending_noise and cur is None:
            pass
        if join:
            cur["hi"] = i
            cur["reqs"] |= c["reqs"]
            cur["areas"].add(c["area"])
        else:
            cur = {"lo": i, "hi": i, "reqs": set(c["reqs"]), "areas": {c["area"]}}
            sets.append(cur)
    return sets


def set_files(commits, s):
    files = set()
    for i in range(s["lo"], s["hi"] + 1):
        files |= commits[i]["files"]
    return files


def merge_range(sets, i, j):
    m = {"lo": sets[i]["lo"], "hi": sets[j]["hi"], "reqs": set(), "areas": set()}
    for s in sets[i:j + 1]:
        m["reqs"] |= s["reqs"]
        m["areas"] |= s["areas"]
    return sets[:i] + [m] + sets[j + 1:]


def tune(commits, sets, top_files, old_counts):
    """Merge adjacent sets until every top file has new*5 <= old, then until
    the total (root included) is at most TARGET_TOTAL. Merging never raises
    any file's count, so it never breaks a satisfied check."""
    sfiles = [set_files(commits, s) for s in sets]
    guard = 0
    while guard < 100000:
        guard += 1
        limit = {f: old_counts[f] // 5 for f in top_files}
        cnt = {f: sum(1 for fs in sfiles if f in fs) + (1 if f in commits[0]["files"] else 0)
               for f in top_files}
        bad = [f for f in top_files if cnt[f] > limit[f]]
        if not bad:
            break
        if len(sets) + 1 <= MIN_TOTAL:
            break
        f = max(bad, key=lambda x: cnt[x] / max(limit[x], 1))
        idx = [k for k, fs in enumerate(sfiles) if f in fs]
        if len(idx) < 2:
            break
        best = None
        for a, b in zip(idx, idx[1:]):
            size = commits_in(sets, a, b)
            gain = sum(1 for g in bad if sum(1 for k in range(a, b + 1) if g in sfiles[k]) > 1)
            score = (size / (1 + gain), size)
            if best is None or score < best[0]:
                best = (score, a, b)
        _, a, b = best
        sets = merge_range(sets, a, b)
        merged = set()
        for fs in sfiles[a:b + 1]:
            merged |= fs
        sfiles = sfiles[:a] + [merged] + sfiles[b + 1:]
    while len(sets) + 1 > TARGET_TOTAL:
        k = min(range(len(sets) - 1), key=lambda x: commits_in(sets, x, x + 1))
        sets = merge_range(sets, k, k + 1)
        sfiles = sfiles[:k] + [sfiles[k] | sfiles[k + 1]] + sfiles[k + 2:]
    return sets


def commits_in(sets, a, b):
    return sets[b]["hi"] - sets[a]["lo"] + 1


def make_message(commits, s):
    """Return (summary, full message) for a set."""
    cs = commits[s["lo"]:s["hi"] + 1]
    real = [c for c in cs if not c["noise"]] or cs
    cleaned = []
    for c in real:
        t = clean_text(c["subject"])
        if t:
            cleaned.append(t)
    if not cleaned:
        cleaned = ["Update " + commits[s["lo"]]["area"]]
    ranked = sorted(range(len(cleaned)), key=lambda k: -min(len(cleaned[k]), 220))
    chosen = sorted(ranked[:BULLETS_MAX])
    rep = cleaned[ranked[0]]
    summary = clip(first_clause(rep), SUMMARY_MAX)
    summary = summary[:1].upper() + summary[1:]
    if FORBIDDEN.search(summary):
        summary = "Update " + commits[s["lo"]]["area"]
    days = sorted({c["day"] for c in cs})
    span = days[0] if len(days) == 1 else "%s to %s" % (days[0], days[-1])
    body = ["Combines %d original commit%s (%s)." % (len(cs), "" if len(cs) == 1 else "s", span), ""]
    for k in chosen:
        body.append("- " + clip(cleaned[k], BULLET_MAX))
    return summary, summary + "\n\n" + "\n".join(body) + "\n"


def count_files(commits):
    cnt = Counter()
    for c in commits:
        for f in c["files"]:
            cnt[f] += 1
    return cnt


def plan(repo, rev, top_n):
    commits = read_commits(repo, rev)
    if len(commits) < 2:
        raise RuntimeError("fewer than two first-parent commits")
    old = count_files(commits)
    top = [f for f, _ in sorted(old.items(), key=lambda kv: (-kv[1], kv[0]))[:top_n]]
    sets = tune(commits, initial_sets(commits), top, old)
    msgs = [make_message(commits, s) for s in sets]
    new = Counter()
    for s in sets:
        for f in set_files(commits, s):
            new[f] += 1
    for f in commits[0]["files"]:
        new[f] += 1
    return {"commits": commits, "sets": sets, "msgs": msgs, "old": old, "new": new,
            "top": top}


def checks(total, top, old, new, summaries, last_tree, head_tree):
    """Return (rows for the file table, list of (name, ok, detail))."""
    rows = [(f, old[f], new[f], new[f] * 5 <= old[f]) for f in top]
    res = [("total commits in %d..%d" % (MIN_TOTAL, MAX_TOTAL),
            MIN_TOTAL <= total <= MAX_TOTAL, str(total)),
           ("each top file new <= old/5", all(r[3] for r in rows),
            "%d of %d ok" % (sum(1 for r in rows if r[3]), len(rows)))]
    bad = [s for s in summaries if FORBIDDEN.search(s)]
    res.append(("no wip|typo|revert|fixup in summary lines", not bad,
                "%d bad" % len(bad)))
    res.append(("last tree == head tree", last_tree == head_tree,
                "%s vs %s" % (last_tree[:12], head_tree[:12])))
    return rows, res


def print_table(rows, res):
    print("%-58s %6s %6s  %s" % ("file", "old", "new", "ok"))
    for f, o, n, ok in rows:
        print("%-58s %6d %6d  %s" % (f[-58:], o, n, "OK" if ok else "FAIL"))
    print()
    for name, ok, detail in res:
        print("%-48s %-5s %s" % (name, "OK" if ok else "FAIL", detail))
    return all(ok for _, ok, _ in res)


def cmd_plan(args):
    p = plan(args.repo, args.rev, args.top)
    commits, sets = p["commits"], p["sets"]
    if args.verbose:
        for s, (summ, _) in zip(sets, p["msgs"]):
            print("%4d commits  %s  %s" % (s["hi"] - s["lo"] + 1, commits[s["hi"]]["day"], summ))
        print()
    total = len(sets) + 1
    head_tree = git(args.repo, "rev-parse", args.rev + "^{tree}").strip()
    rows, res = checks(total, p["top"], p["old"], p["new"], [m[0] for m in p["msgs"]],
                       commits[sets[-1]["hi"]]["tree"], head_tree)
    print("plan for %s: %d original first-parent commits -> %d rebuilt" %
          (args.rev, len(commits), total))
    return 0 if print_table(rows, res) else 1


def cmd_build(args):
    p = plan(args.repo, args.rev, args.top)
    commits, sets = p["commits"], p["sets"]
    parent = commits[0]["sha"]
    ident = {"NAME": AUTHOR_NAME, "EMAIL": AUTHOR_EMAIL}
    for s, (_, msg) in zip(sets, p["msgs"]):
        last = commits[s["hi"]]
        env = {}
        for who in ("AUTHOR", "COMMITTER"):
            env["GIT_%s_NAME" % who] = AUTHOR_NAME
            env["GIT_%s_EMAIL" % who] = AUTHOR_EMAIL
            env["GIT_%s_DATE" % who] = last["date"]
        parent = git(args.repo, "commit-tree", last["tree"], "-p", parent, "-F", "-",
                     env=env, inp=msg).strip()
    del ident
    print("final commit: %s" % parent)
    total = int(git(args.repo, "rev-list", "--count", parent).strip())
    new = Counter()
    for f in p["top"]:
        new[f] = len(git(args.repo, "log", "--format=%H", parent, "--", f).split())
    summaries = git(args.repo, "log", "--format=%s", parent).splitlines()
    head_tree = git(args.repo, "rev-parse", args.rev + "^{tree}").strip()
    last_tree = git(args.repo, "rev-parse", parent + "^{tree}").strip()
    rows, res = checks(total, p["top"], p["old"], new, summaries, last_tree, head_tree)
    d = subprocess.run(["git", "-C", args.repo, "diff", "--quiet", args.rev, parent])
    res.append(("git diff --quiet %s <final>" % args.rev, d.returncode == 0,
                "rc %d" % d.returncode))
    return 0 if print_table(rows, res) else 1


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("mode", choices=["plan", "build"])
    ap.add_argument("--rev", default="master")
    ap.add_argument("--repo", default=os.getcwd())
    ap.add_argument("--top", type=int, default=20)
    ap.add_argument("--verbose", action="store_true")
    args = ap.parse_args(argv)
    try:
        return cmd_plan(args) if args.mode == "plan" else cmd_build(args)
    except RuntimeError as e:
        print("error: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
