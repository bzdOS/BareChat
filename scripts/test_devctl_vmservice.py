#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Unit tests for devctl_vmservice.py.

`find_uri_in_text` is tested against the *actual* stdout lines this project
captured running `flutter run -d linux --debug` headless under Xvfb on this
host (2026-08-27) -- not a hand-written guess at the format -- so a change to
Flutter's own wording breaks this test rather than silently breaking
`devctl.py --vm-service some.log` in the field.

Run: python3 scripts/test_devctl_vmservice.py
"""

from __future__ import annotations

import sys
import unittest

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import devctl_vmservice as vmservice  # noqa: E402


# Captured verbatim from this project's own `flutter run -d linux --debug`
# under Xvfb, 2026-08-27 (see the devctl-vmservice worktree's final report).
REAL_LINUX_STDOUT = (
    "Syncing files to device Linux...                                   305ms\n"
    "\n"
    "Flutter run key commands.\n"
    "r Hot reload. \U0001f525\U0001f525\U0001f525\n"
    "\n"
    "A Dart VM Service on Linux is available at: "
    "http://127.0.0.1:41895/hTssaXjd2Ec=/\n"
    "The Flutter DevTools debugger and profiler on Linux is available at: "
    "http://127.0.0.1:41895/hTssaXjd2Ec=/devtools/?uri=ws://127.0.0.1:41895/hTssaXjd2Ec=/ws\n"
)


class FindUriInTextTests(unittest.TestCase):
    def test_extracts_real_captured_uri(self):
        uri = vmservice.find_uri_in_text(REAL_LINUX_STDOUT)
        self.assertEqual(uri, "http://127.0.0.1:41895/hTssaXjd2Ec=/")

    def test_returns_none_for_unrelated_text(self):
        self.assertIsNone(vmservice.find_uri_in_text("nothing here\nor here\n"))

    def test_does_not_grab_the_devtools_line_by_mistake(self):
        # Regression guard: the DevTools line also contains a URI right after
        # "available at:" -- a naive regex could grab it instead of the VM
        # Service line above it, or grab both and pick the wrong one.
        uri = vmservice.find_uri_in_text(REAL_LINUX_STDOUT)
        self.assertNotIn("devtools", uri)


class HttpToWsTests(unittest.TestCase):
    def test_converts_real_captured_uri(self):
        self.assertEqual(
            vmservice.http_to_ws("http://127.0.0.1:41895/hTssaXjd2Ec=/"),
            "ws://127.0.0.1:41895/hTssaXjd2Ec=/ws",
        )

    def test_passes_through_an_explicit_ws_uri(self):
        given = "ws://127.0.0.1:1234/tok=/ws"
        self.assertEqual(vmservice.http_to_ws(given), given)

    def test_rejects_garbage(self):
        with self.assertRaises(vmservice.VmServiceError):
            vmservice.http_to_ws("not a uri at all")


if __name__ == "__main__":
    unittest.main()
