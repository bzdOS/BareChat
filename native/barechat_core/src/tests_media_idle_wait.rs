// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The media send wait is an idle bound: a send that keeps making progress is
//! waited for however long it takes; one that stands still is answered as
//! queued after the bound, naming the idle time. The queue's update feed is
//! driven by a gate here (a broadcast channel played by the test), with the
//! bound injected at a second or two instead of the real 20 s.

use crate::media_send::{wait_media_outcome, MediaWaitBudget, MediaWaitEnd};
use matrix_sdk::send_queue::{AbstractProgress, RoomSendQueueUpdate};
use ruma_common::OwnedTransactionId;
use std::time::Duration;
use tokio::sync::broadcast;
use tokio::time::Instant;

fn txn(s: &str) -> OwnedTransactionId { s.to_owned().into() }

fn upload(t: &OwnedTransactionId, current: usize) -> RoomSendQueueUpdate {
    RoomSendQueueUpdate::MediaUpload {
        related_to: t.clone(), file: None, index: 0,
        progress: AbstractProgress { current, total: 1000 },
    }
}

fn sent(t: &OwnedTransactionId) -> RoomSendQueueUpdate {
    RoomSendQueueUpdate::SentEvent { transaction_id: t.clone(), event_id: "$ev:localhost".try_into().unwrap() }
}

/// Upload progress for 3.2 s in total, never a gap of the bound (1 s): Sent.
/// A total deadline of 1 s (the old rule) answers queued here.
#[tokio::test(flavor = "multi_thread")]
async fn send_with_steady_progress_past_the_bound_is_sent() {
    let t = txn("t1");
    let (tx, mut rx) = broadcast::channel(64);
    let t2 = t.clone();
    tokio::spawn(async move {
        for i in 1..=8 {
            tokio::time::sleep(Duration::from_millis(400)).await;
            let _ = tx.send(upload(&t2, i * 100));
        }
        let _ = tx.send(sent(&t2));
    });
    let started = Instant::now();
    let budget = MediaWaitBudget::start(started, Duration::from_secs(1));
    let end = wait_media_outcome(&mut rx, &t, budget, None, &NetworkSignal::default(), &|| None).await;
    match end {
        MediaWaitEnd::Sent(id, _) => assert_eq!(id, "$ev:localhost"),
        MediaWaitEnd::Queued(idle) => panic!("queued after idle {idle:?}, total {:?}: progress was ignored", started.elapsed()),
        _ => panic!("unexpected end"),
    }
    assert!(started.elapsed() > Duration::from_millis(1500), "the send must have outlasted the bound");
}

/// One upload tick, then silence: queued after the bound counted from the last
/// progress, reporting about that idle time. Updates of another send and a
/// repeated unchanged progress are not progress.
#[tokio::test(flavor = "multi_thread")]
async fn stalled_send_is_queued_after_the_idle_bound_with_idle_time() {
    let t = txn("t2");
    let other = txn("other");
    let (tx, mut rx) = broadcast::channel(64);
    let (t2, o2) = (t.clone(), other.clone());
    let feeder = tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(500)).await;
        let _ = tx.send(upload(&t2, 100));
        // From now on only noise: another send's progress, and an unchanged tick.
        for i in 0..6 {
            tokio::time::sleep(Duration::from_millis(300)).await;
            let _ = tx.send(upload(&o2, i * 10));
            let _ = tx.send(upload(&t2, 100));
        }
        tx
    });
    let started = Instant::now();
    let budget = MediaWaitBudget::start(started, Duration::from_secs(1));
    let end = wait_media_outcome(&mut rx, &t, budget, None, &NetworkSignal::default(), &|| None).await;
    let total = started.elapsed();
    let MediaWaitEnd::Queued(idle) = end else { panic!("stalled send must end queued") };
    assert!(idle >= Duration::from_millis(950) && idle <= Duration::from_millis(1100), "idle {idle:?}");
    assert!(total >= Duration::from_millis(1450), "bound counts from the last progress, total {total:?}");
    drop(feeder);
}

