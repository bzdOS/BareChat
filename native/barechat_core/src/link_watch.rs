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
//   send) older than that are made again and a stopped queue is woken, and
//   woken again at each later probe that finds it stopped. A read,
//   a key request, an upload or the long poll may just be slow and is left.
//   The pace is fast for SILENT_FAST without an answer, then slows to
//   SILENT_MAX; a new message, a changed local address (looked at every
//   ADDRESS_EVERY, no packet) and a gap in the clock (the process was frozen
//   or the device slept) make it fast again. A restarted sync loop probes at
//   once and keeps the silence it took over (Dart restarts it while offline).
//   For what comes in the sync loop asks here too: a probe is an HTTP answer,
//   never a bare TCP connect; after a round nobody answered the next request
//   goes over a new connection; a process that did not run or a new local
//   address makes every request in flight again (a look every five seconds at
//   the clock and the address, no packet).
// END_AI_HEADER

use std::collections::BTreeSet;
use std::net::{IpAddr, SocketAddr, UdpSocket};
use std::sync::{Arc, Mutex};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant, SystemTime};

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
/// How long a server that does not answer is asked at the fast pace, and the
/// longest pause after that: a phone without a network must not knock for hours.
const SILENT_FAST: Duration = Duration::from_secs(120);
const SILENT_MAX: Duration = Duration::from_secs(30);
/// How often the local address is looked at.
const ADDRESS_EVERY: Duration = Duration::from_secs(5);
/// A sleep that overran this much by the wall clock: the process was not running.
const CLOCK_GAP: Duration = Duration::from_secs(5);
/// The age from which a write in flight counts as part of that standstill (the
/// queue starts it a moment after the watch starts counting).
const STALLED_WRITE: Duration = Duration::from_secs(1);

/// (test builds) The local address the watch sees for a server port.
#[cfg(test)]
pub(crate) static TEST_LOCAL_ADDR: Mutex<std::collections::BTreeMap<u16, IpAddr>> =
    Mutex::new(std::collections::BTreeMap::new());

/// (test builds) A shorter SILENT_FAST for one server port.
#[cfg(test)]
pub(crate) static TEST_SILENT_FAST: Mutex<std::collections::BTreeMap<u16, Duration>> =
    Mutex::new(std::collections::BTreeMap::new());

fn silent_fast(_port: u16) -> Duration {
    #[cfg(test)]
    if let Some(d) = TEST_SILENT_FAST.lock().unwrap_or_else(|p| p.into_inner()).get(&_port) {
        return *d;
    }
    SILENT_FAST
}

/// What a watch leaves for the next one of the same account: since when the
/// server has not answered for these unsent requests, and when that was last seen.
#[derive(Default)]
pub(crate) struct Silence(Option<(BTreeSet<String>, Instant, SystemTime)>);

impl Silence {
    fn keep(&mut self, waiting: &BTreeSet<String>, since: Option<Instant>, now: SystemTime) {
        self.0 = since.map(|since| (waiting.clone(), since, now));
    }

    /// None after a gap longer than the longest pause: nothing watched then.
    fn carried(&self, now: SystemTime) -> Option<(BTreeSet<String>, Instant)> {
        let (waiting, since, seen) = self.0.as_ref()?;
        let gap = now.duration_since(*seen).unwrap_or(Duration::MAX);
        (gap <= SILENT_MAX + CLOCK_GAP).then(|| (waiting.clone(), *since))
    }
}

/// The pause after a probe. `silent`: how long the server has not answered
/// (None: it just did); `judged`: the standstill of this wait was acted on.
fn next_pause(last: Duration, silent: Option<(Duration, Duration)>, judged: bool) -> Duration {
    match silent {
        None if judged => (last * 2).min(PROBE_EVERY_MAX),
        Some((silent, fast)) if silent >= fast => (last * 2).min(SILENT_MAX),
        _ => PROBE_EVERY,
    }
}

