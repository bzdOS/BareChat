// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: link_watch
// purpose: A queued message leaves within seconds of the way to the server
//   coming back. No platform tells the core that the network changed, so the
//   core measures it: while something waits to be sent it asks the server a
//   cheap question on a new connection, and when the answer shows that the
//   requests in flight ride a way that is gone, they are made again.
// invariants: nothing waits to be sent -> no probe, no timer. The way is taken
//   for gone when (a) the server answers after it did not, or (b) the local
//   address towards it changed: every request in flight is made again and the
//   sync loop starts a new round. (c) The server answers while the queue has
//   not moved for STALL (once per wait): the writes (PUT: a message, a to-device
//   send) older than that are made again and a stopped queue is woken. A read,
//   a key request, an upload or the long poll may just be slow and is left.
// END_AI_HEADER

use std::collections::BTreeSet;
use std::net::{IpAddr, SocketAddr, UdpSocket};
use std::sync::{Arc, Mutex};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use matrix_sdk::send_queue::{RoomSendQueueUpdate, SendQueueUpdate};
use matrix_sdk::{Client, Reconnect};
use tokio::sync::Notify;
use tokio::sync::broadcast::Receiver;
use tokio::sync::broadcast::error::RecvError;

use crate::client_types::AccountState;
use crate::e2ee_guard::{QueueResumeGate, resume_send_queue_off_loop};

/// Pause between two probes: with PROBE_TIMEOUT the worst case between the way
/// coming back and its being seen is under 4 s.
const PROBE_EVERY: Duration = Duration::from_secs(2);
const PROBE_TIMEOUT: Duration = Duration::from_secs(2);
/// How long the queue may stand still on a server that answers before the
/// requests in flight are made again.
const STALL: Duration = Duration::from_secs(2);
/// The longest pause while the server keeps answering and the same requests
/// keep waiting (a big upload, a queue the server's errors stopped).
const PROBE_EVERY_MAX: Duration = Duration::from_secs(10);
/// The age from which a write in flight counts as part of that standstill (the
/// queue starts it a moment after the watch starts counting).
const STALLED_WRITE: Duration = Duration::from_secs(1);

/// (test builds) The local address the watch sees for a server port.
#[cfg(test)]
pub(crate) static TEST_LOCAL_ADDR: Mutex<std::collections::BTreeMap<u16, IpAddr>> =
    Mutex::new(std::collections::BTreeMap::new());

#[derive(Default)]
struct Shared {
    renewed: Notify,
    watching: AtomicBool,
    /// When the sync loop was last told to start its round over.
    renewed_at: Mutex<Option<Instant>>,
    /// When the last sync round the server answered was asked.
    answered: Mutex<Option<Instant>>,
}

/// The watch of one sync loop; dropping it stops the watch.
pub(crate) struct LinkWatch {
    shared: Arc<Shared>,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for LinkWatch {
    fn drop(&mut self) {
        self.task.abort();
    }
}

impl LinkWatch {
    pub(crate) fn start(account: Arc<AccountState>, client: Client, gate: QueueResumeGate) -> Self {
        let shared = Arc::new(Shared::default());
        let task = tokio::spawn(watch(account, client, gate, shared.clone()));
        Self { shared, task }
    }

    /// The server answered the sync round asked at `asked`.
    pub(crate) fn round_answered(&self, asked: Instant) {
        *self.shared.answered.lock().unwrap_or_else(|p| p.into_inner()) = Some(asked);
    }

    /// Resolves when the way was renewed after `since`, the start of the
    /// round that waits (an earlier renewal is that round's own way).
    pub(crate) async fn renewed(&self, since: Instant) {
        loop {
            let at = *self.shared.renewed_at.lock().unwrap_or_else(|p| p.into_inner());
            if at.is_some_and(|at| at > since) {
                return;
            }
            self.shared.renewed.notified().await;
        }
    }

