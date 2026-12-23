#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_CHECK_SCHEMA_GEN
# purpose: Verify the committed Dart constants match what the generator
#   produces from the data file.
# intent: One command, one summary line, so a hand edit or a stale generated
#   file stops a build.
# context: usage is check_schema_gen.py [--xml PATH] [--xsd PATH]
#   [--committed PATH] [--committed-finders PATH] [--committed-steps-dir DIR] [--committed-headless-dir DIR]. Checks the headless widget tests too, and the
#   generated Dart files and the scenario step tables (same names, same content). Prints "schema-gen: OK" or "schema-gen: FAIL ...";
#   exit 0 on OK, 1 otherwise. A compared file that git does not track is a FAIL;
#   for files outside a git tree that part is skipped, with a line on stderr.
# END_CHECK_SCHEMA_GEN

import argparse
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
GEN = os.path.join(HERE, "gen_schema.py")


# START_UNTRACKED
# purpose: A generated file that is only on the author's disk passes every
#   content comparison there and is missing from any other checkout.
# input: paths: list[str] — the compared files.
# output: tuple[list[str], list[str]] — names git does not track, and names
#   that are in no git tree at all.
# sideEffects: runs git, reads only.
# END_UNTRACKED
def untracked(paths):
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE")}
    env["LC_ALL"] = "C"

    def git(path, *args):
        return subprocess.run(
            ["git", "-C", os.path.dirname(os.path.abspath(path)), *args],
            capture_output=True, text=True, env=env,
        )

    missing, outside = [], []
    for path in paths:
        name = os.path.basename(path)
        tree = git(path, "rev-parse", "--is-inside-work-tree")
        if tree.returncode != 0 and "not a git repository" in tree.stderr:
            outside.append(name)
        # any other failure of git counts against the file: it was not proven tracked
        elif git(path, "ls-files", "--error-unmatch", "--", name).returncode != 0:
            missing.append(name)
    return missing, outside


# START_MAIN
# purpose: Regenerate into a temporary file and compare with the committed one.
# input: argv: list[str] — optional --xml, --xsd, --committed.
# output: int — exit code.
# sideEffects: runs the generator, prints one line.
# END_MAIN
def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--xml", default=os.path.join(ROOT, "schema", "barechat.xml"))
    ap.add_argument("--xsd", default=os.path.join(ROOT, "schema", "barechat.xsd"))
    ap.add_argument(
        "--committed",
        default=os.path.join(ROOT, "lib", "barechat", "ui", "generated", "keys.g.dart"),
    )
    ap.add_argument(
        "--committed-finders",
        default=os.path.join(ROOT, "test", "barechat", "support", "finders.g.dart"),
    )
    ap.add_argument(
        "--committed-steps-dir", default=None,
        help="directory of the committed scenario step tables; default tool/scenario/generated "
             "when --xml is the default, otherwise they are not compared",
    )
    ap.add_argument(
        "--committed-headless-dir", default=None,
        help="directory of the committed headless widget tests; default test/barechat/generated "
             "when --xml is the default, otherwise they are not compared",
    )
    ap.add_argument(
        "--committed-inspect",
        default=os.path.join(ROOT, "lib", "barechat", "features", "generated", "inspect_endpoints.g.dart"),
    )
    args = ap.parse_args(argv[1:])
    default_xml = os.path.join(ROOT, "schema", "barechat.xml")
    steps_committed = args.committed_steps_dir or (
        os.path.join(ROOT, "tool", "scenario", "generated") if args.xml == default_xml else None)
    headless_committed = args.committed_headless_dir or (
        os.path.join(ROOT, "test", "barechat", "generated") if args.xml == default_xml else None)
    pairs = [
        (args.committed, os.path.join("keys", os.path.basename(args.committed))),
        (
            args.committed_finders,
            os.path.join("finders", os.path.basename(args.committed_finders)),
        ),
        (args.committed_inspect, os.path.join("inspect", os.path.basename(args.committed_inspect))),
    ]
    with tempfile.TemporaryDirectory() as tmp:
        for _, rel in pairs:
            os.makedirs(os.path.join(tmp, os.path.dirname(rel)))
        proc = subprocess.run(
            [
                sys.executable, GEN, "--xml", args.xml, "--xsd", args.xsd,
                "--out", os.path.join(tmp, pairs[0][1]),
                "--finders-out", os.path.join(tmp, pairs[1][1]),
                "--inspect-out", os.path.join(tmp, pairs[2][1]),
                "--steps-dir", os.path.join(tmp, "steps"),
                "--headless-dir", os.path.join(tmp, "headless"),
            ],
            capture_output=True, text=True,
        )
        if proc.returncode != 0:
            reason = " ".join(proc.stderr.split()) or "generator failed"
            print("schema-gen: FAIL validation " + reason)
            return 1
        for committed_path, rel in pairs:
            name = os.path.basename(committed_path)
            try:
                with open(os.path.join(tmp, rel), encoding="utf-8") as fh:
                    generated = fh.read()
                with open(committed_path, encoding="utf-8") as fh:
                    committed = fh.read()
            except OSError as exc:
                print("schema-gen: FAIL %s unreadable: %s" % (name, exc.strerror))
                return 1
            if generated != committed:
                print("schema-gen: FAIL %s differs" % name)
                return 1
        compared = [committed_path for committed_path, _ in pairs]
        if headless_committed:
            gen_dir = os.path.join(tmp, "headless")
            gen_names = set(os.listdir(gen_dir)) if os.path.isdir(gen_dir) else set()
            have_names = {n for n in os.listdir(headless_committed) if n.endswith("_scenario_g_test.dart")} \
                if os.path.isdir(headless_committed) else set()
            if gen_names != have_names:
                print("schema-gen: FAIL headless tests differ in names: %s"
                      % ", ".join(sorted(gen_names ^ have_names)))
                return 1
            for n in sorted(gen_names):
                with open(os.path.join(gen_dir, n), encoding="utf-8") as a, \
                        open(os.path.join(headless_committed, n), encoding="utf-8") as b:
                    if a.read() != b.read():
                        print("schema-gen: FAIL %s differs" % n)
                        return 1
                compared.append(os.path.join(headless_committed, n))
        if steps_committed:
            gen_dir = os.path.join(tmp, "steps")
            gen_names = set(os.listdir(gen_dir)) if os.path.isdir(gen_dir) else set()
            have_names = {n for n in os.listdir(steps_committed) if (n.endswith(".g.tsv") or n in ("ids_g.py", "inspect_g.py"))} \
                if os.path.isdir(steps_committed) else set()
            if gen_names != have_names:
                print("schema-gen: FAIL scenario step tables differ in names: %s"
                      % ", ".join(sorted(gen_names ^ have_names)))
                return 1
            for n in sorted(gen_names):
                with open(os.path.join(gen_dir, n), encoding="utf-8") as a, \
                        open(os.path.join(steps_committed, n), encoding="utf-8") as b:
                    if a.read() != b.read():
                        print("schema-gen: FAIL %s differs" % n)
                        return 1
                compared.append(os.path.join(steps_committed, n))
    missing, outside = untracked(compared)
    if missing:
        print("schema-gen: FAIL не добавлен в git: %s" % ", ".join(missing))
        return 1
    if outside:
        print("schema-gen: not a git tree, tracked check skipped for: %s"
              % ", ".join(outside), file=sys.stderr)
    print("schema-gen: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
