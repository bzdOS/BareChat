#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_PUSH_MODULE
# MODULE: guest_push.py
# purpose: Carry the native core (dll + MANIFEST) and/or a git tree into the
#   Windows guest, sending only files whose sha256 differs, and prove every
#   file by a sha256 the guest computes itself.
# intent: Replace one-off push scripts. The tree is read from git OBJECTS so
#   uncommitted edits can never leak into the guest, and a ref is resolved to
#   the commit sha that was really pushed (a ref such as origin/master moves).
#   A mismatch after the push is fatal: a silently wrong file fails much later
#   in a build with an error that does not point back here.
# input:
#   --core-store/--core-id/--target/--guest-store: core part (host store dir,
#     full id, target triple, guest store dir); the `latest` pointer is never
#     touched
#   --repo/--rev/--guest-dir/--paths: tree part (git dir, sha or ref, guest
#     destination, optional path prefixes)
#   --prune P ...: tree-relative directories whose stale guest files (not in
#     the tree at the commit) are deleted; default none
#   BC_GUEST_DOMAIN: env, required (see guest_agent.py)
# output:
#   last line `OK guest_push: core <id8> ok (...), tree <sha12> N changed/M
#   verified` or `FAIL guest_push: <reason>`; exit code 0/1
# sideEffects:
#   - creates directories and writes files under --guest-store and --guest-dir
#   - writes hash/dir list files and scripts in the guest scratch directory
#   - never deletes a guest file other than its own scratch files, with ONE
#     exception: with --prune P ..., a guest file strictly under <guest-dir>\\P
#     that git does not have at the pushed commit is deleted (nothing outside
#     the given prefixes is ever deleted)
# usedBy: [operators, build runners]
# END_GUEST_PUSH_MODULE
"""Carry build inputs into the Windows guest, send only what differs, verify all.

Two independent parts, either or both per run:

  --core-store DIR --core-id ID --target T --guest-store C:\\...
      barechat_core.dll (from lib/ if the store has one, else the store entry's
      top level) and MANIFEST go to <guest-store>\\core\\<T>\\<ID>\\. A file the
      guest already holds with the same sha256 is skipped. The `latest` pointer
      is never touched.

  --repo GITDIR --rev REV --guest-dir C:\\... [--paths P ...]
      The tree at REV, read from git OBJECTS (ls-tree / cat-file), never from a
      working tree, so uncommitted edits cannot leak into the guest. The guest
      hashes every destination file in one script; only files whose sha256
      differs (or are missing) are sent; then all files are hashed again by the
      guest and a mismatch is a failure. The commit sha actually pushed is
      printed, because a ref such as `origin/master` moves.
      --prune P ...: for each tree-relative directory P, guest files under it
      that the commit does not have are deleted (push only writes, so files
      git dropped would stay and change anything that hashes the directory on
      disk). Nothing outside the given prefixes is ever deleted.

Last line: `OK guest_push: ...` or `FAIL guest_push: <reason>`; exit 0 or 1.
Needs BC_GUEST_DOMAIN (see guest_agent.py).
"""
import argparse
import hashlib
import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

NAME = "guest_push"


# CONTRACT: list_path -> PowerShell source printing `<path>\t<sha256|MISSING>` per line
def ps_hash_script(list_path):
    """Guest script: for each relative-or-absolute path in list_path print
    `<path>\\t<sha256 lowercase | MISSING>`. The list is UTF-8, one per line."""
    return (
        "[Console]::OutputEncoding = [Text.Encoding]::UTF8\n"
        f"foreach ($p in [IO.File]::ReadAllLines({G.ps_quote(list_path)}, "
        "[Text.Encoding]::UTF8)) {\n"
        "  if (-not $p) { continue }\n"
        "  if (Test-Path -LiteralPath $p -PathType Leaf) {\n"
        "    $h = (Get-FileHash -LiteralPath $p -Algorithm SHA256)."
        "Hash.ToLower()\n"
        "  } else { $h = 'MISSING' }\n"
        "  Write-Output ($p + \"`t\" + $h)\n"
        "}\n")


# START_GUEST_HASHES
# purpose: Ask the guest for the sha256 of many guest paths in ONE script.
# input:
#   paths: list[str] - guest paths (any characters but newline)
# output:
#   return: dict path -> sha256 lowercase, or None if the file is missing
# sideEffects: [writes a list file in the guest scratch dir; runs one script]
# postconditions:
#   - every requested path is a key (a path the guest did not report raises)
# tags: [io, computation]
# usedBy: [push_core, push_tree]
def guest_hashes(paths):
    """{guest path: sha256 or None if missing}, computed by the guest."""
    if not paths:
        return {}
    lst = G.guest_tmp() + f"\\hashlist{os.getpid()}.txt"
    G.guest_mkdirs(G.guest_tmp())
    G.guest_write(lst, ("\n".join(paths) + "\n").encode("utf-8"))
    rc, text = G.guest_ps(ps_hash_script(lst))
    if rc != 0:
        raise G.GuestError(f"guest hash script failed ({rc}): {text[-300:]}")
    out = {}
    for line in text.lstrip("\ufeff").splitlines():
        if "\t" in line:
            p, h = line.rsplit("\t", 1)
            out[p] = None if h.strip() == "MISSING" else h.strip()
    missing = [p for p in paths if p not in out]
    if missing:
        raise G.GuestError(f"guest did not report {len(missing)} path(s), "
                           f"first: {missing[0]}")
    return out
