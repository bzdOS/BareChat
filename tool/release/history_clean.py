#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_HISTORY_CLEAN_MODULE
# MODULE: history_clean.py
# purpose: Step after history_rebuild.py build. Takes the final sha of the
#   rebuilt linear chain, copies ONLY that chain into a new standalone bare
#   repository (refs/heads/master, no other refs, no tags), runs git filter-repo
#   there (text replace rules on blobs and messages, Co-authored-by trailers
#   dropped, every identity mapped to one owner identity except kept emails)
#   and prints an acceptance table.
# input: --repo <src repo> --tip <rebuilt sha> [--master <rev, default master>]
#   --out <new bare repo path, must not exist> --patterns <file, one Python
#   regex per line, # comments and empty lines skipped> --replace <file in git
#   filter-repo --replace-text format; literal and regex: only, glob: refused>
#   [--keep-email <substring>, repeatable] [--upstream <file of '<sha256>
#   <where published>' lines: byte-identical third-party artifacts, listed in
#   the report instead of pattern-scanned>].
# output: a table of checks (identities, co-author trailers, pattern hits in
#   every blob and message of every revision, tree equality with --master after
#   the same replace rules, commit count, sha map) and a sha map file
#   <out>/../<basename of out>-sha-map.tsv (header line, then old<TAB>new).
#   Matched text is never printed: only the pattern line number, a hit count
#   and up to 3 paths. Exit 0 when every check passes, 1 when one fails, 2 on a
#   usage, input or git error (including --out already existing).
# sideEffects: creates <out> and the sha-map file next to it, plus a temporary
#   push of the tip into <out>. The source repository is only read.
# usedBy: [release procedure, test_history_clean.py]
# END_HISTORY_CLEAN_MODULE
"""History cleaner producing a standalone bare repository; see the module header."""
import argparse
import bz2
import gzip
import hashlib
import io
import lzma
import os
import re
import subprocess
import sys
import threading
import zipfile

OWNER_NAME = "Andrey Bodrov"
OWNER_EMAIL = "ap.bodrov@gmail.com"
DEFAULT_REPLACEMENT = b"***REMOVED***"   # filter-repo default when no ==>
COAUTH_LINE = re.compile(rb"^[ \t]*co-authored-by:[^\n]*(?:\n|$)", re.I | re.M)
MAX_PATHS = 3


class ToolError(Exception):
    """Usage, input or git failure; exit status 2."""


def run_git(repo, *args, inp=None, cwd=None):
    """Run git against repo (bytes out); raise ToolError on failure."""
    cmd = ["git"] + (["-C", repo] if repo else []) + ["-c", "core.quotepath=off"] + list(args)
    p = subprocess.run(cmd, input=inp, capture_output=True, cwd=cwd)
    if p.returncode != 0:
        raise ToolError("git %s failed: %s" % (" ".join(args[:3]),
                                               p.stderr.decode("utf-8", "replace").strip()))
    return p.stdout


def git_text(repo, *args):
    return run_git(repo, *args).decode("utf-8", "replace")


# ---------------------------------------------------------------- rules

def load_replace_rules(path):
    """Parse a filter-repo --replace-text file into (literals, regexes) like
    filter-repo does: literals first, regexes after, both in file order."""
    literals, regexes = [], []
    with open(path, "rb") as f:
        for lineno, line in enumerate(f, 1):
            line = line.rstrip(b"\r\n")
            repl = DEFAULT_REPLACEMENT
            if b"==>" in line:
                line, repl = line.rsplit(b"==>", 1)
            if line.startswith(b"glob:"):
                raise ToolError("replace file line %d: glob: rules are not supported "
                                "(use literal: or regex:)" % lineno)
            if line.startswith(b"regex:"):
                try:
                    regexes.append((re.compile(line[6:]), repl))
                except re.error as e:
                    raise ToolError("replace file line %d: bad regex: %s" % (lineno, e))
                continue
            if line.startswith(b"literal:"):
                line = line[8:]
            if line:
                literals.append((line, repl))
    return literals, regexes


def is_binary(data):
    return b"\0" in data[:8192]


