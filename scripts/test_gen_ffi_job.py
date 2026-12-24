#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests of the `job: true` generation of gen_ffi.py and ffi_autogen.py.
Run: python3 -m pytest scripts/test_gen_ffi_job.py

START_TEST_GEN_FFI_JOB
purpose: A `result: status` spec entry marked `job: true` yields a Dart body that
  starts the core job, frees its strings, and only then awaits the job; the same
  entry without the flag yields the blocking call. The Rust generator emits a
  `_start` twin without block_on for the names in its job set only.
covers: REQ-ROOM-045
END_TEST_GEN_FFI_JOB

The generators run on small in-memory specs; their output is their product.
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ffi_autogen  # noqa: E402
import gen_ffi  # noqa: E402

KICK = {
    'name': 'barechat_kick_user',
    'params': [{'name': 'handle', 'type': 'pointer'}, {'name': 'room_id', 'type': 'string'},
               {'name': 'user_id', 'type': 'string'},
               {'name': 'reason', 'type': 'string', 'optional': 'named'}],
    'ret': 'i32', 'result': 'status', 'error': 'Kick failed',
}


def dart(fn):
    lines = []
    gen_ffi._auto_status(lines, fn, gen_ffi.GenConfig())
    return '\n'.join(lines)


class DartBody(unittest.TestCase):
    def test_job_body_starts_frees_then_awaits(self):
        body = dart({**KICK, 'job': True})
        start = body.index('_kickUserStart(_liveHandle, _roomId, _userId, _reason ?? nullptr, _jobOp)')
        refused = body.index("throw Exception('Kick failed')")
        free = body.index('malloc.free(_jobOp)')
        wait = body.index("await _awaitJob(jobOp, action: 'Kick failed')")
        self.assertLess(start, refused)
        self.assertLess(refused, free)
        self.assertLess(free, wait, 'strings are freed before the wait, the job owns copies')
        self.assertIn("_jobSlotId('kick_user')", body)
        self.assertNotIn('_kickUser(_handle', body, 'the blocking call is not made')
        self.assertIn('Future<void> kickUser(String roomId, String userId, {String? reason}) async', body)

    def test_without_the_flag_the_call_is_blocking(self):
        # control: the assertions above are not true of a plain entry
        body = dart(KICK)
        self.assertIn('_kickUser(_handle, _roomId, _userId, _reason ?? nullptr)', body)
        self.assertNotIn('_awaitJob', body)
        self.assertNotIn('_jobSlotId', body)

    def test_job_flag_overrides_sync(self):
        body = dart({**KICK, 'job': True, 'sync': True})
        self.assertIn(') async {', body)
        self.assertNotIn('Future.value()', body)

    def test_last_error_text_is_used_when_the_start_is_refused(self):
        body = dart({**KICK, 'job': True, 'last_error': True})
        self.assertIn("throw _coreError(_lastFfiError('Kick failed'))", body)


class RustWrapper(unittest.TestCase):
    METHODS = [('forget', '&self', 'Result<()>'),
               ('set_unread_flag', '&self, unread: bool', 'Result<()>'),
               ('leave', '&self', 'Result<()>')]

    def test_start_twin_only_for_job_methods(self):
        src = ffi_autogen.gen_room_wrappers(self.METHODS, job_methods={'forget', 'set_unread_flag'})
        self.assertIn('fn barechat_forget_start(handle: *mut BareChatClient, room_id: *const c_char, op: *const c_char) -> i32', src)
        self.assertIn('fn barechat_set_unread_flag_start(handle: *mut BareChatClient, room_id: *const c_char, unread: i32, op: *const c_char) -> i32', src)
        self.assertNotIn('barechat_leave_start', src)
        for chunk in src.split('#[unsafe(no_mangle)]'):
            if 'fn barechat_forget_start' in chunk or 'fn barechat_set_unread_flag_start' in chunk:
                self.assertNotIn('block_on', chunk)
                self.assertIn('spawn_async_job(', chunk)
            elif 'fn barechat_forget(' in chunk:
                self.assertIn('block_on', chunk)

    def test_no_job_methods_no_start(self):
        src = ffi_autogen.gen_room_wrappers(self.METHODS, job_methods=set())
        self.assertNotIn('_start', src)


if __name__ == '__main__':
    unittest.main()
