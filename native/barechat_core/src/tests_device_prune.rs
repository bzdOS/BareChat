// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Which devices the cleanup counts as stale.

use crate::device_prune::{stale_devices, DeviceSeen};

const H: u64 = 3_600_000;
fn d(id: &str, ago_h: Option<u64>, now: u64) -> DeviceSeen {
    DeviceSeen { id: id.into(), last_seen_ms: ago_h.map(|h| now - h * H) }
}

#[test]
fn old_devices_are_stale_recent_ones_and_current_are_not() {
    let now = 1_000 * H;
    let list = [d("OLD", Some(100), now), d("RECENT", Some(2), now), d("CUR", Some(500), now), d("EDGE", Some(24), now), d("JUSTOVER", Some(25), now)];
    assert_eq!(stale_devices(&list, "CUR", now, 24 * H), vec!["JUSTOVER", "OLD"]);
}

#[test]
fn never_seen_is_stale_but_never_the_current_device() {
    let now = 1_000 * H;
    let list = [d("NEVER", None, now), d("CUR", None, now)];
    assert_eq!(stale_devices(&list, "CUR", now, 24 * H), vec!["NEVER"]);
}

#[test]
fn future_last_seen_is_recent() {
    let now = 1_000 * H;
    let list = [DeviceSeen { id: "SKEW".into(), last_seen_ms: Some(now + 5 * H) }];
    assert!(stale_devices(&list, "X", now, H).is_empty());
}

#[test]
fn nothing_stale_in_an_empty_or_all_fresh_account() {
    let now = 1_000 * H;
    assert!(stale_devices(&[], "X", now, H).is_empty());
    assert!(stale_devices(&[d("A", Some(0), now)], "X", now, H).is_empty());
}
