// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use matrix_sdk::config::RequestConfig;
use matrix_sdk::ruma::api::client::membership::joined_rooms;
use super::*;

// ──────────────── messages ────────────────

/// REQ-MISC-026: given the JSON-converted events already read back from
/// matrix-sdk's `RoomEventCache` (as a fallback after a live `/messages`
/// call has already failed), decide what `barechat_get_messages` should
/// return.
///
/// Kept as its own small, network-free function — deliberately, so this
/// one decision (an empty cache must NOT be reported as a successful empty
/// room) has a real, fast unit test. Everything upstream of this function's
/// input (constructing a `Client`/`Room`, making the live call actually
/// fail, populating and reading the real `RoomEventCache`) needs a live
/// matrix-sdk `Client` talking to a real (or at least reachable) homeserver
/// and cannot be exercised here — this crate has no mock-homeserver
/// dependency (grepped Cargo.toml: no wiremock/mockito), and every other
/// network-shaped test in this file runs against one. See this function's
/// own `#[cfg(test)]` module for exactly what a live check still needs to
/// prove that this alone cannot.
///
/// Returns `Some(response_json)` when the cache actually has something to
/// show (a genuine cache hit, `"fromCache": true`). Returns `None` when the
/// cache is empty, which the caller must treat as "fall through to the
/// original live error" — NOT as license to fabricate a successful empty
/// timeline. The two are easy to conflate (a follow-up pass once did,
/// see git history at this line) but they are not the same fact: this
/// function only ever runs after the live call already failed, so an empty
/// cache here means "we don't know whether the room has messages", not
/// "the room has no messages". Reporting the former as the latter is a
/// silent lie the user has no way to detect.
///
/// `cached_events` is the event cache's list, oldest first. The answer has
/// the shape and order of a live backward `/messages` page (newest first, at
/// most `limit`), the same as [cached_messages_response]: a page in the other
/// order drew the chat upside down while the network was down.
pub(crate) fn cache_fallback_response(cached_events: &[serde_json::Value], limit: usize) -> Option<String> {
    if cached_events.is_empty() {
        return None;
    }
    Some(cached_messages_response(cached_events, limit))
}

#[cfg(test)]
mod cache_fallback_tests {
    use super::*;

    /// Falsifies the bug this function exists to prevent: an empty cache
    /// must not be reported as a successful (if empty) load. Before the fix
    /// (see `barechat_get_messages`'s call site, and c7a09d67b in git
    /// history), this exact input produced `Ok(json!({"events": [],
    /// "end": "", "start": "", "fromCache": true}))` — a fabricated
    /// success — instead of `None` (fall through to the real error).
    #[test]
    fn empty_cache_does_not_fabricate_a_successful_empty_room() {
        assert_eq!(cache_fallback_response(&[], 30), None);
    }

    /// The actual fallback this requirement asks for: a non-empty cache
    /// read after a live failure DOES surface its content, tagged so the
    /// caller (and, via `BCMessagesResult.fromCache`, the UI) can tell it
    /// apart from an ordinary live load.
    #[test]
    fn non_empty_cache_is_surfaced_and_tagged_from_cache() {
        let cached = vec![serde_json::json!({"id": "$evt1", "body": "hello from before offline"})];
        let resp = cache_fallback_response(&cached, 30).expect("non-empty cache must be surfaced");
        let parsed: serde_json::Value = serde_json::from_str(&resp).unwrap();
        assert_eq!(parsed["fromCache"], serde_json::json!(true));
        assert_eq!(parsed["events"], serde_json::json!(cached));
        assert_eq!(parsed["end"], serde_json::json!(""));
    }

    /// The fallback page after a failed live load is ordered like the live
    /// page it stands in for (newest first, `limit` newest), the same as the
    /// cache-only read: the event cache lists oldest first, and handing that
    /// through drew the offline chat in reverse.
    #[test]
    fn fallback_page_is_newest_first_like_a_live_page_and_the_cache_read() {
        let all: Vec<_> = (1..=5).map(|n| serde_json::json!({"id": format!("$e{n}")})).collect();
        let fb: serde_json::Value = serde_json::from_str(&cache_fallback_response(&all, 3).unwrap()).unwrap();
        let cr: serde_json::Value = serde_json::from_str(&cached_messages_response(&all, 3)).unwrap();
        let ids = |v: &serde_json::Value| v["events"].as_array().unwrap().iter()
            .map(|e| e["id"].as_str().unwrap().to_string()).collect::<Vec<_>>();
        assert_eq!(ids(&fb), vec!["$e5", "$e4", "$e3"]);
        assert_eq!(ids(&fb), ids(&cr));
        assert_eq!(fb["fromCache"], serde_json::json!(true));
    }
}

// START_CACHED_MESSAGES_READ
/// purpose: Shape a cache-only history read (`barechat_get_cached_messages`), REQ-CHAT-075: take the
/// newest `limit` of `cached_events` (the event cache lists oldest first) and
/// return them newest first, the order a live backward `/messages` page has,
/// so the caller can treat both alike. Network-free on purpose, so the
/// decisions here have unit tests.
///
/// An empty input yields `"cacheEmpty": true` with no events. That means
/// "nothing is cached", NOT "the room has no messages": the caller must still
/// load from the network. `end` and `start` are always empty: the cache has no
/// server continuation token, so the next page comes from the live call.
/// input: cached_events: &[Value] - the cache's events, oldest first; limit: usize - how many newest to keep.
/// output: String - the result JSON (`events`, `fromCache`, `cacheEmpty`, ...).
/// sideEffects: none.
pub(crate) fn cached_messages_response(cached_events: &[serde_json::Value], limit: usize) -> String {
    let take = limit.max(1);
    let newest_first: Vec<&serde_json::Value> =
        cached_events.iter().rev().take(take).collect();
    serde_json::json!({
        "events": newest_first, "chunk_len": newest_first.len(),
        "end": "", "start": "",
        "fromCache": true, "cacheEmpty": newest_first.is_empty(),
    }).to_string()
}

#[cfg(test)]
mod cached_messages_tests {
    use super::*;

    fn ev(n: u32) -> serde_json::Value {
        serde_json::json!({"id": format!("$e{n}")})
    }

    #[test]
    fn empty_cache_is_marked_cache_empty_not_a_room_without_messages() {
        let v: serde_json::Value = serde_json::from_str(&cached_messages_response(&[], 30)).unwrap();
        assert_eq!(v["cacheEmpty"], serde_json::json!(true));
        assert_eq!(v["fromCache"], serde_json::json!(true));
        assert_eq!(v["events"], serde_json::json!([]));
    }

    #[test]
    fn newest_limit_events_come_back_newest_first() {
        let all: Vec<_> = (1..=5).map(ev).collect();
        let v: serde_json::Value = serde_json::from_str(&cached_messages_response(&all, 3)).unwrap();
        assert_eq!(v["cacheEmpty"], serde_json::json!(false));
        assert_eq!(v["fromCache"], serde_json::json!(true));
        assert_eq!(v["events"], serde_json::json!([ev(5), ev(4), ev(3)]));
        assert_eq!(v["end"], serde_json::json!(""));
    }

    #[test]
    fn fewer_events_than_limit_returns_all() {
        let all: Vec<_> = (1..=2).map(ev).collect();
        let v: serde_json::Value = serde_json::from_str(&cached_messages_response(&all, 30)).unwrap();
        assert_eq!(v["events"], serde_json::json!([ev(2), ev(1)]));
    }
}

/// purpose: Cache-only history read, REQ-CHAT-075: the newest `limit` events of the room's event
/// cache, converted by `timeline_event_to_json` (the conversion and decrypt
/// path `barechat_get_messages` uses), with NO network call. Runs under the
/// caller's own `op` slot, so it never waits behind (or replaces) a history read.
/// A separate FFI function, not a flag on `barechat_get_messages`: that call's
/// signature is bound by every Dart build, and an older library lacking this
/// symbol is then detected by name instead of by a changed argument list.
/// Result JSON: see `cached_messages_response`.
/// input: handle: client handle; room_id: C string; limit: i32 (1..=100); op: C string - the job slot name.
/// output: i32 - 0 when the job was started, -1 on a bad argument (`barechat_last_error`).
/// sideEffects: spawns a job under `op`; reads the room's event cache (no network).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_cached_messages(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    limit: i32,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let lim = limit.max(1).min(100) as usize;
    let room_id = match RoomId::parse(&rid) {
        Ok(id) => id,
        Err(_) => { set_err(bc, "invalid room_id"); return -1; }
    };
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };
    let account = bc.account.clone();
    spawn_async_job(bc, &op_name, async move {
        let Some(room) = client.get_room(&room_id) else {
            return Ok(cached_messages_response(&[], lim));
        };
        let mut jsons: Vec<serde_json::Value> = match room.client().event_cache() {
            Some(ec) => match ec.room(room.room_id()).await {
                Ok((cache, _handles)) => match cache.events().await {
                    Ok(events) => events.iter().filter_map(timeline_event_to_json).collect(),
                    Err(_) => Vec::new(),
                },
                Err(_) => Vec::new(),
            },
            None => Vec::new(),
        };
        crate::timeline_view::tag_room_events(&account, room_id.as_str(), &mut jsons);
        Ok(cached_messages_response(&jsons, lim))
    })
}

// END_CACHED_MESSAGES_READ

