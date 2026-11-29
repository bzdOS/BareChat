"""Tests for deb-in-container.sh using a fake docker on PATH (never real docker)."""
import os
import stat
import subprocess
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "deb-in-container.sh"

STUB = """#!/bin/bash
echo "$@" >> "$FAKE_LOG"
if [ "$1" = image ]; then
  [ "${FAKE_IMAGE_MISSING:-0}" = 1 ] && exit 1
  exit 0
fi
if [ "$1" = run ]; then
  echo "stub in-container output"
  exit "${FAKE_RUN_RC:-0}"
fi
exit 0
"""


class DebInContainerTest(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(__import__("shutil").rmtree, self.tmp, True)
        bindir = self.tmp / "bin"
        bindir.mkdir()
        d = bindir / "docker"
        d.write_text(STUB)
        d.chmod(d.stat().st_mode | stat.S_IXUSR)
        self.log = self.tmp / "log"
        self.deb = self.tmp / "x.deb"
        self.deb.write_bytes(b"fake")
        self.bindir = bindir

    def run_script(self, *args, **env):
        e = dict(os.environ, PATH=f"{self.bindir}:{os.environ['PATH']}",
                 FAKE_LOG=str(self.log), **env)
        return subprocess.run(["bash", str(SCRIPT), *map(str, args)],
                              capture_output=True, text=True, env=e)

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def test_no_args(self):
        self.assertEqual(self.run_script().returncode, 2)
        self.assertEqual(self.calls(), [])

    def test_missing_file(self):
        self.assertEqual(self.run_script(self.tmp / "nope.deb").returncode, 2)
        self.assertEqual(self.calls(), [])

    def test_non_deb(self):
        f = self.tmp / "x.txt"
        f.write_text("a")
        self.assertEqual(self.run_script(f).returncode, 2)
        self.assertEqual(self.calls(), [])

    def test_run_flags(self):
        r = self.run_script(self.deb)
        self.assertEqual(r.returncode, 0, r.stderr)
        run = [c for c in self.calls() if c.startswith("run ")]
        self.assertEqual(len(run), 1)
        self.assertIn("--rm", run[0].split())
        self.assertIn("--network none", run[0])
        self.assertIn(f"{self.deb}:/pkg/in.deb:ro", run[0])
        self.assertIn("ubuntu:24.04", run[0])

    def test_custom_image(self):
        self.run_script(self.deb, "debian:12")
        self.assertTrue(any(" debian:12 " in c + " " for c in self.calls() if c.startswith("run ")))

    def test_missing_image(self):
        r = self.run_script(self.deb, FAKE_IMAGE_MISSING="1")
        self.assertEqual(r.returncode, 3)
        self.assertIn("not present locally", r.stderr)
        self.assertFalse(any(c.startswith("run ") for c in self.calls()))
        self.assertFalse(any(c.startswith("pull") for c in self.calls()))

    def test_failing_check_propagates(self):
        r = self.run_script(self.deb, FAKE_RUN_RC="1")
        self.assertEqual(r.returncode, 1)
        self.assertIn("FAILED", r.stderr)


if __name__ == "__main__":
    unittest.main()