def content_views(data, depth=0):
    """The bytes a pattern check must read for one blob. A compressed blob
    (xz, gzip, bzip2, zip) is read as its decompressed content: the raw
    compressed bytes are noise, where a short pattern matches by chance (a
    vendored toolchain tarball gave one 4-byte hit with none in its content),
    and a token stored compressed is invisible in them. Anything that does not
    decompress is read raw."""
    try:
        if data[:6] == b"\xfd7zXZ\0":
            inner = [lzma.decompress(data)]
        elif data[:2] == b"\x1f\x8b":
            inner = [gzip.decompress(data)]
        elif data[:3] == b"BZh":
            inner = [bz2.decompress(data)]
        elif data[:4] == b"PK\x03\x04":
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                inner = [z.read(n) for n in z.namelist()]
        else:
            return [data]
    except (lzma.LZMAError, OSError, EOFError, zipfile.BadZipFile, ValueError):
        return [data]
    if depth >= 2:
        return inner
    return [v for x in inner for v in content_views(x, depth + 1)]


def apply_rules(data, rules):
    """Same as filter-repo for blobs: binary data is left alone."""
    if is_binary(data):
        return data
    literals, regexes = rules
    for lit, repl in literals:
        data = data.replace(lit, repl)
    for rx, repl in regexes:
        data = rx.sub(repl, data)
    return data


