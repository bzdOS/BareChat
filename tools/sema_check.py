#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_SEMA_CHECK
# purpose: Verify the semantic-markup (sema) anchors in the repository:
#   pairing and uniqueness of anchor names per file, and (in --changed mode)
#   that changed code in already-adopted directories carries module anchors
#   and contracts.
# intent: Make the markup rule checkable instead of a review-time habit.
#   Upstream's checker only looks at a few languages and misses Dart and
#   PowerShell, which is where most of this repo's markup lives.
# context: Anchors are a name token that starts with the word START or END
#   followed by an underscore and an upper-case name, written inside a
#   comment. Nesting is allowed (module contract around inner regions);
#   crossing is not.
# usage:
#   tools/sema-check.sh [ROOT | FILE...]
#   tools/sema-check.sh --changed BASE [--adopted-dirs a,b] [--root DIR]
#   tools/sema-check.sh --measure [ROOT]
# publicApi:
#   - collect_anchors(text) -> (anchors, problems)
#   - check_pairing(path, text) -> problems
#   - check_module(path, text) -> problems
#   - check_new_public_contracts(path, lines, added) -> problems
#   - main(argv) -> rc
# END_SEMA_CHECK

import argparse
import os
import re
import subprocess
import sys

CODE_EXT = (".dart", ".rs", ".sh", ".ps1", ".py", ".kt", ".swift", ".cpp", ".h")
SKIP_DIR_PARTS = ("build", ".dart_tool", "third_party", "vendor", ".git",
                  "node_modules", "target")
GENERATED_SUFFIXES = (".g.dart", ".freezed.dart")
GENERATED_PREFIXES = ("lib/l10n/",)

# A name token START/END, underscore, then an alphanumeric name; the lookbehind
# keeps identifiers that merely end in the anchor word from matching.
ANCHOR_RE = re.compile(r"(?<![A-Za-z0-9_])(START|END)_([A-Za-z0-9][A-Za-z0-9_]*)")
COMMENT_OPEN_RE = re.compile(r"//|#|/\*|^\s*\*")

DART_DECL_RE = re.compile(
    r"^(?:abstract\s+|sealed\s+|base\s+|final\s+|interface\s+|mixin\s+)*"
    r"(?:class|mixin|enum|extension\s+type)\s+([A-Za-z]\w*)")
DART_FUNC_KEYWORDS = ("import", "export", "part", "library", "typedef", "final",
                      "const", "var", "late", "static", "return", "if", "for",
                      "while", "switch", "else", "extension", "@")
RUST_PUB_RE = re.compile(
    r"^\s*pub\s+(?:unsafe\s+)?(?:async\s+)?(?:extern\s+\"C\"\s+)?"
    r"(fn|struct|enum|trait)\s+(\w+)")


# purpose: Decide whether a repo-relative path is a code file this check covers.
# input: rel: str — path with forward slashes, relative to the scan root.
# output: bool — true for a code extension outside build/vendor/generated paths.
# sideEffects: none.
def is_code_file(rel):
    rel = rel.replace("\\", "/")
    if not rel.endswith(CODE_EXT):
        return False
    if rel.endswith(GENERATED_SUFFIXES) or rel.startswith(GENERATED_PREFIXES):
        return False
    return not any(p in SKIP_DIR_PARTS for p in rel.split("/")[:-1])


# purpose: Index where a line comment/block comment starts outside string literals.
# input: line: str.
# output: int index, or -1 when the line has no comment (a quoted `// ...` is
#   text, not a comment, so an anchor name inside a string is not an anchor).
# sideEffects: none.
def _comment_start(line):
    quote, i = None, 0
    while i < len(line):
        c = line[i]
        if quote:
            if c == "\\":
                i += 1
            elif c == quote:
                quote = None
        elif c in "\"'":
            quote = c
        elif COMMENT_OPEN_RE.match(line, i):
            return i
        i += 1
    return -1


