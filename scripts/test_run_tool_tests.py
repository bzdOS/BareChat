#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/run_tool_tests.sh against a stand-in test suite.

id and sudo are replaced by stubs on PATH in a temporary directory.

Run: python3 -m pytest -p no:cacheprovider scripts/test_run_tool_tests.py
"""

# START_TEST_RUN_TOOL_TESTS
from __future__ import annotations

import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "run_tool_tests.sh"

ID_STUB = '#!/bin/sh\nif [ "$1" = "-u" ]; then echo "$STUB_UID"; else exec /usr/bin/id "$@"; fi\n'
# Records its arguments, then runs the command after "-u <user> -H".
SUDO_STUB = ('#!/bin/sh\nprintf "%s\\n" "$*" >> "$STUB_SUDO_LOG"\n'
             'shift 3\nexec "$@"\n')

GREEN = "def test_green():\n    assert True\n"
RED = "def test_red():\n    assert False\n"
PROBE = ("import os\n\n\ndef test_probe():\n"
         "    assert os.environ['PROBE_VAR'] == 'x'\n"
         "    assert os.environ['PYTHONDONTWRITEBYTECODE'] == '1'\n")


def put(path: Path, text: str, mode: int = 0o644) -> None:
    path.write_text(text)
    path.chmod(mode)


class RunTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        t = Path(self.tmp.name)
        self.stubs = t / "stubs"
        self.stubs.mkdir()
        put(self.stubs / "id", ID_STUB, 0o755)
        put(self.stubs / "sudo", SUDO_STUB, 0o755)
        self.sudo_log = t / "sudo.log"
        self.suite = t / "suite"
        self.suite.mkdir()

    def run_script(self, *args, uid="1000", path=None, extra=None):
        env = {**os.environ, "STUB_UID": uid, "STUB_SUDO_LOG": str(self.sudo_log),
               "PATH": path or f"{self.stubs}{os.pathsep}{os.environ['PATH']}"}
        env.pop("RUN_TOOL_TESTS_DROPPED", None)
        env.update(extra or {})
        return subprocess.run(["bash", str(SCRIPT), *args], capture_output=True,
                              text=True, env=env, cwd=self.suite)

    def leftovers(self):
        return [p for p in self.suite.rglob("*")
                if p.name in ("__pycache__", ".pytest_cache")]

    def test_green_passes_status_and_prints_one_line(self):
        put(self.suite / "test_a.py", GREEN)
        r = self.run_script(str(self.suite))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        lines = r.stdout.splitlines()
        self.assertEqual(len(lines), 1, r.stdout)
        self.assertIn("1 passed", lines[0])

    def test_red_passes_status(self):
        put(self.suite / "test_a.py", RED)
        r = self.run_script(str(self.suite))
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertEqual(len(r.stdout.splitlines()), 1)
        self.assertIn("1 failed", r.stdout)

    def test_no_caches_left(self):
        put(self.suite / "test_a.py", GREEN)
        self.run_script(str(self.suite))
        self.run_script(str(self.suite), uid="0")
        self.assertEqual(self.leftovers(), [])

    def test_flag_and_variable_reach_pytest(self):
        put(self.suite / "test_a.py", GREEN)
        put(self.suite / "test_b.py", RED)
        r = self.run_script("-k", "green", str(self.suite))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("1 passed", r.stdout)
        self.assertIn("1 deselected", r.stdout)

    def test_variable_reaches_tests_directly_and_through_sudo(self):
        put(self.suite / "test_p.py", PROBE)
        for uid in ("1000", "0"):
            r = self.run_script(str(self.suite), uid=uid, extra={"PROBE_VAR": "x"})
            self.assertEqual(r.returncode, 0, f"uid {uid}: {r.stdout}{r.stderr}")

    def test_root_drops_to_agent_through_sudo(self):
        put(self.suite / "test_a.py", GREEN)
        r = self.run_script(str(self.suite), uid="0")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        log = self.sudo_log.read_text()
        self.assertTrue(log.startswith("-u agent -H env "), log)

    def test_root_status_passes_through_sudo(self):
        put(self.suite / "test_a.py", RED)
        r = self.run_script(str(self.suite), uid="0")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)

    def test_non_root_does_not_use_sudo(self):
        put(self.suite / "test_a.py", GREEN)
        self.run_script(str(self.suite))
        self.assertFalse(self.sudo_log.exists())

    def test_root_without_sudo_refuses(self):
        bare = Path(self.tmp.name) / "bare"
        bare.mkdir()
        shutil.copy(self.stubs / "id", bare / "id")
        for tool in ("bash", "dirname"):
            (bare / tool).symlink_to(shutil.which(tool))
        put(self.suite / "test_a.py", GREEN)
        r = self.run_script(str(self.suite), uid="0", path=str(bare))
        self.assertEqual(r.returncode, 2, r.stdout + r.stderr)
        self.assertIn("refusing to run tests as root", r.stderr)
        self.assertEqual(self.leftovers(), [])

    def test_log_receives_full_output(self):
        put(self.suite / "test_a.py", RED)
        log = Path(self.tmp.name) / "full.log"
        self.run_script(str(self.suite), extra={"RUN_TOOL_TESTS_LOG": str(log)})
        self.assertIn("assert False", log.read_text())

    def test_script_is_executable_text(self):
        self.assertTrue(SCRIPT.stat().st_mode & stat.S_IXUSR)


if __name__ == "__main__":
    unittest.main()
# END_TEST_RUN_TOOL_TESTS
