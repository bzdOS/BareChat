# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_PEER_FETCHMEDIA
# purpose: peer.py fetchmedia: optional WAIT_S bounds the name poll and sets the fetch-media
#   timeout to max(180, WAIT_S); default 60 / 180 unchanged. The console is a fake script in a
#   temp dir that records argv; the real console and the stand are never touched.
# END_TEST_PEER_FETCHMEDIA

import json
import os
import stat
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import peer  # noqa: E402
import peer_core  # noqa: E402
import scenario_lib as lib  # noqa: E402

PEER = lib.full_name("peer")


class Run:
    """Calls peer.console for real against a fake BC_CONSOLE_BIN; only subprocess.run's timeout
    is recorded (the fake runs instantly)."""

    def __init__(self, tmp):
        self.tmp = tmp
        self.bin = os.path.join(tmp, "bc_console")
        self.log = os.path.join(tmp, "argv.log")
        self.script('echo "$*" >> "%s"\n'
                    'if [ "$1" = timeline ]; then\n'
                    '  echo \'{"ok":true,"events":[{"body":"x.bin","sender":"@o:s","event_id":"$e1"}]}\'\n'
                    'else echo \'{"ok":true,"sha256":"ab","path":"/p"}\'; fi\n' % self.log)
        self.timeouts = []

    def script(self, body):
        with open(self.bin, "w") as f:
            f.write("#!/bin/sh\n" + body)
        os.chmod(self.bin, 0o755)

    def main(self, argv):
        import subprocess
        real = subprocess.run

        def spy(*a, **k):
            self.timeouts.append((a[0][1], k.get("timeout")))
            return real(*a, **k)
        env = {"SCENARIO_DIR": self.tmp, "BC_CONSOLE_BIN": self.bin, "STAND_HOMESERVER": "http://x"}
        with mock.patch.dict(os.environ, env), \
                mock.patch.object(peer_core.subprocess, "run", spy), \
                mock.patch.object(peer, "accounts", lambda: {PEER: "pw", lib.full_name("phone"): "pw2"}), \
                mock.patch("sys.stdout", new_callable=__import__("io").StringIO):
            with open(os.path.join(self.tmp, "rooms.json"), "w") as f:
                f.write('{"enc": "!r:s"}')
            return peer.main(argv)


class FetchMedia(unittest.TestCase):
    def go(self, *extra):
        with tempfile.TemporaryDirectory() as t:
            run = Run(t)
            rc = run.main(["fetchmedia", "enc", "name:x.bin", os.path.join(t, "out")] + list(extra))
            argv = open(run.log).read().splitlines()
        return rc, dict(run.timeouts), argv

    def test_default_keeps_180(self):
        rc, to, argv = self.go()
        self.assertEqual(rc, 0)
        self.assertEqual(to["fetch-media"], 180)
        self.assertEqual(to["timeline"], 180)
        self.assertEqual(len(argv), 2)

    def test_large_wait_raises_fetch_timeout_only(self):
        rc, to, _ = self.go("300")
        self.assertEqual(rc, 0)
        self.assertEqual(to["fetch-media"], 300)
        self.assertEqual(to["timeline"], 180)

    def test_small_wait_never_lowers_below_180(self):
        _, to, _ = self.go("20")
        self.assertEqual(to["fetch-media"], 180)

    def test_wait_bounds_the_name_poll(self):
        """Timeline never shows the name: with WAIT_S=0 the verb gives up at once (not_found)."""
        with tempfile.TemporaryDirectory() as t:
            run = Run(t)
            run.script('echo \'{"ok":true,"events":[]}\'\n')
            with mock.patch.object(peer.time, "sleep", lambda s: None):
                rc = run.main(["fetchmedia", "enc", "name:x.bin", t, "0"])
        self.assertEqual(rc, 1)
        self.assertEqual([k for k, _ in run.timeouts], ["timeline"])


if __name__ == "__main__":
    unittest.main()
