// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
// Kept: the typed API (`visible_ids`, `VisCtx::from_events`, `AutoPager`,
// `tag_visibility`, `VisCtx::own_user`) is exercised by tests_timeline_view.rs
// and tests_timeline_tag.rs only; the FFI goes through the `*_json` functions.
#![allow(dead_code)]
//! purpose: The pure timeline-view model. It decides which timeline events the
//!   user SEES and whether older history should be paged in automatically. Plain
//!   structs in, plain values out; no I/O, no clock, no matrix-sdk type. It ports
//!   `ChatController.filteredEvents` (lib/barechat/ui/chat_controller.dart:880-918)
//!   and the auto-paging stop in `_maybeAutoPageOlderHistory`
//!   (lib/barechat/ui/chat_view.dart:2058-2095).
//! intent: Close the bug class "pages made only of events the timeline does not
//!   draw make auto-paging run on, page after page": the visible/hidden decision
//!   and the paging decision now live in one place, next to the pager.
//! context: The event input uses the keys `room_json::raw_timeline_to_json`
//!   emits (`id`, `sender_id`, `body`, `message_type`, `event_type`, `redacted`,
//!   `content`, top-level `redacts`); unknown keys are ignored. `tag_visibility` / `tag_room_events` add the
//!   config-independent `"vis"` tag to the events the core returns.
//! NOT PORTED: `_maybeAutoPageOlderHistory`'s `events.isEmpty` early return
//!   (chat_view.dart:2063, "nothing loaded yet") needs the raw model size, which
//!   is not an argument of the decision; the caller keeps that check. Edit events
//!   (`m.replace`) are NOT hidden in the plain view: Dart folds them into their
//!   target before `filteredEvents` runs (models.dart `isEdited` doc), so the
//!   filter itself only drops superseded originals while searching.

use serde::Deserialize;
use std::collections::HashSet;

/// Hard bound on consecutive automatic pages that bring no new visible event.
/// Port of `kAutoPagesWithoutVisibleEvent` (chat_view.dart:2056).
pub const AUTO_PAGES_WITHOUT_VISIBLE_EVENT: u32 = 3;

/// Every setting `filteredEvents` reads.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct TimelineViewConfig {
    /// `SettingKeys.hideStateEvents` (chat_controller.dart:903).
    pub hide_state_events: bool,
    /// `SettingKeys.hideAccountEvents` (chat_controller.dart:911).
    pub hide_account_events: bool,
    /// `ChatController.ignoredUserIds` (chat_controller.dart:850-863, 892).
    pub ignored_users: Vec<String>,
    /// `ChatController.searchQuery`; empty = plain view (chat_controller.dart:888).
    pub search_query: String,
}

/// One timeline event, as the core already sends it to Dart.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct EventInput {
    pub id: String,
    pub sender_id: Option<String>,
    pub body: Option<String>,
    pub message_type: Option<String>,
    pub event_type: Option<String>,
    pub redacted: bool,
    pub content: Option<serde_json::Value>,
    /// Top-level `redacts` (BCEvent.fromJson merges it into content).
    pub redacts: Option<String>,
}