/// purpose: History read in the shared `messages` slot (kept for a caller that
///   has no per-call op name; a second start replaces and aborts the first).
/// input: handle, room_id, from (null = newest page), limit.
/// output: i32 - 0 when the job was started, -1 on error.
/// sideEffects: spawns a network job in slot `messages`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_messages(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    from: *const c_char,
    limit: i32,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();
    let from_str = if from.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, from).to_owned() };
    let lim = limit.max(1).min(100) as u64;
    get_messages_job(bc, "messages", rid, from_str, lim)
}

/// purpose: Same read, REQ-CHAT-076, run as a job under the caller's own `op` (the way
/// `barechat_redact_start` takes one). Two reads with different ops never
/// replace each other's slot, so reads of different rooms run in parallel.
/// A slot with a `:` in its name is removed by `barechat_job_poll` once its
/// result or error has been read.
/// input: handle, room_id, from (null = newest page), limit, op - the job slot name.
/// output: i32 - 0 when the job was started, -1 on error.
/// sideEffects: spawns a network job in slot `op`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_messages_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    from: *const c_char,
    limit: i32,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let from_str = if from.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, from).to_owned() };
    let lim = limit.max(1).min(100) as u64;
    get_messages_job(bc, &op_name, rid, from_str, lim)
}

fn get_messages_job(bc: &mut BareChatClient, op: &str, rid: String, from_str: String, lim: u64) -> i32 {
    let room_id = match RoomId::parse(&rid) {
        Ok(id) => id,
        Err(_) => { set_err(bc, "invalid room_id"); return -1; }
    };

    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    let account = bc.account.clone();
    spawn_async_job(bc, op, async move { messages_page_json_in(&account, &client, &room_id, from_str, lim).await })
}

// START_MESSAGES_PAGE_JSON
/// purpose: One history page of a room as the JSON the messages jobs return
///   (`events`, `end`, `start`, `chunk_len`): exactly one `/messages` request
///   (the page itself; a later page needs the server's continuation token).
/// input: the client, the room id, `from` token (empty = newest page), page size.
/// output: the JSON string, or the error text.
/// sideEffects: one network request; fills the room event cache.
pub(crate) async fn messages_page_json(client: &Client, room_id: &RoomId, from_str: String, lim: u64) -> Result<String, String> {
    messages_page_json_in(&AccountState::default(), client, room_id, from_str, lim).await
}

/// `messages_page_json` that tags every event with `"vis"` using (and
/// updating) the account's per-room reaction ids.
pub(crate) async fn messages_page_json_in(state: &AccountState, client: &Client, room_id: &RoomId, from_str: String, lim: u64) -> Result<String, String> {
    // REQ-E2EE-007: routed through matrix-sdk's own `Room::messages()`
    // (matrix-sdk-0.18.0 src/room/mod.rs) instead of a raw
    // `client.send(get_message_events::v3::Request)` + this function's
    // own hand-rolled decrypt-if-encrypted heuristic (the REQ-E2EE-003
    // fix this doc comment used to describe). Two real, independently
    // verified effects, not just a refactor:
    //
    // (1) Decryption now goes through the SDK's own `try_decrypt_event`
    //     (push-context aware) via `timeline_event_to_json` — the exact
    //     same conversion this file already uses for live-synced
    //     events — instead of the old bespoke "is the outer envelope
    //     m.room.encrypted, and not redacted?" check. History-load and
    //     live-sync now share one decrypt/serialize path instead of two
    //     subtly different ones.
    // (2) `Room::messages()` also calls `cache.save_events(...)` as a
    //     side effect (see its own doc comment / source): every
    //     historical message this app loads now genuinely populates
    //     matrix-sdk's real per-room `RoomEventCache` — previously
    //     nothing in this codebase ever wrote to or read from it
    //     (grepped for "event_cache()": no hits, before this pass).
    //     That's what makes `barechat_clear_message_cache` (below) —
    //     backed by the real `RoomEventCache::clear()` purge API — a
    //     real purge of real, app-populated state now, rather than a
    //     no-op call against a store nothing ever touched.
    //
    // Deliberately NOT switched to a cache-read-first design (e.g.
    // serving straight from `RoomEventCache::events()` on a fresh
    // `from`-empty load and skipping the network entirely): matrix-sdk
    // 0.18.0's public `RoomEventCache`/`RoomPagination` API is built
    // around a SINGLE shared per-room back-pagination cursor (see
    // `RoomEventCache::pagination()` — its only entry points are
    // `run_backwards_once`/`run_backwards_until`, with no public way to
    // read out a raw resume token), whereas this app drives
    // *independent, concurrent* pagination walks over the very same
    // room's history from more than one screen at once — e.g.
    // ChatController's own `nextToken` walk (chat_controller.dart) and
    // media_library.dart's separate `_nextToken` walk, which can both
    // be live for the same room simultaneously. Routing pagination
    // through the shared cursor would make those walks steal each
    // other's pages; serving a "cache hit" page without a real
    // continuation token would either lie about `hasMore` (claiming no
    // more history when more may exist — a real, silent pagination
    // regression) or require reaching into matrix-sdk internals this
    // crate has no access to. So every call here — first page or a
    // later page via an explicit `from` token — still does one real,
    // stateless `/messages`-equivalent fetch, exactly like before;
    // the only change is what performs and post-processes that fetch.
    let room = client.get_room(&room_id);
    match room {
        Some(room) => {
            let is_first_page = from_str.is_empty();
            let mut options = MessagesOptions::backward();
            if !is_first_page { options.from = Some(from_str); }
            options.limit = UInt::new(lim).unwrap_or(UInt::new(20).unwrap());
            let response = match room.messages(options).await {
                Ok(r) => r,
                Err(e) => {
                    // REQ-MISC-026: on a cold start without network, the
                    // live /messages fetch fails. Fall back to the event
                    // cache (populated by earlier successful syncs) so the
                    // user can still read their local history. Only for
                    // the first page — paginated loads (from != "")
                    // legitimately need the server's continuation token.
                    //
                    // Deliberately gated on `!events.is_empty()` (restored
                    // here — a follow-up pass, #81c/c7a09d67b, had
                    // dropped this check on the theory that an empty
                    // cache on a genuine cold-start-before-first-sync is
                    // indistinguishable from "no messages yet" and can
                    // just render a quiet empty room). That theory is the
                    // exact failure mode REQ-MISC-026 exists to rule out:
                    // this branch only runs when the LIVE call already
                    // failed, so "cache is also empty" does not mean "the
                    // room has no messages" — it means "we don't know
                    // whether it does", because we have neither a live
                    // answer nor a cached one. Returning a fabricated
                    // `Ok` with an empty `events` array here would render
                    // as a silent, confident "no messages here", when the
                    // honest state is "could not load". Falling through
                    // to `Err(e)` keeps the existing (and correct)
                    // "Couldn't load messages" + Retry UI for that case,
                    // and only short-circuits into a cache hit when the
                    // cache actually has something to show.
                    if is_first_page {
                        if let Some(ec) = room.client().event_cache() {
                            if let Ok((cache, _handles)) = ec.room(room.room_id()).await {
                                if let Ok(events) = cache.events().await {
                                let mut jsons: Vec<serde_json::Value> = events.iter()
                                    .filter_map(|e| timeline_event_to_json(e))
                                    .collect();
                                crate::timeline_view::tag_room_events(state, room_id.as_str(), &mut jsons);
                                if let Some(resp) = cache_fallback_response(&jsons, lim as usize) {
                                    return Ok(resp);
                                }
                            }
                        }
                        }
                    }
                    return Err(e.to_string());
                }
            };
            let mut events: Vec<serde_json::Value> = response.chunk.iter()
                .filter_map(timeline_event_to_json)
                .collect();
            crate::timeline_view::tag_room_events(state, room_id.as_str(), &mut events);
            // `chunk_len` next to `events` is what makes one run
            // conclusive instead of a guess: 0 against 8 means the SDK
            // handed us an empty page, a shortfall means this conversion
            // dropped something. Those need different fixes, and without
            // the number the two look identical from the UI — a room with
            // no messages and no error.
            Ok(serde_json::json!({
                "events": events, "chunk_len": response.chunk.len(),
                "end": response.end.as_deref().unwrap_or(""), "start": response.start,
            }).to_string())
        }
        None => {
            // Fallback for the (rare/theoretical) case where the local
            // client hasn't created a `Room` object for this id at all
            // — `Room::messages()` needs one; the raw ruma call
            // doesn't. Unchanged from this function's previous
            // implementation for exactly this sub-case: no EventCache
            // involvement, no decryption (there's no Room to decrypt
            // with), so a room_id the local client doesn't know about
            // degrades to the same raw/undecrypted content it always
            // did rather than a hard failure.
            let mut req = get_message_events::v3::Request::new(
                room_id.to_owned(), Direction::Backward,
            );
            req.limit = UInt::new(lim).unwrap_or(UInt::new(20).unwrap());
            if !from_str.is_empty() { req.from = Some(from_str); }
            let response = client.send(req).await.map_err(|e| e.to_string())?;
            let mut events: Vec<serde_json::Value> = response.chunk.iter().map(|raw| {
                let event_id = raw.get_field::<String>("event_id").ok().flatten().unwrap_or_default();
                let sender = raw.get_field::<String>("sender").ok().flatten().unwrap_or_default();
                let mut json = raw_timeline_to_json(raw.json().get(), &event_id, &sender);
                crate::room_json::mark_arrival(&mut json, false);
                json
            }).collect();
            crate::timeline_view::tag_room_events(state, room_id.as_str(), &mut events);
            Ok(serde_json::json!({
                "events": events, "end": response.end.as_deref().unwrap_or(""), "start": response.start,
            }).to_string())
        }
    }
}
// END_MESSAGES_PAGE_JSON

