// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The queued `send-file` result line carries a human `error` cause.

use crate::console_media::{queued_line, QueueState};
use std::time::Duration;

#[test]
fn queued_line_names_queue_error_and_seconds() {
    let st = QueueState { error: Some("upload 413 too large".into()), uploaded: Some(false), queue_enabled: Some(false), ..Default::default() };
    let v = queued_line("$txn1", Duration::from_millis(52_400), Duration::from_millis(20_400), &st);
    assert_eq!(v["ok"], false);
    assert_eq!(v["queued"], true);
    assert_eq!(v["local_id"], "$txn1");
    let e = v["error"].as_str().expect("error key");
    assert!(e.contains("no progress for 20 s"), "{e}");
    assert!(e.contains("send ran 52 s in all"), "{e}");
    assert!(e.contains("upload 413 too large"), "{e}");
    assert!(e.contains("upload not finished"), "{e}");
    assert!(e.contains("disabled"), "{e}");
}

#[test]
fn queued_line_without_observable_error_says_so() {
    let v = queued_line("t", Duration::from_secs(9), Duration::from_secs(7), &QueueState::default());
    assert_eq!(v["error"], "send still queued: no progress for 7 s, send ran 9 s in all, no send-queue error reported, last SDK step not exposed");
    assert_eq!(v["queued"], true);
}