impl EventInput {
    fn et(&self) -> &str {
        self.event_type.as_deref().unwrap_or("")
    }
    fn relates_to(&self) -> Option<&serde_json::Value> {
        self.content.as_ref()?.get("m.relates_to").filter(|v| v.is_object())
    }
    fn rel_type(&self) -> Option<&str> {
        self.relates_to()?.get("rel_type")?.as_str()
    }
    /// models.dart:782 `isReaction`.
    pub fn is_reaction(&self) -> bool {
        match self.et() {
            "m.reaction" => true,
            "m.room.encrypted" => self.rel_type() == Some("m.annotation"),
            _ => false,
        }
    }
    /// models.dart:~773 `isRedaction`.
    pub fn is_redaction(&self) -> bool {
        self.et() == "m.room.redaction"
    }
    /// models.dart `redactsId`: content.redacts, else the top-level key.
    pub fn redacts_id(&self) -> Option<&str> {
        let c = self.content.as_ref().and_then(|c| c.get("redacts")).and_then(|r| r.as_str());
        c.or(self.redacts.as_deref()).filter(|s| !s.is_empty())
    }
    /// models.dart:725 `threadRelationRootId`.
    pub fn thread_root_id(&self) -> Option<&str> {
        if self.rel_type()? != "m.thread" {
            return None;
        }
        self.relates_to()?.get("event_id")?.as_str()
    }
    /// models.dart:887 `messageType` (a sticker with no msgtype is `m.sticker`).
    fn message_type_eff(&self) -> Option<&str> {
        match self.message_type.as_deref() {
            None | Some("") if self.et() == "m.sticker" => Some("m.sticker"),
            other => other,
        }
    }
    /// chat_controller.dart:4205 `isAccountEvent`.
    pub fn is_account_event(&self) -> bool {
        matches!(self.et(), "m.room.member" | "m.room.third_party_invite")
    }
    /// chat_controller.dart:4724 `isUnimportantStateEvent`.
    pub fn is_unimportant_state(&self) -> bool {
        let t = self.et();
        if !t.starts_with("m.room.") || t == "m.room.redaction" || t == "m.room.redacted" {
            return false;
        }
        self.body.as_deref().map_or(true, str::is_empty)
    }
    /// Target of an `m.replace` relation (chat_controller.dart:4737 `supersededByEdit`).
    fn replace_target(&self) -> Option<&str> {
        if self.rel_type()? != "m.replace" {
            return None;
        }
        self.relates_to()?.get("event_id")?.as_str()
    }
}

/// Why an event is (not) drawn.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Visibility {
    Shown,
    HiddenReaction,
    HiddenEdit,
    HiddenThreadReply,
    HiddenRedaction,
    HiddenState,
    HiddenOther,
}

/// Cross-event context of the filter.
#[derive(Debug, Clone, Default)]
pub struct VisCtx {
    /// Not read by the Dart filter; carried for the next step.
    pub own_user: String,
    /// Ids known to be reactions (`ChatController._reactionIds`), so a REDACTED
    /// reaction stays hidden (chat_controller.dart:486-489).
    pub reaction_ids: HashSet<String>,
    /// Ids superseded by a later `m.replace` among the events that survive the
    /// plain filters (`supersededByEdit`, used only while searching).
    pub superseded: HashSet<String>,
}

/// Reaction ids derivable from the events themselves: reaction events and the
/// targets of `unreact` redactions (chat_controller.dart:377-388
/// `_rememberReactions`; the persisted part of the set is the caller's).
pub fn reaction_ids_of(events: &[EventInput]) -> HashSet<String> {
    let mut ids = HashSet::new();
    for e in events {
        if e.is_reaction() {
            ids.insert(e.id.clone());
        }
        if e.is_redaction() {
            let unreact = e.content.as_ref().and_then(|c| c.get("reason")).and_then(|r| r.as_str()) == Some("unreact");
            if let (Some(t), true) = (e.redacts_id(), unreact) {
                ids.insert(t.to_owned());
            }
        }
    }
    ids
}

impl VisCtx {
    /// Builds the context the way `filteredEvents` implies: `superseded` is
    /// computed over the events left after the plain (non-search) filters.
    pub fn from_events(events: &[EventInput], cfg: &TimelineViewConfig, own_user: &str) -> VisCtx {
        VisCtx::from_events_with(events, cfg, own_user, HashSet::new())
    }

