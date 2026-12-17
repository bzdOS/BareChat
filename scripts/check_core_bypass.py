#!/usr/bin/env python3
"""Core bypass allowlist gate for the thin-shell architecture (REQ-ARCH-001).

The architecture direction moves Matrix protocol, E2EE, sync, storage, key and
device handling into the Rust core. The Dart layer should only render, collect
input and integrate platform services. Until each direct touch is migrated,
every network / Matrix HTTP / platform-crypto hit under lib/barechat is recorded
in scripts/core_bypass_allowlist.txt as:

    <repo-relative .dart path> <matching-line hit count> <REQ-ID>

The hit count is the number of lines in the file matching BYPASS_PATTERNS. The
gate is strict in both directions so the allowlist cannot silently rot:

* an actual hit file missing from the allowlist, or with a different count,
  fails (a new/changed bypass must be an explicit, reviewed migration row);
* an allowlist row whose file/count no longer matches fails (shrink the list as
  the logic moves into the core; do not keep dead rows).

Exit code 0 only when the scanned tree matches the allowlist exactly. Stdlib
only so the step runs in the fast static-check lane of scripts/ci.sh.
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

BYPASS_PATTERNS = [
    re.compile(r"package:http/"),
    re.compile(r"HttpClient\("),
    re.compile(r"WebSocket\.connect"),
    re.compile(r"/_matrix/"),
    re.compile(r"Random\.secure"),
]

SCAN_DIR = Path("lib") / "barechat"
ALLOWLIST_RELPATH = Path("scripts") / "core_bypass_allowlist.txt"


def default_root() -> Path:
    # scripts/<this file> -> repository root is the parent of scripts/.
    return Path(__file__).resolve().parent.parent


def count_hits(path: Path) -> int:
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return 0
    total = 0
    for line in text.splitlines():
        if any(pattern.search(line) for pattern in BYPASS_PATTERNS):
            total += 1
    return total


def scan(root: Path, scan_dir: Path):
    actual: dict[str, int] = {}
    errors: list[str] = []
    base = root / scan_dir
    if not base.is_dir():
        return actual, [f"scan directory not found: {scan_dir.as_posix()}"]
    for path in sorted(base.rglob("*.dart")):
        if not path.is_file():
            continue
        rel = path.relative_to(root).as_posix()
        hits = count_hits(path)
        if hits:
            actual[rel] = hits
    return actual, errors


def parse_allowlist(path: Path):
    rows: dict[str, tuple[int, str, int]] = {}
    errors: list[str] = []
    if not path.is_file():
        return rows, [f"allowlist not found: {path}"]
    for lineno, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 3:
            errors.append(
                f"{path.name}:{lineno}: expected <path> <count> <REQ-ID>, got: {raw!r}"
            )
            continue
        rel, count_s, req_id = parts[0], parts[1], parts[2]
        try:
            count = int(count_s)
        except ValueError:
            errors.append(f"{path.name}:{lineno}: count must be an integer, got {count_s!r}")
            continue
        if count <= 0:
            errors.append(f"{path.name}:{lineno}: count must be a positive integer")
        if rel in rows:
            errors.append(f"{path.name}:{lineno}: duplicate allowlist row for {rel}")
            continue
        rows[rel] = (count, req_id, lineno)
    return rows, errors


def resolve_allowlist(root: Path, allowlist: Path | None) -> Path:
    if allowlist is None:
        return root / ALLOWLIST_RELPATH
    if allowlist.is_absolute():
        return allowlist
    return (Path.cwd() / allowlist).resolve()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Core bypass allowlist gate (REQ-ARCH-001)")
    parser.add_argument("--root", type=Path, default=default_root(), help="repository root")
    parser.add_argument("--scan-dir", type=Path, default=SCAN_DIR, help="directory to scan")
    parser.add_argument(
        "--allowlist",
        type=Path,
        default=None,
        help="allowlist file (default: scripts/core_bypass_allowlist.txt under --root)",
    )
    args = parser.parse_args(argv)

    root = args.root.resolve()
    allowlist_path = resolve_allowlist(root, args.allowlist)

    actual, scan_errors = scan(root, args.scan_dir)
    rows, allow_errors = parse_allowlist(allowlist_path)

    problems: list[str] = list(scan_errors) + list(allow_errors)

    for rel, hits in sorted(actual.items()):
        if rel not in rows:
            problems.append(
                f"unexpected bypass hit: {rel} has {hits} hit(s) not in {allowlist_path.name}"
            )
            continue
        expected, req_id, _ = rows[rel]
        if expected != hits:
            problems.append(
                f"count drift: {rel}: allowlist {expected}, found {hits} ({req_id})"
            )

    for rel, (expected, req_id, lineno) in sorted(rows.items()):
        if rel not in actual:
            problems.append(
                f"stale allowlist row: {rel} expected {expected} hit(s) but none found "
                f"({req_id}, {allowlist_path.name}:{lineno})"
            )

    total_hits = sum(actual.values())
    if problems:
        print("core bypass gate: FAIL")
        for problem in problems:
            print(f"  {problem}")
        print(
            f"  actual: {len(actual)} files, {total_hits} hits; "
            f"allowlist: {len(rows)} rows"
        )
        return 1

    print(
        f"core bypass gate: OK - {total_hits} hits in {len(actual)} files "
        f"match {len(rows)} allowlist rows"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
