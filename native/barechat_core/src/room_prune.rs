// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Rooms a test account piled up (every scenario run makes its own and never leaves them).
//! Matrix-generic: the room's creator is the sender of `m.room.create`, the last activity is the
//! timestamp of the newest event from `GET /messages?dir=b&limit=1`, a room is left with
//! `POST /leave` and forgotten with `POST /forget`. Only counts leave this module, never ids or names.

use matrix_sdk::Client;
use ruma::events::room::create::RoomCreateEventContent;

/// What the decision needs to know about one room.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoomFacts { pub creator: Option<String>, pub last_activity_ms: Option<u64> }

/// Counts of one run; no ids, no names.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct PruneCounts { pub joined: usize, pub invited: usize, pub matched: usize, pub left: usize, pub forgotten: usize, pub failed: usize }

/// Pure: does the cleanup remove this room? Only a room whose creator is in `creators` (the
/// account itself and the named peers) and whose last activity is older than `older_than_ms`.
/// A room with an unknown creator is never touched; a matching room with no known activity
/// (an invite, an empty room) counts as old.
pub fn should_prune(room: &RoomFacts, creators: &[String], now_ms: u64, older_than_ms: u64) -> bool {
    let Some(c) = &room.creator else { return false };
    if !creators.iter().any(|x| x == c) { return false; }
    match room.last_activity_ms {
        Some(t) => now_ms.saturating_sub(t) > older_than_ms,
        None => true,
    }
}

/// Leaves and forgets the synced rooms `should_prune` selects. `peers` are full user ids whose
/// rooms count as the account's own. The client must have synced once. A room that fails to
/// leave or forget is counted in `failed` and the run goes on; `dry_run` only counts.
pub async fn prune_rooms(client: &Client, peers: &[String], older_than_hours: u64, dry_run: bool) -> Result<PruneCounts, String> {
    let own = client.user_id().ok_or("not logged in")?.to_string();
    let mut creators = vec![own];
    creators.extend(peers.iter().cloned());
    let now_ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
    let older_ms = older_than_hours.saturating_mul(3_600_000);
    let mut counts = PruneCounts::default();
    let rooms: Vec<(matrix_sdk::Room, bool)> = client.joined_rooms().into_iter().map(|r| (r, false))
        .chain(client.invited_rooms().into_iter().map(|r| (r, true))).collect();
    for (room, invited) in rooms {
        if invited { counts.invited += 1 } else { counts.joined += 1 }
        let creator = match room.get_state_event_static::<RoomCreateEventContent>().await {
            Ok(Some(raw)) => raw.deserialize().ok().map(|e| e.sender().to_string()),
            _ => None,
        };
        // The activity is read only for a room the creator check already selected.
        let mut facts = RoomFacts { creator, last_activity_ms: None };
        let by_creator = should_prune(&RoomFacts { last_activity_ms: None, ..facts.clone() }, &creators, now_ms, older_ms);
        if !by_creator { continue; }
        if !invited {
            let mut opts = matrix_sdk::room::MessagesOptions::backward();
            opts.limit = ruma::UInt::new(1).unwrap();
            let ts = match room.messages(opts).await {
                Ok(m) => m.chunk.first().and_then(|e| e.raw().get_field::<u64>("origin_server_ts").ok().flatten()),
                Err(_) => { counts.failed += 1; continue; }   // activity unknown for a joined room: keep it
            };
            facts.last_activity_ms = ts;
        }
        if !should_prune(&facts, &creators, now_ms, older_ms) { continue; }
        counts.matched += 1;
        if dry_run { continue; }
        if room.leave().await.is_err() { counts.failed += 1; continue; }
        counts.left += 1;
        // Leaving an invite already forgets it (matrix-sdk Room::leave); a joined room is forgotten here.
        if invited { counts.forgotten += 1; continue; }
        if room.forget().await.is_ok() { counts.forgotten += 1 } else { counts.failed += 1 }
    }
    Ok(counts)
}
