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
# input: verify_kconfig.py <k1|k2|k3|k4>  (artefacts from BC_HUB_DIR or, when the
#        catalog lives on a server, BC_TREE_OUT_DIR; default cwd)
#        or verify_kconfig.py [artifacts_dir]
#        or verify_kconfig.py <tree.txt> <hub.tsv>
# output: verdict lines; exit 0 on full agreement, nonzero on divergence/missing.
# sideEffects: none.
# END_MODULE_VERIFY_KCONFIG
import argparse
import os
import sys
from collections import Counter

CONFIGS = ("k1", "k2", "k3", "k4")

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "generated"))
from ids_g import SEMANTICS_IDS  # noqa: E402

HUB_IDS = SEMANTICS_IDS["fleet-hub"]

ARTIFACT_DIR = (os.environ.get("BC_HUB_DIR") or os.environ.get("BC_TREE_OUT_DIR")
                or os.getcwd())
TREE_DEFAULT = os.path.join(ARTIFACT_DIR, "tree-k3.txt")
HUB_DEFAULT = os.path.join(ARTIFACT_DIR, "hub-k3.tsv")

# The K1-K4 matrix of design-k1k4-1981.md (10.12 addendum) as the VERDICT knows it: the
# scenario never names K, so applicability and the expected sync face are decided here.
# (8 sync_status) K1 K2 synced, K3 offline, K4 offline->synced.
SYNC_BY_CONFIG = {"k1": ("synced",), "k2": ("synced",), "k3": ("offline",),
                  "k4": ("offline", "synced")}
# Matrix N/A lines: a scenario that does not apply to a configuration is an explicit
# line with its reason, never a green. Today every scenario applies to every K.
N_A_BY_CONFIG = {}
GENERATED_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "generated")


def na_semantics(config):
    """semantics id -> the N/A scenarios of this configuration that touch it.

    The K cross-comparison cannot attribute a final-state row to a scenario, but
    the generated step table of every N/A scenario names the widgets it would
    have exercised: a row that differs only under those ids is the documented
    N/A, not a divergence. Anything else stays red. Read from the generated
    tables, never a hand list.
    """
    out = {}
    for scenario, _reason in N_A_BY_CONFIG.get(config, []):
        path = os.path.join(GENERATED_DIR, scenario + ".hub.g.tsv")
        if not os.path.exists(path):
            continue
        with open(path, encoding="utf-8") as fh:
            rows = [line.rstrip("\n").split("\t") for line in fh
                    if line.strip() and not line.startswith("#")]
            col = rows[0].index("semantics-id")
            for fields in rows[1:]:
                sid = fields[col] if len(fields) > col else "-"
                if sid and sid != "-":
                    out.setdefault(sid, []).append(scenario)
    return out


def rows_by_key(lines, sep):
    out = {}
    for line in lines:
        key, _, value = line.partition(sep)
        out.setdefault(key, []).append(value)
    return out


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

    Returns None when they agree row by row, else one reason line naming the rows one side
    has more often than the other, and by how much.
    """
    tree = [line.split("|", 1) for line in tree_text.splitlines()]
    hub = [line.split("\t", 1) for line in hub_text.splitlines()]
    if len(tree) != len(hub):
        # Counted, not looked up: a row held twice by one side is extra once.
        have, want = Counter(map(tuple, tree)), Counter(map(tuple, hub))
        only_tree = ["%r x%d" % item for item in (have - want).items()]
        only_hub = ["%r x%d" % item for item in (want - have).items()]
        return ("line count differs tree=%d hub=%d; extra in tree [%s]; extra in hub [%s]"
                % (len(tree), len(hub), ", ".join(only_tree[:3]), ", ".join(only_hub[:3])))
    for i, (t, h) in enumerate(zip(tree, hub), start=1):
        if t != h:
            return "divergence at line %d: tree=%r hub=%r" % (i, t, h)
    return None


# START_VERIFY_SYNC_FACE
# contract:
#   input: an artefact text (tree: pipe fields, hub: tab fields) and its separator.
#   output: the rows with the sync field removed. The K1-K4 matrix deliberately
#     fixes a different sync face per configuration (K3 offline, K1/K2 synced,
#     K4 offline->synced), so the cross-configuration "one tree" comparison must
#     compare everything else; the sync face itself is checked against the
#     matrix by matrix_check.
# sideEffects: none.
def without_sync(text, sep="|"):
    return [line for line in text.splitlines()
            if line.split(sep, 1)[0] != HUB_IDS["sync"]]
# END_VERIFY_SYNC_FACE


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
            elif matrix_check(k, tp):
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
            na = {}
            for c in (a, b):
                for key, scenarios in na_semantics(c).items():
                    na.setdefault(key, []).extend(f"{c}/{s}" for s in scenarios)
            for kind, ext, sep, texts in (("tree", "txt", "|", trees),
                                         ("hub", "tsv", "\t", hubs)):
                if a not in texts or b not in texts:
                    continue
                left = rows_by_key(without_sync(texts[a], sep), sep)
                right = rows_by_key(without_sync(texts[b], sep), sep)
                bad = []
                for key in sorted(set(left) | set(right)):
                    if left.get(key) == right.get(key):
                        continue
                    if key in na:
                        owners = ", ".join(dict.fromkeys(na[key]))
                        print(f"N/A {kind} {a}-{b} {key}: {left.get(key)!r} vs "
                              f"{right.get(key)!r} (explained by N/A scenario(s) {owners})")
                    else:
                        bad.append((key, left.get(key), right.get(key)))
                if bad:
                    print(f"FAIL: {kind}-{a}.{ext} != {kind}-{b}.{ext} "
                          f"(outside the sync face): {bad[:3]}")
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
    rc = compare_pair(tree, hub)
    if rc:
        return rc
    return matrix_check(config, tree)
# END_VERIFY_CONFIG_PAIR


# START_VERIFY_MATRIX
# contract:
#   input: config k1..k4 and the tree artefact path of a hub pair.
#   output: 0 when the hub rows the scenario produced satisfy the K1-K4 matrix the
#     verdict knows (the sync face per configuration); the N/A scenarios of the
#     configuration are printed as explicit lines with their reason, never as green.
#     A pair that carries no fleet-hub row is not a hub pair: the generic pairwise
#     contract only, and the matrix is not applied.
# sideEffects: none.
def matrix_check(config, tree_path):
    lines = read_lines(tree_path) or []
    rows = [line.split("|", 1) for line in lines if "|" in line]
    if not any(key.startswith("fleet-hub.") for key, _ in rows):
        return 0
    for scenario, reason in N_A_BY_CONFIG.get(config, []):
        print(f"N/A {config} {scenario}: {reason}")
    want = SYNC_BY_CONFIG.get(config)
    if want is not None:
        got = [value for key, value in rows if key == HUB_IDS["sync"]]
        if not got:
            print(f"red: {config}: no {HUB_IDS['sync']} row "
                  "(reason: the sync scenario produced no artefact)")
            return 1
        bad = [v for v in got if v not in want]
        if bad:
            print(f"red: {config}: sync shows {bad!r}, the matrix expects {list(want)!r}")
            return 1
    return 0
# END_VERIFY_MATRIX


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
