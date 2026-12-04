// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// FC #267 ("Inviting multiple users with PL100 to a story room merges their
// story into the first user") / REQ-ROOM-035: find_own_story_room and
// barechat_story_feed used to decide "is this account this room's owner" by
// checking whether it currently holds power level >= 100 in a story-typed
// room — a signal any pre-existing room-admin action can grant to a SECOND
// account at any time (room_settings.dart's member list calls the exact
// same generic barechat_set_user_power_level FFI for every room type; story
// rooms are ordinary Matrix rooms and get no special exemption from it).
// Live against the real, external homeserver at 127.0.0.1:8449 (mrgd's, not
// ours), same as every other story/e2ee audit entry's evidence.
//
// IMPORTANT, discovered while writing this test (see
// room_type_never_resolves_against_real_homeserver below, a SEPARATE,
// pre-existing defect this pass found and documents but does not fix): this
// real homeserver silently strips the `type` key out of `creation_content`
// for every room, unconditionally — proven true even for the Matrix spec's
// own `m.space` value, and even via a hand-built HTTP request that bypasses
// ruma/matrix-sdk's own serialization entirely, so this is not a client-side
// bug. That means `room.room_type()` never returns `Some(STORY_TYPE)` for
// ANY room here, from ANY account (including the room's own creator), so
// find_own_story_room's/barechat_story_feed's STORY_TYPE scan filter cannot
// currently be exercised end-to-end against this real homeserver at all —
// the first test below therefore checks the actual FIXED SIGNAL
// (`room.creators()` vs bare power level) directly, rather than through
// find_own_story_room/barechat_story_feed's full scan, which the room_type()
// defect would make pass (or fail) for the wrong reason regardless of this
// fix. The creators()-based fix in find_own_story_room/barechat_story_feed
// is still the objectively correct ownership signal, and becomes load-bearing
// again the moment the room_type()-detection defect is separately fixed
// (e.g. by switching to a dedicated state-event marker, following the same
// pattern `m.space.child` already proves works against this homeserver).
#[cfg(test)]
mod story_room_ownership_fc267 {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_suffix() -> u128 {
        SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()
    }