# END_GUEST_HASHES


# CONTRACT: dirs -> list file in guest -> one script creating all -> GuestError on failure
def ensure_dirs(dirs):
    dirs = sorted(set(dirs))
    if not dirs:
        return
    lst = G.guest_tmp() + f"\\dirlist{os.getpid()}.txt"
    G.guest_mkdirs(G.guest_tmp())
    G.guest_write(lst, ("\n".join(dirs) + "\n").encode("utf-8"))
    rc, text = G.guest_ps(
        f"foreach ($d in [IO.File]::ReadAllLines({G.ps_quote(lst)}, "
        "[Text.Encoding]::UTF8)) { if ($d) { New-Item -ItemType Directory "
        "-Force -Path $d | Out-Null } }\n")
    if rc != 0:
        raise G.GuestError(f"mkdir script failed ({rc}): {text[-300:]}")


# CONTRACT: list_path -> PowerShell source printing the full path of every regular file under each directory listed (one per line) in list_path
def ps_prune_list_script(list_path):
    return (
        "# prune-list\n"
        "[Console]::OutputEncoding = [Text.Encoding]::UTF8\n"
        f"foreach ($d in [IO.File]::ReadAllLines({G.ps_quote(list_path)}, "
        "[Text.Encoding]::UTF8)) {\n"
        "  if (-not $d) { continue }\n"
        "  Get-ChildItem -LiteralPath $d -Recurse -File -Force "
        "-ErrorAction SilentlyContinue | ForEach-Object { "
        "Write-Output $_.FullName }\n"
        "}\n")


# CONTRACT: list_path -> PowerShell source deleting every file path listed in list_path
def ps_prune_delete_script(list_path):
    return (
        "# prune-delete\n"
        f"foreach ($p in [IO.File]::ReadAllLines({G.ps_quote(list_path)}, "
        "[Text.Encoding]::UTF8)) {\n"
        "  if ($p) { Remove-Item -LiteralPath $p -Force }\n"
        "}\n")


# CONTRACT: (repo, commit, prefixes) -> {normalized prefix: set of tree files under it}; GuestError on a bad prefix
def prune_keep(repo, commit, prune):
    keep = {}
    for raw in prune:
        pre = raw.rstrip("/")
        if (not pre or pre.startswith("/") or "\\" in pre or ":" in pre
                or ".." in pre.split("/") or "." in pre.split("/")):
            raise G.GuestError(f"bad prune prefix {raw!r}: must be a "
                               "relative directory inside the tree")
        ents, _ = tree_entries(repo, commit, [pre + "/"])
        if not ents:
            raise G.GuestError(f"prune prefix {raw!r} is not a directory "
                               f"in the tree at {commit[:8]}")
        keep[pre] = {n for n, _ in ents}
    return keep


# START_PRUNE_GUEST
# purpose: Delete guest files under the prune prefixes that the tree at the
#   commit does not have; prove none is left.
# input: guest_dir, keep ({prefix: set of tree-relative files}, from prune_keep)
# output: return: int - number of stale files deleted
# sideEffects: [writes list files in the guest scratch dir; runs guest scripts;
#   deletes guest files strictly under <guest_dir>\\<prefix>]
# postconditions:
#   - no file under any prefix is absent from keep (else GuestError)
# tags: [io, persistence]
# usedBy: [push_tree]
def prune_guest(guest_dir, keep):
    roots = {pre: guest_dir + "\\" + pre.replace("/", "\\") for pre in keep}
    keep_l = {guest_dir.lower() + "\\" + n.replace("/", "\\").lower()
              for names in keep.values() for n in names}
    G.guest_mkdirs(G.guest_tmp())

    def stale_files():
        lst = G.guest_tmp() + f"\\prunelist{os.getpid()}.txt"
        G.guest_write(lst, ("\n".join(roots.values()) + "\n").encode("utf-8"))
        rc, text = G.guest_ps(ps_prune_list_script(lst))
        if rc != 0:
            raise G.GuestError(f"guest prune list failed ({rc}): "
                               f"{text[-300:]}")
        bases = [r.lower() + "\\" for r in roots.values()]
        out = []
        for line in text.lstrip("\ufeff").splitlines():
            line = line.strip("\r")
            if not line:
                continue
            if not any(line.lower().startswith(b) for b in bases):
                raise G.GuestError(f"guest listed a path outside the prune "
                                   f"prefixes: {line}")
            if line.lower() not in keep_l:
                out.append(line)
        return out

    stale = stale_files()
    if stale:
        lst = G.guest_tmp() + f"\\prunedel{os.getpid()}.txt"
        G.guest_write(lst, ("\n".join(stale) + "\n").encode("utf-8"))
        rc, text = G.guest_ps(ps_prune_delete_script(lst))
        if rc != 0:
            raise G.GuestError(f"guest prune delete failed ({rc}): "
                               f"{text[-300:]}")
        left = stale_files()
        if left:
            raise G.GuestError(f"{len(left)} stale file(s) remain after "
                               f"prune, first: {left[0]}")
        for n in stale[:20]:
            print(f"  removed stale {n}")
        if len(stale) > 20:
            print(f"  ... and {len(stale) - 20} more")
    return len(stale)