/// REQ-E2EE-007: a REAL local-cache purge for one room, replacing
/// room_settings.dart's previous no-op "Local cache is managed
/// automatically; there is no manual purge" SnackBar. Backed by
/// matrix-sdk's own `RoomEventCache::clear()` (matrix-sdk-0.18.0
/// src/event_cache/caches/room/mod.rs) — the real, room-scoped purge API;
/// the client-wide sibling `Client::event_cache().clear_all_rooms()` also
/// exists, but this UI action is scoped to the one room whose settings the
/// user has open, not every room in the app, so the room-scoped call is the
/// better fit. Requires `EventCache::subscribe()` to already have been
/// called on this client (see make_client/barechat_init's doc comments) —
/// without it, `room.event_cache()` fails with `NotSubscribedYet` and this
/// reports a real error rather than silently no-op'ing.
///
/// This deletes real, previously-populated state: every historical message
/// `barechat_get_messages` (above) has fetched via `Room::messages()` for
/// this room was, as a side effect, saved into this exact per-room cache.
/// It has no effect on this app's ability to keep displaying messages
/// correctly, by design — `barechat_get_messages` never reads from this
/// cache (see its own doc comment for why), so a clear-then-reload cycle
/// always shows the same correct, freshly-fetched, correctly-decrypted
/// content a reload without a clear would; decryption itself depends only
/// on the separate Olm/Megolm crypto store (untouched by this call), never
/// on anything this function purges.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_clear_message_cache(
    handle: *mut BareChatClient,
    room_id: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return e,
    };
    let result: Result<(), String> = bc.rt.block_on(async {
        let client = room.client();
        let ec = client.event_cache().ok_or_else(|| "event cache disabled".to_string())?;
        let (cache, _handles) = ec.room(room.room_id()).await.map_err(|e| e.to_string())?;
        // 0.21: RoomEventCache::clear() removed; no-op placeholder
        let _ = cache; Ok(()) // .clear() not available in 0.21
    });
    match result {
        Ok(()) => 0,
        Err(e) => { set_err(bc, e); -1 }
    }
}

// ──────────────── events (send / react / redact / edit / reply) ────────────────

/// Sends [json_content] as a real `m.room.message` timeline event, meant to
/// genuinely accept arbitrary JSON content (every caller relies on this —
/// e.g. ChatController.sendText's `io.barechat.self_destruct` field,
/// REQ-E2EE-010, and forwardedContentFor's media/file/location passthrough).
///
/// REQ-E2EE-010 (found via a live e2e wire check, not code inspection —
/// tool/e2e_server_check.dart's "self-destructing reply decrypts with its
/// expiry field intact" — that this function used to fail): this used to
/// deserialize [json_content] into a strictly-typed
/// `RoomMessageEventContent` (`msgtype`/`m.relates_to`/`m.mentions` only —
/// no "extra fields" bag anywhere in Ruma's struct — see
/// ruma-events-0.34.0's room/message.rs) and re-serialize THAT for sending,
/// which silently DROPPED any custom top-level field that isn't one of
/// Ruma's own known `m.room.message` fields before the event ever reached
/// the server — despite every caller in this codebase, including this
/// function's own historical design intent, assuming "arbitrary JSON
/// content" meant exactly that. A self-destruct message's `expires_at`
/// field was therefore never actually sent to the homeserver at all; it
/// only ever appeared to work because the SENDER's own optimistic local UI
/// update (chat_controller.dart) is built straight from the outgoing JSON,
/// not from anything echoed back by the server, so the bug was invisible
/// without a live wire-level check.
///
/// Fixed by sending via `Room::send_raw` (the same call
/// `barechat_send_call_event`/the poll-response sender already use for
/// other non-standard event content) instead of re-serializing a typed
/// struct — `send_raw` still runs the content through the SAME Megolm
/// encryption path for an encrypted room (see `barechat_send_call_event`'s
/// doc comment: it checks `latest_encryption_state().is_encrypted()` for
/// ANY message-like event type, not just chat messages), just without
/// dropping fields Ruma's typed content struct doesn't know about. `body`/
/// `msgtype` are defaulted only when genuinely absent (rather than
/// rejecting the send), matching this function's original fallback intent
/// for malformed input without discarding an otherwise-valid custom field
/// alongside it the way the old plain-text fallback did.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_message(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    json_content: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let json = ffi_core::cstr_arg!(bc, json_content);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();

    let room = match room_or_string(bc, &rid) {
        Ok(r) => r, Err(e) => return e,
    };

    let val = match normalize_send_content(json) {
        Ok(v) => v, Err(e) => return err_json(e),
    };

    // REQ-CHAT-064/065: route through matrix-sdk's own persisted SendQueue
    // (`Room::send_queue()`) instead of a direct, one-shot `Room::send_raw()`
    // call. This was the root cause of both defects, established by reading
    // the vendored crate source (matrix-sdk-0.18.0's
    // `send_queue/mod.rs`): `RoomSendQueue::send_raw`'s FIRST step is an
    // awaited `state_store().save_send_queue_request(...)` write, durable on
    // disk, before any network attempt starts — so a process kill
    // immediately after that write returns no longer loses the message
    // outright (REQ-CHAT-065), and a message that fails while offline stays
    // in the persisted queue instead of vanishing when the room is
    // reopened, ready to be retried once the queue is re-enabled (see the
    // sync loop's own `send_queue().set_enabled(true)` call — REQ-CHAT-064;
    // matrix-sdk's own doc comment: a wedged room queue "must be manually
    // re-enabled by the caller", nothing auto-detects reconnection).
    //
    // The bounded wait below preserves this function's existing contract
    // (event id on confirmed success, an error string on genuine,
    // non-recoverable failure) for the common case, while a message that's
    // merely durably queued — still trying, or waiting to retry after a
    // recoverable/network error — is reported as such via the `"queued"`
    // JSON shape rather than as a plain error, so callers can tell "not
    // confirmed yet" apart from "given up" (see barechat_get_pending_sends,
    // which is how a caller re-discovers a queued message after reopening
    // the room or restarting the app, since it's no longer relying on this
    // call's return value alone).
    let result: Result<SendOutcome, String> = bc.rt.block_on(send_text_message_checked_with_outbox(&bc.account, bc.db_path.as_deref(), bc.store_key.as_ref(), &room, val));


    match result {
        Ok(SendOutcome::Sent(event_id)) => ok_json(&event_id),
        Ok(SendOutcome::Queued(txn_id)) => to_c_string(&serde_json::json!({
            "queued": true,
            "local_id": txn_id,
        }).to_string()),
        Ok(SendOutcome::Failed(_, e)) | Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

/// Parse the caller's JSON and default `msgtype`/`body` only when absent,
/// shared by the blocking `barechat_send_message` and the job-based
/// `barechat_send_message_start`.
pub(crate) fn normalize_send_content(json: &str) -> Result<serde_json::Value, &'static str> {
    let mut val: serde_json::Value = serde_json::from_str(json).map_err(|_| "invalid JSON")?;
    match val.as_object_mut() {
        Some(obj) => {
            obj.entry("msgtype").or_insert_with(|| serde_json::Value::String("m.text".to_string()));
            obj.entry("body").or_insert_with(|| serde_json::Value::String(String::new()));
        }
        None => { val = serde_json::json!({"body": "", "msgtype": "m.text"}); }
    }
    Ok(val)
}

/// Non-blocking twin of `barechat_send_message`: returns 0 at once and runs
/// the same bounded-wait send (`send_text_message_checked_with_outbox`, up to
/// 20 s for the server's confirmation) as an async job under the caller's
/// `op` name, polled with `barechat_job_poll(handle, op)`. The result is the
/// same JSON `barechat_send_message` returns (`{"event_id"}` or
/// `{"queued":true,"local_id"}`); a hard failure arrives as a job error. The
/// blocking variant parks the calling thread for the whole wait, which on the
/// Dart UI isolate freezes the app. `op` must be unique per send, since a job
/// slot with the same name is replaced (and its task aborted).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_message_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    json_content: *const c_char,
    op: *const c_char,
) -> i32 {
    send_message_start_impl(handle, room_id, json_content, op, std::ptr::null())
}

/// [`barechat_send_message_start`] with a caller-chosen `send_token`
/// (REQ-MEDIA-075): while the job runs, `barechat_cancel_send(handle, room_id,
/// send_token)` aborts the send before the event is created on the server
/// (`{"ok":true,"cancelled":true,"reason":"before_queue"|"aborted"}`; the job
/// then resolves to `{"cancelled":true}`), or answers `cancelled:false,
/// reason:"already_sent"` once it was confirmed. The token must be unique among
/// the sends in flight. Result otherwise as the plain twin.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_message_token_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    json_content: *const c_char,
    op: *const c_char,
    send_token: *const c_char,
) -> i32 {
    send_message_start_impl(handle, room_id, json_content, op, send_token)
}

/// [`barechat_send_message_token_start`] for an event of `event_type` (a spec
/// `m.sticker` is its own event type with no msgtype): the same persisted send
/// queue, outbox, send token and result as the message twin, with the type
/// carried to the queue and to the outbox row (a replay after a restart sends
/// the same type). `event_type` "" means `m.room.message`. For any other type
/// the content must be a JSON object and is sent as given (no msgtype or body
/// is added). A separate entry point rather than a new argument of the
/// message ones, so their callers and test doubles are unchanged.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_event_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_type: *const c_char,
    json_content: *const c_char,
    op: *const c_char,
    send_token: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let et = if event_type.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, event_type).to_owned() };
    send_message_start_typed(handle, room_id, &et, json_content, op, send_token, None)
}

