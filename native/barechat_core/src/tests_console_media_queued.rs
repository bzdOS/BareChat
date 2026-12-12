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
    assert_eq!(v["error"], "send still queued: no progress for 7 s, send ran 9 s in all, no send-queue error reported, last requests: observer not installed");
    assert_eq!(v["queued"], true);
}

#[test]
fn queued_line_carries_the_request_snapshot_instead_of_the_stub() {
    let st = QueueState { requests: Some("last requests: PUT send 200 312ms; POST keys_claim in flight 18400ms".into()), ..Default::default() };
    let e = queued_line("t", Duration::from_secs(20), Duration::from_secs(20), &st)["error"].as_str().unwrap().to_string();
    assert!(e.ends_with(", last requests: PUT send 200 312ms; POST keys_claim in flight 18400ms"), "{e}");
    assert!(!e.contains("not exposed"), "{e}");
}

#[test]
fn queued_line_names_how_long_the_setup_took() {
    let st = QueueState { setup: Some(Duration::from_millis(5_230)), ..Default::default() };
    let e = queued_line("t", Duration::from_secs(20), Duration::from_secs(20), &st)["error"].as_str().unwrap().to_string();
    assert!(e.contains(", setup before the send took 5230 ms"), "{e}");
    let none = queued_line("t", Duration::from_secs(1), Duration::from_secs(1), &QueueState::default())["error"].as_str().unwrap().to_string();
    assert!(!none.contains("setup before the send"), "{none}");
}