/// The local address towards the server, and when it was looked at.
struct Route {
    target: SocketAddr,
    seen: Option<IpAddr>,
    looked: Instant,
}

impl Route {
    fn new(target: SocketAddr) -> Self {
        Self { target, seen: local_addr_towards(target), looked: Instant::now() }
    }

    /// The server's address is known now.
    fn towards(&mut self, server: SocketAddr) {
        if server != self.target {
            *self = Self::new(server);
        }
    }

    /// A new local address since the last look (at most one per ADDRESS_EVERY).
    fn moved(&mut self) -> bool {
        if self.looked.elapsed() < ADDRESS_EVERY {
            return false;
        }
        self.looked = Instant::now();
        let now = local_addr_towards(self.target);
        let moved = now.is_some() && now != self.seen;
        self.seen = now;
        moved
    }
}

/// A client that never pools: every question goes over a new connection.
pub(crate) fn probe_client(server: &str) -> Option<reqwest::Client> {
    crate::client_build::build_http(server, || {
        reqwest::Client::builder()
            .connect_timeout(PROBE_TIMEOUT)
            .timeout(PROBE_TIMEOUT)
            .pool_max_idle_per_host(0)
    })
    .ok()
}

/// The server's answer to the cheapest question, or None: nothing, or a server
/// error (a proxy whose server is away). A connection that is only accepted
/// is not an answer.
pub(crate) async fn server_answer(probe: &reqwest::Client, homeserver: &reqwest::Url) -> Option<reqwest::Response> {
    let url = homeserver.join("_matrix/client/versions").ok()?;
    probe.get(url).send().await.ok().filter(|answer| !answer.status().is_server_error())
}

/// The requests from now on go over new connections; those in flight stay.
pub(crate) fn drop_pooled(client: &Client) {
    renew(client, Instant::now(), Reconnect::Idle);
}

/// How often the sync loop looks at the clock and the local address.
const WAKE_TICK: Duration = Duration::from_secs(5);

/// (test builds) How far the wall clock of one server port has jumped.
#[cfg(test)]
pub(crate) static TEST_WALL_JUMP: Mutex<std::collections::BTreeMap<u16, Duration>> =
    Mutex::new(std::collections::BTreeMap::new());

fn wall(_port: u16) -> SystemTime {
    #[cfg(test)]
    if let Some(jump) = TEST_WALL_JUMP.lock().unwrap_or_else(|p| p.into_inner()).get(&_port) {
        return SystemTime::now() + *jump;
    }
    SystemTime::now()
}

/// Looks every WAKE_TICK for as long as the loop lives, whatever the loop is
/// doing (a round, a pause between rounds): the connections are old when the
/// process did not run (the device slept, it was frozen) or the local address
/// towards the server changed. The wall clock is compared with the pause that
/// was asked for, not with the monotonic clock: that one stands still in sleep
/// on Linux, Android and Apple and runs on in Windows.
async fn wake_watch(client: Client, shared: Arc<Shared>) {
    let homeserver = client.homeserver();
    let port = homeserver.port_or_known_default().unwrap_or(443);
    // the way to any outside address stands for the way to the server
    let mut route = Route::new(SocketAddr::from(([192, 0, 2, 1], port)));
    loop {
        let before = wall(port);
        tokio::time::sleep(WAKE_TICK).await;
        let slept = wall(port).duration_since(before).is_ok_and(|took| took > WAKE_TICK + CLOCK_GAP);
        if !slept && !route.moved() {
            continue;
        }
        let why = if slept { "slept" } else { "address_changed" };
        tracing::info!("link watch: {why}, requests in flight are made again");
        client.doubt_device_lists();
        // A process that only got no processor looks like one that slept.
        renew(&client, Instant::now(), if slept { Reconnect::KeepSending } else { Reconnect::All });
        shared.restart_round();
    }
}

#[derive(Default)]
struct Shared {
    renewed: Notify,
    watching: AtomicBool,
    /// When the sync loop was last told to start its round over.
    renewed_at: Mutex<Option<Instant>>,
    /// When the last sync round the server answered was asked.
    answered: Mutex<Option<Instant>>,
}