# END_PRUNE_GUEST


# ---------------------------------------------------------------- core part

# START_PUSH_CORE
# purpose: Put barechat_core.dll and MANIFEST into
#   <guest-store>\\core\\<target>\\<id>\\ unless the guest already has them.
# input:
#   args: Namespace - core_store, core_id, target, guest_store
# output:
#   return: str - summary fragment `core <id8> ok (N pushed, M unchanged ...)`
# sideEffects: [creates the guest id directory; writes the two files]
# postconditions:
#   - both files hash identically in the guest and on the host
# tags: [io, persistence]
# usedBy: [main]
def push_core(args):
    # START_PUSH_CORE_LOAD
    for need in ("core_id", "target", "guest_store"):
        if not getattr(args, need):
            raise G.GuestError(f"--core-store needs --{need.replace('_', '-')}")
    src = os.path.join(args.core_store, "core", args.target, args.core_id)
    files = {}
    for name, cands in (("barechat_core.dll", ("lib/barechat_core.dll",
                                               "barechat_core.dll")),
                        ("MANIFEST", ("MANIFEST",))):
        hit = next((os.path.join(src, c) for c in cands
                    if os.path.isfile(os.path.join(src, c))), None)
        if hit is None:
            raise G.GuestError(f"core file {name} not found under {src}")
        files[name] = open(hit, "rb").read()
    gdir = f"{args.guest_store}\\core\\{args.target}\\{args.core_id}"
    gpaths = {n: gdir + "\\" + n for n in files}
    # END_PUSH_CORE_LOAD
    # START_PUSH_CORE_SEND
    have = guest_hashes(list(gpaths.values()))
    pushed = skipped = 0
    for name, blob in files.items():
        want = hashlib.sha256(blob).hexdigest()
        if have[gpaths[name]] == want:
            skipped += 1
            continue
        G.guest_mkdirs(gdir)
        G.guest_write(gpaths[name], blob)
        pushed += 1
    # END_PUSH_CORE_SEND
    # START_PUSH_CORE_VERIFY
    after = guest_hashes(list(gpaths.values()))
    for name, blob in files.items():
        if after[gpaths[name]] != hashlib.sha256(blob).hexdigest():
            raise G.GuestError(f"core {name} differs in the guest after push")
    return (f"core {args.core_id[:8]} ok ({pushed} pushed, {skipped} "
            f"unchanged, sha256 checked by guest)")
    # END_PUSH_CORE_VERIFY
# END_PUSH_CORE


# ---------------------------------------------------------------- tree part

# CONTRACT: (repo, git args) -> stdout bytes | CalledProcessError
def git(repo, *a, **kw):
    return subprocess.run(["git", "-C", repo, *a], capture_output=True,
                          check=True, **kw).stdout


# CONTRACT: (repo, commit, paths) -> [(path, blob id)] regular files, symlinks and submodules skipped
def tree_entries(repo, commit, paths):
    raw = git(repo, "ls-tree", "-r", "-z", commit, *(["--"] + paths
                                                      if paths else []))
    ents, skipped = [], 0
    for rec in raw.split(b"\0"):
        if not rec:
            continue
        meta, name = rec.split(b"\t", 1)
        mode, kind, obj = meta.decode().split()
        if kind != "blob" or mode == "120000":   # submodule or symlink
            skipped += 1
            continue
        ents.append((name.decode("utf-8"), obj))
    return ents, skipped


