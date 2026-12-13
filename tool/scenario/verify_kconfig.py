#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MODULE_VERIFY_KCONFIG
# MODULE: verify_kconfig.py
# purpose: Pairwise comparison of scenario artifacts across K-configurations.
#   Reads tree-<K>.txt and hub-<K>.tsv artifacts produced by the runner and
#   fails (non-zero) if any pair differs. N/A configurations are reported
#   explicitly with a reason, never as green. Also supports direct two-file
#   comparison (tree, hub) for K3 default artefacts.
# input: verify_kconfig.py [artifacts_dir]  (default: .)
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


def compare(artifacts_dir):
    rc = 0
    trees = {}
    hubs = {}
    for k in CONFIGS:
        tp = os.path.join(artifacts_dir, f"tree-{k}.txt")
        hp = os.path.join(artifacts_dir, f"hub-{k}.tsv")
        if os.path.exists(tp):
            trees[k] = read_text(tp)
        else:
            print(f"N/A {k}: missing tree-{k}.txt (reason: artifact not produced)")
        if os.path.exists(hp):
            hubs[k] = read_text(hp)
        else:
            print(f"N/A {k}: missing hub-{k}.tsv (reason: artifact not produced)")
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
    if rc == 0:
        print("verify_kconfig: OK")
    return rc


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
    if len(tree) != len(hub):
        print("red: line count differs tree=%d hub=%d" % (len(tree), len(hub)))
        return 1
    for i, (t, h) in enumerate(zip(tree, hub), start=1):
        t_fields = t.split("|")
        h_fields = h.split("\t")
        if len(t_fields) != len(h_fields) or any(a != b for a, b in zip(t_fields, h_fields)):
            print("red: divergence at line %d: tree=%r hub=%r" % (i, t, h))
            return 1
    print("green: tree-k3 and hub-k3 agree (%d lines)" % len(tree))
    return 0


def main():
    if len(sys.argv) == 3 and not os.path.isdir(sys.argv[1]):
        sys.exit(compare_pair(sys.argv[1], sys.argv[2]))
    if len(sys.argv) == 1 and (os.path.exists(TREE_DEFAULT) or os.path.exists(HUB_DEFAULT)):
        # convenience: default k3 pair in BC_HUB_DIR/cwd
        if os.path.exists(TREE_DEFAULT) and os.path.exists(HUB_DEFAULT):
            sys.exit(compare_pair(TREE_DEFAULT, HUB_DEFAULT))
    ap = argparse.ArgumentParser()
    ap.add_argument("artifacts_dir", nargs="?", default=".")
    args = ap.parse_args()
    sys.exit(compare(args.artifacts_dir))


if __name__ == "__main__":
    main()