def load_patterns(path):
    pats = []
    with open(path, "r", encoding="utf-8") as f:
        for lineno, line in enumerate(f, 1):
            line = line.rstrip("\r\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            try:
                pats.append((lineno, re.compile(line), re.compile(line.encode("utf-8"))))
            except re.error as e:
                raise ToolError("patterns file line %d: bad regex: %s" % (lineno, e))
    return pats


# ---------------------------------------------------------------- git helpers

def read_blobs(repo, shas):
    """Yield (sha, data) for each sha through one git cat-file --batch."""
    shas = list(shas)
    p = subprocess.Popen(["git", "-C", repo, "cat-file", "--batch"],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.DEVNULL)

    def feed():
        try:
            for s in shas:
                p.stdin.write(s.encode() + b"\n")
            p.stdin.close()
        except BrokenPipeError:
            pass
    t = threading.Thread(target=feed, daemon=True)
    t.start()
    try:
        for s in shas:
            head = p.stdout.readline().split()
            if len(head) != 3:
                raise ToolError("cat-file: no object %s" % s)
            size = int(head[2])
            data = p.stdout.read(size)
            p.stdout.read(1)
            yield s, data
    finally:
        t.join()
        p.stdout.close()
        p.wait()


def ls_tree(repo, rev):
    """{path: (mode, type, sha)} of the whole tree of rev."""
    out = run_git(repo, "ls-tree", "-r", "-z", "--full-tree", rev)
    res = {}
    for ent in out.split(b"\0"):
        if not ent:
            continue
        meta, path = ent.split(b"\t", 1)
        mode, typ, sha = meta.decode().split()
        res[path] = (mode, typ, sha)
    return res


def object_hasher(repo):
    fmt = git_text(repo, "rev-parse", "--show-object-format").strip() or "sha1"
    return hashlib.sha256 if fmt == "sha256" else hashlib.sha1


def blob_sha(hasher, data):
    return hasher(b"blob %d\0" % len(data) + data).hexdigest()


# ---------------------------------------------------------------- steps

def build_callbacks(keep_emails):
    """Return (message_callback_code, commit_callback_code) for filter-repo."""
    msg = (
        "import re\n"
        "m = re.sub(rb'(?im)^[ \\t]*co-authored-by:[^\\n]*(?:\\n|$)', b'', message)\n"
        "m = m.rstrip()\n"
        "return (m + b'\\n') if m else m\n")
    commit = (
        "keep = %r\n"
        "for who in ('author', 'committer'):\n"
        "    em = getattr(commit, who + '_email').lower()\n"
        "    if any(k in em for k in keep):\n"
        "        continue\n"
        "    setattr(commit, who + '_name', %r)\n"
        "    setattr(commit, who + '_email', %r)\n"
    ) % ([k.lower().encode() for k in keep_emails], OWNER_NAME.encode(), OWNER_EMAIL.encode())
    return msg, commit


def transfer_and_filter(args):
    """Create the bare repo with only the tip chain and run filter-repo."""
    run_git(None, "init", "--bare", "--initial-branch=master", args.out)
    run_git(args.repo, "push", "--quiet", args.out, "%s:refs/heads/master" % args.tip)
    msg_cb, commit_cb = build_callbacks(args.keep_email)
    cmd = ["git", "-C", args.out, "filter-repo", "--force",
           "--replace-text", os.path.abspath(args.replace),
           "--replace-message", os.path.abspath(args.replace),
           "--message-callback", msg_cb, "--commit-callback", commit_cb]
    p = subprocess.run(cmd, capture_output=True)
    if p.returncode != 0:
        raise ToolError("git filter-repo failed: %s" % p.stderr.decode("utf-8", "replace").strip())


def check_identities(out, keep_emails):
    owner = "%s <%s>" % (OWNER_NAME, OWNER_EMAIL)
    bad = 0
    for line in git_text(out, "log", "--all", "--format=%an <%ae>|%cn <%ce>").splitlines():
        for ident in line.split("|"):
            email = ident[ident.rfind("<") + 1:].rstrip(">").lower()
            if ident != owner and not any(k.lower() in email for k in keep_emails):
                bad += 1
    return bad == 0, "%d foreign identities" % bad


def check_trailers(out):
    msgs = run_git(out, "log", "--all", "-z", "--format=%B").split(b"\0")
    n = sum(len(COAUTH_LINE.findall(m)) for m in msgs)
    return n == 0, "%d trailer lines" % n


def load_upstream(path):
    """--upstream file: '<sha256 hex> <where it is published>' per line, '#'
    and blank lines skipped. Returns the set of sha256 digests."""
    if not path:
        return set()
    out = set()
    with open(path, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            digest = line.split()[0].lower()
            if not re.fullmatch(r"[0-9a-f]{64}", digest):
                raise ToolError("--upstream line %d: not a sha256 digest" % n)
            out.add(digest)
    return out


def check_patterns(out, patterns, upstream=frozenset()):
    """Return (ok, detail, report lines). Never reports matched text. A blob
    whose sha256 is in `upstream` is a third-party artifact published byte for
    byte elsewhere (a pinned toolchain archive): it is not ours to judge and is
    counted and listed instead of scanned."""
    hits = {ln: [0, []] for ln, _, _ in patterns}      # line -> [count, paths]
    bin_paths = []
    nbin = 0
    paths = {}
    for line in git_text(out, "rev-list", "--objects", "--all").splitlines():
        sha, _, path = line.partition(" ")
        if path:
            paths.setdefault(sha, []).append(path)
    blob_shas = []
    # find blob objects among the listed ones
    p = subprocess.run(["git", "-C", out, "cat-file", "--batch-check=%(objectname) %(objecttype)"],
                       input="\n".join(paths).encode(), capture_output=True)
    for line in p.stdout.decode().splitlines():
        sha, typ = line.split()
        if typ == "blob":
            blob_shas.append(sha)
    skipped = []
    for sha, data in read_blobs(out, blob_shas):
        where = paths.get(sha, ["<blob %s>" % sha[:12]])
        if upstream and hashlib.sha256(data).hexdigest() in upstream:
            skipped.extend(where)
            continue
        if is_binary(data):
            nbin += 1
            hit_here = False
            views = content_views(data)
            for ln, _, brx in patterns:
                c = sum(len(brx.findall(v)) for v in views)
                if c:
                    hit_here = True
                    hits[ln][0] += c
                    hits[ln][1].extend(where)
            if hit_here:
                bin_paths.extend(where)
        else:
            text = data.decode("utf-8", "replace")
            for ln, rx, _ in patterns:
                c = len(rx.findall(text))
                if c:
                    hits[ln][0] += c
                    hits[ln][1].extend(where)
    log = git_text(out, "log", "--all", "-z", "--format=%H%x1f%B")
    for rec in log.split("\0"):
        if not rec.strip():
            continue
        sha, _, body = rec.partition("\x1f")
        for ln, rx, _ in patterns:
            c = len(rx.findall(body))
            if c:
                hits[ln][0] += c
                hits[ln][1].append("<message of %s>" % sha.strip()[:12])
    lines = []
    total = 0
    for ln, (c, ps) in hits.items():
        if c:
            total += c
            uniq = []
            for x in ps:
                if x not in uniq:
                    uniq.append(x)
            lines.append("  patterns line %d: %d hit(s) in %s%s" % (
                ln, c, ", ".join(uniq[:MAX_PATHS]),
                " (+%d more)" % (len(uniq) - MAX_PATHS) if len(uniq) > MAX_PATHS else ""))
    if bin_paths:
        uniq = sorted(set(bin_paths))
        lines.append("  binary blobs with a hit (archives read decompressed) (%d): %s" % (
            len(uniq), ", ".join(uniq[:MAX_PATHS * 3])))
    if skipped:
        uniq = sorted(set(skipped))
        lines.append("  pinned upstream artifacts not scanned (%d): %s" % (
            len(uniq), ", ".join(uniq[:MAX_PATHS * 3])))
    detail = "%d hit(s), %d pattern(s), %d binary blob(s) read as bytes, %d upstream blob(s)" % (
        total, len(patterns), nbin, len(set(skipped)))
    return total == 0, detail, lines


def check_tree(args, rules):
    """Compare out master tree with --master tree after the replace rules."""
    src_tree = ls_tree(args.repo, args.master)
    out_tree = ls_tree(args.out, "master")
    hasher = object_hasher(args.out)
    bad = []
    for path in sorted(set(src_tree) | set(out_tree)):
        if path not in src_tree or path not in out_tree:
            bad.append(path)
    blobs = [(p, e[2]) for p, e in src_tree.items() if p in out_tree and e[1] == "blob"]
    expect = {}
    for (path, _), (_, data) in zip(blobs, read_blobs(args.repo, [b[1] for b in blobs])):
        expect[path] = blob_sha(hasher, apply_rules(data, rules))
    for path, (mode, typ, sha) in src_tree.items():
        if path not in out_tree:
            continue
        omode, otyp, osha = out_tree[path]
        want = expect.get(path, sha)
        if (mode, typ) != (omode, otyp) or want != osha:
            bad.append(path)
    shown = [b.decode("utf-8", "replace") for b in bad[:MAX_PATHS]]
    detail = "%d differing path(s) of %d%s" % (len(bad), len(src_tree),
                                              (": " + ", ".join(shown)) if shown else "")
    return not bad, detail


def write_sha_map(args):
    """Write the sha map from filter-repo's commit-map; return (rows, ok_rows)."""
    cmap = os.path.join(args.out, "filter-repo", "commit-map")
    if not os.path.exists(cmap):
        raise ToolError("filter-repo wrote no commit-map")
    old_chain = set(git_text(args.repo, "rev-list", args.tip).split())
    new_chain = set(git_text(args.out, "rev-list", "master").split())
    rows = []
    with open(cmap) as f:
        next(f, None)
        for line in f:
            parts = line.split()
            if len(parts) == 2 and parts[0] in old_chain:
                rows.append((parts[0], parts[1]))
    out_abs = os.path.abspath(args.out.rstrip("/"))
    mapfile = os.path.join(os.path.dirname(out_abs), os.path.basename(out_abs) + "-sha-map.tsv")
    with open(mapfile, "w") as f:
        f.write("old_sha\tnew_sha\n")
        for o, n in rows:
            f.write("%s\t%s\n" % (o, n))
    good = sum(1 for _, n in rows if n in new_chain)
    return rows, good, mapfile, len(old_chain)


def verify(args, rules, patterns):
    results = []
    extra = []
    results.append(("identities: owner only (+kept)",) + check_identities(args.out, args.keep_email))
    results.append(("no Co-authored-by lines",) + check_trailers(args.out))
    ok, detail, lines = check_patterns(args.out, patterns, load_upstream(args.upstream))
    results.append(("zero pattern hits, all revisions",) + (ok, detail))
    extra.extend(lines)
    results.append(("tree == --master tree after replace",) + check_tree(args, rules))
    n_old = int(git_text(args.repo, "rev-list", "--count", args.tip).strip())
    n_new = int(git_text(args.out, "rev-list", "--count", "master").strip())
    results.append(("commit count equals tip chain", n_old == n_new,
                    "%d -> %d" % (n_old, n_new)))
    rows, good, mapfile, nchain = write_sha_map(args)
    results.append(("sha map covers every commit", len(rows) == nchain == good,
                    "%d rows, %d chain, %d resolvable; %s" % (len(rows), nchain, good, mapfile)))
    return results, extra


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--repo", required=True)
    ap.add_argument("--tip", required=True)
    ap.add_argument("--master", default="master")
    ap.add_argument("--out", required=True)
    ap.add_argument("--patterns", required=True)
    ap.add_argument("--replace", required=True)
    ap.add_argument("--keep-email", action="append", default=[])
    ap.add_argument("--upstream", default=None,
                    help="file of '<sha256> <where published>' lines: blobs with these digests are "
                         "third-party artifacts and are not pattern-scanned (listed in the report)")
    args = ap.parse_args(argv)
    try:
        if os.path.exists(args.out):
            raise ToolError("--out %s already exists; refusing" % args.out)
        rules = load_replace_rules(args.replace)
        patterns = load_patterns(args.patterns)
        args.tip = git_text(args.repo, "rev-parse", "--verify", args.tip + "^{commit}").strip()
        transfer_and_filter(args)
        results, extra = verify(args, rules, patterns)
    except (ToolError, OSError) as e:
        print("error: %s" % e, file=sys.stderr)
        return 2
    for name, ok, detail in results:
        print("%-40s %-5s %s" % (name, "OK" if ok else "FAIL", detail))
    for line in extra:
        print(line)
    return 0 if all(ok for _, ok, _ in results) else 1


if __name__ == "__main__":
    sys.exit(main())