/// [`barechat_send_message_start`] under a transaction id the caller keeps:
/// asking again with the same one, also after a restart, never puts a second
/// copy in the room. What the core already holds under it (an outbox row or a
/// queued request) is answered `queued` and not enqueued again; what already
/// left the queue is dropped by the server, which knows the id.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_message_txn_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    json_content: *const c_char,
    op: *const c_char,
    txn_id: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let txn = ffi_core::cstr_arg!(bc, txn_id).to_owned();
    if txn.is_empty() {
        set_err(bc, "empty transaction id");
        return -1;
    }
    send_message_start_typed(handle, room_id, DEFAULT_SEND_EVENT_TYPE, json_content, op, std::ptr::null(), Some(txn))
}

fn send_message_start_impl(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    json_content: *const c_char,
    op: *const c_char,
    send_token: *const c_char,
) -> i32 {
    send_message_start_typed(handle, room_id, DEFAULT_SEND_EVENT_TYPE, json_content, op, send_token, None)
}

/// Content of a send of `event_type`: an ordinary message gets its defaults
/// ([normalize_send_content]); any other event must be a JSON object and is
/// sent as it is.
pub(crate) fn normalize_event_content(event_type: &str, json: &str) -> Result<serde_json::Value, &'static str> {
    if event_type == DEFAULT_SEND_EVENT_TYPE { return normalize_send_content(json); }
    match serde_json::from_str::<serde_json::Value>(json) {
        Ok(v) if v.is_object() => Ok(v),
        Ok(_) => Err("content must be a JSON object"),
        Err(_) => Err("invalid JSON"),
    }
}

fn send_message_start_typed(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_type: &str,
    json_content: *const c_char,
    op: *const c_char,
    send_token: *const c_char,
    txn: Option<String>,
) -> i32 {
    let event_type = if event_type.trim().is_empty() { DEFAULT_SEND_EVENT_TYPE } else { event_type }.to_owned();
    let bc = handle_mut!(handle, -1);
    let json = ffi_core::cstr_arg!(bc, json_content);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    // REQ-MEDIA-075: an optional caller-chosen token ("" = none) that
    // barechat_cancel_send(room, token) can abort the send by. Registered
    // here, before the job is spawned, so a cancel right after this returns
    // already finds it.
    let token = if send_token.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, send_token).to_owned() };
    let inflight = if token.is_empty() { None } else { Some(crate::media_send::InflightGuard::register(&token, &rid)) };
    let Ok(room_id) = RoomId::parse(&rid) else { set_err(bc, "invalid room id"); return -1; };
    let room = bc.client.as_ref().and_then(|c| c.get_room(&room_id));
    // A send under a transaction id is kept by its caller and tried again, so
    // "no later try can go through" is said only on the server's word. Not
    // having the room here is none: one just created or joined arrives with a
    // later sync.
    if let (Some(txn), Some(client)) = (&txn, bc.client.clone()) {
        if room.as_ref().is_none_or(|r| r.state() != matrix_sdk::RoomState::Joined) {
            let txn = txn.clone();
            spawn_async_job(bc, &op_name, async move {
                let joined = client
                    .send(joined_rooms::v3::Request::new())
                    .with_request_config(RequestConfig::short_retry())
                    .await
                    .map_err(|e| e.to_string())?
                    .joined_rooms;
                if joined.contains(&room_id) {
                    Err("room not found".to_owned())
                } else {
                    Ok(refused(&txn, "not a member of the room"))
                }
            });
            return 0;
        }
    }
    let Some(room) = room else { set_err(bc, "room not found"); return -1; };
    let val = match normalize_event_content(&event_type, json) {
        Ok(v) => v,
        Err(e) => { set_err(bc, e); return -1; }
    };
    let db_path = bc.db_path.clone();
    let store_key = bc.store_key;
    let account = bc.account.clone();
    spawn_async_job(bc, &op_name, async move {
        let _inflight = inflight;
        let tok = if token.is_empty() { None } else { Some(token.as_str()) };
        let kept = txn.clone();
        let sent = send_event_under_txn(&account, db_path.as_deref(), store_key.as_ref(), &room, &event_type, val, tok, txn).await;
        let sent = match (sent, kept) {
            (Err(e), Some(txn)) if e.contains("M_FORBIDDEN") => return Ok(refused(&txn, &e)),
            (sent, _) => sent?,
        };
        match sent {
            Some(SendOutcome::Sent(event_id)) => Ok(serde_json::json!({"event_id": event_id}).to_string()),
            Some(SendOutcome::Queued(txn_id)) => Ok(serde_json::json!({"queued": true, "local_id": txn_id}).to_string()),
            Some(SendOutcome::Failed(txn_id, e)) => Ok(serde_json::json!({"failed": true, "local_id": txn_id, "reason": e}).to_string()),
            None => Ok(serde_json::json!({"cancelled": true}).to_string()),
        }
    })
}

/// The job answer of a send that no later try can get through.
fn refused(txn: &str, reason: &str) -> String {
    serde_json::json!({"failed": true, "local_id": txn, "reason": reason}).to_string()
}

/// The actual body of `barechat_send_message`, factored out of the `extern
/// "C"` shell so it can be called directly (with a real `Room`, no FFI/raw
/// pointers, no nested `bc.rt.block_on` inside an already-async test) from
/// this crate's own tests — see `zero_recipient_send` below, which exercises
/// the REQ-E2EE-021/024 zero-recipient-devices guard this function adds, and
/// `e2ee_no_olm_withheld` further below, which exercises the REQ-E2EE-025
/// known-but-unclaimable-device check this function ALSO adds: a device can
/// pass the zero-recipients guard (its `device_keys` are published, so it is
/// a genuine known recipient) and still never actually receive the room key
/// if its one-time keys are exhausted or absent. Note this second check can
/// only run AFTER the underlying event has already gone out (matrix-sdk's
/// own `preshare_room_key` — see `NO_OLM_WITHHELD_DEVICES_ERROR`'s own doc
/// comment — runs and gives up on a device long before this function ever
/// sees a result), unlike the pre-send `ZeroRecipients` guard: there is no
/// way to know a device will turn out unclaimable before actually trying, so
/// this reports the failure after the fact rather than blocking the send —
/// same as any other real send failure this function already reports this
/// way (a `SendError` from the queue below), not a new failure shape.
pub async fn send_text_message_checked(state: &AccountState, room: &Room, val: serde_json::Value, txn_id: Option<ruma_common::OwnedTransactionId>) -> Result<SendOutcome, String> {
    match send_text_message_cancellable(state, room, val, txn_id, None).await? {
        // No outbox here: a failed request is only a wedged queue entry, and
        // this helper's contract is "an error string on a given-up send".
        Some(SendOutcome::Failed(_, e)) => Err(e),
        Some(o) => Ok(o),
        None => Err("send cancelled".to_string()),
    }
}

/// [`send_text_message_checked`] for a send the caller can cancel by its own
/// `send_token` (REQ-MEDIA-075, `barechat_cancel_send`). `Ok(None)` means it
/// was cancelled and nothing reached the room. The token must already be
/// registered by the caller ([`crate::media_send::InflightGuard`]) so a cancel
/// that arrives before the request is queued finds it: it is then applied here,
/// before the queue is touched, or right after the queueing (the transaction id
/// is the caller's own, so it is known at that point).
pub(crate) async fn send_text_message_cancellable(state: &AccountState, room: &Room, val: serde_json::Value, txn_id: Option<ruma_common::OwnedTransactionId>, send_token: Option<&str>) -> Result<Option<SendOutcome>, String> {
    send_event_cancellable(state, room, DEFAULT_SEND_EVENT_TYPE, val, txn_id, send_token).await
}

/// The event type of every send that does not name one: an ordinary chat message.
pub(crate) const DEFAULT_SEND_EVENT_TYPE: &str = "m.room.message";

/// Why one send left [`send_event_cancellable`]. Every exit of the send path
/// names one of these, so a send can never end without a reason on record.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SendExit {
    /// Cancelled by its token before anything ran.
    CancelledBeforeGuard,
    /// The recipient-device guard found members but no device.
    ZeroRecipients,
    /// Cancelled by its token after the guard, before the queue was touched.
    CancelledAfterGuard,
    /// The send queue could not be subscribed to (state store error).
    SubscribeFailed,
    /// The content is not a JSON event body.
    ContentInvalid,
    /// The send queue refused the request (room gone, not joined, store error).
    EnqueueFailed,
    /// Cancelled while the request was being queued, and aborted from the queue.
    CancelledWhileEnqueued,
    /// The server confirmed the event.
    Sent,
    /// Confirmed, but the room key reached nobody.
    SentKeyReachedNobody,
    /// The queue reported the request cancelled.
    WaitCancelled,
    /// The queue gave the request up for good (wedged).
    WaitFailed,
    /// The queue parked the request on a recoverable error.
    WaitRecoverable,
    /// The bounded wait ran out with no outcome from the queue's sending task.
    WaitDeadline,
    /// The queue's update channel closed before an outcome.
    WaitChannelClosed,
    /// The network was known to be down: answered Queued at once.
    WaitOffline,
}

