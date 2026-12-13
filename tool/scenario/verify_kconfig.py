#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Pairwise comparison of scenario artifacts across K-configurations.

Reads tree-<K>.txt and hub-<K>.tsv artifacts produced by the runner and fails
(non-zero) if any pair differs. N/A configurations are reported explicitly
with a reason, never as green.
"""
import argparse
import os
import sys

CONFIGS = ("k1", "k2", "k3", "k4")


def read_text(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("artifacts_dir", nargs="?", default=".")
    args = ap.parse_args()
    sys.exit(compare(args.artifacts_dir))


if __name__ == "__main__":
    main()