# purpose: Find the anchors of one file.
# input: text: str — full file contents.
# output: (list of (kind, name, lineno), list of problem strings) — only
#   matches written inside a comment count as anchors.
# sideEffects: none.
def collect_anchors(text):
    found = []
    for n, line in enumerate(text.splitlines(), 1):
        for m in ANCHOR_RE.finditer(line):
            cs = _comment_start(line)
            if 0 <= cs < m.start():
                found.append((m.group(1), m.group(2), n))
    return found, []


# purpose: Check pairing, uniqueness and nesting of the anchors in one file.
# input: path: str — used only in messages; text: str — file contents.
# output: list[str] of `path:line: reason` problems (empty when fine).
# sideEffects: none.
def check_pairing(path, text):
    anchors, _ = collect_anchors(text)
    problems = []
    open_stack = []  # (name, line)
    seen_start, seen_end = {}, {}
    for kind, name, n in anchors:
        if kind == "START":
            if name in seen_start:
                problems.append(f"{path}:{n}: duplicate START_{name} (first at line {seen_start[name]})")
                continue
            seen_start[name] = n
            open_stack.append((name, n))
        else:
            if name in seen_end:
                problems.append(f"{path}:{n}: duplicate END_{name} (first at line {seen_end[name]})")
                continue
            seen_end[name] = n
            names = [s[0] for s in open_stack]
            if name not in names:
                problems.append(f"{path}:{n}: END_{name} has no matching START_{name}")
                continue
            while open_stack and open_stack[-1][0] != name:
                inner, inner_line = open_stack.pop()
                problems.append(f"{path}:{n}: crossing: END_{name} while START_{inner} (line {inner_line}) is still open")
            open_stack.pop()
    for name, n in open_stack:
        problems.append(f"{path}:{n}: START_{name} has no END_{name}")
    return problems


# purpose: Require a closed top-level anchor pair holding a `purpose:` line.
# input: path: str; text: str.
# output: list[str] problems — one when the module contract is missing.
# sideEffects: none.
def check_module(path, text):
    anchors, _ = collect_anchors(text)
    lines = text.splitlines()
    starts = {name: n for kind, name, n in anchors if kind == "START"}
    for kind, name, n in anchors:
        if kind == "END" and name in starts and starts[name] < n:
            body = lines[starts[name]: n - 1]
            if any(re.search(r"\bpurpose:", b) for b in body):
                return []
            return [f"{path}:{starts[name]}: module anchor START_{name} has no `purpose:` contract line inside it"]
    return [f"{path}:1: adopted directory: file needs a module anchor pair with a `purpose:` contract"]


# purpose: Does a contract (doc comment with `purpose:`) sit right above line idx?
# input: lines: list[str]; idx: int — 0-based index of the declaration line.
# output: bool.
# sideEffects: none.
def _has_contract_above(lines, idx):
    j = idx - 1
    while j >= 0 and lines[j].lstrip().startswith("@"):
        j -= 1
    block = []
    while j >= 0 and re.match(r"\s*(///|//|\*|/\*)", lines[j]):
        if ANCHOR_RE.search(lines[j]):
            break  # an anchor line ends the block: a module header is not this symbol's contract
        block.append(lines[j])
        j -= 1
    return any(re.search(r"\bpurpose:", b) for b in block)


# purpose: Recognise a public top-level Dart function declaration line.
# input: line: str.
# output: bool — heuristic: column 0, public name, a `(` before any `=`,
#   not a statement keyword.
# sideEffects: none.
def _is_dart_public_function(line):
    if not line or line[0] in " \t}/)]" or line.startswith(DART_FUNC_KEYWORDS):
        return False
    head = line.split("(", 1)
    if len(head) < 2 or "=" in head[0] or ";" in head[0]:
        return False
    m = re.search(r"([A-Za-z_]\w*)\s*(<[^>]*>)?\s*$", head[0])
    return bool(m) and not m.group(1).startswith("_")


