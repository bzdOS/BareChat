#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""check_screen_session.py refuses an unbound facade in a screen and lets a getter read through."""
import pathlib
import subprocess
import sys
import tempfile

CHECK = pathlib.Path(__file__).resolve().parent / "check_screen_session.py"
ALLOWED = """final a = BareChatBackend().userId;
final b = BareChatBackend.screen();
// BareChatBackend() in a comment
resolve: BareChatBackend().resolveMxc,
if (!BareChatBackend().isInitialized) {}
"""
REFUSED = [
    "final _backend = BareChatBackend();",
    "await BareChatBackend().sendTextMessage(id, text);",
    "await AppState().backend.archiveSentMedia(bytes);",
    "await BareChatBackend()\n    .redact(room, event);",
    "final b = BareChatBackend() as dynamic;",
    "ChatController(AppState().backend, room);",
    "await BareChatBackend.screen().archiveSentMedia(bytes);",
    "final b = BareChatBackend.screen() as dynamic;",
    "await BareChatBackend.screen()\n    .redact(room, event);",
]


def run(code, name="lib/barechat/ui/screen.dart"):
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp)
        for directory in ("lib/barechat/ui", "lib/barechat/agent/ui"):
            (root / directory).mkdir(parents=True)
        (root / name).write_text(code)
        return subprocess.run([sys.executable, str(CHECK), tmp], capture_output=True, text=True).returncode


failures = [code for code in REFUSED if run(code) != 1]
if run(ALLOWED) != 0:
    failures.append("allowed forms were refused")
if run(REFUSED[0], "lib/barechat/agent/ui/x.dart") != 1:
    failures.append("agent screens are not read")
for failure in failures:
    print("FAIL:", failure)
print("test_check_screen_session: %d failing" % len(failures))
sys.exit(1 if failures else 0)