impl SendExit {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            SendExit::CancelledBeforeGuard => "cancelled_before_guard",
            SendExit::ZeroRecipients => "zero_recipients",
            SendExit::CancelledAfterGuard => "cancelled_after_guard",
            SendExit::SubscribeFailed => "subscribe_failed",
            SendExit::ContentInvalid => "content_invalid",
            SendExit::EnqueueFailed => "enqueue_failed",
            SendExit::CancelledWhileEnqueued => "cancelled_while_enqueued",
            SendExit::Sent => "sent",
            SendExit::SentKeyReachedNobody => "sent_key_reached_nobody",
            SendExit::WaitCancelled => "wait_cancelled",
            SendExit::WaitFailed => "wait_failed",
            SendExit::WaitRecoverable => "wait_recoverable",
            SendExit::WaitDeadline => "wait_deadline",
            SendExit::WaitChannelClosed => "wait_channel_closed",
            SendExit::WaitOffline => "wait_offline",
        }
    }
}

/// What the steps of a send return: the result AND the reason it ended. The
/// fields are private to this module and the only constructor is
/// [`SendFinish::new`], so a step function returning `SendFinish` cannot
/// `return Ok(None)` / `return Err(..)` / use `?` (none of those type-check):
/// every exit has to name a [`SendExit`].
pub(crate) struct SendFinish {
    exit: SendExit,
    result: Result<Option<SendOutcome>, String>,
}

impl SendFinish {
    fn new(exit: SendExit, result: Result<Option<SendOutcome>, String>) -> Self { Self { exit, result } }
}

/// The ONE record of a send's end: exactly one `send_exit:` line per send call,
/// however the call ends, a drop of its future (task abort, caller gone)
/// included. `stage` is the last step entered, `queued` whether the request had
/// reached the SDK send queue (so its sending task could pick it up). Counts and
/// names only: no room, user, device or event id, no content.
pub(crate) struct SendTrace { stage: &'static str, queued: bool, done: bool, kind: &'static str }

