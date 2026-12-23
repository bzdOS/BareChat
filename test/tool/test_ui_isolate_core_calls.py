#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: No core call bound on the UI isolate waits inside block_on: on a bad
#   network such a call freezes the window for the whole round trip.
# input: the generated Dart bindings and the Rust sources of the core.
# output: unittest verdict; a failure names the calls.
# END_AI_HEADER
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]

# Each with the reason its block_on never holds a running app's UI isolate.
ALLOWED = {
    "barechat_init": "bound for tests and fakes; the app opens through initOffUi",
    "barechat_destroy": "block_on runs on the teardown thread",
    "barechat_logout": "the server half runs first in barechat_logout_remote",
    "barechat_sync": "one-shot sync with no caller in the app",
}


# What holds the calling thread: a future driven to the end, a teardown still
# closing a store, a condition variable.
WAITS = re.compile(r"block_on|\bwait_teardown\(|\.wait(?:_timeout)?(?:_while)?\(")


# START_UI_BOUND_BLOCKING
# purpose: The symbols the backend resolves into a UI-isolate field whose core
#   function body waits (see WAITS).
def ui_bound_blocking():
    dart = (ROOT / "lib/barechat/backend/rust_sdk_backend.dart").read_text()
    bound = set(re.findall(
        r"PerfTrace\.w\d\('\w+', _native<[^>]*>\('(barechat_\w+)'", dart))
    blocking = set()
    for source in (ROOT / "native/barechat_core/src").glob("*.rs"):
        text = source.read_text()
        for found in re.finditer(r'extern "C" fn (barechat_\w+)\b', text):
            body = text[found.start():text.find("\n}\n", found.start())]
            if WAITS.search(body):
                blocking.add(found.group(1))
    return bound, blocking
# END_UI_BOUND_BLOCKING


class UiIsolate(unittest.TestCase):
    def test_no_blocking_core_call_is_bound_on_the_ui_isolate(self):
        bound, blocking = ui_bound_blocking()
        self.assertIn("barechat_user_id", bound, "the binding pattern is stale")
        self.assertEqual(sorted((bound & blocking) - set(ALLOWED)), [])

    def test_the_app_never_uses_the_one_shot_sync(self):
        calls = [str(p) for p in (ROOT / "lib").rglob("*.dart")
                 if re.search(r"[bB]ackend[!?]?\.sync\(", p.read_text())]
        self.assertEqual(calls, [])


if __name__ == "__main__":
    unittest.main()
