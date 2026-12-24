// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: The pure chat-list model. Plain structs in, plain structs out; no
//!   I/O, no clock (the caller passes "now"), no matrix-sdk type. It ports the
//!   decisions the Dart client made in `room_store.dart`, `chat_list.dart`,
//!   `chat_list_item.dart`, `models.dart` and `room_activity.dart`: how a sync
//!   tick merges into the previous rows, which rooms show, in which order, in
//!   which section, what the preview line says, and the badge counts. The row
//!   input uses the JSON keys `room_json::room_to_json` /
//!   `room_probe::room_to_json_async` emit, so a producer can deserialize one
//!   row JSON straight into [`RowInput`].
//!
//! The order is a total order (favourites, unread, sort time, then room id), so
//! the same rows give the same list whatever order they came in (restart seed
//! versus sync batch).

// Some model reads (ids, row, sort_time, clear) have test-only callers: the
// FFI entry points that use them live in room_list.rs.
#![allow(dead_code)]

use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

const DAY_MS: i64 = 86_400_000;

// ───────────────────────────── input types ─────────────────────────────

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Membership {
    Join,
    Invite,
    Leave,
    Knock,
    Ban,
    #[default]
    #[serde(other)]
    Unknown,
}

/// The `latest_event` object of a room row (keys as `room_json` emits them).
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct LatestEvent {
    pub id: String,
    pub sender_id: Option<String>,
    pub sender_name: Option<String>,
    pub body: Option<String>,
    pub formatted_body: Option<String>,
    pub message_type: Option<String>,
    pub event_type: Option<String>,
    pub origin_server_ts: i64,
    pub redacted: bool,
    pub content: Option<serde_json::Value>,
    pub utd_reason: Option<String>,
}

impl LatestEvent {
    /// Dart `BCEvent.fromJson`: a sticker with no message type reads `m.sticker`.
    fn msgtype(&self) -> Option<&str> {
        match self.message_type.as_deref() {
            Some(m) if !m.is_empty() => Some(m),
            _ if self.event_type.as_deref() == Some("m.sticker") => Some("m.sticker"),
            other => other,
        }
    }
    fn is_redaction(&self) -> bool {
        self.event_type.as_deref() == Some("m.room.redaction")
    }
    fn is_reaction(&self) -> bool {
        match self.event_type.as_deref() {
            Some("m.reaction") => true,
            Some("m.room.encrypted") => {
                self.relation_type().as_deref() == Some("m.annotation")
            }
            _ => false,
        }
    }
    fn relation_type(&self) -> Option<String> {
        self.content
            .as_ref()?
            .get("m.relates_to")?
            .get("rel_type")?
            .as_str()
            .map(str::to_owned)
    }
    /// A reaction or a redaction: never a visible message.
    pub fn is_invisible_for_preview(&self) -> bool {
        self.is_reaction() || self.is_redaction()
    }
    /// A bare state event that carries no text a row could show.
    pub fn is_state_noise_for_preview(&self) -> bool {
        matches!(
            self.event_type.as_deref(),
            Some(
                "m.room.member"
                    | "m.room.name"
                    | "m.room.topic"
                    | "m.room.avatar"
                    | "m.room.power_levels"
                    | "m.room.join_rules"
                    | "m.room.history_visibility"
                    | "m.room.guest_access"
                    | "m.room.canonical_alias"
                    | "m.room.create"
                    | "m.room.encryption"
                    | "m.room.pinned_events"
                    | "m.room.server_acl"
                    | "m.space.child"
                    | "m.space.parent"
            )
        )
    }
    /// Cannot stand as a preview: invisible or bare state. An undecryptable
    /// event is NOT such an event.
    pub fn is_unpreviewable(&self) -> bool {
        self.is_invisible_for_preview() || self.is_state_noise_for_preview()
    }
    fn caption(&self) -> Option<String> {
        let c = self.content.as_ref()?;
        let pick = |k: &str| {
            c.get(k)
                .and_then(|v| v.get("caption"))
                .and_then(|v| v.as_str())
                .map(str::to_owned)
        };
        pick("file").or_else(|| pick("info"))
    }
}

/// One room as a tick delivers it. Every field but `id` may be missing.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct RowInput {
    pub id: String,
    pub name: Option<String>,
    /// The room's canonical alias, the display name's first fallback.
    pub canonical_alias: Option<String>,
    pub topic: Option<String>,
    pub membership: Membership,
    pub is_direct_chat: bool,
    pub is_space: bool,
    pub space_children: Vec<String>,
    pub is_favourite: bool,
    pub is_low_priority: bool,
    pub is_archived: bool,
    pub is_muted: bool,
    pub is_marked_unread: bool,
    pub notification_count: u32,
    pub highlight_count: u32,
    pub unread_count: u32,
    pub has_new_messages: bool,
    /// The core merged the unread state itself (`merged_*` fields present):
    /// the three counts above are authoritative even when lower than stored.
    pub unread_merged: bool,
    pub fully_read: Option<String>,
    pub latest_event: Option<LatestEvent>,
    pub latest_event_time: i64,
    pub joined_at: i64,
    pub member_count: u32,
    /// `None`: the core has no reading (not `false`).
    pub is_encrypted: Option<bool>,
    pub typing_user_ids: Vec<String>,
}