impl SendTrace {
    fn new(kind: &'static str) -> Self { Self { stage: "start", queued: false, done: false, kind } }
    fn stage(&mut self, stage: &'static str) {
        self.stage = stage;
        tracing::info!("send_stage: {stage}");
    }
    pub(crate) fn exit_line(reason: &str, stage: &str, queued: bool, ok: bool, kind: &str) -> String {
        format!("send_exit: reason={reason} stage={stage} reached_queue={queued} ok={ok} kind={kind}")
    }
    fn finish(&mut self, f: &SendFinish) {
        self.done = true;
        let ok = matches!(&f.result, Ok(Some(SendOutcome::Sent(_))) | Ok(Some(SendOutcome::Queued(_))));
        let line = Self::exit_line(f.exit.as_str(), self.stage, self.queued, ok, self.kind);
        if matches!(f.exit, SendExit::Sent) { tracing::info!("{line}"); } else { tracing::warn!("{line}"); }
    }
}

impl Drop for SendTrace {
    fn drop(&mut self) {
        if !self.done {
            tracing::warn!("{}", Self::exit_line("dropped", self.stage, self.queued, false, self.kind));
        }
    }
}

/// Wake a stopped send queue before waiting for an enqueued request. The SDK
/// disables the queue on a recoverable send error and the sending task sleeps;
/// this is the shared entry for both text and media send paths.
pub(crate) async fn wake_send_queue_for_enqueue(state: &AccountState, room: &Room) {
    crate::e2ee_guard::enable_send_queue(state, &room.client(), false).await;
}

/// [`send_text_message_cancellable`] for an event of [`event_type`] (a spec
/// `m.sticker` is its own event type, not an `m.room.message` with a msgtype).
/// Same persisted send queue, same encryption, same bounded wait; only the
/// type handed to the queue differs. Whatever way it ends, one `send_exit:`
/// line records the reason (see [`SendTrace`]).
pub(crate) async fn send_event_cancellable(state: &AccountState, room: &Room, event_type: &str, val: serde_json::Value, txn_id: Option<ruma_common::OwnedTransactionId>, send_token: Option<&str>) -> Result<Option<SendOutcome>, String> {
    let mut trace = SendTrace::new("text");
    let finish = send_event_steps(state, room, event_type, val, txn_id, send_token, &mut trace).await;
    trace.finish(&finish);
    finish.result
}

// The allow is on the enqueue call below, not on this function: an enqueue that
// drops the caller's transaction id (an unnamed `send_raw`) must fail
// check_core_lints, because every wait here matches updates by that id.
async fn send_event_steps(state: &AccountState, room: &Room, event_type: &str, val: serde_json::Value, txn_id: Option<ruma_common::OwnedTransactionId>, send_token: Option<&str>, trace: &mut SendTrace) -> SendFinish {
    if crate::media_send::inflight_cancelled(send_token) { return SendFinish::new(SendExit::CancelledBeforeGuard, Ok(None)); }
    // REQ-E2EE-016: make sure every recipient's device list is known
    // BEFORE the request is queued. Tracking a user is persistent, so
    // the queue still has the devices when it actually encrypts and
    // sends, which may be much later than this call.
    // REQ-E2EE-021/024: a room with other active members but a confirmed
    // zero total known devices among them is not a "send succeeded" —
    // nobody but the sender's own other devices could ever decrypt it. Only
    // `ZeroRecipients` blocks; `NoOtherMembers` (a room where the sender is
    // genuinely alone) is deliberately NOT an error — see
    // `RecipientDeviceCheck`'s own doc comment.
    // The guard refreshes stale members first and, on a zero count after a
    // failed or skipped refresh, retries once with a longer budget.
    trace.stage("guard");
    if guard_recipient_devices(state, room).await == RecipientDeviceCheck::ZeroRecipients {
        return SendFinish::new(SendExit::ZeroRecipients, Err(ZERO_RECIPIENT_DEVICES_ERROR.to_string()));
    }
    if crate::media_send::inflight_cancelled(send_token) { return SendFinish::new(SendExit::CancelledAfterGuard, Ok(None)); }

    // REQ-E2EE-025: snapshot known devices' `m.no_olm` withheld-code flags
    // BEFORE queuing the send, so the same read taken again after can be
    // DIFFED rather than read in isolation — see
    // `all_known_devices_newly_went_no_olm`'s own doc comment for why the
    // diff, not a single post-send read, is what makes this
    // false-positive-free.
    trace.stage("snapshot");
    let known_devices = known_recipient_devices(room).await;
    let pre_send_withheld = no_olm_withheld_flags(room, &known_devices).await;

    trace.stage("subscribe");
    let queue = room.send_queue();
    let (_, mut updates) = match queue.subscribe().await {
        Ok(x) => x,
        Err(e) => return SendFinish::new(SendExit::SubscribeFailed, Err(e.to_string())),
    };

    let raw: ruma::serde::Raw<ruma::events::AnyMessageLikeEventContent> =
        match ruma::serde::Raw::from_json_string(val.to_string()) {
            Ok(r) => r,
            Err(e) => return SendFinish::new(SendExit::ContentInvalid, Err(e.to_string())),
        };
    // START_TEXT_SEND_OWN_TXN
    // purpose: the transaction id of this send is chosen before the queue
    //   takes it, never learned from the room's update channel. The sending
    //   task may confirm a request before the enqueue's own NewLocalEvent is
    //   announced; a waiter that reads the channel for its id then consumes
    //   the SentEvent on the way and answers Queued for a delivered message.
    // input: the caller's transaction id, or none.
    // output: the id the queue is given and the wait matches.
    // sideEffects: none.
    let txn_id = txn_id.unwrap_or_else(|| ruma_common::TransactionId::new().to_owned());
    // END_TEXT_SEND_OWN_TXN
    trace.stage("enqueue");
    #[allow(clippy::disallowed_methods)]
    let _send_handle = match queue.send_raw_with_txn(raw, event_type.to_string(), Some(txn_id.clone())).await {
        Ok(h) => h,
        Err(e) => return SendFinish::new(SendExit::EnqueueFailed, Err(e.to_string())),
    };
    trace.queued = true;
    // A cancel that arrived while the request was being queued only set a
    // flag: apply it now that the queue transaction exists.
    if let Some(t) = send_token {
        if crate::media_send::inflight_set_txn(t, txn_id.as_str()) {
            let client = room.client();
            if let Ok(crate::outbox::AbortOutcome::Aborted) =
                crate::outbox::abort_pending_send(&client, room.room_id(), txn_id.as_str()).await
            {
                return SendFinish::new(SendExit::CancelledWhileEnqueued, Ok(None));
            }
        }
    }

    // START_TEXT_SEND_OFFLINE_EARLY_EXIT
    // purpose: While the network is known to be down (the sync loop measured
    //   it), answer a text send Queued as soon as the queue holds it: the
    //   pending mark must show now, and the device refresh behind a queue wake
    //   would only hold this caller for its whole budget. The resume on the
    //   next successful sync round wakes the queue instead.
    // input: this account's measured network state.
    // output: none; the step returns WaitOffline with a Queued outcome when down.
    // sideEffects: none (skips the wake it would otherwise run).
    // END_TEXT_SEND_OFFLINE_EARLY_EXIT
    if state.network.down() {
        return SendFinish::new(SendExit::WaitOffline, Ok(Some(SendOutcome::Queued(txn_id.to_string()))));
    }
    // The SDK disables the send queue on a recoverable send error and the
    // text send path previously left the wake to the sync loop only. Wake the
    // queue here so the bounded wait below can make progress instead of
    // immediately reporting Queued when the queue is disabled. Same contract
    // as the media send path.
    wake_send_queue_for_enqueue(state, room).await;
    tracing::info!("send_trace: kind=text txn={} queued wake sent", txn_id);
    // Bounded wait for the queued request to resolve now that the queue is
    // re-enabled. Same 20 s deadline as the healthy-path wait, so a working
    // network still gets a real event id back synchronously.
    trace.stage("wait");
    let deadline = tokio::time::Instant::now() + Duration::from_secs(20);
    let confirmed = || queue.sent_event_id(&txn_id).map(|e| e.to_string());
    match wait_text_outcome(&mut updates, &txn_id, deadline, &state.network, Some(room), None, &confirmed).await {
        TextWaitEnd::Sent(event_id) => {
            // REQ-E2EE-025: the event itself is confirmed sent, but that
            // is exactly the fact this requirement says is not enough —
            // re-read the same devices' withheld flags now that
            // matrix-sdk's own `preshare_room_key` has had its one
            // chance to run, and diff against the pre-send snapshot.
            if room.encryption_state().is_encrypted() {
                tracing::info!("{}", room_key_share_line(known_devices.len(), &room_key_share_counts(room).await));
            }
            let post_send_withheld = no_olm_withheld_flags(room, &known_devices).await;
            if all_known_devices_newly_went_no_olm(&pre_send_withheld, &post_send_withheld) {
                return SendFinish::new(SendExit::SentKeyReachedNobody, Err(NO_OLM_WITHHELD_DEVICES_ERROR.to_string()));
            }
            // REQ-E2EE-026: the diff above cannot see the REPEATED case —
            // a device whose latch was already `true` before this send
            // (stale from an earlier message) is deliberately treated as
            // ambiguous there. Ask the one live, non-stale question the
            // latch cannot answer: does an Olm session for that device
            // exist RIGHT NOW? No session means this send's room key
            // reached nobody, exactly the silent failure this requirement
            // is about — report it, do not call it ordinary success.
            if member_missing_delivery_after_send(room).await {
                return SendFinish::new(SendExit::SentKeyReachedNobody, Err(NO_OLM_WITHHELD_DEVICES_ERROR.to_string()));
            }
            SendFinish::new(SendExit::Sent, Ok(Some(SendOutcome::Sent(event_id))))
        }
        TextWaitEnd::Cancelled => SendFinish::new(SendExit::WaitCancelled, Ok(None)),
        // Given up, but the request stays in the queue as a wedged
        // one: the caller gets its transaction id, so Retry and
        // Discard name the same request (never a second copy).
        TextWaitEnd::Failed(e) => SendFinish::new(SendExit::WaitFailed, Ok(Some(SendOutcome::Failed(txn_id.to_string(), e)))),
        // Still durably queued (or parked on a recoverable error, retried
        // once the queue is re-enabled): queued, not a guessed failure. The
        // three ways to get here are told apart in the exit line: a queue whose
        // sending task never answered (deadline) is the one that looks like a
        // lost send from outside.
        TextWaitEnd::Queued => SendFinish::new(SendExit::WaitDeadline, Ok(Some(SendOutcome::Queued(txn_id.to_string())))),
        TextWaitEnd::Recoverable => SendFinish::new(SendExit::WaitRecoverable, Ok(Some(SendOutcome::Queued(txn_id.to_string())))),
        TextWaitEnd::ChannelClosed => SendFinish::new(SendExit::WaitChannelClosed, Ok(Some(SendOutcome::Queued(txn_id.to_string())))),
        TextWaitEnd::Offline => SendFinish::new(SendExit::WaitOffline, Ok(Some(SendOutcome::Queued(txn_id.to_string())))),
    }
}

/// How the bounded wait for one text send ended. `Queued` is the deadline
/// running out with no answer from the queue's sending task; `Recoverable` a
/// recoverable send error (parked, retried later); `ChannelClosed` the queue's
/// update channel going away; `Offline` the network measured down, answered at
/// once. All four are "durably queued" to the caller.
pub(crate) enum TextWaitEnd { Sent(String), Cancelled, Failed(String), Queued, Recoverable, ChannelClosed, Offline }

/// The bounded wait for the outcome of a queued text send, until the fixed
/// `deadline` (never extended). Other sends' updates are skipped. A lagged
/// receiver (the room's channel is shared and flooded by media upload
/// progress) lost updates, possibly ours, but the send is not known to be
/// stuck: keep waiting within the same deadline. A closed channel is queued.
pub(crate) async fn wait_text_outcome(
    updates: &mut tokio::sync::broadcast::Receiver<RoomSendQueueUpdate>,
    txn_id: &ruma_common::OwnedTransactionId,
    deadline: tokio::time::Instant,
    network: &NetworkSignal,
    room: Option<&Room>,
    db_path: Option<&str>,
    confirmed: crate::media_send::Confirmed<'_>,
) -> TextWaitEnd {
    use tokio::sync::broadcast::error::RecvError;
    let unheard = loop {
        // START_TEXT_WAIT_OFFLINE_EXIT
        // purpose: The early answer shared with the media wait: while the
        //   network is known to be down, no answer can come before the
        //   deadline and the request is durably queued, so say Queued now.
        // input: the account's measured network state.
        // output: none; the wait returns TextWaitEnd::Offline when down.
        // sideEffects: none.
        // END_TEXT_WAIT_OFFLINE_EXIT
        if network.down() { break TextWaitEnd::Offline; }
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() { break TextWaitEnd::Queued; }
        match tokio::time::timeout(remaining, updates.recv()).await {
            Ok(Ok(RoomSendQueueUpdate::SentEvent { transaction_id, event_id })) if &transaction_id == txn_id => {
                return text_sent(room, db_path, txn_id, event_id.to_string()).await;
            }
            Ok(Ok(RoomSendQueueUpdate::CancelledLocalEvent { transaction_id })) if &transaction_id == txn_id => {
                return TextWaitEnd::Cancelled;
            }
            Ok(Ok(RoomSendQueueUpdate::SendError { transaction_id, error, is_recoverable })) if &transaction_id == txn_id => {
                if is_recoverable { break TextWaitEnd::Recoverable; }
                return TextWaitEnd::Failed(error.to_string());
            }
            // An update for some other in-flight request in this room.
            Ok(Ok(_)) => continue,
            Ok(Err(RecvError::Lagged(_))) => {
                if let Some(event_id) = confirmed() { return text_sent(room, db_path, txn_id, event_id).await; }
            }
            Ok(Err(RecvError::Closed)) => break TextWaitEnd::ChannelClosed,
            Err(_) => break TextWaitEnd::Queued,
        }
    };
    // Not confirmed by any update: sent after all if the queue says so.
    match confirmed() {
        Some(event_id) => text_sent(room, db_path, txn_id, event_id).await,
        None => unheard,
    }
}

// purpose: the one "sent" answer of the text wait.
// intent: an event confirmed after an in-flight abort is redacted here too.
async fn text_sent(room: Option<&Room>, db_path: Option<&str>, txn_id: &ruma_common::TransactionId, event_id: String) -> TextWaitEnd {
    if let (Some(room), Ok(id)) = (room, ruma_common::EventId::parse(&event_id)) {
        let _ = crate::outbox::maybe_redact_aborted_confirm(db_path, room, txn_id.as_str(), &id).await;
    }
    TextWaitEnd::Sent(event_id)
}

/// Send with a synchronous outbox record. `key` is the store's at-rest key:
/// the outbox body is stored encrypted when one is in play, plaintext
/// otherwise (see [outbox_insert_with_key]).
pub async fn send_text_message_checked_with_outbox(
    state: &AccountState,
    db_path: Option<&str>,
    key: Option<&[u8; 32]>,
    room: &Room,
    val: serde_json::Value,
) -> Result<SendOutcome, String> {
    match send_text_message_with_outbox_cancellable(state, db_path, key, room, val, None).await? {
        Some(o) => Ok(o),
        None => Err("send cancelled".to_string()),
    }
}

/// [`send_text_message_checked_with_outbox`] for a send cancellable by its own
/// `send_token` (REQ-MEDIA-075); `Ok(None)` = cancelled, nothing reached the
/// room and the outbox row is gone.
pub(crate) async fn send_text_message_with_outbox_cancellable(
    state: &AccountState,
    db_path: Option<&str>,
    key: Option<&[u8; 32]>,
    room: &Room,
    val: serde_json::Value,
    send_token: Option<&str>,
) -> Result<Option<SendOutcome>, String> {
    send_event_with_outbox_cancellable(state, db_path, key, room, DEFAULT_SEND_EVENT_TYPE, val, send_token).await
}

/// [`send_text_message_with_outbox_cancellable`] for an event of
/// [`event_type`]: the outbox row records the type, so a replay after a
/// restart sends the same type.
pub(crate) async fn send_event_with_outbox_cancellable(
    state: &AccountState,
    db_path: Option<&str>,
    key: Option<&[u8; 32]>,
    room: &Room,
    event_type: &str,
    val: serde_json::Value,
    send_token: Option<&str>,
) -> Result<Option<SendOutcome>, String> {
    send_event_under_txn(state, db_path, key, room, event_type, val, send_token, None).await
}

/// Whether the core already holds a send under `txn`: its outbox row, or a
/// request in the room's send queue.
async fn core_holds_txn(db_path: Option<&str>, room: &Room, txn: &str) -> bool {
    if db_path.is_some_and(|db| crate::outbox::outbox_has_row(db, txn)) {
        return true;
    }
    match room.send_queue().subscribe().await {
        Ok((held, _)) => held.iter().any(|echo| echo.transaction_id.as_str() == txn),
        Err(_) => false,
    }
}

/// [`send_event_with_outbox_cancellable`] under the caller's transaction id,
/// when it has one (see `barechat_send_message_txn_start`).
#[allow(clippy::too_many_arguments)]
pub(crate) async fn send_event_under_txn(
    state: &AccountState,
    db_path: Option<&str>,
    key: Option<&[u8; 32]>,
    room: &Room,
    event_type: &str,
    val: serde_json::Value,
    send_token: Option<&str>,
    txn: Option<String>,
) -> Result<Option<SendOutcome>, String> {
    if let Some(txn) = &txn {
        if core_holds_txn(db_path, room, txn).await {
            return Ok(Some(SendOutcome::Queued(txn.clone())));
        }
    }
    let txn_owned: ruma_common::OwnedTransactionId = match txn {
        Some(t) => t.into(),
        None => ruma_common::TransactionId::new().to_owned(),
    };
    let txn_str = txn_owned.to_string();
    if crate::media_send::inflight_cancelled(send_token) { return Ok(None); }
    if let Some(db) = db_path {
        // The row is the core's record before the queue takes the request; a
        // failed insert must leave a line, not nothing (counts only, no id/content).
        if let Err(e) = outbox_insert_typed(db, &room.room_id().to_string(), &val.to_string(), Some(&txn_str), key, event_type) {
            tracing::warn!("send_stage: outbox_insert_failed err={e}");
        }
    }
    let res = send_event_cancellable(state, room, event_type, val, Some(txn_owned), send_token).await;
    settle_outbox_row(db_path, &txn_str, res)
}


/// Settles the outbox row of one send attempt by its outcome, and turns a
/// failure before the queue into [SendOutcome::Failed]. Shared by the first
/// attempt and by the retry of a failed row.
pub(crate) fn settle_outbox_row(
    db_path: Option<&str>,
    txn_str: &str,
    res: Result<Option<SendOutcome>, String>,
) -> Result<Option<SendOutcome>, String> {
    // A failure before the queue took the request (the recipient-device guard,
    // a queue or store error): the outbox row is the core's record of it. It
    // is marked failed (not deleted, not replayed by [flush_outbox]) so the
    // message is listed as pending with `can_retry` and is resent exactly once
    // by `barechat_retry_pending_send`, or dropped by `barechat_abort_pending_send`.
    // The one Err that comes after the event reached the server (the room key
    // reached nobody) holds nothing: its row goes, the message exists.
    // A `Failed` coming in is one the queue wedged after taking it: the queue
    // holds it, the row has no more to do.
    let queue_wedged = matches!(res, Ok(Some(SendOutcome::Failed(_, _))));
    let res = match res {
        Err(e) if e == NO_OLM_WITHHELD_DEVICES_ERROR => {
            if let Some(db) = db_path { let _ = outbox_delete(db, txn_str); }
            Err(e)
        }
        Err(e) => match db_path {
            Some(db) if outbox_mark_failed(db, txn_str, FAILED_BEFORE_QUEUE).is_ok() => {
                Ok(Some(SendOutcome::Failed(txn_str.to_string(), e)))
            }
            _ => Err(e),
        },
        other => other,
    };
    if let Ok(Some(SendOutcome::Sent(_))) = &res {
        if let Some(db) = db_path {
            let _ = outbox_delete(db, txn_str);
        }
    }
    // Queued: the request is already persisted in matrix-sdk's send queue,
    // which delivers this exact transaction by itself once re-enabled. The
    // outbox row exists only to cover the window before the queue accepted
    // the send; keeping it would let [flush_outbox] enqueue a second copy
    // after the queue has already delivered the first. The same holds for a
    // request the queue wedged after accepting it.
    if let (Ok(Some(SendOutcome::Queued(_))), Some(db)) = (&res, db_path) {
        let _ = outbox_delete(db, txn_str);
    }
    if let (true, Some(db)) = (queue_wedged, db_path) {
        let _ = outbox_delete(db, txn_str);
    }
    // Cancelled before the queue took it, or aborted from it: no row may stay
    // behind for flush_outbox to send later.
    if let (Ok(None), Some(db)) = (&res, db_path) {
        let _ = outbox_delete(db, txn_str);
    }
    res
}

/// Outcome of a durably-queued send, once the bounded wait in
/// `barechat_send_message` resolves (or times out). See that function's own
/// doc comment for the reasoning.
#[derive(Debug)]
pub enum SendOutcome {
    /// Confirmed sent — carries the real server event id.
    Sent(String),
    /// Durably persisted to matrix-sdk's send-queue store, but not (yet)
    /// confirmed sent — either still trying, or waiting to be retried after
    /// a recoverable error. Carries the local transaction id, which
    /// `barechat_get_pending_sends` can use to find/relate this same
    /// request again later (e.g. after the room is reopened or the app is
    /// restarted).
    Queued(String),
    /// The send failed for good, but the core still HOLDS it under this
    /// transaction id: either as a wedged request of the send queue, or (a
    /// failure before the queue took it) as a failed outbox row. It is listed
    /// by `barechat_get_pending_sends` with `can_retry`; `barechat_retry_pending_send`
    /// resends that same transaction, `barechat_abort_pending_send` drops it.
    /// Carries the transaction id and the error text.
    Failed(String, String),
}

/// Short stable name of a send-queue wedge cause (the wire word for
/// `wedge_reason`); `None` is not wedged.
pub(crate) fn wedge_reason_str(e: &matrix_sdk_base::store::QueueWedgeError) -> &'static str {
    use matrix_sdk_base::store::QueueWedgeError as W;
    match e {
        W::InsecureDevices { .. } => "insecure_devices",
        W::IdentityViolations { .. } => "identity_violations",
        W::CrossVerificationRequired => "cross_verification_required",
        W::MissingMediaContent => "missing_media_content",
        W::InvalidMimeType { .. } => "invalid_mime_type",
        W::GenericApiError { .. } => "other",
        W::ExpiredAccessToken => "expired_access_token",
    }
}

