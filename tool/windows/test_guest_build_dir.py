# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_BUILD_DIR_MODULE
# MODULE: test_guest_build_dir.py
# purpose: Test that guest_build.py builds on disk E: by default (C: is too
#   small) and that an explicit --guest-dir still wins.
# input: none (pytest)
# output: pass/fail
# sideEffects: []
# usedBy: [pytest]
# END_TEST_GUEST_BUILD_DIR_MODULE
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_build as B  # noqa: E402


def _dir_used(argv):
    a = B.make_parser().parse_args(argv)
    return a.guest_dir.replace("/", "\\").rstrip("\\")


def test_default_guest_dir_is_on_e_drive():
    assert _dir_used(["--rev", "HEAD"]) == "E:\\bc-gb"


def test_explicit_guest_dir_is_kept():
    assert _dir_used(["--rev", "HEAD", "--guest-dir", "C:/tree"]) == "C:\\tree"