    /// `from_events` with reaction ids the caller remembers from other pages.
    fn from_events_with(events: &[EventInput], cfg: &TimelineViewConfig, own_user: &str, known_reactions: HashSet<String>) -> VisCtx {
        let mut reaction_ids = reaction_ids_of(events);
        reaction_ids.extend(known_reactions);
        let mut ctx = VisCtx { own_user: own_user.to_owned(), reaction_ids, superseded: HashSet::new() };
        let survivors: Vec<&EventInput> = events.iter().filter(|e| plain_stage(e, cfg, &ctx) == Visibility::Shown).collect();
        ctx.superseded = survivors.iter().filter_map(|e| e.replace_target().map(str::to_owned)).collect();
        ctx
    }
}

/// The config-independent class of one event: what kind of thing it is, before
/// any user toggle (`hide_state_events`, `hide_account_events`, ignored users,
/// search) is looked at. The core sends it to Dart as the event's `"vis"` key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EventClass {
    Shown,
    Reaction,
    Redaction,
    ThreadReply,
    /// A `m.room.*` state event with no body, other than a redaction.
    StateNoise,
    /// `m.room.member` / `m.room.third_party_invite`.
    Account,
}

impl EventClass {
    /// The wire tag of the `"vis"` key.
    pub fn tag(self) -> &'static str {
        match self {
            EventClass::Shown => "shown",
            EventClass::Reaction => "reaction",
            EventClass::Redaction => "redaction",
            EventClass::ThreadReply => "thread_reply",
            EventClass::StateNoise => "state_noise",
            EventClass::Account => "account",
        }
    }
}

/// Every decision of `filteredEvents` that does not depend on config, in the
/// Dart order: redaction, reaction (a redacted known reaction too), thread
/// reply, account event, unimportant state.
pub fn event_class(ev: &EventInput, ctx: &VisCtx) -> EventClass {
    if ev.is_redaction() {
        return EventClass::Redaction;
    }
    if ev.is_reaction() || (ev.redacted && ctx.reaction_ids.contains(&ev.id)) {
        return EventClass::Reaction;
    }
    if ev.thread_root_id().is_some() {
        return EventClass::ThreadReply;
    }
    class_below_thread(ev)
}

/// The class a thread reply has once the thread step is skipped (while searching).
fn class_below_thread(ev: &EventInput) -> EventClass {
    if ev.is_account_event() {
        EventClass::Account
    } else if ev.is_unimportant_state() {
        EventClass::StateNoise
    } else {
        EventClass::Shown
    }
}

/// Applies the config toggles of the plain (non-search) stage to a class.
fn apply_toggles(class: EventClass, ev: &EventInput, cfg: &TimelineViewConfig) -> Visibility {
    let class = match class {
        // :887-891 thread replies leave the main timeline (kept while searching).
        EventClass::ThreadReply if !cfg.search_query.is_empty() => class_below_thread(ev),
        c => c,
    };
    match class {
        EventClass::Redaction => return Visibility::HiddenRedaction,
        EventClass::Reaction => return Visibility::HiddenReaction,
        EventClass::ThreadReply => return Visibility::HiddenThreadReply,
        _ => {}
    }
    // :892-896 REQ-MOD-002 ignored senders.
    if let Some(s) = &ev.sender_id {
        if cfg.ignored_users.iter().any(|u| u == s) {
            return Visibility::HiddenOther;
        }
    }
    let hidden = match class {
        // :903-905 REQ-THEME-011.
        EventClass::StateNoise => cfg.hide_state_events,
        // :903-905 and :911-913 REQ-CHAT-057 (an account event may also be unimportant state).
        EventClass::Account => cfg.hide_account_events || (cfg.hide_state_events && ev.is_unimportant_state()),
        _ => false,
    };
    if hidden { Visibility::HiddenState } else { Visibility::Shown }
}

/// Everything `filteredEvents` applies before the search step.
fn plain_stage(ev: &EventInput, cfg: &TimelineViewConfig, ctx: &VisCtx) -> Visibility {
    apply_toggles(event_class(ev, ctx), ev, cfg)
}

