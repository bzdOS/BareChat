#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""An error reading the app's own databases is not "nothing there".

A read turned into empty, no or zero hides unsent messages, sends them unasked
or drops their files. Such a line is allowed only under a comment
"empty-on-error: <why it is harmless>".
"""
import pathlib
import re
import sys

SRC = pathlib.Path(__file__).resolve().parent.parent / "native/barechat_core/src"
FILES = ["outbox.rs", "media_reconcile.rs", "local_store.rs", "timeline.rs"]
BAD = [
    r"let Ok\([^)]*\) = (?:crate::outbox::)?(?:outbox_open|open|conn\.prepare|store\.get)\b",
    r"query_map\([^;]*?unwrap_or_default\(\)",
    r"filter_map\((?:\|r\| r\.ok\(\)|Result::ok)\)",
    r"query_row\([^;]*?(?:unwrap_or\w*\(|\.is_ok\(\))",
    r"std::fs::read\([^;]*?\.ok\(\)",
    r"outbox_failed_txns\([^;]*?(?:unwrap_or|\.ok\(\))",
    r"get_media_content\([^;]*?\.ok\(\)",
]


def findings(text):
    text = text.split("\n#[cfg(test)]\nmod ")[0]
    for pattern in BAD:
        for m in re.finditer(pattern, text):
            line = text.count("\n", 0, m.start())
            # The function around it, from the comment above its signature.
            head = text[: m.start()]
            start = max(head.rfind("\n}\n"), 0)
            if "empty-on-error:" not in head[start:]:
                yield line + 1, m.group(0).split("\n")[0]


def main():
    bad = [
        f"{name}:{line}: {code}"
        for name in FILES
        for line, code in findings((SRC / name).read_text())
    ]
    for line in bad:
        print(line)
    print(f"check_store_reads: {len(bad)} finding(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
