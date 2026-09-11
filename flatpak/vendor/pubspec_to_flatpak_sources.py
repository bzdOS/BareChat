#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-FileCopyrightText: TheAppgineer (original pubspec_generator.py logic)
#
# SPDX-License-Identifier: MIT
#
# Adapted, with only cosmetic changes (module docstring, CLI defaults, and
# dropping the git-package branch's `.cargo` typo workaround this project
# doesn't need), from flatpak-flutter's own `pubspec_generator.py`:
#   https://github.com/TheAppgineer/flatpak-flutter/blob/main/pubspec_generator/pubspec_generator.py
# (MIT-licensed; that project is itself referenced by flatpak-builder-tools'
# own README as the de-facto Flutter/Flathub vendoring tool — there is no
# separate, cleaner official "flatpak-pub-generator" as of this writing).
#
# Turns a Dart `pubspec.lock` into the flatpak-builder `sources` list needed
# to populate a PUB_CACHE directory *without* any network access, so
# `flutter pub get --offline` can resolve this project's dependencies purely
# from what flatpak-builder already staged.
#
# Usage:
#   python3 pubspec_to_flatpak_sources.py /path/to/pubspec.lock -o pubspec-sources.json
#
# Deliberately reads ONLY the committed pubspec.lock -- never the local
# ~/.pub-cache -- so re-running this against the same lockfile always
# reproduces byte-identical output, on any machine, regardless of what
# happens to already be cached there.

import argparse
import json
from typing import Any, Dict, List, Optional, Tuple

import yaml

PUB_DEV_ARCHIVES = "https://pub.dev/api/archives"
PUB_CACHE = "pub-cache"

_FlatpakSource = Dict[str, Any]


def _git_package_sources(package: Any) -> List[_FlatpakSource]:
    repo_url = str(package["description"]["url"])
    name = repo_url.rstrip("/").split("/")[-1].removesuffix(".git")
    commit = package["description"]["resolved-ref"]
    assert commit, "git-sourced pub package has no resolved-ref commit"

    return [
        {
            "type": "git",
            "url": repo_url,
            "commit": commit,
            "dest": f".{PUB_CACHE}/git/{name}-{commit}",
        }
    ]


def _package_sources(name: str, package: Any) -> Optional[List[_FlatpakSource]]:
    source = package.get("source")

    if source == "git":
        return _git_package_sources(package)

    if source != "hosted":
        # "sdk" packages (flutter, flutter_test, sky_engine, ...) ship inside
        # the Flutter SDK itself, not pub.dev -- nothing to vendor here. Any
        # other unrecognized source is surfaced, not silently dropped.
        if source != "sdk":
            print(f"pubspec_to_flatpak_sources: unhandled source {source!r} for {name}, skipping")
        return None

    version = package["version"]
    description = package["description"]
    if "sha256" not in description:
        print(f"pubspec_to_flatpak_sources: no sha256 for {name}-{version}, skipping")
        return None
    sha256 = description["sha256"]

    dest = f".{PUB_CACHE}/hosted/pub.dev/{name}-{version}"
    return [
        {
            "type": "archive",
            "archive-type": "tar-gzip",
            "url": f"{PUB_DEV_ARCHIVES}/{name}-{version}.tar.gz",
            "sha256": sha256,
            "strip-components": 0,
            "dest": dest,
        },
        {
            "type": "inline",
            "contents": sha256,
            "dest": f".{PUB_CACHE}/hosted-hashes/pub.dev",
            "dest-filename": f"{name}-{version}.sha256",
        },
    ]


def generate_sources(pubspec_lock_paths: List[str]) -> Tuple[List[_FlatpakSource], int]:
    sources: List[_FlatpakSource] = []
    deduped = 0

    for path in pubspec_lock_paths:
        with open(path, "r") as stream:
            lock = yaml.safe_load(stream)

        for name, package in lock["packages"].items():
            pkg_sources = _package_sources(name, package)
            if not pkg_sources:
                continue
            for source in pkg_sources:
                if source in sources:
                    deduped += 1
                else:
                    sources.append(source)

    return sources, deduped


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pubspec_lock", nargs="+", help="Path(s) to pubspec.lock file(s)")
    parser.add_argument("-o", "--output", default="pubspec-sources.json")
    args = parser.parse_args()

    sources, deduped = generate_sources(args.pubspec_lock)
    with open(args.output, "w") as out:
        json.dump(sources, out, indent=4, sort_keys=False)
        out.write("\n")

    print(f"Wrote {len(sources)} source entries to {args.output} ({deduped} deduped)")


if __name__ == "__main__":
    main()