/// Whether [ev] is drawn, and if not why. Port of `filteredEvents`
/// (chat_controller.dart:880-918) plus `filterSearchResults`
/// (chat_controller.dart:4753-4768) for a non-empty `search_query`.
pub fn visibility(ev: &EventInput, cfg: &TimelineViewConfig, ctx: &VisCtx) -> Visibility {
    let v = plain_stage(ev, cfg, ctx);
    if v != Visibility::Shown || cfg.search_query.is_empty() {
        return v;
    }
    // filterSearchResults: state (body == null) never matches (#1999).
    if ev.et().starts_with("m.room.") && ev.body.is_none() {
        return Visibility::HiddenState;
    }
    // #2524: the pre-edit original never matches.
    if ctx.superseded.contains(&ev.id) {
        return Visibility::HiddenEdit;
    }
    let q = cfg.search_query.to_lowercase();
    let body_match = ev.body.as_deref().map_or(false, |b| b.to_lowercase().contains(&q));
    let sender_match = ev.sender_id.as_deref().map_or(false, |s| s.to_lowercase().contains(&q));
    let is_message = ev.message_type_eff().map_or(false, |m| !m.is_empty()) && ev.et() != "m.reaction";
    if (body_match || sender_match) && is_message { Visibility::Shown } else { Visibility::HiddenOther }
}

/// Ids of the drawn events, in input order.
pub fn visible_ids(events: &[EventInput], cfg: &TimelineViewConfig, own_user: &str) -> Vec<String> {
    let ctx = VisCtx::from_events(events, cfg, own_user);
    events.iter().filter(|e| visibility(e, cfg, &ctx) == Visibility::Shown).map(|e| e.id.clone()).collect()
}

/// Why automatic paging stops.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StopReason {
    /// The server has nothing older (`!_ctrl.hasMore`, chat_view.dart:2063).
    NoMoreHistory,
    /// The list can scroll (`maxScrollExtent > 0`, :2072); scrolling pages on.
    CanScroll,
    /// `AUTO_PAGES_WITHOUT_VISIBLE_EVENT` pages in a row showed nothing new (:2081).
    NoVisibleProgress,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PageDecision {
    Fetch,
    Stop(StopReason),
}

/// Port of the decision in `_maybeAutoPageOlderHistory` (chat_view.dart:2063-2082).
/// `visible_before` is the visible count at the previous automatic page,
/// `visible_after` the current one; more visible events reset the budget (:2075-2080).
/// `pages_without_visible` is the counter before this decision. Checks run in the
/// Dart order: has_more, can_scroll, budget.
pub fn page_more(visible_before: usize, visible_after: usize, pages_without_visible: u32, can_scroll: bool, has_more: bool) -> PageDecision {
    if !has_more {
        return PageDecision::Stop(StopReason::NoMoreHistory);
    }
    if can_scroll {
        return PageDecision::Stop(StopReason::CanScroll);
    }
    let spent = if visible_after > visible_before { 0 } else { pages_without_visible };
    if spent >= AUTO_PAGES_WITHOUT_VISIBLE_EVENT {
        return PageDecision::Stop(StopReason::NoVisibleProgress);
    }
    PageDecision::Fetch
}

/// The state Dart keeps in `_autoPagesWithoutVisible` / `_autoPageVisibleBaseline`
/// (chat_view.dart:2058-2059).
#[derive(Debug, Clone, Default)]
pub struct AutoPager {
    pages_without_visible: u32,
    baseline: Option<usize>,
}

impl AutoPager {
    /// Decides, and on `Fetch` records the page (Dart :2082-2084). Dart's first
    /// baseline is -1; here it is 0, which is the same because the counter is 0
    /// on the first call.
    pub fn decide(&mut self, visible_now: usize, can_scroll: bool, has_more: bool) -> PageDecision {
        let before = self.baseline.unwrap_or(0);
        let d = page_more(before, visible_now, self.pages_without_visible, can_scroll, has_more);
        if d == PageDecision::Fetch {
            if visible_now > before {
                self.pages_without_visible = 0;
            }
            self.pages_without_visible += 1;
            self.baseline = Some(visible_now);
        }
        d
    }
}

