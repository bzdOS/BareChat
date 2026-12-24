// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Regression tests for the destroy FFI boundary.
//
// barechat_destroy was neither idempotent nor panic-safe across the FFI
// boundary:
//
// 1. Double-free — the logout flow called _destroy(_handle) twice. The
//    destroyed: AtomicBool flag makes the second call a no-op.
//
// 2. Panic crossing the FFI boundary — dropping the matrix-sdk Client inside
//    block_on can panic (deadpool-sync "Task has been cancelled" at sqlite
//    teardown). A panic in extern "C" calls abort() → SIGABRT. catch_unwind
//    now contains it to a Rust-level Result.
//
// These tests verify: null handle is a safe no-op, single destroy frees
// cleanly, double destroy is idempotent, and the destroyed flag is set
// before any field teardown (so a re-entrant or concurrent call short-
// circuits without touching freed memory).

use std::ptr;
use std::sync::atomic::Ordering;

use crate::{barechat_destroy, barechat_init, BareChatClient};

#[test]
fn destroy_null_handle_is_a_safe_noop() {
    // A null pointer must not crash — Dart may hold nullptr after a prior
    // dispose and still call destroy() on it.
    barechat_destroy(ptr::null_mut());
}

#[test]
fn destroy_single_call_frees_cleanly() {
    let handle = barechat_init(ptr::null(), ptr::null());
    assert!(!handle.is_null(), "init must return a valid handle");
    let bc = unsafe { &*handle };
    assert!(
        !bc.destroyed.load(Ordering::SeqCst),
        "new handle must not be destroyed yet"
    );
    // First destroy — frees the Box exactly once. The process surviving to
    // the next line (no SIGABRT) is the assertion.
    barechat_destroy(handle);
}

#[test]
fn destroy_double_call_is_idempotent() {
    let handle = barechat_init(ptr::null(), ptr::null());
    assert!(!handle.is_null());
    // First call — proceeds, frees the Box, sets destroyed=true via swap.
    barechat_destroy(handle);
    // Second destroy call — the destroyed flag (still in the freed block,
    // not yet recycled by the allocator) reads as true: destroy returns
    // immediately and does NOT call drop(Box::from_raw(handle)) again.
    // Without this guard the second call would double-free → SIGABRT.
    barechat_destroy(handle);
    // Process surviving past this line = idempotency + catch_unwind both work.
}

#[test]
fn destroy_sets_destroyed_flag_before_field_teardown() {
    // Verify the destroyed flag is set BEFORE any field teardown occurs.
    // A concurrent or re-entrant call that enters catch_unwind after the
    // swap will see destroyed=true and short-circuit.
    let handle = barechat_init(ptr::null(), ptr::null());
    assert!(!handle.is_null());
    // Pre-set destroyed=true to simulate a prior or concurrent destroy.
    let bc = unsafe { &mut *handle };
    bc.destroyed.store(true, Ordering::SeqCst);
    // destroy should enter catch_unwind, see destroyed=true, and return
    // immediately — the Box is NOT freed, so we must clean up manually.
    barechat_destroy(handle);
    // Verify the handle is still valid (Box not freed).
    let bc = unsafe { &*handle };
    assert!(bc.destroyed.load(Ordering::SeqCst));
    // Manual cleanup since destroy returned early.
    unsafe { drop(Box::from_raw(handle)); }
}

#[test]
fn destroy_handles_constructed_client_without_panic() {
    // Construct a BareChatClient directly (not via barechat_init) to verify
    // destroy works on a freshly-built handle with no client, no tasks, and
    // no pending jobs — the minimal empty-session destroy path.
    let bc = BareChatClient::for_tests(tokio::runtime::Runtime::new().expect("runtime"), None);
;
    let handle = Box::into_raw(Box::new(bc));
    barechat_destroy(handle);
    // No crash = success.
}

#[test]
fn calls_on_a_released_handle_answer_instead_of_crashing() {
    // An account switch releases the handle while the open chat can still
    // start a call: Dart then passes null.
    let h = ptr::null_mut();
    let s = c"!r:example.org".as_ptr();
    let read = crate::barechat_get_read_up_to(h, s);
    let answer = unsafe { std::ffi::CStr::from_ptr(read) }.to_str().unwrap();
    assert!(answer.contains(r#""read_up_to_event_id":null"#), "{answer}");
    crate::barechat_free_string(read);
    for call in [
        crate::barechat_leave,
        crate::barechat_join,
        crate::barechat_discard_room_key,
        crate::barechat_enable_encryption,
        crate::barechat_forget,
    ] {
        assert_eq!(call(h, s), -1);
    }
    assert_eq!(crate::barechat_set_is_direct(h, s, 1), -1);
    assert_eq!(crate::barechat_set_unread_flag(h, s, 1), -1);
    assert_eq!(crate::barechat_forget_start(h, s, s), -1);
    assert_eq!(crate::barechat_set_unread_flag_start(h, s, 1, s), -1);
}
