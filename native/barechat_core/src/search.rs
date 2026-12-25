// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── server-side message search ────────────────

/// Search messages across all joined rooms using the Matrix /search endpoint
/// (server-side full-text search, so this reaches history the local
/// timeline has never paged in — REQ-FIND-016).
/// Returns a JSON array of `{"room_id","event_id","sender","body","ts"}`,
/// most-recent-first (`order_by: recent`), capped at `limit` (any
/// non-positive value falls back to 20, matching every existing caller).
///
/// Two properties worth knowing before calling this:
///  - `limit` really is enforced now — both requested from the server via
///    `filter.limit` AND capped again client-side below (so a homeserver
///    that ignores the filter can't hand back an unbounded response over
///    FFI). Before this fix `limit` was accepted but silently discarded
///    (the parameter was named `_limit`), so this same endpoint always
///    returned however many results the server felt like sending — proven
///    live in `search_messages_ffi_e2e::respects_the_requested_limit`.
///  - This has no room_id filter: it is intentionally a search across every
///    room the caller has joined, not one room. A caller that wants
///    "search only THIS room" filters the returned `room_id` field itself
///    (see the Dart-side call site) rather than this function growing a
///    room-scoping parameter, which would be an ABI change for a filter
///    the caller can already apply for free on an already-small result set.
///  - Matrix's server-side search only ever sees plaintext: a message sent
///    into an end-to-end-encrypted room is stored server-side as opaque
///    megolm ciphertext, so this endpoint can never find it by content —
///    confirmed live against a real encrypted room in
///    `search_messages_ffi_e2e::does_not_find_content_in_encrypted_rooms`.
///    A caller that wants full-history search inside an encrypted room
///    needs local indexing instead; this function alone cannot provide it.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_search_messages(
    handle: *mut BareChatClient,
    query: *const c_char,
    limit: i32,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let query = ffi_core::cstr_arg!(bc, query).to_owned();
    search(bc, query, None, limit)
}

/// `barechat_search_messages` in the rooms of `rooms_json` (an array of room
/// ids) and nowhere else: the server is asked for those rooms only, and what it
/// sends of another one is dropped. An empty array finds nothing and asks
/// nothing.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_search_messages_in(
    handle: *mut BareChatClient,
    query: *const c_char,
    rooms_json: *const c_char,
    limit: i32,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let query = ffi_core::cstr_arg!(bc, query).to_owned();
    let rooms = ffi_core::cstr_arg!(bc, rooms_json).to_owned();
    let rooms: Vec<ruma::OwnedRoomId> = match serde_json::from_str(&rooms) {
        Ok(r) => r,
        Err(_) => return err_json("bad room list"),
    };
    if rooms.is_empty() {
        return CString::new("[]").unwrap_or_default().into_raw();
    }
    search(bc, query, Some(rooms), limit)
}

fn search(
    bc: &mut BareChatClient,
    query: String,
    rooms: Option<Vec<ruma::OwnedRoomId>>,
    limit: i32,
) -> *mut c_char {
    use ruma::api::client::search::search_events;
    let client = match client_or_int(bc) { Ok(c) => c, Err(_) => return err_json("not logged in") };
    let effective_limit: usize = if limit > 0 { limit as usize } else { 20 };

    let mut criteria = search_events::v3::Criteria::new(query);
    criteria.keys = Some(vec![search_events::v3::SearchKeys::ContentBody]);
    criteria.order_by = Some(search_events::v3::OrderBy::Recent);
    criteria.include_state = Some(false);
    criteria.event_context = search_events::v3::EventContext::new();
    // Ask the server to cap the result set too — cheaper than fetching
    // everything and truncating, and the other half of the belt-and-braces
    // fix alongside the client-side truncate below.
    criteria.filter.limit = ruma::UInt::new(effective_limit as u64);
    criteria.filter.rooms = rooms.clone();

    let mut categories = search_events::v3::Categories::new();
    categories.room_events = Some(criteria);

    let res = bc.rt.block_on(async {
        let req = search_events::v3::Request::new(categories);
        client.send(req).await.map_err(|e| e.to_string())
    });

    let json = match res {
        Ok(response) => {
            let results = response.search_categories.room_events.results;
            let mut out = Vec::new();
            for r in results {
                // Enforce the cap ourselves too: a homeserver that ignores
                // (or only loosely honors) `filter.limit` above must never
                // be able to make this FFI call hand Dart an unbounded
                // amount of data.
                if out.len() >= effective_limit { break; }
                let raw = match r.result { Some(raw) => raw, None => continue };
                let json = match serde_json::from_str::<serde_json::Value>(raw.json().get()) {
                    Ok(v) => v, Err(_) => continue,
                };
                let event_type = json.get("type").and_then(|t| t.as_str()).unwrap_or("");
                if event_type != "m.room.message" { continue; }
                let content = json.get("content").cloned().unwrap_or_default();
                let body = content.get("body").and_then(|b| b.as_str()).unwrap_or("").to_owned();
                if body.trim().is_empty() { continue; }
                let room_id = json.get("room_id").and_then(|v| v.as_str()).unwrap_or("").to_owned();
                if rooms.as_ref().is_some_and(|only| only.iter().all(|r| r.as_str() != room_id)) {
                    continue;
                }
                let event_id = json.get("event_id").and_then(|v| v.as_str()).unwrap_or("").to_owned();
                let sender = json.get("sender").and_then(|v| v.as_str()).unwrap_or("").to_owned();
                let ts = json.get("origin_server_ts").and_then(|v| v.as_u64()).unwrap_or(0);
                out.push(serde_json::json!({
                    "room_id": room_id, "event_id": event_id,
                    "sender": sender, "body": body, "ts": ts,
                }));
            }
            CString::new(serde_json::to_string(&serde_json::Value::Array(out)).unwrap_or_default()).unwrap_or_default().into_raw()
        }
        Err(e) => { set_err(bc, e); err_json("search failed") }
    };
    json
}

