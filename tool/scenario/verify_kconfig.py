#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MODULE_VERIFY_KCONFIG
# MODULE: verify_kconfig.py
# purpose: Pairwise comparison of scenario artifacts across K-configurations.
#   Reads tree-<K>.txt and hub-<K>.tsv artifacts produced by the runner and
#   fails (non-zero) if any pair differs: tree-<K> against hub-<K> inside one
#   configuration, and every configuration against every other (one tree).
#   N/A configurations are reported explicitly with a reason, never as green:
#   a counter without artefacts is not a verdict.
# input: verify_kconfig.py <k1|k2|k3|k4>  (artefacts from BC_HUB_DIR, default cwd)
#        or verify_kconfig.py [artifacts_dir]
#        or verify_kconfig.py <tree.txt> <hub.tsv>
# output: verdict lines; exit 0 on full agreement, nonzero on divergence/missing.
# sideEffects: none.
# END_MODULE_VERIFY_KCONFIG
import argparse
import os
import sys

CONFIGS = ("k1", "k2", "k3", "k4")

ARTIFACT_DIR = os.environ.get("BC_HUB_DIR", os.getcwd())
TREE_DEFAULT = os.path.join(ARTIFACT_DIR, "tree-k3.txt")
HUB_DEFAULT = os.path.join(ARTIFACT_DIR, "hub-k3.tsv")


def read_text(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def read_lines(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return [line.rstrip("\n") for line in fh]
    except OSError:
        return None


def pair_diff(tree_text, hub_text):
    """Compare a tree artefact (pipe fields) with a hub artefact (tab fields).

    Returns None when they agree row by row, else one reason line.
    """
    tree = [line.split("|") for line in tree_text.splitlines()]
    hub = [line.split("\t") for line in hub_text.splitlines()]
    if len(tree) != len(hub):
        only_tree = [r for r in tree if r not in hub]
        only_hub = [r for r in hub if r not in tree]
        return ("line count differs tree=%d hub=%d; only tree %r; only hub %r"
                % (len(tree), len(hub), only_tree[:3], only_hub[:3]))
    for i, (t, h) in enumerate(zip(tree, hub), start=1):
        if t != h:
            return "divergence at line %d: tree=%r hub=%r" % (i, t, h)
    return None


# START_VERIFY_COMPARE_DIR
# contract:
#   input: a directory holding tree-<K>.txt / hub-<K>.tsv for any of K1-K4.
#   output: exit 0 only when at least one configuration is present, every
#     present configuration has BOTH artefacts and agrees tree<->hub, and all
#     present configurations agree with each other; an absent configuration is
#     one explicit N/A line with its reason, while an empty directory or a
#     half-present configuration is red.
# sideEffects: none.
def compare(artifacts_dir):
    rc = 0
    trees = {}
    hubs = {}
    for k in CONFIGS:
        tp = os.path.join(artifacts_dir, f"tree-{k}.txt")
        hp = os.path.join(artifacts_dir, f"hub-{k}.tsv")
        if os.path.exists(tp):
            trees[k] = read_text(tp)
        if os.path.exists(hp):
            hubs[k] = read_text(hp)
        if k in trees and k in hubs:
            why = pair_diff(trees[k], hubs[k])
            if why:
                print(f"FAIL: {k}: tree-{k}.txt != hub-{k}.tsv ({why})")
                rc = 1
        elif k in trees or k in hubs:
            have = f"tree-{k}.txt" if k in trees else f"hub-{k}.tsv"
            print(f"FAIL: {k}: incomplete artefact set (have {have})")
            rc = 1
        else:
            print(f"N/A {k}: no tree-{k}.txt and no hub-{k}.tsv (reason: configuration not produced)")
    for a in CONFIGS:
        for b in CONFIGS:
            if a >= b:
                continue
            if a in trees and b in trees and trees[a] != trees[b]:
                print(f"FAIL: tree-{a}.txt != tree-{b}.txt")
                rc = 1
            if a in hubs and b in hubs and hubs[a] != hubs[b]:
                print(f"FAIL: hub-{a}.tsv != hub-{b}.tsv")
                rc = 1
    if not trees and not hubs:
        print(f"red: no artefacts in {artifacts_dir} (reason: nothing to verify)")
        return 1
    if rc == 0:
        print("verify_kconfig: OK")
    return rc
# END_VERIFY_COMPARE_DIR


# START_VERIFY_CONFIG_PAIR
# contract:
#   input: config in {"k1","k2","k3","k4"}, artifacts_dir.
#   output: exit 0 only when both tree-<K>.txt and hub-<K>.tsv exist and agree;
#     nonzero with an explicit reason line when either is missing or they diverge.
# sideEffects: none.
def verify_config(config, artifacts_dir):
    tree = os.path.join(artifacts_dir, f"tree-{config}.txt")
    hub = os.path.join(artifacts_dir, f"hub-{config}.tsv")
    missing = [os.path.basename(p) for p in (tree, hub) if not os.path.exists(p)]
    if missing:
        for name in missing:
            print(f"red: {config}: missing artefact {name} (reason: not produced)")
        return 1
    return compare_pair(tree, hub)
# END_VERIFY_CONFIG_PAIR


def compare_pair(tree_path, hub_path):
    tree = read_lines(tree_path)
    hub = read_lines(hub_path)
    if tree is None:
        print("red: tree artefact missing: %s" % tree_path)
        return 1
    if hub is None:
        print("red: hub artefact missing: %s" % hub_path)
        return 1
    if len(tree) == 0 or len(hub) == 0:
        print("red: empty artefact set tree=%d hub=%d" % (len(tree), len(hub)))
        return 1
    why = pair_diff("\n".join(tree), "\n".join(hub))
    if why:
        print("red: %s" % why)
        return 1
    print("green: %s and %s agree (%d lines)"
          % (os.path.basename(tree_path), os.path.basename(hub_path), len(tree)))
    return 0


def main(argv=None):
    args = list(sys.argv[1:] if argv is None else argv)
    if len(args) == 2 and not os.path.isdir(args[0]):
        sys.exit(compare_pair(args[0], args[1]))
    if len(args) == 1 and args[0] in CONFIGS:
        sys.exit(verify_config(args[0], ARTIFACT_DIR))
    if not args and os.path.exists(TREE_DEFAULT) and os.path.exists(HUB_DEFAULT):
        # convenience: default k3 pair in BC_HUB_DIR/cwd
        sys.exit(compare_pair(TREE_DEFAULT, HUB_DEFAULT))
    ap = argparse.ArgumentParser(description="Verify K-configuration hub artefacts.")
    ap.add_argument("artifacts_dir", nargs="?", default=".")
    ns = ap.parse_args(args)
    sys.exit(compare(ns.artifacts_dir))


if __name__ == "__main__":
    main()