/// Tags every event of a page with `"vis"` = `event_class(..).tag()`. A value
/// that does not deserialize into `EventInput` gets no tag. `known_reaction_ids`
/// are reaction ids seen on other pages, so a redacted reaction stays "reaction".
pub fn tag_visibility(events: &mut [serde_json::Value], known_reaction_ids: &HashSet<String>) {
    tag_visibility_collect(events, known_reaction_ids);
}

/// `tag_visibility`, returning the reaction ids found in this page.
fn tag_visibility_collect(events: &mut [serde_json::Value], known: &HashSet<String>) -> HashSet<String> {
    let inputs: Vec<Option<EventInput>> = events.iter().map(|v| serde_json::from_value::<EventInput>(v.clone()).ok()).collect();
    let page: Vec<EventInput> = inputs.iter().flatten().cloned().collect();
    let mut ctx = VisCtx { reaction_ids: reaction_ids_of(&page), ..VisCtx::default() };
    let page_ids = ctx.reaction_ids.clone();
    ctx.reaction_ids.extend(known.iter().cloned());
    for (v, inp) in events.iter_mut().zip(inputs.iter()) {
        if let (Some(inp), Some(o)) = (inp, v.as_object_mut()) {
            o.insert("vis".to_owned(), serde_json::json!(event_class(inp, &ctx).tag()));
        }
    }
    page_ids
}

/// Most reaction ids kept per room in `AccountState::room_reaction_ids`.
pub const MAX_REACTION_IDS_PER_ROOM: usize = 5000;

/// Tags a page of `room_id` using the room's remembered reaction ids, then
/// remembers the page's own. The lock is never held across anything slow.
pub(crate) fn tag_room_events(state: &crate::AccountState, room_id: &str, events: &mut [serde_json::Value]) {
    let known = {
        let m = state.room_reaction_ids.lock().unwrap_or_else(|e| e.into_inner());
        m.get(room_id).cloned().unwrap_or_default()
    };
    let page_ids = tag_visibility_collect(events, &known);
    if page_ids.is_empty() {
        return;
    }
    let mut m = state.room_reaction_ids.lock().unwrap_or_else(|e| e.into_inner());
    let set = m.entry(room_id.to_owned()).or_default();
    set.extend(page_ids.iter().cloned());
    if set.len() > MAX_REACTION_IDS_PER_ROOM {
        // keep this page's ids, fill the rest from the old ones
        let old: Vec<String> = set.iter().filter(|i| !page_ids.contains(*i)).cloned().collect();
        let room = MAX_REACTION_IDS_PER_ROOM.saturating_sub(page_ids.len());
        *set = page_ids.into_iter().chain(old.into_iter().take(room)).collect();
    }
}

fn error_json(msg: impl std::fmt::Display) -> String {
    serde_json::json!({"error": msg.to_string()}).to_string()
}

/// `visible_ids` over JSON: `events_json` an array of event objects (the keys of
/// `EventInput`), `config_json` a `TimelineViewConfig` (every key optional, empty
/// string = default). Returns a JSON array of the visible ids in input order, or
/// `{"error": "..."}` on bad JSON.
pub fn visible_ids_json(events_json: &str, config_json: &str, own_user: &str) -> String {
    let events: Vec<EventInput> = match serde_json::from_str(events_json) {
        Ok(v) => v,
        Err(e) => return error_json(format!("events_json: {e}")),
    };
    let jc: JsonConfig = if config_json.trim().is_empty() {
        JsonConfig::default()
    } else {
        match serde_json::from_str(config_json) {
            Ok(v) => v,
            Err(e) => return error_json(format!("config_json: {e}")),
        }
    };
    let ctx = VisCtx::from_events_with(&events, &jc.cfg, own_user, jc.known_reaction_ids.into_iter().collect());
    let ids: Vec<&str> = events.iter().filter(|e| visibility(e, &jc.cfg, &ctx) == Visibility::Shown).map(|e| e.id.as_str()).collect();
    serde_json::to_string(&ids).unwrap_or_else(error_json)
}