    fn temp_store(label: &str) -> String {
        let dir = std::env::temp_dir().join(format!("bc_story_owner_{}_{}", label, unique_suffix()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    async fn register_fresh(username: &str, password: &str, store: &str) -> Client {
        let client = make_client(&test_homeserver(), Some(store), None).await.expect("make_client");
        let mut request = register_api::v3::Request::new();
        request.username = Some(username.to_owned());
        request.password = Some(password.to_owned());
        request.initial_device_display_name = Some("BareChat-story-owner-test".to_owned());
        register_with_uia_loop(&client, request).await.expect("register (dummy UIA)");
        client
    }

    async fn pump_sync(client: &Client, rounds: usize) {
        let mut token: Option<String> = None;
        for _ in 0..rounds {
            let settings = match &token {
                Some(t) => SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            if let Ok(resp) = client.sync_once(settings).await {
                token = Some(resp.next_batch);
            }
        }
    }

    /// The actual FC #267 root cause, isolated from the unrelated room_type()
    /// defect documented below: owner creates an (ordinary, encrypted) room,
    /// invites a viewer, and later promotes that viewer to PL100 in the SAME
    /// room — exactly what room_settings.dart's generic "make admin"
    /// member-list action does for ANY room, story rooms included, since
    /// nothing exempts them from it. A bare "power level >= 100" ownership
    /// check (this function's behaviour before the fix) is fooled by this:
    /// it would make find_own_story_room treat the promoted viewer as owning
    /// the OWNER's room too, so the viewer's own next `ensure_story_room_impl`
    /// call (posting their own story) would reuse — merge their post into —
    /// the owner's existing room instead of creating a separate one of their
    /// own. `room.creators()` reads the immutable `m.room.create` sender
    /// instead, which a later power-level grant can never alter.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn creators_survive_a_later_pl100_promotion_but_bare_power_level_does_not() {
        init_logging();
        let suffix = unique_suffix();
        let owner_user = format!("bc_story_owner_{}", suffix);
        let viewer_user = format!("bc_story_viewer_{}", suffix);
        let password = "story-owner-fc267-pw-1!";

        let owner = register_fresh(&owner_user, password, &temp_store("owner")).await;
        let viewer = register_fresh(&viewer_user, password, &temp_store("viewer")).await;
        let owner_id = owner.user_id().expect("owner has a user id").to_owned();
        let viewer_id = viewer.user_id().expect("viewer has a user id").to_owned();

        let mut req = create_room::v3::Request::new();
        req.preset = Some(create_room::v3::RoomPreset::PrivateChat);
        req.invite = vec![viewer_id.clone()];
        let owners_room = owner.create_room(req).await.expect("create owner's room");
        owners_room.enable_encryption().await.expect("enable_encryption");
        let owners_room_id = owners_room.room_id().to_owned();

        pump_sync(&viewer, 2).await;
        viewer.join_room_by_id(&owners_room_id).await.expect("viewer joins");
        pump_sync(&owner, 2).await;
        pump_sync(&viewer, 2).await;

        // Owner promotes viewer to PL100 in the SAME room — the exact
        // action room_settings.dart's member list exposes for any room.
        owners_room
            .update_power_levels(vec![(&viewer_id, ruma::Int::from(100))])
            .await
            .expect("promote viewer to PL100");
        pump_sync(&owner, 2).await;
        pump_sync(&viewer, 2).await;

        // Control: the OLD, buggy signal (bare PL100) does now hold for the
        // viewer in this room — proving the promotion really happened and
        // really would have fooled the pre-fix check.
        let viewer_room = viewer.get_room(&owners_room_id).expect("viewer has the room locally");
        let viewer_level = viewer_room.get_user_power_level(&viewer_id).await.unwrap_or(UserPowerLevel::Int(ruma::Int::from(0)));
        assert!(viewer_level >= ruma::Int::from(100), "viewer should hold PL100 in the owner's room after promotion");

        // The FIX under test: room.creators() must still say only the
        // owner created this room, never the merely-promoted viewer — this
        // is exactly the signal find_own_story_room/barechat_story_feed now
        // use instead of bare power level (see this file's earlier diff).
        let creators = viewer_room.creators().expect("room.creators() should resolve from the synced create event");
        assert!(creators.iter().any(|u| u == &owner_id), "owner must be among the room's creators");
        assert!(!creators.iter().any(|u| u == &viewer_id), "a merely-promoted viewer must NOT be counted as a creator");

        // And from the owner's own side, unaffected by the promotion.
        let owners_creators = owners_room.creators().expect("owner's own handle should also resolve creators()");
        assert!(owners_creators.iter().any(|u| u == &owner_id));
        assert!(!owners_creators.iter().any(|u| u == &viewer_id));
    }

    /// Documents a SEPARATE, pre-existing defect found while writing the
    /// test above, external to this codebase: this real homeserver strips
    /// the `type` key out of `creation_content` for every room it creates,
    /// unconditionally — proven three independent ways below (this
    /// account's own local room handle right after creation and after five
    /// extra syncs, a value re-fetched fresh via `Client::get_room`, and a
    /// value read straight off the SERVER via a raw state-event GET) — and
    /// it does this for the Matrix spec's OWN `m.space` value exactly as it
    /// does for this app's custom `im.barechat.story`, so this is not a
    /// custom-value-specific rejection, and a hand-built HTTP POST that
    /// bypasses ruma/matrix-sdk's request serialization entirely shows the
    /// exact same stripped result, so this is not a client-side
    /// serialization bug either. Net effect: `room.room_type()` never
    /// resolves to the type it was created with, for anyone, against this
    /// real target homeserver — which is *why* the test above deliberately
    /// checks `room.creators()` directly rather than through
    /// find_own_story_room's/barechat_story_feed's full STORY_TYPE-filtered
    /// scan (that scan's very first line would always `continue` past every
    /// room here, masking whichever ownership check follows it, fixed or
    /// not). Not fixed by this pass — this is a materially different,
    /// pre-existing defect from the one this pass was scoped to (see this
    /// pass's audit entry for the follow-up this was split into).
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn room_type_never_resolves_against_real_homeserver() {
        init_logging();
        let suffix = unique_suffix();
        let owner_user = format!("bc_story_roomtype_{}", suffix);
        let password = "story-roomtype-defect-pw-1!";
        let owner = register_fresh(&owner_user, password, &temp_store("roomtype")).await;

        let mut creation_content = create_room::v3::CreationContent::new();
        creation_content.room_type = Some(RoomType::from(STORY_TYPE));
        let raw_creation_content = ruma::serde::Raw::new(&creation_content).expect("serialize creation_content");
        let mut req = create_room::v3::Request::new();
        req.preset = Some(create_room::v3::RoomPreset::PrivateChat);
        req.creation_content = Some(raw_creation_content);
        let room = owner.create_room(req).await.expect("create room with custom type");
        room.enable_encryption().await.expect("enable_encryption");

        assert_eq!(room.room_type().as_ref().map(|t| t.as_str()), None, "room_type() should be None right after creation (a bare local stub) — this line is not the defect, see below");
        pump_sync(&owner, 5).await;
        assert_eq!(
            room.room_type().as_ref().map(|t| t.as_str()),
            None,
            "EXTERNAL HOMESERVER DEFECT no longer reproduces: room_type() now resolves after syncing. \
             If this starts failing, the room_type()-detection redesign this was split out for may no \
             longer be necessary — re-check find_own_story_room/barechat_story_feed's STORY_TYPE scan live."
        );
        if let Some(fresh) = owner.get_room(room.room_id()) {
            assert_eq!(fresh.room_type().as_ref().map(|t| t.as_str()), None, "a freshly re-fetched Room handle should show the same stripped result");
        }

        // Ground truth: ask the SERVER directly what it actually persisted,
        // bypassing matrix-sdk's local cache entirely.
        let state_req = ruma::api::client::state::get_state_event_for_key::v3::Request::new(
            room.room_id().to_owned(),
            ruma::events::StateEventType::RoomCreate,
            "".to_owned(),
        );
        let server_content: serde_json::Value = owner
            .send(state_req)
            .await
            .map(|resp| serde_json::from_str(resp.event_or_content.get()).unwrap_or_default())
            .expect("fetch server's own m.room.create content");
        assert!(
            server_content.get("type").is_none(),
            "EXTERNAL HOMESERVER DEFECT no longer reproduces: the server now persists creation_content's \
             'type' field (got {server_content}). If this starts failing, the room_type()-detection \
             redesign this was split out for may no longer be necessary."
        );
    }
}

// REQ-ROOM-044 fix: `room_type_never_resolves_against_real_homeserver` above
// proved `room.room_type()`/`creation_content.type` never resolves against
// this real homeserver, for any account, even after several syncs. This
// module proves the FIX that replaces it: a dedicated custom state event
// (STORY_ROOM_MARKER_TYPE, "im.barechat.story_room", empty state key, sent
// by `ensure_story_room_impl` right after create+encrypt — see that fn's own
// comment for why AFTER, not before), detected by PRESENCE
// (`room_has_type_marker`) instead of by reading `creation_content` back —
// the exact shape `m.space.child` (`barechat_add_space_child`) already
// proves persists correctly as a plain state event against this exact
// homeserver. Live against the real, external homeserver at 127.0.0.1:8449
// (mrgd's, not ours), same as every other story/e2ee audit entry's evidence.
//
// Exercises the REAL production functions (`ensure_story_room_impl`,
// `find_own_story_room`), not a reimplementation of their logic, so this
// test would fail if those functions' actual code paths regressed — not
// just if the underlying `room_has_type_marker` primitive did.
#[cfg(test)]
mod story_room_marker_req_room_044 {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_suffix() -> u128 {
        SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()
    }

    fn temp_store(label: &str) -> String {
        let dir = std::env::temp_dir().join(format!("bc_story_marker_{}_{}", label, unique_suffix()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    async fn register_fresh(username: &str, password: &str, store: &str) -> Client {
        let client = make_client(&test_homeserver(), Some(store), None).await.expect("make_client");
        let mut request = register_api::v3::Request::new();
        request.username = Some(username.to_owned());
        request.password = Some(password.to_owned());
        request.initial_device_display_name = Some("BareChat-story-marker-test".to_owned());
        register_with_uia_loop(&client, request).await.expect("register (dummy UIA)");
        client
    }

    /// A genuinely fresh client/session for an ALREADY-registered account —
    /// new temp sqlite store, so its local cache starts completely empty.
    /// This is what REQ-ROOM-044's own `<verify>` clause means by "a fresh
    /// client/session with no prior local cache".
    async fn login_fresh(username: &str, password: &str, store: &str) -> Client {
        let client = make_client(&test_homeserver(), Some(store), None).await.expect("make_client (fresh login)");
        client.matrix_auth().login_username(username, password)
            .initial_device_display_name("BareChat-story-marker-test-fresh")
            .send().await.expect("login (fresh session, no prior local cache)");
        client
    }

    async fn pump_sync(client: &Client, rounds: usize) {
        let mut token: Option<String> = None;
        for _ in 0..rounds {
            let settings = match &token {
                Some(t) => SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            if let Ok(resp) = client.sync_once(settings).await {
                token = Some(resp.next_batch);
            }
        }
    }

    /// REQ-ROOM-044's own `<verify>` clause, proven three ways in one
    /// deterministic scenario:
    /// (1) a FRESH client/session for the room's own CREATOR — a brand new
    ///     `Client`/sqlite store, no prior local cache at all — resolves the
    ///     marker after syncing, through the REAL `find_own_story_room` scan.
    /// (2) a genuinely SEPARATE account (an invited viewer, never the
    ///     creator) resolves the SAME marker on the owner's room — the exact
    ///     signal `barechat_story_feed` depends on to list OTHER users'
    ///     story rooms.
    /// (3) FALSIFICATION, checked FIRST: an ordinary room with no marker is
    ///     NOT misclassified as a story room by either the low-level
    ///     primitive or the real scan.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn story_room_marker_resolves_for_fresh_session_and_other_members() {
        init_logging();
        let suffix = unique_suffix();
        let owner_user = format!("bc_story_marker_owner_{}", suffix);
        let viewer_user = format!("bc_story_marker_viewer_{}", suffix);
        let password = "story-marker-req044-pw-1!";

        let owner = register_fresh(&owner_user, password, &temp_store("owner")).await;
        let owner_id = owner.user_id().expect("owner has a user id").to_owned();
        let viewer = register_fresh(&viewer_user, password, &temp_store("viewer")).await;
        let viewer_id = viewer.user_id().expect("viewer has a user id").to_owned();

        // Real production path: creates + encrypts + marks the room.
        let room = ensure_story_room_impl(&owner).await.expect("ensure_story_room_impl");
        let room_id = room.room_id().to_owned();
        room.invite_user_by_id(&viewer_id).await.expect("invite viewer");

        pump_sync(&owner, 2).await;
        pump_sync(&viewer, 2).await;
        viewer.join_room_by_id(&room_id).await.expect("viewer joins");
        pump_sync(&owner, 2).await;
        pump_sync(&viewer, 2).await;

        // (3) FALSIFICATION control, checked before the positive assertions
        // so a check that always returns true can't hide behind them: an
        // ordinary, unmarked room must not be recognized as a story room.
        let mut plain_req = create_room::v3::Request::new();
        plain_req.preset = Some(create_room::v3::RoomPreset::PrivateChat);
        let plain_room = owner.create_room(plain_req).await.expect("create plain room");
        assert!(
            !room_has_type_marker(&owner, &plain_room, STORY_ROOM_MARKER_TYPE, STORY_TYPE).await,
            "an ordinary room with no marker must not be misclassified as a story room"
        );
        let same_session_found = find_own_story_room(&owner, &owner_id).await;
        assert_eq!(
            same_session_found.map(|r| r.room_id().to_owned()),
            Some(room_id.clone()),
            "find_own_story_room (same session) must still resolve to the REAL story room, not the plain one"
        );

        // (1) FRESH client/session for the owner — brand new Client/store,
        // no prior local cache — must resolve the marker and the real scan.
        let owner_fresh = login_fresh(&owner_user, password, &temp_store("owner_fresh")).await;
        pump_sync(&owner_fresh, 5).await;
        let fresh_room = owner_fresh.get_room(&room_id).expect("fresh session should have synced the room");
        assert!(
            room_has_type_marker(&owner_fresh, &fresh_room, STORY_ROOM_MARKER_TYPE, STORY_TYPE).await,
            "a FRESH client/session with no prior local cache must resolve the story-room marker"
        );
        let fresh_found = find_own_story_room(&owner_fresh, &owner_id).await;
        assert_eq!(
            fresh_found.map(|r| r.room_id().to_owned()),
            Some(room_id.clone()),
            "find_own_story_room must resolve the same room from a fresh session (empty local cache, no id-cache hit)"
        );

        // (2) A genuinely separate account (never the creator, and one that
        // — unlike owner_fresh above — has been syncing *incrementally*
        // since before this room's marker even existed, the realistic shape
        // of `barechat_story_feed`'s actual caller) must resolve the same
        // marker on the OWNER's room. This is the exact case that caught
        // room_has_type_marker's first (local-cache) implementation being
        // unreliable here — see that function's own doc comment.
        let viewer_room = viewer.get_room(&room_id).expect("viewer has the room locally");
        assert!(
            room_has_type_marker(&viewer, &viewer_room, STORY_ROOM_MARKER_TYPE, STORY_TYPE).await,
            "a genuinely separate member (never the creator) must also resolve the marker"
        );
        assert!(
            !viewer_room.creators().is_some_and(|c| c.iter().any(|u| u == &viewer_id)),
            "sanity: the viewer really is not this room's creator (so this is a real 'other member' check)"
        );
    }
}

// REQ-ROOM-044, Spaces side: the same `creation_content.room_type` defect
// that never resolves for story rooms (see the module above) is not
// specific to the `im.barechat.story` value — `room_type_never_resolves_
// against_real_homeserver` already showed this real homeserver drops
// creation_content's `type` key unconditionally, for ANY value — so
// `Room::is_space()` (which reads that same field) never resolves either.
// This module proves the fix on that side: `room_to_json`/`room_to_json_
// async`'s `is_space` field now resolves via SPACE_ROOM_MARKER_TYPE's
// presence (room_has_type_marker) instead. Builds the room the same way
// `barechat_create_space` itself does (create_room with
// `creation_content.room_type = RoomType::Space`, then the marker state
// event), rather than calling that `extern "C"` FFI function directly,
// since exercising it needs only the same matrix-sdk `Client`/`Room` calls
// this test already uses elsewhere. Live against the real, external
// homeserver at 127.0.0.1:8449 (mrgd's, not ours).
#[cfg(test)]
mod space_marker_req_room_044 {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_suffix() -> u128 {
        SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()
    }

    fn temp_store(label: &str) -> String {
        let dir = std::env::temp_dir().join(format!("bc_space_marker_{}_{}", label, unique_suffix()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    async fn register_fresh(username: &str, password: &str, store: &str) -> Client {
        let client = make_client(&test_homeserver(), Some(store), None).await.expect("make_client");
        let mut request = register_api::v3::Request::new();
        request.username = Some(username.to_owned());
        request.password = Some(password.to_owned());
        request.initial_device_display_name = Some("BareChat-space-marker-test".to_owned());
        register_with_uia_loop(&client, request).await.expect("register (dummy UIA)");
        client
    }

    async fn pump_sync(client: &Client, rounds: usize) {
        let mut token: Option<String> = None;
        for _ in 0..rounds {
            let settings = match &token {
                Some(t) => SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            if let Ok(resp) = client.sync_once(settings).await {
                token = Some(resp.next_batch);
            }
        }
    }

    /// (1) Creator's own session, (2) a genuinely separate member (invited,
    /// syncing incrementally — the same shape that caught the story-room
    /// marker check's first, local-cache-only implementation being
    /// unreliable), both resolve `is_space` via the marker. (3)
    /// FALSIFICATION: an ordinary room stays `is_space: false`.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn space_marker_resolves_via_room_to_json_for_creator_and_other_member() {
        let st = AccountState::shared();
        init_logging();
        let suffix = unique_suffix();
        let owner_user = format!("bc_space_marker_owner_{}", suffix);
        let viewer_user = format!("bc_space_marker_viewer_{}", suffix);
        let password = "space-marker-req044-pw-1!";

        let owner = register_fresh(&owner_user, password, &temp_store("owner")).await;
        let viewer = register_fresh(&viewer_user, password, &temp_store("viewer")).await;
        let viewer_id = viewer.user_id().expect("viewer has a user id").to_owned();

        // Mirrors barechat_create_space's real production body exactly.
        let mut creation_content = create_room::v3::CreationContent::new();
        creation_content.room_type = Some(RoomType::Space);
        let raw_creation_content = ruma::serde::Raw::new(&creation_content).expect("serialize creation_content");
        let mut req = create_room::v3::Request::new();
        req.invite = vec![viewer_id.clone()];
        req.creation_content = Some(raw_creation_content);
        req.preset = Some(create_room::v3::RoomPreset::PrivateChat);
        let space_room = owner.create_room(req).await.expect("create space room");
        space_room.send_state_event_raw(SPACE_ROOM_MARKER_TYPE, "", serde_json::json!({"marked": true})).await
            .expect("send space marker");
        let room_id = space_room.room_id().to_owned();

        pump_sync(&owner, 2).await;
        pump_sync(&viewer, 2).await;
        viewer.join_room_by_id(&room_id).await.expect("viewer joins");
        pump_sync(&owner, 2).await;
        pump_sync(&viewer, 2).await;

        // (3) FALSIFICATION, checked first: an ordinary room must not be
        // misclassified as a space.
        let mut plain_req = create_room::v3::Request::new();
        plain_req.preset = Some(create_room::v3::RoomPreset::PrivateChat);
        let plain_room = owner.create_room(plain_req).await.expect("create plain room");
        let plain_json = room_to_json_async(&st, &owner, &plain_room).await;
        assert_eq!(
            plain_json["is_space"], serde_json::json!(false),
            "an ordinary room with no marker must not be misclassified as a space"
        );

        // (1) The creator's own (original, same-session) room handle.
        let owner_json = room_to_json_async(&st, &owner, &space_room).await;
        assert_eq!(
            owner_json["is_space"], serde_json::json!(true),
            "the creator's own session must resolve is_space via the marker"
        );

        // (2) A genuinely separate member, never the creator.
        let viewer_room = viewer.get_room(&room_id).expect("viewer has the room locally");
        let viewer_json = room_to_json_async(&st, &viewer, &viewer_room).await;
        assert_eq!(
            viewer_json["is_space"], serde_json::json!(true),
            "a genuinely separate member (never the creator) must also resolve is_space via the marker"
        );
    }
}