// REQ-FIND-016: `barechat_search_messages` existed with zero callers
// anywhere in `lib/` (grepped fresh: bound in rust_sdk_backend.dart,
// forwarded by barechat_backend.dart, called from nowhere else) — so its
// own behavior against a real homeserver had never actually been confirmed,
// only assumed from reading the code. These tests call the REAL extern "C"
// entry point (never bypassing it to hit matrix-sdk's search API directly)
// against the real mrgd homeserver at 127.0.0.1:8449, following the same
// barechat_init-restores-a-persisted-session pattern chat_064_065_repro
// uses, and establish:
//   1. it genuinely finds a real message by content (the core, previously
//      unproven claim this requirement's audit gap named);
//   2. the `limit` parameter — previously named `_limit` and silently
//      discarded — is now actually enforced (falsified both ways: red
//      against the pre-fix code, which returned every match regardless of
//      the requested limit; green after the fix above);
//   3. a term that was never sent anywhere correctly returns zero results,
//      not an error and not a false positive;
//   4. content inside an end-to-end-encrypted room is NOT findable this
//      way — a real property of Matrix's server-side search (it only ever
//      sees ciphertext there), not a defect, but decisive for how any UI
//      built on this must behave for encrypted rooms.
//
// Run explicitly (needs the real, live mrgd homeserver):
// `cargo test --manifest-path native/barechat_core/Cargo.toml --lib
// search_messages_ffi_e2e -- --nocapture --ignored --test-threads=1`
#[cfg(test)]
mod search_messages_ffi_e2e {
    use super::*;
    use std::ffi::CStr;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_suffix() -> u128 {
        SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()
    }