/// The JSON config: a `TimelineViewConfig` plus `known_reaction_ids`, the reaction
/// ids the caller remembers from other pages (so a redacted reaction stays hidden).
#[derive(Default, Deserialize)]
#[serde(default)]
struct JsonConfig {
    #[serde(flatten)]
    cfg: TimelineViewConfig,
    known_reaction_ids: Vec<String>,
}

#[derive(Deserialize)]
struct PageMoreInput {
    visible_before: usize,
    visible_after: usize,
    pages_without_visible: u32,
    can_scroll: bool,
    has_more: bool,
}

/// `page_more` over JSON. Input `{visible_before, visible_after,
/// pages_without_visible, can_scroll, has_more}`; output `{"page": bool, "stop":
/// "no_more_history" | "can_scroll" | "no_visible" | null}`, or `{"error": ".."}`.
pub fn page_more_json(input_json: &str) -> String {
    let i: PageMoreInput = match serde_json::from_str(input_json) {
        Ok(v) => v,
        Err(e) => return error_json(format!("input_json: {e}")),
    };
    let (page, stop) = match page_more(i.visible_before, i.visible_after, i.pages_without_visible, i.can_scroll, i.has_more) {
        PageDecision::Fetch => (true, None),
        PageDecision::Stop(StopReason::NoMoreHistory) => (false, Some("no_more_history")),
        PageDecision::Stop(StopReason::CanScroll) => (false, Some("can_scroll")),
        PageDecision::Stop(StopReason::NoVisibleProgress) => (false, Some("no_visible")),
    };
    serde_json::json!({"page": page, "stop": stop}).to_string()
}

// START_BARECHAT_TIMELINE_VISIBLE_IDS
/// purpose: Which timeline events the user sees, decided by the core.
/// input: `events_json` array of events (id, sender_id, body, message_type,
///   event_type, redacted, content, redacts), `config_json` a TimelineViewConfig
///   (every key optional), `own_user` the signed-in user id.
/// output: JSON array of visible ids in input order, or `{"error":"..."}`.
/// sideEffects: none.
// END_BARECHAT_TIMELINE_VISIBLE_IDS
#[unsafe(no_mangle)]
pub extern "C" fn barechat_timeline_visible_ids(
    events_json: *const std::os::raw::c_char,
    config_json: *const std::os::raw::c_char,
    own_user: *const std::os::raw::c_char,
) -> *mut std::os::raw::c_char {
    let events = ffi_core::cstr_arg!(events_json).to_owned();
    let cfg = ffi_core::cstr_arg!(config_json).to_owned();
    let own = ffi_core::cstr_arg!(own_user).to_owned();
    ffi_core::to_c_string(&visible_ids_json(&events, &cfg, &own))
}

// START_BARECHAT_TIMELINE_PAGE_MORE
/// purpose: Whether the timeline pages older history in automatically.
/// input: `input_json` `{visible_before, visible_after, pages_without_visible,
///   can_scroll, has_more}`.
/// output: `{"page":bool,"stop":"no_more_history"|"can_scroll"|"no_visible"|null}`
///   or `{"error":"..."}`.
/// sideEffects: none.
// END_BARECHAT_TIMELINE_PAGE_MORE
#[unsafe(no_mangle)]
pub extern "C" fn barechat_timeline_page_more(input_json: *const std::os::raw::c_char) -> *mut std::os::raw::c_char {
    let input = ffi_core::cstr_arg!(input_json).to_owned();
    ffi_core::to_c_string(&page_more_json(&input))
}
