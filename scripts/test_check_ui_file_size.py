#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: check_ui_file_size.py reds on growth and on a new big file, and its baseline only comes down.
import contextlib
import io
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_ui_file_size as size  # noqa: E402

BIG = size.LIMIT + 100


class UiFileSizeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = os.path.join(self.tmp.name, "base.json")

    def write(self, name, n):
        path = os.path.join(self.tmp.name, size.UI, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as fh:
            fh.write(b"x" * n)

    def run_check(self, ceilings, *extra):
        with open(self.base, "w", encoding="utf-8") as fh:
            json.dump({"ceilings": {size.UI.replace(os.sep, "/") + "/" + k: v for k, v in ceilings.items()}}, fh)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            rc = size.main(["--root", self.tmp.name, "--baseline", self.base, *extra])
        return rc, out.getvalue()

    def ceilings(self):
        with open(self.base, encoding="utf-8") as fh:
            return {k.rsplit("/", 1)[1]: v for k, v in json.load(fh)["ceilings"].items()}

    def test_small_files_and_a_big_one_at_its_ceiling_pass(self):
        self.write("widgets/a.dart", size.LIMIT)
        self.write("big.dart", BIG)
        self.assertEqual(self.run_check({"big.dart": BIG})[0], 0)

    def test_new_big_file_is_red(self):
        self.write("widgets/new.dart", size.LIMIT + 1)
        rc, out = self.run_check({})
        self.assertEqual(rc, 1)
        self.assertIn("widgets/new.dart", out)

    def test_growth_past_the_ceiling_is_red_and_cannot_be_recorded(self):
        self.write("big.dart", BIG + 1)
        self.assertEqual(self.run_check({"big.dart": BIG})[0], 1)
        self.assertEqual(self.run_check({"big.dart": BIG}, "--write-baseline")[0], 1)
        self.assertEqual(self.ceilings(), {"big.dart": BIG})

    def test_write_baseline_lowers_and_drops(self):
        self.write("big.dart", BIG)
        self.write("split.dart", 10)
        self.assertEqual(self.run_check({"big.dart": BIG + 50, "split.dart": BIG})[0], 1)
        self.assertEqual(self.run_check({"big.dart": BIG + 50, "split.dart": BIG}, "--write-baseline")[0], 0)
        self.assertEqual(self.ceilings(), {"big.dart": BIG})

    def test_generated_files_are_skipped(self):
        self.write("generated/keys.g.dart", BIG)
        self.write("a.dart", 1)
        self.assertEqual(self.run_check({})[0], 0)

    def test_the_repo_passes(self):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            rc = size.main([])
        self.assertEqual(rc, 0, out.getvalue())


if __name__ == "__main__":
    unittest.main()