    fn temp_store(label: &str) -> String {
        let dir = std::env::temp_dir().join(format!("bc_search_ffi_{}_{}", label, unique_suffix()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    /// Local copy of the same `pump_sync` helper every other real-homeserver
    /// test module in this file defines for itself (private per-module, see
    /// e.g. `chat_064_065_repro`'s own copy's doc comment for why).
    async fn pump_sync(client: &Client, rounds: usize, label: &str) {
        let mut token: Option<String> = None;
        for i in 0..rounds {
            let settings = match &token {
                Some(t) => SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            match client.sync_once(settings).await {
                Ok(resp) => {
                    eprintln!("[search-ffi:{label}] sync_once round {i} ok, rooms.joined={}", resp.rooms.joined.len());
                    token = Some(resp.next_batch);
                }
                Err(e) => eprintln!("[search-ffi:{label}] sync_once round {i} FAILED: {e}"),
            }
        }
    }

    /// Registers a fresh `bc_`-prefixed account, persists its session to
    /// `store` the same way `barechat_login` does (`save_session`), creates
    /// one room (encrypted if `encrypted`), sends each of `bodies` as a real
    /// `m.room.message` event, syncs, then returns the room id — a later,
    /// independent `barechat_init(store)` restores this exact session,
    /// exactly like a real cold start.
    async fn register_persist_and_seed(
        username: &str, password: &str, store: &str, room_name: &str,
        encrypted: bool, bodies: &[String],
    ) -> ruma::OwnedRoomId {
        let client = make_client(&test_homeserver(), Some(store), None).await.expect("make_client");
        let mut request = register_api::v3::Request::new();
        request.username = Some(username.to_owned());
        request.password = Some(password.to_owned());
        request.initial_device_display_name = Some("BareChat-search-ffi-test".to_owned());
        register_with_uia_loop(&client, request).await.expect("register (dummy UIA)");
        let session = client.matrix_auth().session().expect("session must exist right after register");
        save_session(store, &test_homeserver(), &session, None);

        let mut room_req = create_room::v3::Request::new();
        room_req.name = Some(room_name.to_owned());
        room_req.preset = Some(create_room::v3::RoomPreset::PrivateChat);
        let created = client.create_room(room_req).await.expect("create_room");
        if encrypted {
            created.enable_encryption().await.expect("enable_encryption");
        }
        let room_id = created.room_id().to_owned();
        pump_sync(&client, 2, "setup").await;

        let room = client.get_room(&room_id).expect("account has its own just-created room locally");
        for body in bodies {
            let result = room
                .send_raw("m.room.message", serde_json::json!({"msgtype": "m.text", "body": body}))
                .await;
            assert!(result.is_ok(), "seeding message {:?} must succeed: {:?}", body, result.err());
        }
        pump_sync(&client, 2, "setup-post-send").await;
        room_id
    }

    /// Calls the REAL `barechat_search_messages` FFI entry point via
    /// `spawn_blocking` — it builds its own `.block_on()` internally (see
    /// its own body, `bc.rt.block_on(...)`), and calling that directly from
    /// this test's own tokio worker thread panics ("Cannot start a runtime
    /// from within a runtime"), exactly as `chat_064_065_repro`'s doc
    /// comment already established for the other FFI entry points shaped
    /// this way.
    async fn ffi_search(handle_addr: usize, query: &str, limit: i32) -> serde_json::Value {
        let query = query.to_owned();
        let raw = tokio::task::spawn_blocking(move || {
            let q = CString::new(query).unwrap();
            let ptr = barechat_search_messages(handle_addr as *mut BareChatClient, q.as_ptr(), limit);
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        }).await.unwrap();
        serde_json::from_str(&raw)
            .unwrap_or_else(|e| panic!("barechat_search_messages must return valid JSON, got {raw:?}: {e}"))
    }

    async fn restore_handle(store: &str) -> usize {
        let db_path = store.to_owned();
        let handle_addr = tokio::task::spawn_blocking(move || {
            let db_c = CString::new(db_path.as_str()).unwrap();
            barechat_init(db_c.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(handle_addr != 0, "barechat_init must restore the just-saved session");
        handle_addr
    }

    /// The core, previously-unproven claim: a real message really is found
    /// by content through the real FFI call, AND the `limit` parameter
    /// (previously silently ignored — see the fix's own doc comment) is now
    /// genuinely enforced. Both halves are falsified in both directions in
    /// one test: without the fix this would return all 5 seeded matches
    /// regardless of the limit=2 request (proven true by the second,
    /// generous-limit call below actually finding all 5); with the fix, the
    /// limit=2 call is capped.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs the real mrgd homeserver at 127.0.0.1:8449"]
    async fn finds_a_real_message_and_respects_the_requested_limit() {
        init_logging();
        let suffix = unique_suffix();
        let user = format!("bc_searchffi_{suffix}");
        let password = "search-ffi-pw-1!";
        let store = temp_store("main");
        let token = format!("findme{suffix}");

        let matching_bodies: Vec<String> = (0..5).map(|i| format!("{token} message number {i}")).collect();
        let mut all_bodies = matching_bodies.clone();
        all_bodies.push("this one has nothing to do with the search term".to_owned());

        let room_id = register_persist_and_seed(
            &user, password, &store, &format!("bc-search-ffi-{suffix}"), false, &all_bodies,
        ).await;

        let handle_addr = restore_handle(&store).await;

        // Give the server's own search index a moment — it indexes on
        // persist, not on any client's sync, but isn't guaranteed to be
        // synchronous with the /send response.
        let mut parsed = serde_json::Value::Null;
        for attempt in 0..10 {
            parsed = ffi_search(handle_addr, &token, 2).await;
            let len = parsed.as_array().map(|a| a.len()).unwrap_or(0);
            if len > 0 { break; }
            eprintln!("[search-ffi] attempt {attempt}: 0 results yet, retrying");
            tokio::time::sleep(std::time::Duration::from_secs(1)).await;
        }

        eprintln!("[search-ffi] limit=2 search for {token:?} -> {parsed}");
        let results = parsed.as_array().unwrap_or_else(|| panic!("successful search must return a JSON array, got {parsed}"));
        assert!(!results.is_empty(), "REQ-FIND-016: a real message containing the searched term must be found via the real /search endpoint — this is the core, previously-unproven claim");
        assert!(
            results.len() <= 2,
            "the fix for the previously-ignored `limit` parameter must cap the FFI response at the requested limit (2), got {} results: {parsed}",
            results.len()
        );
        for r in results {
            let body = r.get("body").and_then(|b| b.as_str()).unwrap_or("");
            assert!(body.contains(&token), "every returned result must actually contain the searched term, got body {body:?}");
            let rid = r.get("room_id").and_then(|v| v.as_str()).unwrap_or("");
            assert_eq!(rid, room_id.as_str(), "result must be attributed to the room it was actually sent in");
            assert!(!r.get("event_id").and_then(|v| v.as_str()).unwrap_or("").is_empty(), "result must carry a real event_id (needed for jump-to-context)");
            assert!(!r.get("sender").and_then(|v| v.as_str()).unwrap_or("").is_empty(), "result must carry a real sender");
        }

        // Generous limit: confirms all 5 seeded matches are genuinely
        // reachable, which is what proves the limit=2 cap above was the
        // fix actually working rather than "only 2 ever existed".
        let full = ffi_search(handle_addr, &token, 20).await;
        let full_results = full.as_array().unwrap_or_else(|| panic!("array expected, got {full}"));
        assert_eq!(
            full_results.len(), matching_bodies.len(),
            "with a generous limit, every one of the {} seeded matching messages must be found, got: {full}",
            matching_bodies.len()
        );

        tokio::task::spawn_blocking(move || { barechat_destroy(handle_addr as *mut BareChatClient); }).await.unwrap();
    }

    /// Falsification, direction 2 (no false positives): a term that was
    /// never sent anywhere must come back empty — not an error, not a
    /// spurious match.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs the real mrgd homeserver at 127.0.0.1:8449"]
    async fn returns_no_results_for_a_term_that_was_never_sent() {
        init_logging();
        let suffix = unique_suffix();
        let user = format!("bc_searchffi_neg_{suffix}");
        let password = "search-ffi-pw-2!";
        let store = temp_store("neg");
        let seeded = format!("unrelatedcontent{suffix}");
        let absent_term = format!("nonexistentnonce{suffix}xyz");

        register_persist_and_seed(
            &user, password, &store, &format!("bc-search-ffi-neg-{suffix}"), false, &[seeded],
        ).await;

        let handle_addr = restore_handle(&store).await;

        let parsed = ffi_search(handle_addr, &absent_term, 20).await;
        eprintln!("[search-ffi] negative-control search for {absent_term:?} -> {parsed}");
        let results = parsed.as_array().unwrap_or_else(|| panic!("even a no-match search must return a JSON array, not an error: {parsed}"));
        assert!(results.is_empty(), "a term that was never sent anywhere must return zero results, got: {parsed}");

        tokio::task::spawn_blocking(move || { barechat_destroy(handle_addr as *mut BareChatClient); }).await.unwrap();
    }

    /// Confirms the documented Matrix limitation live: server-side search
    /// cannot see into an end-to-end-encrypted room, because the server
    /// only ever stores ciphertext there. Not a defect in
    /// `barechat_search_messages` — this is the fact that decides how any
    /// UI built on top of it must behave for encrypted rooms (fall back to
    /// the existing local/loaded-timeline filter there; never claim
    /// full-history server search works for an encrypted room).
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs the real mrgd homeserver at 127.0.0.1:8449"]
    async fn does_not_find_content_in_encrypted_rooms() {
        init_logging();
        let suffix = unique_suffix();
        let user = format!("bc_searchffi_enc_{suffix}");
        let password = "search-ffi-pw-3!";
        let store = temp_store("enc");
        let token = format!("encryptedfindme{suffix}");

        register_persist_and_seed(
            &user, password, &store, &format!("bc-search-ffi-enc-{suffix}"), true,
            &[format!("{token} secret plaintext")],
        ).await;

        let handle_addr = restore_handle(&store).await;

        // Same short retry window as the positive test, so a slow index
        // isn't mistaken for "correctly not found".
        let mut parsed = serde_json::Value::Null;
        for _ in 0..5 {
            parsed = ffi_search(handle_addr, &token, 20).await;
            tokio::time::sleep(std::time::Duration::from_secs(1)).await;
        }
        eprintln!("[search-ffi] encrypted-room search for {token:?} -> {parsed}");
        let results = parsed.as_array().unwrap_or_else(|| panic!("array expected, got {parsed}"));
        assert!(
            results.is_empty(),
            "a message sent into an end-to-end-encrypted room must not be findable by plaintext \
             content via the server-side /search endpoint — the server only ever has ciphertext; \
             if this is non-empty either the room did not end up encrypted or the server \
             unexpectedly indexed plaintext, and either way the UI-design assumption this test \
             backs is wrong: {parsed}"
        );

        tokio::task::spawn_blocking(move || { barechat_destroy(handle_addr as *mut BareChatClient); }).await.unwrap();
    }
}