# CONTRACT: (repo, entries) -> {path: sha256} via ONE git cat-file --batch process
def blob_hashes(repo, ents):
    """sha256 of every blob via ONE `git cat-file --batch` process."""
    proc = subprocess.Popen(["git", "-C", repo, "cat-file", "--batch"],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    out = {}
    for name, obj in ents:
        proc.stdin.write(obj.encode() + b"\n")
        proc.stdin.flush()
        head = proc.stdout.readline().split()
        if len(head) != 3 or head[1] != b"blob":
            raise G.GuestError(f"git object {obj} for {name} unreadable")
        data = proc.stdout.read(int(head[2]))
        proc.stdout.read(1)
        out[name] = hashlib.sha256(data).hexdigest()
    proc.stdin.close()
    proc.wait()
    return out


# START_PUSH_TREE
# purpose: Make a guest directory match the git tree at a revision, sending
#   only differing files, then verify all of them in the guest.
# input:
#   args: Namespace - repo, rev, guest_dir, paths, prune (optional list of
#     tree-relative directories; absent or empty = delete nothing)
# output:
#   return: str - `tree <sha12> N changed/M verified[, N stale removed]`
# sideEffects: [creates guest directories; writes the differing files; with
#   prune, deletes guest files under those prefixes that the commit lacks and
#   no other guest file]
# preconditions:
#   - rev resolves to a commit in repo
# postconditions:
#   - every file under the pushed paths has the sha256 it has in git
# rationale: one extra re-send of a mismatching file is allowed because a
#   handoff fault has been seen to heal on re-write; a second mismatch is real.
# tags: [io, persistence]
# usedBy: [main]
def push_tree(args):
    # START_PUSH_TREE_RESOLVE
    if not (args.rev and args.guest_dir):
        raise G.GuestError("--repo needs --rev and --guest-dir")
    try:
        commit = git(args.repo, "rev-parse", "--verify",
                     args.rev + "^{commit}").decode().strip()
    except subprocess.CalledProcessError:
        raise G.GuestError(f"revision {args.rev} not found in {args.repo}")
    ents, skipped = tree_entries(args.repo, commit, args.paths)
    if not ents:
        raise G.GuestError(f"no files at {commit[:8]} for the given paths")
    objs = dict(ents)
    want = blob_hashes(args.repo, ents)
    prune = list(getattr(args, "prune", None) or [])
    keep = prune_keep(args.repo, commit, prune) if prune else {}
    gpath = {n: args.guest_dir + "\\" + n.replace("/", "\\") for n in objs}
    # END_PUSH_TREE_RESOLVE

    # START_PUSH_TREE_SEND
    have = guest_hashes(list(gpath.values()))
    changed = sorted(n for n in objs if have[gpath[n]] != want[n])
    ensure_dirs(gpath[n].rsplit("\\", 1)[0] for n in changed)
    for n in changed:
        G.guest_write(gpath[n], git(args.repo, "cat-file", "blob", objs[n]))
    # END_PUSH_TREE_SEND

    # START_PUSH_TREE_VERIFY
    after = guest_hashes(list(gpath.values()))
    bad = [n for n in objs if after[gpath[n]] != want[n]]
    if bad:   # one re-send: a handoff fault has been seen to heal on re-write
        for n in bad:
            G.guest_write(gpath[n], git(args.repo, "cat-file", "blob", objs[n]))
        again = guest_hashes([gpath[n] for n in bad])
        bad = [n for n in bad if again[gpath[n]] != want[n]]
    if bad:
        raise G.GuestError(f"{len(bad)} file(s) differ after push, first: "
                           f"{bad[0]}")
    for n in changed[:20]:
        print(f"  pushed {n}")
    if len(changed) > 20:
        print(f"  ... and {len(changed) - 20} more")
    removed = prune_guest(args.guest_dir, keep) if keep else 0
    note = f", {skipped} non-regular skipped" if skipped else ""
    if prune:
        note += f", {removed} stale removed"
    return (f"tree {commit[:12]} {len(changed)} changed/{len(objs)} verified"
            f"{note}")
    # END_PUSH_TREE_VERIFY
# END_PUSH_TREE


# CONTRACT: argv -> push_core? -> push_tree? -> verdict line
def main():
    # START_GUEST_PUSH_MAIN
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--core-store")
    ap.add_argument("--core-id")
    ap.add_argument("--target")
    ap.add_argument("--guest-store")
    ap.add_argument("--repo")
    ap.add_argument("--rev")
    ap.add_argument("--guest-dir")
    ap.add_argument("--paths", nargs="*", default=[])
    ap.add_argument("--prune", nargs="*", default=[])
    args = ap.parse_args()
    if not (args.core_store or args.repo):
        G.finish(False, NAME, "give --core-store ... and/or --repo ...")

    def go():
        parts = []
        if args.core_store:
            parts.append(push_core(args))
        if args.repo:
            parts.append(push_tree(args))
        return True, ", ".join(parts)

    G.run(NAME, go)
    # END_GUEST_PUSH_MAIN


if __name__ == "__main__":
    main()
