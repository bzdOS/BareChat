#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Gate "logic in UI" (owner order 08.12: decisions belong in the core). tool/ui_logic_lint.dart walks the
#   Dart AST of lib/barechat/** and prints the decision sites that must live in the core (Matrix error codes in
#   string literals, retry timers, list ordering in the room-list/timeline files, resend of a backend send/upload
#   call from a catch/retry function). This wrapper compares them with tool/ui_logic_baseline.json: a frozen
#   baseline that may only shrink. RED on every new finding AND on a baseline entry that vanished (the baseline is
#   shrunk in the same change, --write-baseline).
# input: --root DIR (default: this repo), --baseline FILE (default tool/ui_logic_baseline.json under --root's
#   tool dir next to this repo), --write-baseline, --stats.
# output: rc 0 and a one-line summary as the last line; rc 1 with one line per new / vanished finding then the
#   summary; rc 2 when the Dart lint itself cannot run or parse.
# intent: findings are keyed by (file, function, class, needle), never by line number; a repeated identical
#   finding is counted. Model: tool/check_selectors.py.
# sideEffects: --write-baseline rewrites the baseline file.
import argparse
import atexit
import functools
import json
import os
import shutil
import subprocess
import sys
import tempfile
from collections import Counter

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LINT = os.path.join("tool", "ui_logic_lint.dart")
DEFAULT_BASELINE = os.path.join(REPO, "tool", "ui_logic_baseline.json")
CLASSES = ("matrix-error", "retry-timer", "list-order", "resend")
NOTE = ("Frozen 'logic in UI' decision sites of lib/barechat (Dart). May only shrink. "
        "Regenerate with: python3 scripts/check_ui_logic.py --write-baseline")


def key_of(f):
    return (f["file"], f["function"], f["class"], f["needle"])


# purpose: The lint as a kernel file, compiled once per process.
# intent: `dart run` rebuilds the package's native build hooks and compiles the script on every call
#   (about 10 s here against 0.2 s for the kernel), and the tests call the lint a dozen times.
@functools.lru_cache(maxsize=None)
def lint_kernel():
    d = tempfile.mkdtemp(prefix="ui_logic_lint.")
    atexit.register(shutil.rmtree, d, ignore_errors=True)
    out = os.path.join(d, "lint.dill")
    p = subprocess.run(["dart", "compile", "kernel", LINT, "-o", out], cwd=REPO, capture_output=True, text=True,
                       timeout=600)
    if p.returncode != 0:
        raise RuntimeError("ui_logic_lint.dart did not compile (rc %d): %s" % (p.returncode, (p.stderr or p.stdout)[-2000:]))
    return out


def run_lint(root):
    p = subprocess.run(["dart", lint_kernel(), "--root", root], cwd=REPO, capture_output=True, text=True,
                       timeout=600)
    if p.returncode != 0:
        raise RuntimeError("ui_logic_lint.dart exited %d: %s" % (p.returncode, (p.stderr or p.stdout)[-2000:]))
    # the dart tool may print banners before the JSON line: the document is the last non-empty line
    lines = [x for x in p.stdout.splitlines() if x.strip()]
    try:
        data = json.loads(lines[-1])
    except (IndexError, ValueError) as e:
        raise RuntimeError("cannot parse the lint output (%s): %s" % (e, p.stdout[-1000:]))
    if data.get("parse_failures"):
        raise RuntimeError("%d file(s) failed to parse: %s" % (data["parse_failures"], p.stderr[-1000:]))
    if data.get("files_scanned", 0) < 1:
        raise RuntimeError("no Dart file scanned under %s/lib/barechat" % root)
    return data["findings"]


def to_baseline(findings):
    c = Counter(key_of(f) for f in findings)
    return [{"file": k[0], "function": k[1], "class": k[2], "needle": k[3], "count": n}
            for k, n in sorted(c.items())]


def load_baseline(path):
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
    return Counter({(e["file"], e["function"], e["class"], e["needle"]): e["count"] for e in data["frozen"]})


def check(findings, base):
    cur = Counter(key_of(f) for f in findings)
    new, gone, seen = [], [], Counter()
    for f in sorted(findings, key=lambda f: (f["file"], f.get("line", 0))):
        k = key_of(f)
        seen[k] += 1
        if seen[k] > base.get(k, 0):
            new.append("new %s: %s:%s %s in %s -- decide it in the core, not in Dart"
                       % (f["class"], f["file"], f.get("line", "?"), f["needle"], f["function"]))
    for k, n in sorted(base.items()):
        if cur.get(k, 0) < n:
            gone.append("baseline entry no longer exists: %s %s %s %s (%d -> %d)"
                        % (k[0], k[1], k[2], k[3], n, cur.get(k, 0)))
    return new, gone


def stats(findings):
    per_class = Counter(f["class"] for f in findings)
    per_file = Counter(f["file"] for f in findings)
    out = ["per class:"] + ["  %-13s %d" % (c, per_class.get(c, 0)) for c in CLASSES]
    out.append("per file (top 10 of %d):" % len(per_file))
    for fn, n in sorted(per_file.items(), key=lambda kv: (-kv[1], kv[0]))[:10]:
        row = Counter(f["class"] for f in findings if f["file"] == fn)
        out.append("  %3d %s  %s" % (n, fn, " ".join("%s=%d" % (c, row[c]) for c in CLASSES if row[c])))
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description="Gate logic-in-UI decision sites in lib/barechat against a baseline.")
    ap.add_argument("--root", default=REPO)
    ap.add_argument("--baseline", default=DEFAULT_BASELINE)
    ap.add_argument("--write-baseline", action="store_true")
    ap.add_argument("--stats", action="store_true")
    a = ap.parse_args(argv)
    try:
        findings = run_lint(os.path.abspath(a.root))
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as e:
        print("check_ui_logic: %s" % e)
        print("ui logic: lint failed")
        return 2
    if a.stats:
        print("\n".join(stats(findings)))
    if a.write_baseline:
        ents = to_baseline(findings)
        with open(a.baseline, "w", encoding="utf-8") as fh:
            fh.write('{"note": %s,\n "frozen": [\n' % json.dumps(NOTE))
            fh.write(",\n".join("  " + json.dumps(e, sort_keys=True) for e in ents))
            fh.write("\n]}\n")
        print("ui logic: baseline written, %d entries, %d findings" % (len(ents), len(findings)))
        return 0
    try:
        base = load_baseline(a.baseline)
    except (OSError, ValueError, KeyError) as e:
        print("check_ui_logic: cannot read the baseline %s: %s" % (a.baseline, e))
        print("ui logic: baseline unreadable")
        return 2
    new, gone = check(findings, base)
    for line in new + gone:
        print(line)
    if gone:
        print("a frozen finding was removed: run python3 scripts/check_ui_logic.py --write-baseline "
              "so the baseline shrinks (in the same change)")
    n = sum(base.values())
    if new or gone:
        print("ui logic: RED, %d new, %d vanished (baseline %d frozen)" % (len(new), len(gone), n))
        return 1
    print("ui logic: OK, %d frozen decision sites, none new" % n)
    return 0


if __name__ == "__main__":
    sys.exit(main())