/// Nothing at all: queued after exactly the bound, idle equals the bound.
#[tokio::test(flavor = "multi_thread")]
async fn silent_send_is_queued_after_the_bound() {
    let t = txn("t3");
    let (_tx, mut rx) = broadcast::channel::<RoomSendQueueUpdate>(8);
    let budget = MediaWaitBudget::start(Instant::now(), Duration::from_secs(1));
    let MediaWaitEnd::Queued(idle) = wait_media_outcome(&mut rx, &t, budget, None, &NetworkSignal::default(), &|| None).await else { panic!("must be queued") };
    assert_eq!(idle, Duration::from_secs(1));
}

/// Deterministic budget rule: touch restarts the bound; idle_for counts from it.
#[test]
fn budget_touch_restarts_and_idle_counts_from_last_progress() {
    let t0 = Instant::now();
    let mut b = MediaWaitBudget::start(t0, Duration::from_secs(20));
    b.touch(t0 + Duration::from_secs(15));
    assert_eq!(b.remaining(t0 + Duration::from_secs(30)), Duration::from_secs(5));
    assert_eq!(b.idle_for(t0 + Duration::from_secs(30)), Duration::from_secs(15));
    assert!(b.remaining(t0 + Duration::from_secs(35)).is_zero());
}

// ---- text send wait: a lagged receiver is not a queued answer ----

use crate::sync_state::NetworkSignal;
use crate::timeline::{wait_text_outcome, TextWaitEnd};

/// Channel of 32, a flood of 100 upload updates of another send, then our
/// SentEvent: the receiver lags, and the answer must still be Sent.
#[tokio::test(flavor = "multi_thread")]
async fn text_wait_survives_lag_from_upload_flood_and_is_sent() {
    let t = txn("txt1");
    let other = txn("big");
    let (tx, mut rx) = broadcast::channel(32);
    for i in 0..100 { tx.send(upload(&other, i)).unwrap(); }
    tx.send(sent(&t)).unwrap();
    let deadline = Instant::now() + Duration::from_secs(2);
    match wait_text_outcome(&mut rx, &t, deadline, &NetworkSignal::default(), None, None, &|| None).await {
        TextWaitEnd::Sent(id) => assert_eq!(id, "$ev:localhost"),
        _ => panic!("lagged receiver was answered as not sent"),
    }
}

/// Lagged, then silence: queued only when the same bound runs out (not extended).
#[tokio::test(flavor = "multi_thread")]
async fn text_wait_lagged_then_silent_is_queued_at_the_bound() {
    let t = txn("txt2");
    let other = txn("big");
    let (tx, mut rx) = broadcast::channel(32);
    for i in 0..100 { tx.send(upload(&other, i)).unwrap(); }
    let started = Instant::now();
    let deadline = started + Duration::from_secs(1);
    assert!(matches!(wait_text_outcome(&mut rx, &t, deadline, &NetworkSignal::default(), None, None, &|| None).await, TextWaitEnd::Queued));
    let took = started.elapsed();
    assert!(took >= Duration::from_millis(950) && took < Duration::from_millis(1500), "took {took:?}");
    drop(tx);
}

/// The queue's channel going away is its own answer (still queued to the caller,
/// but told apart from a deadline in the send's exit line).
#[tokio::test(flavor = "multi_thread")]
async fn text_wait_closed_channel_is_told_apart_from_the_deadline() {
    let t = txn("txt3");
    let (tx, mut rx) = broadcast::channel(32);
    drop(tx);
    let deadline = Instant::now() + Duration::from_secs(5);
    assert!(matches!(wait_text_outcome(&mut rx, &t, deadline, &NetworkSignal::default(), None, None, &|| None).await, TextWaitEnd::ChannelClosed));
}


/// The bound is already spent when the wait begins, but the queue has delivered
/// the confirmation: it is read once before giving up, so the send is Sent.
#[tokio::test(flavor = "multi_thread")]
async fn spent_bound_still_honours_an_already_delivered_sent_event() {
    let t = txn("t_spent");
    let (tx, mut rx) = broadcast::channel(64);
    tx.send(sent(&t)).unwrap();
    let began = Instant::now();
    let budget = MediaWaitBudget::start(began - Duration::from_secs(5), Duration::from_secs(1));
    match wait_media_outcome(&mut rx, &t, budget, None, &NetworkSignal::default(), &|| None).await {
        MediaWaitEnd::Sent(id, _) => assert_eq!(id, "$ev:localhost"),
        MediaWaitEnd::Queued(idle) => panic!("queued after idle {idle:?} though SentEvent was already delivered"),
        _ => panic!("unexpected end"),
    }
}