// ───────────────────────────── config ─────────────────────────────

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Filter {
    #[default]
    All,
    Unread,
    Invites,
    Spaces,
    Direct,
    Groups,
    Mentions,
    Muted,
    Fav,
    Archived,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ChatListView {
    pub filter: Filter,
    pub query: String,
    pub folder: Option<String>,
    /// The "hide empty" toggle: spaces with no (aggregated) unread are hidden.
    pub hide_empty_spaces: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ChatListConfig {
    /// A joined room with no activity for longer than this many days is
    /// inactive; 0 turns the rule off. The ONE inactive rule.
    pub inactive_days: u32,
    /// REQ-FIND-009: with N > 0 a room with no activity for longer than N days
    /// also counts as archived (see [`effectively_archived`]); 0 is off.
    /// Separate from `inactive_days` (the fixed INACTIVE section).
    pub auto_archive_days: u32,
    pub auto_accept_invites: bool,
    pub hide_read: bool,
    pub hide_low_priority: bool,
    pub manual_order: Vec<String>,
    /// Set: sort purely by `manual_order` (the user's drag order).
    pub manual_order_mode: bool,
    pub manually_unread: Vec<String>,
    /// Event ids the user hid locally; such a latest event is not a preview.
    pub hidden_event_ids: Vec<String>,
    /// room id -> folder label.
    pub folders: HashMap<String, String>,
    pub view: ChatListView,
    /// Overrides the clock the caller passed (ms since the epoch); lets a
    /// caller or a test pin "now".
    pub now_ms: Option<i64>,
}

impl Default for ChatListConfig {
    fn default() -> Self {
        ChatListConfig {
            inactive_days: 30,
            auto_archive_days: 0,
            auto_accept_invites: false,
            hide_read: false,
            hide_low_priority: false,
            manual_order: Vec::new(),
            manual_order_mode: false,
            manually_unread: Vec::new(),
            hidden_event_ids: Vec::new(),
            folders: HashMap::new(),
            view: ChatListView::default(),
            now_ms: None,
        }
    }
}

// ───────────────────────────── output types ─────────────────────────────

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PreviewKind {
    Typing,
    Call,
    Image,
    Audio,
    Video,
    File,
    Sticker,
    UndecryptableWaiting,
    UndecryptableNoKey,
    Undecryptable,
    Text,
    Members,
    Encrypted,
    Empty,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Preview {
    pub kind: PreviewKind,
    /// Typing: the name part of the single typist, or the count when many.
    /// Image/Text: caption, else body. File: body. Members: the count.
    /// Others: none.
    pub text: Option<String>,
    /// The sender to prefix (not in a direct chat, not while typing, not the
    /// own user); the UI resolves the display name (`sender_name` is the one
    /// the event carried).
    pub sender_id: Option<String>,
    pub sender_name: Option<String>,
    /// The latest event is the own user's.
    pub own: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct RowOut {
    pub id: String,
    pub name: Option<String>,
    pub topic: Option<String>,
    pub membership: Membership,
    pub is_direct_chat: bool,
    pub is_space: bool,
    pub is_favourite: bool,
    pub is_low_priority: bool,
    pub is_archived: bool,
    pub is_muted: bool,
    pub is_encrypted: Option<bool>,
    pub member_count: u32,
    pub sort_time: i64,
    /// Own or (for a space) aggregated notification count.
    pub notification_count: u32,
    pub highlight_count: u32,
    /// Unread by any measure (counts, new messages, manual mark, a space's
    /// unread descendants).
    pub unread: bool,
    pub manually_unread: bool,
    pub mention: bool,
    pub inactive: bool,
    pub folder: Option<String>,
    pub preview: Preview,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Sections {
    pub invites: Vec<RowOut>,
    pub favourites: Vec<RowOut>,
    pub active: Vec<RowOut>,
    pub inactive: Vec<RowOut>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Counts {
    pub unread_rooms: u32,
    pub invites: u32,
    pub total_notifications: u32,
    /// Effectively archived rooms (REQ-FIND-009), the Archived chip's count.
    pub archived: u32,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct ChatListState {
    pub rev: u64,
    pub sections: Sections,
    pub counts: Counts,
    /// The folder names in use (the distinct values of `cfg.folders`), in
    /// display order: sorted, no repeats. The folder filter menu lists these.
    #[serde(default)]
    pub folders: Vec<String>,
    /// The ids of the spaces that are nobody's child (no space lists them in
    /// its `space_children`), over every known room, ordered by display name
    /// (case-insensitive), then id. The spaces sidebar walks this.
    #[serde(default)]
    pub top_level_spaces: Vec<String>,
}

/// The name the room is shown under: its name when that is trustworthy (the
/// "Empty Room" placeholder is distrusted once the member count says the room
/// is not empty), else its canonical alias, else its id.
pub fn display_name(r: &RowInput) -> &str {
    let trusted = r.name.as_deref().filter(|n| !(*n == "Empty Room" && r.member_count > 1));
    trusted.or(r.canonical_alias.as_deref()).unwrap_or(&r.id)
}

impl ChatListState {
    /// The ids in display order: invites, favourites, active, inactive.
    pub fn ids(&self) -> Vec<String> {
        let s = &self.sections;
        s.invites
            .iter()
            .chain(&s.favourites)
            .chain(&s.active)
            .chain(&s.inactive)
            .map(|r| r.id.clone())
            .collect()
    }
}

// ───────────────────────────── pure rules ─────────────────────────────

/// Whether `ev` lifts its room in the chat list (room_store.dart
/// `bumpsOrder`): a message of any type but `m.notice`, an encrypted event, a
/// sticker, a poll start, an own message of any type, the own join. Notices
/// from others, edits, reactions, redactions and other state do not.
pub fn bumps_order(ev: &LatestEvent, own_user: Option<&str>) -> bool {
    if ev.is_invisible_for_preview() {
        return false;
    }
    if ev.relation_type().as_deref() == Some("m.replace") {
        return false;
    }
    let own = own_user.is_some() && ev.sender_id.as_deref() == own_user;
    match ev.event_type.as_deref() {
        Some("m.room.message") => own || ev.msgtype() != Some("m.notice"),
        Some("m.room.encrypted")
        | Some("m.sticker")
        | Some("m.poll.start")
        | Some("org.matrix.msc3381.poll.start") => true,
        Some("m.room.member") => own,
        _ => false,
    }
}

/// room_store.dart `_activityFor`: the sort time after a tick's reading.
fn activity_for(
    membership: Membership,
    latest: Option<&LatestEvent>,
    latest_event_time: i64,
    joined_at: i64,
    existing_activity: Option<i64>,
    own_user: Option<&str>,
) -> i64 {
    if membership != Membership::Join {
        return 0;
    }
    if let Some(ev) = latest {
        if bumps_order(ev, own_user) {
            return if ev.origin_server_ts > 0 { ev.origin_server_ts } else { latest_event_time };
        }
    }
    if let Some(a) = existing_activity {
        if a > 0 {
            return a;
        }
    }
    if latest_event_time > 0 { latest_event_time } else { joined_at }
}

/// models.dart `sortTime`: activity, else latest event time, else join time.
fn sort_time_of(activity: i64, r: &RowInput) -> i64 {
    if activity > 0 {
        activity
    } else if r.latest_event_time > 0 {
        r.latest_event_time
    } else {
        r.joined_at
    }
}

/// Whether a row's activity is only its join time, the last resort of
/// `activity_for` for a row with no event time. A join time (for a room that was
/// there before the sign-in, the time of its create event) says nothing of when
/// the room was last active, so the first event time a later read brings
/// (`apply_backfill`) takes its place; left in the activity it
/// would keep the row where the first sync put it.
fn ordered_by_join_time(activity: i64, r: &RowInput) -> bool {
    activity > 0 && activity == r.joined_at
}

/// The ONE inactive rule (replaces `isEffectivelyArchived` and
/// `isRoomInactive`): no activity for longer than `inactive_days`. Never for an
/// invite, a favourite, a room with any unread state (counts, new messages,
/// marked unread, manually unread), or an unknown activity time (unknown is not
/// old). `inactive_days == 0` is off.
pub fn is_inactive(
    r: &RowInput,
    sort_time: i64,
    manually_unread: bool,
    inactive_days: u32,
    now_ms: i64,
) -> bool {
    if inactive_days == 0 {
        return false;
    }
    if r.membership == Membership::Invite
        || r.is_favourite
        || manually_unread
        || r.is_marked_unread
        || r.has_new_messages
        || r.notification_count > 0
        || r.highlight_count > 0
    {
        return false;
    }
    if sort_time <= 0 {
        return false;
    }
    sort_time < now_ms - i64::from(inactive_days) * DAY_MS
}

/// REQ-FIND-009: a room is archived when the user tagged it so, or when
/// `auto_archive_days` > 0 and its last activity is older than that many days.
/// Never auto-archived: invites, favourites, rooms with a notification or
/// highlight count, and rooms whose activity time is unknown (0). A new event
/// moves the time inside the window and brings the room back by itself.
pub fn effectively_archived(r: &RowInput, sort_time: i64, cfg: &ChatListConfig, now_ms: i64) -> bool {
    if r.is_archived {
        return true;
    }
    if cfg.auto_archive_days == 0 {
        return false;
    }
    if r.membership == Membership::Invite
        || r.is_favourite
        || r.notification_count > 0
        || r.highlight_count > 0
    {
        return false;
    }
    if sort_time <= 0 {
        return false;
    }
    sort_time < now_ms - i64::from(cfg.auto_archive_days) * DAY_MS
}

/// The one mention test (chat_list.dart `_isMention` and the row's):
/// the latest event is not the own user's and its body names the own user.
pub fn is_mention(latest: Option<&LatestEvent>, own_user: Option<&str>) -> bool {
    let (Some(me), Some(ev)) = (own_user, latest) else { return false };
    ev.sender_id.as_deref() != Some(me)
        && ev.body.as_deref().map_or(false, |b| b.contains(&format!("@{me}")))
}

// ───────────────────────────── model ─────────────────────────────

#[derive(Clone, Debug, PartialEq)]
struct Row {
    r: RowInput,
    /// Time of the latest event that lifted the room (0 unknown).
    activity: i64,
}

#[derive(Debug, Default)]
pub struct ChatListModel {
    rooms: HashMap<String, Row>,
    pending_leave: HashSet<String>,
    /// Rooms the core joined that no tick has confirmed as joined yet
    /// (see [`next_membership`]).
    joined_locally: HashSet<String>,
    removed_ids: HashSet<String>,
    /// Room ids the push rules mute, once the core has read them (`None`:
    /// not read yet, rows keep what they carry). Applied to every row a tick
    /// brings, so a tick (which carries no mute state) never clears it.
    muted_ids: Option<HashSet<String>>,
    own_user: Option<String>,
    /// Bumps only when something the list shows changed.
    pub rev: u64,
}

impl ChatListModel {
    pub fn new(own_user: Option<String>) -> Self {
        ChatListModel { own_user, ..Default::default() }
    }

    pub fn set_own_user(&mut self, own_user: Option<String>) {
        if self.own_user != own_user {
            self.own_user = own_user;
            self.rev += 1;
        }
    }

    pub fn len(&self) -> usize {
        self.rooms.len()
    }
    pub fn is_empty(&self) -> bool {
        self.rooms.is_empty()
    }
    pub fn row(&self, id: &str) -> Option<&RowInput> {
        self.rooms.get(id).map(|x| &x.r)
    }
    pub fn sort_time(&self, id: &str) -> Option<i64> {
        self.rooms.get(id).map(|x| sort_time_of(x.activity, &x.r))
    }

    /// Logout / account switch.
    pub fn clear(&mut self) {
        if !self.rooms.is_empty() {
            self.rev += 1;
        }
        self.rooms.clear();
        self.pending_leave.clear();
        self.joined_locally.clear();
        self.removed_ids.clear();
    }

    /// Takes one tick. `full == false`: an incremental sync batch (room_store
    /// `merge`). `full == true`: a snapshot from the local store (the cold-start
    /// seed, `addMissing`): only unknown rooms are added, a known room is never
    /// touched (its data came from a sync batch and is fresher), a room dropped
    /// as left is not brought back, and a membership the snapshot does not
    /// know reads as joined (`seededAsJoined`).
    pub fn apply_tick(&mut self, mut rows: Vec<RowInput>, full: bool) {
        if let Some(muted) = &self.muted_ids {
            for r in rows.iter_mut() {
                r.is_muted = muted.contains(&r.id);
            }
        }
        let before: HashMap<String, Option<Row>> = rows
            .iter()
            .map(|r| (r.id.clone(), self.rooms.get(&r.id).cloned()))
            .collect();
        let mut changed = false;
        if full {
            for mut r in rows {
                if self.rooms.contains_key(&r.id) || self.removed_ids.contains(&r.id) {
                    continue;
                }
                if r.membership == Membership::Unknown {
                    r.membership = Membership::Join;
                }
                if r.membership == Membership::Leave {
                    self.pending_leave.insert(r.id.clone());
                }
                self.rooms.insert(r.id.clone(), Row { r, activity: 0 });
            }
        } else {
            changed = self.merge_batch(rows);
        }
        if !changed {
            changed = before
                .iter()
                .any(|(id, old)| old.as_ref() != self.rooms.get(id));
        }
        if changed {
            self.rev += 1;
        }
    }

    /// Returns whether a room was dropped.
    fn merge_batch(&mut self, rows: Vec<RowInput>) -> bool {
        let own = self.own_user.clone();
        let own = own.as_deref();
        let mut ids_in_batch: HashSet<String> = HashSet::new();
        for t in rows {
            ids_in_batch.insert(t.id.clone());
            let id = t.id.clone();
            let membership = t.membership;
            let merged = match self.rooms.get(&id) {
                None => {
                    let activity = activity_for(
                        t.membership,
                        t.latest_event.as_ref(),
                        t.latest_event_time,
                        t.joined_at,
                        None,
                        own,
                    );
                    Row { r: t, activity }
                }
                Some(old) => merge_row(old, t, own, self.joined_locally.contains(&id)),
            };
            // A tick that reads Join confirms a local join; any other tick
            // that was not overruled (a leave, a ban) ends it as well.
            if merged.r.membership != Membership::Join || membership == Membership::Join {
                self.joined_locally.remove(&id);
            }
            self.rooms.insert(id.clone(), merged);
            if membership == Membership::Leave {
                self.pending_leave.insert(id);
            } else {
                self.pending_leave.remove(&id);
            }
        }
        // A leave is confirmed only for rooms already pending from a prior tick
        // that this tick did not mention at all; a room the user marked unread
        // is kept (REQ-MISC-017).
        let to_remove: Vec<String> = self
            .pending_leave
            .iter()
            .filter(|id| !ids_in_batch.contains(*id))
            .filter(|id| !self.rooms.get(*id).map_or(false, |x| x.r.is_marked_unread))
            .cloned()
            .collect();
        let dropped = !to_remove.is_empty();
        for id in to_remove {
            self.rooms.remove(&id);
            self.pending_leave.remove(&id);
            self.removed_ids.insert(id);
        }
        dropped
    }

    /// Ids of the rooms the account is joined to.
    pub fn joined_ids(&self) -> HashSet<String> {
        self.rooms
            .values()
            .filter(|x| x.r.membership == Membership::Join)
            .map(|x| x.r.id.clone())
            .collect()
    }

    /// Joined rooms the sync left with NO evidence at all: no previewable
    /// latest event and no event time, or no member count (a direct chat
    /// excepted from the count rule). Only the server can say more about them.
    /// Sorted.
    pub fn needs_backfill(&self) -> Vec<String> {
        let mut v: Vec<String> = self
            .rooms
            .values()
            .filter(|x| x.r.membership == Membership::Join && !x.r.is_space)
            .filter(|x| {
                let no_time = x.r.latest_event_time <= 0
                    && x.r.latest_event.as_ref().map_or(true, |e| e.is_unpreviewable());
                no_time || (x.r.member_count == 0 && !x.r.is_direct_chat)
            })
            .map(|x| x.r.id.clone())
            .collect();
        v.sort();
        v
    }

    /// Takes what a server read found for a room the sync left empty: the
    /// event time and joined member count only where the row has none (a real
    /// tick value always wins). The preview itself is chosen by Dart and comes
    /// in through `set_latest_event`. Returns whether the row changed.
    pub fn apply_backfill(&mut self, id: &str, time: i64, members: u32) -> bool {
        let Some(row) = self.rooms.get_mut(id) else { return false };
        let mut changed = false;
        if time > 0 && row.r.latest_event_time <= 0 {
            row.r.latest_event_time = time;
            if ordered_by_join_time(row.activity, &row.r) {
                row.activity = 0;
            }
            changed = true;
        }
        if members > 0 && row.r.member_count == 0 {
            row.r.member_count = members;
            changed = true;
        }
        if changed {
            self.rev += 1;
        }
        changed
    }

    /// Joined rooms whose previewable latest event has a sender but no display
    /// name: (room id, sender id). Sorted.
    pub fn needs_sender_name(&self) -> Vec<(String, String)> {
        let mut v: Vec<(String, String)> = self
            .rooms
            .values()
            .filter(|x| x.r.membership == Membership::Join)
            .filter_map(|x| {
                let e = x.r.latest_event.as_ref().filter(|e| !e.is_unpreviewable())?;
                let sid = e.sender_id.as_deref().filter(|s| !s.is_empty())?;
                if e.sender_name.as_deref().unwrap_or("").is_empty() {
                    Some((x.r.id.clone(), sid.to_owned()))
                } else {
                    None
                }
            })
            .collect();
        v.sort();
        v
    }

    /// Every known room id, sorted.
    pub fn room_ids(&self) -> Vec<String> {
        let mut v: Vec<String> = self.rooms.keys().cloned().collect();
        v.sort();
        v
    }

    /// Records which rooms the push rules mute (the full set) and applies it to
    /// the rows now and to every later tick. Returns whether a row changed.
    pub fn set_muted_ids(&mut self, muted: HashSet<String>) -> bool {
        let mut changed = false;
        for (id, row) in self.rooms.iter_mut() {
            let m = muted.contains(id);
            if row.r.is_muted != m {
                row.r.is_muted = m;
                changed = true;
            }
        }
        self.muted_ids = Some(muted);
        if changed {
            self.rev += 1;
        }
        changed
    }

    /// Takes the latest event Dart chose for a room (Dart is the one place a
    /// preview is chosen) only if the room has none yet (a later sync batch
    /// with a real latest event always wins). It also fills the event time and
    /// the activity a row had none of. Returns whether the row changed.
    pub fn set_latest_event(&mut self, id: &str, ev: LatestEvent) -> bool {
        let own = self.own_user.clone();
        let Some(row) = self.rooms.get_mut(id) else { return false };
        let lacks = row.r.latest_event.as_ref().map_or(true, |e| e.is_unpreviewable());
        if !lacks || ev.is_unpreviewable() {
            return false;
        }
        if row.r.latest_event_time <= 0 {
            row.r.latest_event_time = ev.origin_server_ts;
            if ordered_by_join_time(row.activity, &row.r) {
                row.activity = 0;
            }
        }
        if row.activity == 0 && bumps_order(&ev, own.as_deref()) {
            row.activity = ev.origin_server_ts;
        }
        row.r.latest_event = Some(ev);
        self.rev += 1;
        true
    }

    /// A room this account has just created: listed at once, before a sync
    /// tick carries it. Goes in the way a snapshot row does, so a known room
    /// is never touched and the first tick of this room replaces it in place.
    pub fn note_created(&mut self, mut room: RowInput, now_ms: i64) {
        room.membership = Membership::Join;
        room.joined_at = now_ms;
        room.latest_event_time = now_ms;
        self.apply_tick(vec![room], true);
    }

    /// A join the core reported as ok: a still-pending invite becomes joined.
    pub fn mark_joined(&mut self, id: &str) -> bool {
        let Some(row) = self.rooms.get_mut(id) else { return false };
        if row.r.membership == Membership::Join {
            return false;
        }
        row.r.membership = Membership::Join;
        self.joined_locally.insert(id.to_owned());
        self.pending_leave.remove(id);
        self.rev += 1;
        true
    }

    /// The core confirmed enabling encryption.
    pub fn mark_encrypted(&mut self, id: &str) -> bool {
        let Some(row) = self.rooms.get_mut(id) else { return false };
        if row.r.is_encrypted == Some(true) {
            return false;
        }
        row.r.is_encrypted = Some(true);
        self.rev += 1;
        true
    }

    /// Records the resolved member display name on the room's latest event.
    pub fn set_latest_sender_name(&mut self, id: &str, name: &str) -> bool {
        let Some(row) = self.rooms.get_mut(id) else { return false };
        let Some(ev) = row.r.latest_event.as_mut() else { return false };
        if ev.sender_name.as_deref() == Some(name) {
            return false;
        }
        ev.sender_name = Some(name.to_owned());
        self.rev += 1;
        true
    }
}

/// Membership a known row takes from a sync tick.
///
/// `joined_locally`: the core reported a join of this room as ok
/// ([`ChatListModel::mark_joined`]) and no tick has confirmed it yet. A sync
/// request already in flight when the join went through still lists the room
/// under `rooms.invite` (sync_loop.rs sets the membership from the section),
/// and the SDK's room state may not know it yet: such an Invite or Unknown
/// tick predates the join and is ignored. Every other tick is taken as is, so a
/// kick followed by a new invite (one sync, after the join was confirmed)
/// still shows the invite, and Leave/Ban always apply.
fn next_membership(old: Membership, tick: Membership, joined_locally: bool) -> Membership {
    if joined_locally
        && old == Membership::Join
        && matches!(tick, Membership::Invite | Membership::Unknown)
    {
        Membership::Join
    } else {
        tick
    }
}

/// room_store.dart `_mergeBatch` for a room already known.
fn merge_row(old: &Row, t: RowInput, own: Option<&str>, joined_locally: bool) -> Row {
    let e = &old.r;
    let membership = next_membership(e.membership, t.membership, joined_locally);
    // Unread: matrix-sdk may report 0 on a tick that carries no new events, so
    // the count stays monotonic until the read marker advances; a tick the core
    // merged itself is authoritative even when lower (a real read reset).
    let read_marker_advanced = e.fully_read != t.fully_read;
    let authoritative = t.unread_merged || read_marker_advanced;
    let notification_count = if authoritative {
        t.notification_count
    } else {
        t.notification_count.max(e.notification_count)
    };
    let unread_count = if authoritative { t.unread_count } else { t.unread_count.max(e.unread_count) };
    let has_new_messages = if t.unread_merged {
        t.has_new_messages
    } else if read_marker_advanced {
        t.has_new_messages
    } else {
        t.has_new_messages || notification_count > 0
    };
    // Encryption never reverts; a tick without the reading says nothing.
    let is_encrypted = match t.is_encrypted {
        Some(v) => Some(e.is_encrypted.unwrap_or(false) || v),
        None => e.is_encrypted,
    };
    // A tick with no latest event, or a reaction or redaction, says nothing
    // about the last visible message (or about the time): keep what is known.
    let no_latest = t.latest_event.is_none();
    let keeps_latest = no_latest || t.latest_event.as_ref().map_or(false, |x| x.is_unpreviewable());
    let keeps_time = (no_latest && t.latest_event_time == 0)
        || t.latest_event.as_ref().map_or(false, |x| x.is_invisible_for_preview());
    let latest_event = if !keeps_latest {
        let mut ev = t.latest_event.clone();
        // Same event as before: keep the display name already resolved.
        if let (Some(n), Some(o)) = (ev.as_mut(), e.latest_event.as_ref()) {
            if n.id == o.id && n.sender_name.as_deref().unwrap_or("").is_empty()
                && !o.sender_name.as_deref().unwrap_or("").is_empty()
            {
                n.sender_name = o.sender_name.clone();
            }
        }
        ev
    } else {
        e.latest_event.clone().filter(|o| !o.is_unpreviewable())
    };
    let latest_event_time = if keeps_time { e.latest_event_time } else { t.latest_event_time };
    let joined_at = if t.joined_at > 0 { t.joined_at } else { e.joined_at };
    // `_activityFor(_keepsExistingTime(room) ? existing : room, existing)`
    let activity = if keeps_time {
        activity_for(e.membership, e.latest_event.as_ref(), e.latest_event_time, e.joined_at, Some(old.activity), own)
    } else {
        activity_for(membership, t.latest_event.as_ref(), t.latest_event_time, t.joined_at, Some(old.activity), own)
    };
    let mut n = t;
    n.membership = membership;
    n.notification_count = notification_count;
    n.unread_count = unread_count;
    n.has_new_messages = has_new_messages;
    n.is_encrypted = is_encrypted;
    n.latest_event = latest_event;
    n.latest_event_time = latest_event_time;
    n.joined_at = joined_at;
    Row { r: n, activity }
}

// ───────────────────────────── state ─────────────────────────────

struct Ctx<'a> {
    by_id: HashMap<&'a str, &'a Row>,
    manual: HashSet<&'a str>,
}

impl<'a> Ctx<'a> {
    fn manual(&self, id: &str) -> bool {
        self.manual.contains(id)
    }

    /// room_store.dart `aggregatedNotificationCount`.
    fn agg_notifications(&self, space: &RowInput, seen: &mut HashSet<String>) -> u32 {
        if !seen.insert(space.id.clone()) {
            return 0;
        }
        let mut total = space.notification_count;
        for cid in &space.space_children {
            if seen.contains(cid) {
                continue;
            }
            let Some(child) = self.by_id.get(cid.as_str()) else { continue };
            total += if child.r.is_space {
                self.agg_notifications(&child.r, seen)
            } else {
                child.r.notification_count
            };
        }
        total
    }

    /// room_store.dart `aggregatedHasUnread`.
    fn agg_has_unread(&self, space: &RowInput, seen: &mut HashSet<String>) -> bool {
        if !seen.insert(space.id.clone()) {
            return false;
        }
        if space.has_new_messages || self.manual(&space.id) {
            return true;
        }
        for cid in &space.space_children {
            if seen.contains(cid) {
                continue;
            }
            let Some(child) = self.by_id.get(cid.as_str()) else { continue };
            if child.r.is_space {
                if self.agg_has_unread(&child.r, seen) {
                    return true;
                }
            } else if child.r.has_new_messages || self.manual(&child.r.id) {
                return true;
            }
        }
        false
    }

    /// chat_list.dart `_isUnread`.
    fn is_unread(&self, r: &RowInput) -> bool {
        if r.has_new_messages || r.notification_count > 0 || self.manual(&r.id) {
            return true;
        }
        r.is_space && self.agg_has_unread(r, &mut HashSet::new())
    }

    /// The unread test of the "unread" filter and "hide read" (no aggregation).
    fn plain_unread(&self, r: &RowInput) -> bool {
        r.has_new_messages || r.notification_count > 0 || self.manual(&r.id)
    }
}

/// The newest previewable event of `events` (JSON as `timeline_event_to_json`
/// emits, oldest first) that can stand as a room's preview: not a reaction, a
/// redaction, bare state or an edit. Used by the backfill to pick what an
/// evidence-less first-sync row shows until Dart chooses its own preview.
pub(crate) fn pick_preview(events: &[serde_json::Value]) -> Option<LatestEvent> {
    events.iter().rev().find_map(|j| {
        let ev: LatestEvent = serde_json::from_value(j.clone()).ok()?;
        let is_edit = ev
            .content
            .as_ref()
            .and_then(|c| c.pointer("/m.relates_to/rel_type"))
            .and_then(|r| r.as_str())
            == Some("m.replace");
        (!ev.id.is_empty() && !ev.is_unpreviewable() && !is_edit).then_some(ev)
    })
}

/// The latest event as a preview may use it: not a reaction/redaction/bare
/// state event, not one the user hid.
fn preview_event<'a>(r: &'a RowInput, hidden: &HashSet<&str>) -> Option<&'a LatestEvent> {
    r.latest_event
        .as_ref()
        .filter(|e| !e.is_unpreviewable() && !hidden.contains(e.id.as_str()))
}

/// chat_list_item.dart preview chain; no localized strings, a kind plus data.
fn build_preview(r: &RowInput, ev: Option<&LatestEvent>, notif: u32, has_unread_flag: bool, own: Option<&str>) -> Preview {
    let _ = has_unread_flag;
    let typing = &r.typing_user_ids;
    let (kind, text) = if !typing.is_empty() {
        if typing.len() > 1 {
            (PreviewKind::Typing, Some(typing.len().to_string()))
        } else {
            let name = typing[0].split(':').next().unwrap_or("").replacen('@', "", 1);
            (PreviewKind::Typing, Some(name))
        }
    } else if ev.map_or(false, |e| e.event_type.as_deref() == Some("m.call.invite")) {
        (PreviewKind::Call, None)
    } else if let Some(e) = ev {
        match e.msgtype() {
            Some("m.image") => (PreviewKind::Image, e.caption().or_else(|| e.body.clone())),
            Some("m.audio") => (PreviewKind::Audio, None),
            Some("m.video") => (PreviewKind::Video, None),
            Some("m.file") => (PreviewKind::File, e.body.clone()),
            Some("m.sticker") => (PreviewKind::Sticker, None),
            _ if e.event_type.as_deref() == Some("m.room.encrypted")
                && e.body.as_deref().unwrap_or("").is_empty() =>
            {
                match e.utd_reason.as_deref() {
                    Some("waiting") => (PreviewKind::UndecryptableWaiting, None),
                    Some("unavailable") => (PreviewKind::UndecryptableNoKey, None),
                    _ => (PreviewKind::Undecryptable, None),
                }
            }
            _ => (PreviewKind::Text, Some(e.caption().or_else(|| e.body.clone()).unwrap_or_default())),
        }
    } else {
        // No readable latest event. The room topic is deliberately not a
        // preview (a description passes for the last message).
        let traffic = r.latest_event_time > 0 || r.has_new_messages || notif > 0;
        let encrypted = match r.is_encrypted {
            Some(true) => true,
            // Encryption not read yet: traffic we cannot read still must not
            // read "no messages".
            None => traffic,
            Some(false) => false,
        };
        if encrypted {
            (PreviewKind::Encrypted, None)
        } else if !r.is_direct_chat && r.member_count > 0 {
            (PreviewKind::Members, Some(r.member_count.to_string()))
        } else {
            (PreviewKind::Empty, None)
        }
    };
    let own_flag = ev.map_or(false, |e| own.is_some() && e.sender_id.as_deref() == own);
    let show_sender = !r.is_direct_chat
        && typing.is_empty()
        && ev.map_or(false, |e| e.sender_id.is_some() && e.sender_id.as_deref() != own);
    Preview {
        kind,
        text,
        sender_id: if show_sender { ev.and_then(|e| e.sender_id.clone()) } else { None },
        sender_name: if show_sender { ev.and_then(|e| e.sender_name.clone()) } else { None },
        own: own_flag,
    }
}

impl ChatListModel {
    /// The visible list for `cfg` at `now_ms`: filtered, ordered and sectioned,
    /// plus the badge counts. Pure; the same rows give the same output whatever
    /// order they were delivered in.
    pub fn state(&self, cfg: &ChatListConfig, now_ms: i64) -> ChatListState {
        let own = self.own_user.as_deref();
        let mut all: Vec<&Row> = self.rooms.values().collect();
        let st = |x: &Row| sort_time_of(x.activity, &x.r);
        // The base order (room_store `rooms`): sort time desc, then id.
        all.sort_by(|a, b| st(b).cmp(&st(a)).then_with(|| a.r.id.cmp(&b.r.id)));
        let ctx = Ctx {
            by_id: all.iter().map(|x| (x.r.id.as_str(), *x)).collect(),
            manual: cfg.manually_unread.iter().map(String::as_str).collect(),
        };
        let hidden: HashSet<&str> = cfg.hidden_event_ids.iter().map(String::as_str).collect();
        let view = &cfg.view;
        let searching = !view.query.is_empty();
        let filter = view.filter;
        let mention_of = |x: &Row| is_mention(x.r.latest_event.as_ref().filter(|e| !e.is_unpreviewable()), own);

        let mut list: Vec<&Row> = all.clone();
        if cfg.auto_accept_invites {
            // The invite is about to be joined by the auto-accept.
            list.retain(|x| x.r.membership != Membership::Invite);
        }
        if !searching {
            // An archived room is out of every filter but "archived", unless a
            // search is looking for it.
            list.retain(|x| effectively_archived(&x.r, st(x), cfg, now_ms) == (filter == Filter::Archived));
        }
        match filter {
            Filter::Invites => list.retain(|x| x.r.membership == Membership::Invite),
            Filter::Unread => list.retain(|x| ctx.plain_unread(&x.r)),
            Filter::Spaces => list.retain(|x| x.r.is_space),
            Filter::Direct => list.retain(|x| x.r.is_direct_chat && !x.r.is_space),
            Filter::Groups => list.retain(|x| !x.r.is_direct_chat && !x.r.is_space),
            Filter::Mentions => list.retain(|x| mention_of(x)),
            Filter::Muted => list.retain(|x| x.r.is_muted),
            Filter::Fav => list.retain(|x| x.r.is_favourite),
            Filter::All | Filter::Archived => {}
        }
        if let Some(f) = &view.folder {
            list.retain(|x| cfg.folders.get(&x.r.id) == Some(f));
        }
        if searching {
            let q = view.query.to_lowercase();
            list.retain(|x| {
                x.r.name.as_deref().map_or(false, |n| n.to_lowercase().contains(&q))
                    || x.r.topic.as_deref().map_or(false, |n| n.to_lowercase().contains(&q))
                    || x.r.id.to_lowercase().contains(&q)
            });
        }
        if view.hide_empty_spaces {
            list.retain(|x| !(x.r.is_space && !ctx.is_unread(&x.r)));
        }
        if filter == Filter::All && !searching {
            if cfg.hide_read {
                list.retain(|x| ctx.plain_unread(&x.r));
            }
            if cfg.hide_low_priority {
                list.retain(|x| !x.r.is_low_priority);
            }
            // A space child has its own entry point (the space).
            let children: HashSet<&str> = all
                .iter()
                .filter(|x| x.r.is_space)
                .flat_map(|x| x.r.space_children.iter().map(String::as_str))
                .collect();
            if !children.is_empty() {
                list.retain(|x| !children.contains(x.r.id.as_str()));
            }
        }

        if cfg.manual_order_mode {
            // Purely the user's drag order; rooms never placed follow in the
            // base order (already sorted, the sort is stable).
            let pos: HashMap<&str, usize> =
                cfg.manual_order.iter().enumerate().rev().map(|(i, s)| (s.as_str(), i)).collect();
            list.sort_by(|a, b| match (pos.get(a.r.id.as_str()), pos.get(b.r.id.as_str())) {
                (None, None) => std::cmp::Ordering::Equal,
                (None, Some(_)) => std::cmp::Ordering::Greater,
                (Some(_), None) => std::cmp::Ordering::Less,
                (Some(x), Some(y)) => x.cmp(y),
            });
        } else {
            let fav_first = filter == Filter::All && !searching;
            list.sort_by(|a, b| {
                if fav_first && a.r.is_favourite != b.r.is_favourite {
                    return b.r.is_favourite.cmp(&a.r.is_favourite);
                }
                let (ua, ub) = (ctx.is_unread(&a.r), ctx.is_unread(&b.r));
                if ua != ub {
                    return ub.cmp(&ua);
                }
                st(b).cmp(&st(a)).then_with(|| a.r.id.cmp(&b.r.id))
            });
        }

        // The user's own drag order is one flat list; search shows one flat
        // result list (it must reach inactive rooms); invites, spaces and
        // archived are not "dead chat" views.
        let show_inactive_section = !searching
            && !cfg.manual_order_mode
            && !matches!(filter, Filter::Invites | Filter::Spaces | Filter::Archived);
        let fav_section = filter == Filter::All && !searching && !cfg.manual_order_mode;
        let mut sections = Sections::default();
        for x in list {
            let r = &x.r;
            let sort_time = st(x);
            let manual = ctx.manual(&r.id);
            let inactive = is_inactive(r, sort_time, manual, cfg.inactive_days, now_ms);
            let notif = if r.is_space {
                ctx.agg_notifications(r, &mut HashSet::new())
            } else {
                r.notification_count
            };
            let pev = preview_event(r, &hidden);
            let unread = ctx.is_unread(r);
            let out = RowOut {
                id: r.id.clone(),
                name: r.name.clone(),
                topic: r.topic.clone(),
                membership: r.membership,
                is_direct_chat: r.is_direct_chat,
                is_space: r.is_space,
                is_favourite: r.is_favourite,
                is_low_priority: r.is_low_priority,
                is_archived: r.is_archived,
                is_muted: r.is_muted,
                is_encrypted: r.is_encrypted,
                member_count: r.member_count,
                sort_time,
                notification_count: notif,
                highlight_count: r.highlight_count,
                unread,
                manually_unread: manual,
                mention: is_mention(pev, own),
                inactive,
                folder: cfg.folders.get(&r.id).cloned(),
                preview: build_preview(r, pev, notif, unread, own),
            };
            if r.membership == Membership::Invite && !cfg.manual_order_mode {
                sections.invites.push(out);
            } else if inactive && show_inactive_section {
                sections.inactive.push(out);
            } else if r.is_favourite && fav_section {
                sections.favourites.push(out);
            } else {
                sections.active.push(out);
            }
        }

        // Counts over every known room (not the filtered list).
        let unread_rooms = all.iter().filter(|x| ctx.is_unread(&x.r)).count() as u32;
        let invites = if cfg.auto_accept_invites {
            0
        } else {
            all.iter().filter(|x| x.r.membership == Membership::Invite).count() as u32
        };
        let mut manual_left: HashSet<&str> = ctx.manual.clone();
        let mut total: u32 = 0;
        for x in &all {
            total += x.r.notification_count;
            manual_left.remove(x.r.id.as_str());
        }
        total += manual_left.len() as u32;

        let archived = all
            .iter()
            .filter(|x| effectively_archived(&x.r, st(x), cfg, now_ms))
            .count() as u32;
        let mut folders: Vec<String> = cfg.folders.values().cloned().collect();
        folders.sort();
        folders.dedup();
        let child_ids: HashSet<&str> = all
            .iter()
            .filter(|x| x.r.is_space)
            .flat_map(|x| x.r.space_children.iter().map(String::as_str))
            .collect();
        let mut top: Vec<&Row> =
            all.iter().copied().filter(|x| x.r.is_space && !child_ids.contains(x.r.id.as_str())).collect();
        top.sort_by_cached_key(|x| (display_name(&x.r).to_lowercase(), x.r.id.clone()));
        let top_level_spaces = top.iter().map(|x| x.r.id.clone()).collect();
        ChatListState {
            rev: self.rev,
            sections,
            counts: Counts { unread_rooms, invites, total_notifications: total, archived },
            folders,
            top_level_spaces,
        }
    }
}

// ───────────────────────────── feed and JSON ─────────────────────────────

/// models.dart `fromJson`: a row carrying any `merged_*` unread key was merged
/// by the core; its merged values replace the raw counts and the row is
/// authoritative (`unread_merged`).
fn apply_merged_unread(r: &mut RowInput, v: &serde_json::Value) {
    let n = v.get("merged_notification_count").and_then(|x| x.as_u64());
    let u = v.get("merged_unread_count").and_then(|x| x.as_u64());
    let h = v.get("merged_has_new_messages").and_then(|x| x.as_bool());
    if n.is_none() && u.is_none() && h.is_none() {
        return;
    }
    r.unread_merged = true;
    if let Some(n) = n {
        r.notification_count = n as u32;
    }
    if let Some(u) = u {
        r.unread_count = u as u32;
    }
    if let Some(h) = h {
        r.has_new_messages = h;
    }
}

// START_FEED_CHAT_LIST_ROWS
/// purpose: The one place a tick's row JSON enters the model. Each row (the
///   JSON `room_to_json` / `joined_room_json_async` emit, unknown keys
///   ignored) is deserialized into a [`RowInput`]; a row that does not
///   deserialize (not an object, no string `id`, a key of the wrong type) is
///   skipped and counted, the rest of the tick still applies. Then ONE
///   `apply_tick(rows, full)` runs.
/// input: the model, the tick's rows array, `full` (snapshot, not a batch).
/// output: how many rows were skipped.
/// sideEffects: mutates the model; bumps `rev` only when the list changed.
// END_FEED_CHAT_LIST_ROWS
pub fn feed_rows(model: &mut ChatListModel, rows: &[serde_json::Value], full: bool) -> usize {
    let mut skipped = 0usize;
    let mut parsed: Vec<RowInput> = Vec::with_capacity(rows.len());
    for v in rows {
        match serde_json::from_value::<RowInput>(v.clone()) {
            Ok(mut r) if !r.id.is_empty() => {
                apply_merged_unread(&mut r, v);
                parsed.push(r);
            }
            _ => skipped += 1,
        }
    }
    model.apply_tick(parsed, full);
    skipped
}

// START_LAST_ANSWER
/// purpose: The last chat-list answer of an account, handed out again while it
///   still holds: the same config, the same model `rev`, and young enough for
///   the parts that move with the clock (the inactive and archive thresholds,
///   counted in days).
// END_LAST_ANSWER
pub struct LastAnswer {
    pub cfg: String,
    pub rev: u64,
    pub at_ms: i64,
    pub json: std::sync::Arc<str>,
}

impl LastAnswer {
    /// How far the clock may move before an unchanged model is read again.
    pub const MAX_AGE_MS: i64 = 60_000;

    pub fn holds(&self, cfg: &str, rev: u64, now_ms: i64) -> bool {
        self.cfg == cfg && self.rev == rev && (0..Self::MAX_AGE_MS).contains(&(now_ms - self.at_ms))
    }
}

// START_CHAT_LIST_STATE_JSON
/// purpose: The model's state as the JSON the FFI and the console return.
///   `cfg_json` is a [`ChatListConfig`] (every key optional; an empty string
///   is the default config).
/// input: the model, the config JSON, now in ms since the epoch.
/// output: `{"ok":true,"rev":N,"state":{...}}`, or `{"ok":false,"error":"..."}`
///   when the config does not parse.
/// sideEffects: none.
// END_CHAT_LIST_STATE_JSON
pub fn chat_list_state_json(model: &ChatListModel, cfg_json: &str, now_ms: i64) -> String {
    let cfg: ChatListConfig = if cfg_json.trim().is_empty() {
        ChatListConfig::default()
    } else {
        match serde_json::from_str(cfg_json) {
            Ok(c) => c,
            Err(e) => {
                return serde_json::json!({"ok": false, "error": format!("bad chat list config: {e}")})
                    .to_string();
            }
        }
    };
    let state = model.state(&cfg, cfg.now_ms.unwrap_or(now_ms));
    match serde_json::to_value(&state) {
        Ok(v) => serde_json::json!({"ok": true, "rev": state.rev, "state": v}).to_string(),
        Err(e) => serde_json::json!({"ok": false, "error": format!("state json: {e}")}).to_string(),
    }
}

// START_CHAT_LIST_COMPUTE_JSON
/// purpose: The chat list for a given set of rows, with no account behind it:
///   a fresh model is fed `rows_json` as a full snapshot and its state is
///   returned in the same JSON shape as [`chat_list_state_json`]. The same
///   rules as the stateful model, so a caller holding only a row list (a
///   widget test, a preview) gets the list the account would show.
/// input: `rows_json` an array of row objects (the keys `room_to_json` emits),
///   `own_user` the signed-in user id ("" = none), `cfg_json` a
///   [`ChatListConfig`], now in ms since the epoch.
/// output: `{"ok":true,"rev":N,"state":{...}}`, or `{"ok":false,"error":"..."}`
///   when the rows are not a JSON array or the config does not parse.
/// sideEffects: none.
// END_CHAT_LIST_COMPUTE_JSON
pub fn chat_list_compute_json(rows_json: &str, own_user: &str, cfg_json: &str, now_ms: i64) -> String {
    let rows: Vec<serde_json::Value> = match serde_json::from_str(rows_json) {
        Ok(r) => r,
        Err(e) => {
            return serde_json::json!({"ok": false, "error": format!("bad chat list rows: {e}")}).to_string();
        }
    };
    let own = if own_user.is_empty() { None } else { Some(own_user.to_owned()) };
    let mut model = ChatListModel::new(own);
    feed_rows(&mut model, &rows, true);
    chat_list_state_json(&model, cfg_json, now_ms)
}
