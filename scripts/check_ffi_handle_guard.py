#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Every exported core function that takes a client handle answers a null one: Dart holds null after
#   an account switch released the handle, and reading through it ends the process.
# input: native/barechat_core/src/**/*.rs. output: the offending functions; rc 1 when there is one.
# END_AI_HEADER
"""Fail on an extern "C" function that reads a client handle without a null check."""
import pathlib
import re
import sys

SRC = pathlib.Path(__file__).resolve().parents[1] / "native/barechat_core/src"
FUNCTION = re.compile(r'extern\s+"C"\s+fn\s+(\w+)\s*\(([^{]*?)\)[^{]*\{', re.S)
HANDLE = re.compile(r"(\w+)\s*:\s*\*(?:mut|const)\s+(?:crate::)?BareChatClient")


def body_after(source, start):
    depth, end = 1, start
    while depth and end < len(source):
        depth += {"{": 1, "}": -1}.get(source[end], 0)
        end += 1
    return source[start:end - 1]


def unguarded(source):
    for found in FUNCTION.finditer(source):
        handle = HANDLE.search(found.group(2))
        if not handle:
            continue
        name, body = handle.group(1), body_after(source, found.end())
        checked = re.search(
            r"handle_(?:ref|mut)!\(\s*{0}\b|\b{0}\.is_null\(\)|\b{0}\.as_(?:ref|mut)\(\)".format(name), body)
        # A body that is one call passing the handle on: the callee checks it.
        passed_on = re.fullmatch(r"\s*\w+\(\s*%s\b[^;{}]*\)\s*" % name, body)
        if not checked and not passed_on:
            yield found.group(1)


def main():
    bad = ["%s: %s" % (path.relative_to(SRC), fn) for path in sorted(SRC.rglob("*.rs"))
           if not path.name.startswith("tests") for fn in unguarded(path.read_text())]
    for line in bad:
        print("no null check of the handle: " + line)
    print("check_ffi_handle_guard: %d offending" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