# purpose: Require a contract on each newly added public class/function.
# input: path: str; lines: list[str] — file lines; added: set[int] of 1-based
#   line numbers that are new (all lines for a new file).
# output: list[str] problems. Dart: top-level class/mixin/enum and functions.
#   Rust: pub fn/struct/enum/trait. Other languages: not checked.
# sideEffects: none.
def check_new_public_contracts(path, lines, added):
    problems = []
    for i, line in enumerate(lines):
        if (i + 1) not in added:
            continue
        name = None
        if path.endswith(".dart"):
            m = DART_DECL_RE.match(line)
            if m and not m.group(1).startswith("_"):
                name = m.group(1)
            elif _is_dart_public_function(line):
                name = re.search(r"([A-Za-z_]\w*)\s*(<[^>]*>)?\s*\(", line).group(1)
        elif path.endswith(".rs"):
            m = RUST_PUB_RE.match(line)
            if m:
                name = m.group(2)
        if name and not _has_contract_above(lines, i):
            problems.append(f"{path}:{i + 1}: new public `{name}` has no contract (a doc comment with `purpose:`)")
    return problems


# purpose: Run git and return stdout.
# input: args: list[str]; cwd: str.
# output: str — stdout; raises SystemExit(2) with a message when git fails.
# sideEffects: spawns a git process.
def _git(args, cwd):
    r = subprocess.run(["git"] + args, cwd=cwd, capture_output=True, text=True)
    if r.returncode != 0:
        sys.stderr.write(f"sema-check: git {' '.join(args)} failed: {r.stderr.strip()}\n")
        raise SystemExit(2)
    return r.stdout


# purpose: Resolve the files to scan for a root directory.
# input: root: str.
# output: list[str] of repo-relative-to-root paths. Tracked files when root is
#   inside a git work tree (untracked junk is not scanned), else a directory walk.
# sideEffects: reads the filesystem / runs git.
def list_files(root):
    inside = subprocess.run(["git", "rev-parse", "--is-inside-work-tree"], cwd=root,
                            capture_output=True, text=True)
    if inside.returncode == 0:
        out = _git(["ls-files", "-z", "--full-name", "."], root)
        top = _git(["rev-parse", "--show-toplevel"], root).strip()
        prefix = os.path.relpath(root, top).replace("\\", "/")
        names = [n for n in out.split("\0") if n]
        if prefix != ".":
            names = [n[len(prefix) + 1:] for n in names if n.startswith(prefix + "/")]
        return sorted(names)
    found = []
    for dp, dns, fns in os.walk(root):
        dns[:] = [d for d in dns if d not in SKIP_DIR_PARTS]
        for f in fns:
            found.append(os.path.relpath(os.path.join(dp, f), root).replace("\\", "/"))
    return sorted(found)


# purpose: Read a file as text, tolerant of bad bytes.
# input: path: str.
# output: str, or None when unreadable (deleted/binary-ish).
# sideEffects: reads a file.
def _read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return None


# purpose: Treat a file carrying a generator banner as generated.
# input: text: str.
# output: bool.
# sideEffects: none.
def _looks_generated(text):
    return "GENERATED CODE - DO NOT MODIFY" in "\n".join(text.splitlines()[:5])


# purpose: Pairing check over a set of files.
# input: root: str; rels: list[str].
# output: (problems, files_checked, pairs).
# sideEffects: reads files.
def run_pairing(root, rels):
    problems, nfiles, npairs = [], 0, 0
    for rel in rels:
        if not is_code_file(rel):
            continue
        text = _read(os.path.join(root, rel))
        if text is None or _looks_generated(text):
            continue
        nfiles += 1
        problems += check_pairing(rel, text)
        npairs += sum(1 for k, _, _ in collect_anchors(text)[0] if k == "START")
    return problems, nfiles, npairs


