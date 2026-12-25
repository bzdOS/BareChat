// BareChat (VENDOR-PATCH.md, device list trust).
//! Which device lists may be encrypted for. An answer counts only if it was
//! asked for since the connection was last doubted and the device has not
//! slept since; `preshare_room_key` asks for the others before sharing.

use std::{
    collections::HashMap,
    sync::Mutex,
    time::{Duration, Instant, SystemTime},
};

use ruma::{OwnedRoomId, OwnedUserId, RoomId, UserId};

/// How far the wall clock may run ahead of the monotonic one (which stands
/// still in sleep on Linux, Android and Apple) before it means a sleep.
const CLOCK_GAP: Duration = Duration::from_secs(5);

#[derive(Debug)]
pub(crate) struct DeviceListTrust(Mutex<Trust>);

#[derive(Debug)]
struct Trust {
    doubted: Instant,
    /// When each answered query was asked, by both clocks.
    asked: HashMap<OwnedUserId, (Instant, SystemTime)>,
    /// Rooms let through without an answer.
    released: HashMap<OwnedRoomId, Instant>,
}

impl Default for DeviceListTrust {
    fn default() -> Self {
        let trust = Trust { doubted: Instant::now(), asked: HashMap::new(), released: HashMap::new() };
        Self(Mutex::new(trust))
    }
}

impl DeviceListTrust {
    fn lock(&self) -> std::sync::MutexGuard<'_, Trust> {
        self.0.lock().unwrap_or_else(|p| p.into_inner())
    }

    pub(crate) fn doubt(&self) {
        self.lock().doubted = Instant::now();
    }

    pub(crate) fn answered(&self, users: &[OwnedUserId], asked: (Instant, SystemTime)) {
        let mut trust = self.lock();
        for user in users {
            trust.asked.insert(user.clone(), asked);
        }
    }

    pub(crate) fn current(&self, user: &UserId) -> bool {
        let trust = self.lock();
        trust.asked.get(user).is_some_and(|(at, wall)| {
            *at >= trust.doubted
                && wall.elapsed().map_or(true, |passed| passed <= at.elapsed() + CLOCK_GAP)
        })
    }

    pub(crate) fn release(&self, room: &RoomId) {
        self.lock().released.insert(room.to_owned(), Instant::now());
    }

    pub(crate) fn released(&self, room: &RoomId) -> bool {
        let trust = self.lock();
        trust.released.get(room).is_some_and(|at| *at >= trust.doubted)
    }

    /// Test control: as if the device had slept for `by` since every answer.
    pub(crate) fn sleep(&self, by: Duration) {
        for (_, wall) in self.lock().asked.values_mut() {
            *wall -= by;
        }
    }
}
