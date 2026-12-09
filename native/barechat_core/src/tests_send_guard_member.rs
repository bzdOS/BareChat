//! Per-member decision of the post-send Olm-session guard (pure function).
use crate::e2ee_guard::member_without_olm_delivery as undelivered;

#[test]
fn send_guard_member_live_device_covers_dead_device() {
    // (a) B: live (not withheld, session) + dead (withheld, no session)
    assert!(!undelivered(&["B", "B"], &[false, true], &[true, false]));
}

#[test]
fn send_guard_member_only_dead_devices_is_undelivered() {
    // (b)
    assert!(undelivered(&["B", "B"], &[true, true], &[false, false]));
}

#[test]
fn send_guard_member_one_dead_member_fails_the_send() {
    // (c) A delivered, B all dead latched
    assert!(undelivered(&["A", "B", "B"], &[false, true, true], &[true, false, false]));
}

#[test]
fn send_guard_member_brand_new_device_is_not_flagged() {
    // (d)
    assert!(!undelivered(&["B"], &[false], &[false]));
}

#[test]
fn send_guard_member_empty_and_mismatch_are_not_flagged() {
    // (e)
    assert!(!undelivered::<&str>(&[], &[], &[]));
    assert!(!undelivered(&["B", "B"], &[true, true], &[false]));
    assert!(!undelivered(&["B"], &[true, true], &[false, false]));
}