# purpose: Load the adopted-directory list.
# input: spec: str or None — comma list; None reads sema-adopted-dirs.txt beside this script.
# output: list[str] of directory prefixes without trailing slash.
# sideEffects: reads a file.
def load_adopted(spec):
    if spec is not None:
        return [d.strip().strip("/") for d in spec.split(",") if d.strip()]
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "sema-adopted-dirs.txt")
    text = _read(path) or ""
    return [l.strip().strip("/") for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")]


# purpose: Added line numbers per file between the merge base and the working tree.
# input: root: str; base: str.
# output: dict path -> set[int]; new files map to None (every line is new).
# sideEffects: runs git.
def changed_files(root, base):
    mb = _git(["merge-base", base, "HEAD"], root).strip()
    result = {}
    names = _git(["diff", "--name-only", "--no-renames", "--diff-filter=AM", mb], root).split("\n")
    for n in filter(None, names):
        result[n] = set()
    diff = _git(["diff", "-U0", "--no-renames", "--diff-filter=AM", mb], root)
    cur = None
    for line in diff.split("\n"):
        if line.startswith("+++ b/"):
            cur = line[6:]
        elif line.startswith("--- /dev/null"):
            cur = None
        elif line.startswith("@@") and cur is not None:
            m = re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)
            start, cnt = int(m.group(1)), int(m.group(2) if m.group(2) is not None else 1)
            result.setdefault(cur, set()).update(range(start, start + cnt))
    for n in filter(None, _git(["ls-files", "-o", "--exclude-standard"], root).split("\n")):
        result[n] = None
    return result


# purpose: --changed mode: pairing on changed files plus module/contract rules
#   inside adopted directories.
# input: root, base, adopted spec.
# output: (problems, files_checked, pairs).
# sideEffects: reads files, runs git.
def run_changed(root, base, adopted_spec):
    adopted = load_adopted(adopted_spec)
    changed = changed_files(root, base)
    rels = sorted(r for r in changed if is_code_file(r))
    problems, nfiles, npairs = run_pairing(root, rels)
    for rel in rels:
        if not any(rel.startswith(d + "/") for d in adopted):
            continue
        text = _read(os.path.join(root, rel))
        if text is None or _looks_generated(text):
            continue
        problems += check_module(rel, text)
        lines = text.splitlines()
        added = set(range(1, len(lines) + 1)) if changed[rel] is None else changed[rel]
        problems += check_new_public_contracts(rel, lines, added)
    return problems, nfiles, npairs


# purpose: --measure mode: per directory, the share of code files with anchors.
# input: root: str.
# output: prints `dir marked/total pct` lines for every directory with a marked file.
# sideEffects: reads files, prints.
def run_measure(root):
    tot, mk = {}, {}
    for rel in list_files(root):
        if not is_code_file(rel):
            continue
        text = _read(os.path.join(root, rel)) or ""
        marked = bool(collect_anchors(text)[0])
        parts = rel.split("/")[:-1]
        for i in range(1, len(parts) + 1):
            d = "/".join(parts[:i])
            tot[d] = tot.get(d, 0) + 1
            mk[d] = mk.get(d, 0) + marked
    for d in sorted(tot):
        if mk[d]:
            print(f"{d} {mk[d]}/{tot[d]} {100 * mk[d] // tot[d]}%")
    return 0


# purpose: Command-line entry.
# input: argv: list[str].
# output: rc 0 clean, 1 violations, 2 usage/git error.
# sideEffects: prints the result lines.
def main(argv):
    ap = argparse.ArgumentParser(prog="sema-check")
    ap.add_argument("paths", nargs="*")
    ap.add_argument("--changed", metavar="BASE")
    ap.add_argument("--adopted-dirs")
    ap.add_argument("--root", default=".")
    ap.add_argument("--measure", action="store_true")
    a = ap.parse_args(argv)
    if a.measure:
        return run_measure(a.paths[0] if a.paths else a.root)
    if a.changed:
        root = os.path.abspath(a.root)
        problems, nfiles, npairs = run_changed(root, a.changed, a.adopted_dirs)
    elif len(a.paths) == 1 and os.path.isdir(a.paths[0]):
        root = os.path.abspath(a.paths[0])
        problems, nfiles, npairs = run_pairing(root, list_files(root))
    else:
        root = os.getcwd()
        problems, nfiles, npairs = run_pairing(root, a.paths or list_files(root))
    if problems:
        print("\n".join(problems))
        return 1
    print(f"sema-check: OK {nfiles} {npairs}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