impl Shared {
    /// The round in flight rides an old way: the loop starts another.
    fn restart_round(&self) {
        *self.renewed_at.lock().unwrap_or_else(|p| p.into_inner()) = Some(Instant::now());
        self.renewed.notify_one();
    }
}

/// The watch of one sync loop; dropping it stops the watch.
pub(crate) struct LinkWatch {
    shared: Arc<Shared>,
    task: tokio::task::JoinHandle<()>,
    wake: tokio::task::JoinHandle<()>,
}

impl Drop for LinkWatch {
    fn drop(&mut self) {
        self.task.abort();
        self.wake.abort();
    }
}

impl LinkWatch {
    pub(crate) fn start(account: Arc<AccountState>, client: Client, gate: QueueResumeGate) -> Self {
        let shared = Arc::new(Shared::default());
        let wake = tokio::spawn(wake_watch(client.clone(), shared.clone()));
        let task = tokio::spawn(watch(account, client, gate, shared.clone()));
        Self { shared, task, wake }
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

/// Whether a room with something to send has its queue switched off: a send
/// error does that, and only a wake undoes it.
async fn queue_stopped(client: &Client) -> bool {
    let Ok(rooms) = client.state_store().load_rooms_with_unsent_requests().await else { return false };
    rooms.iter().any(|id| client.get_room(id).is_some_and(|room| !room.send_queue().is_enabled()))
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
    let url = client.homeserver();
    let Some(probe) = probe_client(url.as_str()) else {
        tracing::warn!("link watch: no probe client");
        return;
    };
    let mut updates = client.send_queue().subscribe();
    let port = url.port_or_known_default().unwrap_or(443);
    let fast = silent_fast(port);
    // Until the server has answered once, the way to any outside address
    // (a documentation one; nothing is sent to it) stands for the way to it.
    let mut route = Route::new(SocketAddr::from(([192, 0, 2, 1], port)));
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
        let carried = account.link_silence.lock().unwrap_or_else(|p| p.into_inner()).carried(SystemTime::now());
        let (mut same, mut silent_since) = match carried {
            Some((waiting, since)) => (waiting, Some(since)),
            None => (BTreeSet::new(), None),
        };
        let mut pause = PROBE_EVERY;
        // When the last probe without an answer was sent, and the first one
        // of this silence.
        let mut unanswered: Option<Instant> = None;
        let mut stall_done = false;
        let mut moved = false;
        loop {
            let waiting = unsent(&client).await;
            if waiting.is_empty() {
                break;
            }
            if waiting != same {
                (same, since, stall_done, pause) = (waiting, Instant::now(), false, PROBE_EVERY);
                silent_since = silent_since.map(|_| Instant::now());
            }
            moved |= route.moved();
            let asked = Instant::now();
            match server_answer(&probe, &url).await {
                Some(answer) => {
                    if let Some(server) = answer.remote_addr() {
                        route.towards(server);
                    }
                    let lost = unanswered.take();
                    silent_since = None;
                    if lost.is_some() || moved {
                        // A round asked and answered since the loss proves the
                        // way was back then: what is younger is not cut, and
                        // the loop needs no restart.
                        let answered = *shared.answered.lock().unwrap_or_else(|p| p.into_inner());
                        let proven = answered.filter(|at| !moved && lost.is_some_and(|lost| *at > lost));
                        let why = if moved { "address_changed" } else { "answered_again" };
                        // A probe can go unanswered beside an upload that fills the link.
                        let what = if moved { Reconnect::All } else { Reconnect::KeepSending };
                        moved = false;
                        client.doubt_device_lists();
                        tracing::info!("link watch: {why}, requests in flight are made again");
                        renew(&client, proven.unwrap_or_else(Instant::now), what);
                        if proven.is_none() {
                            shared.restart_round();
                        }
                    } else if !stall_done && since.elapsed() >= STALL {
                        stall_done = true;
                        tracing::info!("link watch: queue_stalled, old requests are made again");
                        if let Some(old) = Instant::now().checked_sub(STALLED_WRITE) {
                            renew(&client, old, Reconnect::Writes);
                        }
                        resume_send_queue_off_loop(&account, &client, &mut false, &gate).await;
                    } else if stall_done && queue_stopped(&client).await {
                        // refused again after the standstill was judged
                        tracing::info!("link watch: queue_stopped, woken again");
                        resume_send_queue_off_loop(&account, &client, &mut false, &gate).await;
                    }
                    pause = next_pause(pause, None, stall_done);
                }
                None => {
                    client.doubt_device_lists();
                    unanswered = Some(asked);
                    let silent = silent_since.get_or_insert(asked).elapsed();
                    pause = next_pause(pause, Some((silent, fast)), stall_done);
                }
            }
            account.link_silence.lock().unwrap_or_else(|p| p.into_inner())
                .keep(&same, silent_since, SystemTime::now());
            // The probe that judges a standstill is due when it is reached,
            // not one whole pause later.
            let wait = match STALL.checked_sub(since.elapsed()) {
                Some(left) if !left.is_zero() => pause.min(left),
                _ => pause,
            };
            let due = Instant::now() + wait;
            while let Some(left) = due.checked_duration_since(Instant::now()).filter(|d| !d.is_zero()) {
                let chunk = left.min(ADDRESS_EVERY);
                let slept_at = SystemTime::now();
                tokio::select! {
                    _ = tokio::time::sleep(chunk) => {}
                    // A new message ends a long pause.
                    _ = queued_anew(&mut updates), if pause > PROBE_EVERY => break,
                }
                let frozen = slept_at.elapsed().is_ok_and(|took| took > chunk + CLOCK_GAP);
                let changed = route.moved();
                if changed || frozen {
                    moved |= changed;
                    (pause, silent_since) = (PROBE_EVERY, None);
                    break;
                }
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
    match crate::client_build::app_http_client(client.homeserver().as_str()) {
        Ok(fresh) => client.reconnect(fresh, older_than, what),
        Err(why) => tracing::warn!("link watch: no new connections: {why}"),
    }
}

#[cfg(test)]
mod pace_tests {
    use super::*;

    #[test]
    fn a_restarted_watch_keeps_the_silence_and_a_frozen_process_does_not() {
        let (mut silence, waiting) = (Silence::default(), BTreeSet::from(["t".to_string()]));
        let (since, seen) = (Instant::now(), SystemTime::now());
        silence.keep(&waiting, Some(since), seen);
        assert_eq!(silence.carried(seen + SILENT_MAX), Some((waiting.clone(), since)));
        assert_eq!(silence.carried(seen + Duration::from_secs(600)), None, "slept: fast again");
        silence.keep(&waiting, None, seen);
        assert_eq!(silence.carried(seen), None, "answered: nothing to keep");
    }

    /// Probes in ten minutes of a link that never answers; `cost` is how long
    /// one unanswered probe takes (0: refused or no route at once).
    fn probes_in_ten_minutes(cost: Duration) -> usize {
        let (mut t, mut pause, mut count) = (Duration::ZERO, PROBE_EVERY, 0);
        while t < Duration::from_secs(600) {
            count += 1;
            t += cost;
            pause = next_pause(pause, Some((t, SILENT_FAST)), false);
            t += pause;
        }
        count
    }

    #[test]
    fn ten_minutes_without_a_link_cost_a_bounded_number_of_probes() {
        let (at_once, timed_out) = (probes_in_ten_minutes(Duration::ZERO), probes_in_ten_minutes(PROBE_TIMEOUT));
        eprintln!("[probes in 10 min] refused={at_once} dead={timed_out}");
        assert!(at_once <= 80, "{at_once}");
        assert!(timed_out <= 50, "{timed_out}");
    }
}