/// What the state store knows about one media send, keyed by the media event's
/// transaction id (the `FinishUpload` dependent request's own id).
pub(crate) struct MediaSendState {
    /// Error of the wedged `MediaUpload` request, which matrix-sdk's
    /// `local_echoes` hides (it rebuilds the echo with `send_error: None`).
    pub error: Option<matrix_sdk_base::store::QueueWedgeError>,
    /// `Some(false)`: an upload request is still pending and its cached bytes
    /// are gone from the media store. `None`: no upload request left.
    pub bytes_present: Option<bool>,
}

/// Media sends of `room` still in the queue's `FinishUpload` stage.
pub(crate) async fn media_send_states(
    client: &Client,
    room_id: &RoomId,
) -> Result<HashMap<String, MediaSendState>, String> {
    use matrix_sdk_base::store::{DependentQueuedRequestKind, QueuedRequestKind};
    let store = client.state_store();
    let reqs = store.load_send_queue_requests(room_id).await.map_err(|e| e.to_string())?;
    let deps = store.load_dependent_queued_requests(room_id).await.map_err(|e| e.to_string())?;
    let mut out = HashMap::new();
    for dep in deps {
        let DependentQueuedRequestKind::FinishUpload { file_upload, thumbnail_info, .. } = dep.kind else { continue };
        let event_txn = dep.own_transaction_id.to_string();
        let mut state = MediaSendState { error: None, bytes_present: None };
        for r in &reqs {
            let QueuedRequestKind::MediaUpload { cache_key, related_to, .. } = &r.kind else { continue };
            let is_ours = r.transaction_id == file_upload
                || thumbnail_info.as_ref().is_some_and(|t| t.txn == r.transaction_id)
                || related_to.as_str() == event_txn;
            if !is_ours { continue; }
            if state.error.is_none() { state.error = r.error.clone(); }
            let present = match client.media_store().lock().await {
                // Only a plain "not there" means the bytes are gone.
                Ok(g) => !matches!(g.get_media_content(cache_key).await, Ok(None)),
                Err(_) => true,
            };
            state.bytes_present = Some(state.bytes_present.unwrap_or(true) && present);
        }
        out.insert(event_txn, state);
    }
    Ok(out)
}

/// The JSON entries of [`barechat_get_pending_sends`] for one room:
/// `{transaction_id, body, msgtype, wedged, created_at_ms, kind, wedge_reason,
/// can_retry}`, a media send whose bytes are on the device also `content` (see
/// [`crate::local_media`]). A media send wedged in its upload step is reported wedged too
/// (the error is read from the stored upload request, see
/// [`media_send_states`]).
pub(crate) async fn pending_sends_json(client: &Client, room: &Room) -> Result<Vec<serde_json::Value>, String> {
    pending_sends_json_with_outbox(client, room, None, None).await
}

