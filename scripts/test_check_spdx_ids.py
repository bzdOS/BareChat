#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_CHECK_SPDX_IDS
# purpose: Tests of scripts/check_spdx_ids.py against temporary git repos.
# intent: Each bad id class is rejected and a clean tree passes, so the
#   checker is shown red on a real defect and green once it is gone.
# END_TEST_CHECK_SPDX_IDS

import os
import subprocess
import sys
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check_spdx_ids.py")
TAG = "SPDX-License" + "-Identifier: "


def run_on(files):
    with tempfile.TemporaryDirectory() as d:
        os.makedirs(os.path.join(d, "LICENSES"))
        for lic in ("AGPL-3.0-or-later", "MIT"):
            open(os.path.join(d, "LICENSES", lic + ".txt"), "w").close()
        for name, text in files.items():
            with open(os.path.join(d, name), "w") as fh:
                fh.write(text)
        subprocess.run(["git", "-C", d, "init", "-q"], check=True)
        subprocess.run(["git", "-C", d, "add", "-A"], check=True)
        p = subprocess.run([sys.executable, SCRIPT, d], capture_output=True, text=True)
        return p.returncode, p.stdout


class SpdxIds(unittest.TestCase):
    def test_clean_tree_passes(self):
        rc, _ = run_on({"a.py": "# " + TAG + "AGPL-3.0-or-later\n",
                        "b.md": "<!-- " + TAG + "MIT -->\n"})
        self.assertEqual(rc, 0)

    def test_wrong_case_rejected(self):
        rc, out = run_on({"a.py": "# " + TAG + "AGPL-3.0-or-Later\n"})
        self.assertEqual(rc, 1)
        self.assertIn("a.py:1", out)

    def test_made_up_version_rejected(self):
        rc, _ = run_on({"a.py": "# " + TAG + "AGPL-0.0\n"})
        self.assertEqual(rc, 1)

    def test_expression_checks_every_id(self):
        rc, _ = run_on({"a.py": "# " + TAG + "MIT OR Bogus-1.0\n"})
        self.assertEqual(rc, 1)

    def test_escaped_newline_in_string_literal_passes(self):
        rc, out = run_on({"g.py": 'X = "# ' + TAG + 'AGPL-3.0-or-later\\n"\n'})
        self.assertEqual(rc, 0, out)

    def test_unknown_id_in_string_literal_rejected(self):
        rc, out = run_on({"g.py": 'X = "# ' + TAG + 'Bogus-1.0\\n"\n'})
        self.assertEqual(rc, 1)
        self.assertIn("Bogus-1.0", out)


if __name__ == "__main__":
    unittest.main()