    /// Something waits to be sent, so the server is being probed.
    pub(crate) fn watching(&self) -> bool {
        self.shared.watching.load(Ordering::SeqCst)
    }
}

/// The stored requests that can still be sent (a wedged one waits for the
/// user, not for the network), by transaction id.
async fn unsent(client: &Client) -> BTreeSet<String> {
    let store = client.state_store();
    let mut waiting = BTreeSet::new();
    let Ok(rooms) = store.load_rooms_with_unsent_requests().await else { return waiting };
    for room in rooms {
        if let Ok(requests) = store.load_send_queue_requests(&room).await {
            waiting.extend(requests.iter().filter(|r| r.error.is_none()).map(|r| r.transaction_id.to_string()));
        }
    }
    waiting
}

/// The local address packets to `server` would leave from. No packet is sent.
fn local_addr_towards(server: SocketAddr) -> Option<IpAddr> {
    #[cfg(test)]
    if let Some(ip) = TEST_LOCAL_ADDR.lock().unwrap_or_else(|p| p.into_inner()).get(&server.port()) {
        return Some(*ip);
    }
    let any = if server.is_ipv4() { "0.0.0.0:0" } else { "[::]:0" };
    let socket = UdpSocket::bind(any).ok()?;
    socket.connect(server).ok()?;
    socket.local_addr().ok().map(|a| a.ip())
}

async fn watch(account: Arc<AccountState>, client: Client, gate: QueueResumeGate, shared: Arc<Shared>) {
    // Never pooled: every probe is a new connection.
    let Ok(probe) = reqwest::Client::builder()
        .connect_timeout(PROBE_TIMEOUT)
        .timeout(PROBE_TIMEOUT)
        .pool_max_idle_per_host(0)
        .build()
    else {
        tracing::warn!("link watch: no probe client");
        return;
    };
    let Ok(url) = client.homeserver().join("_matrix/client/versions") else { return };
    let mut updates = client.send_queue().subscribe();
    loop {
        shared.watching.store(false, Ordering::SeqCst);
        // Idle: woken by the queue itself, no timer.
        while unsent(&client).await.is_empty() {
            if let Err(RecvError::Closed) = updates.recv().await {
                return;
            }
        }
        shared.watching.store(true, Ordering::SeqCst);
        // Since when the same requests wait: any change of them is movement.
        let mut since = Instant::now();
        let mut same = BTreeSet::new();
        let mut pause = PROBE_EVERY;
        // When the last probe without an answer was sent.
        let mut unanswered: Option<Instant> = None;
        let mut stall_done = false;
        let mut route: Option<(SocketAddr, IpAddr)> = None;
        loop {
            let waiting = unsent(&client).await;
            if waiting.is_empty() {
                break;
            }
            if waiting != same {
                (same, since, stall_done, pause) = (waiting, Instant::now(), false, PROBE_EVERY);
            }
            let asked = Instant::now();
            let moved = route.is_some_and(|(server, ip)| local_addr_towards(server).is_some_and(|now| now != ip));
            match probe.get(url.clone()).send().await {
                Ok(answer) if !answer.status().is_server_error() => {
                    route = answer
                        .remote_addr()
                        .and_then(|server| local_addr_towards(server).map(|ip| (server, ip)));
                    let lost = unanswered.take();
                    if lost.is_some() || moved {
                        // A round asked and answered since the loss proves the
                        // way was back then: what is younger is not cut, and
                        // the loop needs no restart.
                        let answered = *shared.answered.lock().unwrap_or_else(|p| p.into_inner());
                        let proven = answered.filter(|at| !moved && lost.is_some_and(|lost| *at > lost));
                        let why = if moved { "address_changed" } else { "answered_again" };
                        tracing::info!("link watch: {why}, requests in flight are made again");
                        renew(&client, proven.unwrap_or_else(Instant::now), Reconnect::All);
                        if proven.is_none() {
                            *shared.renewed_at.lock().unwrap_or_else(|p| p.into_inner()) = Some(Instant::now());
                            shared.renewed.notify_one();
                        }
                    } else if stall_done {
                        pause = (pause * 2).min(PROBE_EVERY_MAX);
                    } else if since.elapsed() >= STALL {
                        stall_done = true;
                        tracing::info!("link watch: queue_stalled, old requests are made again");
                        if let Some(old) = Instant::now().checked_sub(STALLED_WRITE) {
                            renew(&client, old, Reconnect::Writes);
                        }
                        resume_send_queue_off_loop(&account, &client, &mut false, &gate).await;
                    }
                }
                _ => {
                    unanswered = Some(asked);
                    pause = PROBE_EVERY;
                }
            }
            // The probe that judges a standstill is due when it is reached,
            // not one whole pause later.
            let next = match STALL.checked_sub(since.elapsed()) {
                Some(left) if !left.is_zero() => pause.min(left),
                _ => pause,
            };
            // A change of the queue (a new message, one gone) ends the pause.
            tokio::select! {
                _ = tokio::time::sleep(next) => {}
                _ = queued_anew(&mut updates), if pause > PROBE_EVERY => {}
            }
        }
    }
}

/// Resolves when something new is queued (upload progress and the like do
/// not count).
async fn queued_anew(updates: &mut Receiver<SendQueueUpdate>) {
    loop {
        match updates.recv().await {
            Ok(SendQueueUpdate { update: RoomSendQueueUpdate::NewLocalEvent(_), .. }) => return,
            Err(RecvError::Closed) => std::future::pending().await,
            _ => {}
        }
    }
}

fn renew(client: &Client, older_than: Instant, what: Reconnect) {
    client.reconnect(crate::client_build::app_http_client(), older_than, what);
}