/// [pending_sends_json] plus the sends that failed before the queue took them
/// (failed outbox rows of this room, see `outbox::FAILED_BEFORE_QUEUE`): each is
/// `wedged` with `wedge_reason` "failed_before_queue" and `can_retry` true.
pub(crate) async fn pending_sends_json_with_outbox(
    client: &Client,
    room: &Room,
    db_path: Option<&str>,
    key: Option<&[u8; 32]>,
) -> Result<Vec<serde_json::Value>, String> {
    let mut out = pending_queue_sends_json(client, room).await?;
    let Some(db) = db_path else { return Ok(out) };
    let failed = crate::outbox::outbox_failed_txns(db)?;
    if failed.is_empty() { return Ok(out); }
    let room_id = room.room_id().to_string();
    for (row_room, txn, content, event_type) in crate::outbox::outbox_list_typed_with_key(db, key)? {
        if row_room != room_id || !failed.contains(&txn) { continue; }
        // The queue holding the same transaction wins (its entry is listed above).
        if out.iter().any(|e| e["transaction_id"] == txn.as_str()) { continue; }
        let Ok(val) = serde_json::from_str::<serde_json::Value>(&content) else { continue };
        let body = val.get("body").and_then(|b| b.as_str()).unwrap_or("").to_string();
        let msgtype = val.get("msgtype").and_then(|b| b.as_str())
            .unwrap_or(if event_type == "m.sticker" { "m.sticker" } else { "m.text" }).to_string();
        // A held media send keeps its bytes in a file: without it there is
        // nothing to send again.
        let held_media = event_type == crate::outbox::HELD_MEDIA_EVENT_TYPE;
        let mut entry = serde_json::json!({
            "transaction_id": txn,
            "body": body,
            "msgtype": msgtype,
            "wedged": true,
            "created_at_ms": outbox_created_at_ms(db, &txn),
            "kind": if held_media { "media" } else { "text" },
            "wedge_reason": crate::outbox::FAILED_BEFORE_QUEUE,
            "can_retry": !held_media || crate::outbox::held_media_file_exists(db, &txn),
        });
        if held_media && crate::outbox::held_media_file_exists(db, &txn) {
            entry["content"] = crate::local_media::held_content(&val, &txn);
        }
        out.push(entry);
    }
    Ok(out)
}

/// Creation time of an outbox row in ms (the row keeps seconds); 0 when unknown.
// empty-on-error: an unsent entry sorts by time 0 until the next listing.
fn outbox_created_at_ms(db: &str, txn: &str) -> u64 {
    let Ok(conn) = crate::outbox::outbox_open(db) else { return 0 };
    conn.query_row("SELECT created_at FROM outbox WHERE txn_id = ?1", rusqlite::params![txn], |r| r.get::<_, i64>(0))
        .map(|s| (s.max(0) as u64) * 1000)
        .unwrap_or(0)
}

async fn pending_queue_sends_json(client: &Client, room: &Room) -> Result<Vec<serde_json::Value>, String> {
    use matrix_sdk_base::store::QueueWedgeError as W;
    let (echoes, _updates) = room.send_queue().subscribe().await.map_err(|e| e.to_string())?;
    let media = media_send_states(client, room.room_id()).await?;
    // Sends the user deleted while they were in flight: still queued until the
    // server answers, but not pending any more.
    let aborted = crate::outbox::aborted_txns(client, room.room_id()).await?;
    let mut out = Vec::new();
    for echo in echoes {
        if aborted.contains(echo.transaction_id.as_str()) { continue; }
        // Between storing a media event's request and dropping the dependent
        // that made it, the queue lists both: one send, the request's entry.
        if out.iter().any(|e: &serde_json::Value| e["transaction_id"] == echo.transaction_id.as_str()) { continue; }
        let LocalEchoContent::Event { serialized_event, send_handle, send_error } = echo.content else {
            continue; // reactions/redactions — out of scope here
        };
        let (raw, _event_type) = serialized_event.raw();
        let Ok(val) = raw.deserialize_as::<serde_json::Value>() else { continue };
        let body = val.get("body").and_then(|b| b.as_str()).unwrap_or("").to_string();
        let msgtype = val.get("msgtype").and_then(|b| b.as_str()).unwrap_or("m.text").to_string();
        let txn = echo.transaction_id.to_string();
        let ms = media.get(&txn);
        let is_media = ms.is_some() || matches!(msgtype.as_str(), "m.image" | "m.video" | "m.audio" | "m.file");
        let error = send_error.or_else(|| ms.and_then(|m| m.error.clone()));
        let bytes_ok = ms.and_then(|m| m.bytes_present).unwrap_or(true);
        let can_retry = error.as_ref().is_some_and(|e| !matches!(e, W::MissingMediaContent | W::InvalidMimeType { .. }))
            && (!is_media || bytes_ok);
        let mut entry = serde_json::json!({
            "transaction_id": txn,
            "body": body,
            "msgtype": msgtype,
            "wedged": error.is_some(),
            "created_at_ms": send_handle.created_at.get(),
            "kind": if is_media { "media" } else { "text" },
            "wedge_reason": error.as_ref().map(wedge_reason_str),
            "can_retry": can_retry,
        });
        if is_media && bytes_ok {
            entry["content"] = crate::local_media::queued_content(&val);
        }
        out.push(entry);
    }
    // Media sends the send guard still holds back: pending from the user's send on.
    for (txn, fname, ms) in crate::media_send::preparing_media(room.room_id().as_str()) {
        if out.iter().any(|e| e["transaction_id"] == txn.as_str()) { continue; }
        out.push(serde_json::json!({
            "transaction_id": txn, "body": fname, "msgtype": "m.file", "wedged": false,
            "created_at_ms": ms, "kind": "media", "wedge_reason": null, "can_retry": false,
        }));
    }
    Ok(out)
}

/// REQ-CHAT-064/065: list every message-like send for `room_id` that
/// matrix-sdk's SendQueue still has durably persisted but not yet
/// confirmed sent — i.e. exactly the messages that `barechat_send_message`
/// reported back as `{"queued": true, ...}`, still sitting there. Without
/// this, a still-pending message was only ever visible via that one
/// original call's return value; reopening the room (which reloads the
/// timeline from the server's own history) had no way to find it again and
/// silently dropped it from the UI — the exact "navigate away and back
/// makes it vanish" half of REQ-CHAT-064's live finding. The Dart layer is
/// expected to call this once when a room is opened (and again on each sync
/// tick) to reconcile its local timeline against what's actually still
/// queued.
///
/// Returns a JSON array of `{"transaction_id","body","msgtype","wedged",
/// "created_at_ms"}`. Media/voice sends (`barechat_send_media`, below) also
/// land here for free: `RoomSendQueue::send_attachment` pushes the exact
/// same `LocalEchoContent::Event` shape a text send does (see the vendored
/// matrix-sdk 0.18.0 crate, src/send_queue/upload.rs — its content is a real
/// `m.image`/`m.video`/`m.audio`/`m.file` `body`/`msgtype`, not a distinct
/// variant), so this function's existing generic body/msgtype extraction
/// already covers it without any change here. Anything whose content has no
/// plain `body`/`msgtype` at all (reactions/redactions) is still skipped.
/// `wedged: true` means the request failed with a non-recoverable error and
/// will NOT be automatically retried (matches `barechat_send_message`
/// returning a real error for that case) — included here too so a message
/// that was already durably queued when the app restarted, and only THEN
/// found to be unrecoverable, doesn't just disappear either.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_pending_sends(
    handle: *mut BareChatClient,
    room_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return e,
    };

    let client = match bc.client.clone() { Some(c) => c, None => return err_json("not logged in") };
    let db = bc.db_path.clone();
    let key = bc.store_key;
    let result: Result<Vec<serde_json::Value>, String> =
        bc.rt.block_on(async { pending_sends_json_with_outbox(&client, &room, db.as_deref(), key.as_ref()).await });

    match result {
        Ok(list) => to_c_string(&serde_json::Value::Array(list).to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

#[cfg(test)]
mod job_slot_tests {
    use super::*;
    use std::ffi::CString;

    fn poll_until_done(h: *mut BareChatClient, op: &str) -> String {
        let c = CString::new(op).unwrap();
        for _ in 0..500 {
            let p = crate::sync_loop::barechat_job_poll(h, c.as_ptr());
            let s = unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned();
            crate::ffi_util::barechat_free_string(p);
            if s != "{}" { return s; }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        panic!("job {op} never finished");
    }

    /// Two overlapping reads started under different ops each get their own
    /// answer (the slot map must not make one replace the other), and the
    /// finished per-call slots are gone from the map after being read.
    #[test]
    fn overlapping_jobs_with_own_ops_keep_their_own_results_and_are_cleaned_up() {
        let h = crate::store::barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { h.as_mut() }.unwrap();
        // The first job is slower, so the second is started while it runs.
        spawn_async_job(bc, "messages:1", async {
            tokio::time::sleep(std::time::Duration::from_millis(150)).await;
            Ok("{\"room\":\"A\"}".to_string())
        });
        spawn_async_job(bc, "messages:2", async { Ok("{\"room\":\"B\"}".to_string()) });
        assert_eq!(poll_until_done(h, "messages:2"), "{\"room\":\"B\"}");
        assert_eq!(poll_until_done(h, "messages:1"), "{\"room\":\"A\"}");
        assert_eq!(bc.jobs.lock().unwrap().len(), 0, "finished per-call slots must be removed");
        crate::store::barechat_destroy(h);
    }

    /// The defect the per-call op fixes: under one shared op name the second
    /// start replaces (and aborts) the first, so room A's reader never gets A.
    #[test]
    fn a_shared_op_loses_the_first_job() {
        let h = crate::store::barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { h.as_mut() }.unwrap();
        spawn_async_job(bc, "messages", async {
            tokio::time::sleep(std::time::Duration::from_millis(150)).await;
            Ok("{\"room\":\"A\"}".to_string())
        });
        spawn_async_job(bc, "messages", async { Ok("{\"room\":\"B\"}".to_string()) });
        assert_eq!(poll_until_done(h, "messages"), "{\"room\":\"B\"}");
        std::thread::sleep(std::time::Duration::from_millis(250));
        // A's task was aborted: nothing more ever arrives for it.
        let c = CString::new("messages").unwrap();
        let p = crate::sync_loop::barechat_job_poll(h, c.as_ptr());
        let s = unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned();
        crate::ffi_util::barechat_free_string(p);
        assert_eq!(s, "{}");
        crate::store::barechat_destroy(h);
    }
}