/// Nothing delivered and the bound spent: still Queued at once (no extra wait).
#[tokio::test(flavor = "multi_thread")]
async fn spent_bound_with_nothing_delivered_is_queued_at_once() {
    let t = txn("t_spent2");
    let (_tx, mut rx) = broadcast::channel::<RoomSendQueueUpdate>(64);
    let began = Instant::now();
    let budget = MediaWaitBudget::start(began - Duration::from_secs(5), Duration::from_secs(1));
    let end = wait_media_outcome(&mut rx, &t, budget, None, &NetworkSignal::default(), &|| None).await;
    assert!(matches!(end, MediaWaitEnd::Queued(_)));
    assert!(began.elapsed() < Duration::from_millis(500));
}

// ---- known offline: both waits answer at once, not at their bound ----

/// The network measured down: the text wait says Offline (queued to the
/// caller) at once, instead of holding the caller for the whole deadline.
#[tokio::test(flavor = "multi_thread")]
async fn text_wait_offline_answers_queued_at_once() {
    let t = txn("txt_off");
    let (_tx, mut rx) = broadcast::channel::<RoomSendQueueUpdate>(8);
    let net = NetworkSignal::default();
    net.set(true);
    let started = Instant::now();
    let end = wait_text_outcome(&mut rx, &t, started + Duration::from_secs(5), &net, None, None, &|| None).await;
    assert!(matches!(end, TextWaitEnd::Offline), "known offline must end as Offline, not the deadline");
    assert!(started.elapsed() < Duration::from_secs(1), "offline waited {:?}", started.elapsed());
}

/// The network measured down: the media wait answers Queued at once too.
#[tokio::test(flavor = "multi_thread")]
async fn media_wait_offline_answers_queued_at_once() {
    let t = txn("med_off");
    let (_tx, mut rx) = broadcast::channel::<RoomSendQueueUpdate>(8);
    let net = NetworkSignal::default();
    net.set(true);
    let started = Instant::now();
    let budget = MediaWaitBudget::start(started, Duration::from_secs(5));
    let end = wait_media_outcome(&mut rx, &t, budget, None, &net, &|| None).await;
    assert!(matches!(end, MediaWaitEnd::Queued(_)), "known offline must answer Queued");
    assert!(started.elapsed() < Duration::from_secs(1), "offline waited {:?}", started.elapsed());
}

/// The confirm is lost from the channel (the receiver lagged): the queue's
/// record still says the send is done, for text and media alike.
#[tokio::test(flavor = "multi_thread")]
async fn a_confirm_lost_from_the_channel_is_read_from_the_queue_state() {
    let t = txn("t1");
    let other = txn("other");
    let confirmed = || Some("$ev:localhost".to_string());

    let (tx, mut rx) = broadcast::channel(1);
    let _ = tx.send(sent(&t));
    let _ = tx.send(sent(&other));
    let deadline = Instant::now() + Duration::from_secs(1);
    match wait_text_outcome(&mut rx, &t, deadline, &NetworkSignal::default(), None, None, &confirmed).await {
        TextWaitEnd::Sent(id) => assert_eq!(id, "$ev:localhost"),
        _ => panic!("a delivered text was not reported sent"),
    }

    let (tx, mut rx) = broadcast::channel(1);
    let _ = tx.send(sent(&t));
    let _ = tx.send(sent(&other));
    let budget = MediaWaitBudget::start(Instant::now(), Duration::from_secs(1));
    match wait_media_outcome(&mut rx, &t, budget, None, &NetworkSignal::default(), &confirmed).await {
        MediaWaitEnd::Sent(id, _) => assert_eq!(id, "$ev:localhost"),
        _ => panic!("a delivered attachment was not reported sent"),
    }
}
