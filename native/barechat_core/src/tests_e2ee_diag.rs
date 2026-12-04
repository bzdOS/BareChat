// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── e2ee root-cause diagnostic (agent/e2ee-rootcause) ────────────────
//
// Narrow, decisive measurement of why the RECEIVING side of E2EE never
// decrypts (see task brief — a previous pass proved SENDING works: a real
// m.room.encrypted event with megolm ciphertext lands on the server, but
// the recipient's local crypto store shows zero Olm sessions and only ONE
// known device (almost certainly its own), meaning /keys/query never
// brought the other side's device list in. This test reuses the exact
// production helpers (make_client, register_with_uia_loop, and the same
// create_room/enable_encryption/send_raw/sync_once calls
// barechat_create_room/barechat_send_message/barechat_sync use) against
// the REAL, external, not-ours homeserver at 127.0.0.1:8449 (server_name
// "localhost"), with two freshly-registered `bc_`-prefixed accounts, and
// RUST_LOG turned up so matrix-sdk-crypto's own tracing tells us whether
// /keys/query was ever issued, and if so what it returned.
#[cfg(test)]
mod e2ee_rootcause_diagnostic {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_suffix() -> u128 {
        SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()
    }

    fn temp_store(label: &str) -> String {
        let dir = std::env::temp_dir().join(format!("bc_e2ee_rootcause_{}_{}", label, unique_suffix()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    async fn register_fresh(username: &str, password: &str, store: &str) -> Client {
        let client = make_client(&test_homeserver(), Some(store), None).await.expect("make_client");
        let mut request = register_api::v3::Request::new();
        request.username = Some(username.to_owned());
        request.password = Some(password.to_owned());
        request.initial_device_display_name = Some("BareChat-e2ee-rootcause".to_owned());
        register_with_uia_loop(&client, request).await.expect("register (dummy UIA)");
        client
    }

    /// Drives `client.sync_once()` in a tight loop `rounds` times, exactly
    /// the same primitive barechat_sync/barechat_sync_start use in
    /// production (see either's own doc comment) — this is what's supposed
    /// to drive the crypto machine's `send_outgoing_requests()` (and thus
    /// any pending `/keys/query`), per matrix-sdk-0.18.0's own
    /// `Client::sync_once` source at client/mod.rs:2835.
    async fn pump_sync(client: &Client, rounds: usize, label: &str) {
        let mut token: Option<String> = None;
        for i in 0..rounds {
            let settings = match &token {
                Some(t) => SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            match client.sync_once(settings).await {
                Ok(resp) => {
                    // Direct measurement of the SyncResponse's own `to_device`
                    // field (matrix-sdk-base-0.18.0 src/sync.rs:59,
                    // `Vec<ProcessedToDeviceEvent>`) — bypasses whatever log
                    // target matrix-sdk-crypto/base do or don't emit at, so
                    // this can't be a logging-filter gap.
                    eprintln!(
                        "[diag:{label}] sync_once round {i} ok, next_batch={}, to_device.len()={}, rooms.joined={}",
                        resp.next_batch, resp.to_device.len(), resp.rooms.joined.len()
                    );
                    token = Some(resp.next_batch);
                }
                Err(e) => eprintln!("[diag:{label}] sync_once round {i} FAILED: {e}"),
            }
        }
    }

    /// Point 3 of the post-fix verification: does OUR OWN race exist?
    ///
    /// The reference test above gives Erin two sync rounds after Frank joins
    /// before she sends, which is headroom a real user's create -> invite ->
    /// type -> send sequence does not guarantee. This one removes exactly that
    /// headroom and changes nothing else: Erin sends the instant Frank has
    /// joined, without syncing to observe the join.
    ///
    /// Why it matters: share_room_key picks its recipients from the LOCAL state
    /// store (matrix-sdk-base-0.18.0/src/client.rs:1021) and never fetches. If
    /// Erin has not yet processed Frank's m.room.member event, she shares the
    /// key with nobody -- and that SUCCEEDS, silently. This test measures how
    /// many of Frank's devices Erin knows at the moment of sending, which is
    /// the number that decides whether the message is readable.
    ///
    /// Deliberately measured, not the field this project already got wrong:
    /// SyncResponse.to_device.len() CANNOT see room-key delivery, because
    /// matrix-sdk-crypto's receive_sync_changes returns room keys in a separate
    /// Vec<RoomKeyInfo> (machine/mod.rs:1728) that never reaches
    /// SyncResponse.to_device. It reads 0 whether decryption works or not. The
    /// only honest signal is whether Frank can read the plaintext body.
    ///
    /// Run with:
    ///   cargo test --lib e2ee_rootcause_diagnostic::send_immediately -- --nocapture --test-threads=1
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn send_immediately_after_join_without_sync_headroom() {
        init_logging();
        let suffix = unique_suffix();
        let erin_user = format!("bc_race_a_{}", suffix);
        let frank_user = format!("bc_race_b_{}", suffix);
        let password = "e2ee-race-diag-pw-1!";

        let erin = register_fresh(&erin_user, password, &temp_store("race_a")).await;
        let frank = register_fresh(&frank_user, password, &temp_store("race_b")).await;
        let frank_id = frank.user_id().expect("frank has a user id").to_owned();
        eprintln!("[race] erin={:?} frank={:?}", erin.user_id(), frank.user_id());

        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-e2ee-race-{}", suffix));
        req.invite = vec![frank_id.clone()];
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = erin.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        eprintln!("[race] room {room_id} created, encryption enabled");

        // Erin needs the room in her local store at all, or send has nothing to
        // send to. This is not the headroom under test -- the headroom is the
        // sync round that lets her observe Frank's JOIN, and that is what we omit.
        pump_sync(&erin, 2, "race-erin-post-create").await;

        frank.join_room_by_id(&room_id).await.expect("frank joins");
        // Frank MUST get his own sync rounds here, and this is not headroom for
        // the thing under test -- it is what lets Frank's client upload its
        // device_keys at all. The homeserver's maintainer pointed out the
        // chicken-and-egg: a member's devices can only appear in anyone's
        // /keys/query AFTER that member has uploaded them. Omitting this made an
        // earlier version of this test remove TWO variables while claiming to
        // remove one, so "0 devices" could equally have meant "Frank never
        // uploaded" rather than "Erin never queried". Keeping it isolates the
        // variable actually under test: Erin's own opportunity to observe the
        // join and query for his devices.
        pump_sync(&frank, 2, "race-frank-post-join").await;
        eprintln!("[race] frank joined AND synced (device_keys uploaded); erin does NOT sync before sending");

        // THE MEASUREMENT, taken at the moment of sending.
        let members_at_send = erin
            .state_store()
            .get_user_ids(&room_id, RoomMemberships::ACTIVE)
            .await
            .unwrap_or_default();
        let devices_at_send = erin.encryption().get_user_devices(&frank_id).await.map(|d| d.devices().count());
        eprintln!("[race] AT SEND TIME: erin's local members={:?}", members_at_send);
        eprintln!("[race] AT SEND TIME: erin knows {:?} device(s) for frank", devices_at_send);

        let erin_room = erin.get_room(&room_id).expect("erin has the room locally");
        match erin_room
            .send_raw("m.room.message", serde_json::json!({"msgtype":"m.text","body":"race probe"}))
            .await
        {
            Ok(r) => eprintln!("[race] send SUCCEEDED: event_id={}", r.response.event_id),
            Err(e) => eprintln!("[race] send FAILED: {e}"),
        }

        // Generous receive window: we are asking whether the key EVER arrives,
        // not how fast. A pass here with a slow arrival is still a pass.
        pump_sync(&frank, 6, "race-frank-recv").await;

        let frank_room = frank.get_room(&room_id).expect("frank has the room locally");
        let mut opts = MessagesOptions::backward();
        opts.limit = ruma::UInt::new(10).unwrap();
        let msgs = frank_room.messages(opts).await.expect("frank fetches messages");
        let mut readable = false;
        for ev in &msgs.chunk {
            let v: serde_json::Value = match serde_json::to_value(ev.raw().json()) {
                Ok(v) => v, Err(_) => continue,
            };
            let body = v.pointer("/content/body").and_then(|b| b.as_str()).unwrap_or("");
            let ty = v.pointer("/type").and_then(|b| b.as_str()).unwrap_or("");
            eprintln!("[race] frank sees type={ty} body={body:?}");
            if body == "race probe" { readable = true; }
        }

        eprintln!("[race] === VERDICT ===");
        eprintln!("[race] devices known to erin at send time: {:?}", devices_at_send);
        eprintln!(
            "[race] frank could read the plaintext: {} -- {}",
            readable,
            if readable {
                "NO RACE: sending without sync headroom still delivered a usable key"
            } else {
                "RACE CONFIRMED: key shared with too few devices, message unreadable"
            }
        );
    }

    /// REQ-E2EE-016 fix verification. Exact same scenario as
    /// `send_immediately_after_join_without_sync_headroom` above (same zero
    /// headroom before Erin sends) with exactly one line added:
    /// `ensure_recipient_devices_fresh(&erin_room).await` immediately before
    /// the send, exactly what `barechat_send_message`/`barechat_send_reply`/
    /// `barechat_send_call_event`/edit/reaction now all do in production.
    /// Unlike the test above (which only prints a verdict), this one
    /// `assert!`s: it must FAIL loudly if the fix regresses.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn fix_send_immediately_after_join_without_sync_headroom() {
        let st = AccountState::shared();
        init_logging();
        let suffix = unique_suffix();
        let erin_user = format!("bc_racefix_a_{}", suffix);
        let frank_user = format!("bc_racefix_b_{}", suffix);
        let password = "e2ee-race-diag-pw-1!";

        let erin = register_fresh(&erin_user, password, &temp_store("racefix_a")).await;
        let frank = register_fresh(&frank_user, password, &temp_store("racefix_b")).await;
        let frank_id = frank.user_id().expect("frank has a user id").to_owned();

        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-e2ee-racefix-{}", suffix));
        req.invite = vec![frank_id.clone()];
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = erin.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();

        pump_sync(&erin, 2, "racefix-erin-post-create").await;
        frank.join_room_by_id(&room_id).await.expect("frank joins");
        pump_sync(&frank, 2, "racefix-frank-post-join").await;
        eprintln!("[racefix] frank joined AND synced; erin does NOT sync before sending (same race as before)");

        let devices_before_fix = erin.encryption().get_user_devices(&frank_id).await.map(|d| d.devices().count());
        eprintln!("[racefix] devices erin knows for frank BEFORE the fix call: {:?}", devices_before_fix);

        let erin_room = erin.get_room(&room_id).expect("erin has the room locally");

        // THE FIX, applied exactly as production now does in
        // barechat_send_message/barechat_send_reply/barechat_send_call_event/
        // edit/reaction: force a live /keys/query for active room members
        // immediately before sending.
        ensure_recipient_devices_fresh(&st, &erin_room).await;

        let devices_after_fix = erin.encryption().get_user_devices(&frank_id).await.map(|d| d.devices().count());
        eprintln!("[racefix] devices erin knows for frank AFTER the fix call: {:?}", devices_after_fix);
        assert_eq!(
            devices_after_fix.as_ref().ok(),
            Some(&1usize),
            "fix should have brought frank's device into erin's local crypto store via a live /keys/query"
        );

        let send_result = erin_room
            .send_raw("m.room.message", serde_json::json!({"msgtype":"m.text","body":"racefix probe"}))
            .await;
        assert!(send_result.is_ok(), "send should still succeed: {:?}", send_result.err());

        pump_sync(&frank, 6, "racefix-frank-recv").await;

        let frank_room = frank.get_room(&room_id).expect("frank has the room locally");
        let mut opts = MessagesOptions::backward();
        opts.limit = ruma::UInt::new(10).unwrap();
        let msgs = frank_room.messages(opts).await.expect("frank fetches messages");
        let mut readable = false;
        for ev in &msgs.chunk {
            let v: serde_json::Value = match serde_json::to_value(ev.raw().json()) {
                Ok(v) => v, Err(_) => continue,
            };
            let body = v.pointer("/content/body").and_then(|b| b.as_str()).unwrap_or("");
            let ty = v.pointer("/type").and_then(|b| b.as_str()).unwrap_or("");
            eprintln!("[racefix] frank sees type={ty} body={body:?}");
            if body == "racefix probe" { readable = true; }
        }

        assert!(
            readable,
            "FIX DID NOT WORK: frank still could not decrypt/read erin's message sent \
             immediately after his join, with no sync headroom on erin's side"
        );

        // Other half of the acceptance evidence: the SERVER's own copy of
        // this event must still be genuine ciphertext — frank.messages()
        // above decrypts client-side, which could hide a case where this
        // "fix" actually weakened encryption (e.g. by sending plaintext).
        // A raw, undecrypted request (bypassing matrix-sdk's own decrypt
        // pipeline, same primitive REQ-E2EE-016's original evidence used)
        // proves that didn't happen.
        let mut raw_req = get_message_events::v3::Request::new(
            room_id.clone(),
            Direction::Backward,
        );
        raw_req.limit = ruma::UInt::new(10).unwrap();
        let raw_resp = frank.send(raw_req).await.expect("raw messages fetch");
        let mut saw_ciphertext = false;
        for raw_ev in &raw_resp.chunk {
            let v: serde_json::Value = serde_json::to_value(raw_ev.json()).unwrap_or_default();
            if v.get("type").and_then(|t| t.as_str()) == Some("m.room.encrypted") {
                let alg = v.pointer("/content/algorithm").and_then(|a| a.as_str());
                let has_ciphertext = v.pointer("/content/ciphertext").is_some();
                eprintln!("[racefix] server's RAW copy: algorithm={:?} has_ciphertext={}", alg, has_ciphertext);
                if alg == Some("m.megolm.v1.aes-sha2") && has_ciphertext {
                    saw_ciphertext = true;
                }
            }
        }
        assert!(
            saw_ciphertext,
            "the server's own stored copy of the event must be genuine megolm ciphertext — \
             the fix must not have weakened encryption to make decryption succeed"
        );
        eprintln!("[racefix] === VERDICT: FIX CONFIRMED — frank read real plaintext AND the \
                    server's own copy is still genuine ciphertext ===");
    }

    /// REQ-E2EE-016 gap closure. The original fix only reached
    /// `barechat_send_message`/`barechat_send_call_event`/
    /// `barechat_send_reaction`/`barechat_edit_message`/`barechat_send_reply`;
    /// `barechat_send_beacon_update`, `barechat_send_poll_response` and
    /// `barechat_post_story` shared the identical bug and were scoped out.
    /// This test reproduces the EXACT same zero-sync-headroom race as
    /// `fix_send_immediately_after_join_without_sync_headroom` above, but
    /// sends the three previously-uncovered content shapes — `m.beacon`
    /// (via `room.send`, exactly what `barechat_send_beacon_update` now
    /// does), a raw `m.poll.response` (via `room.send_raw`, exactly what
    /// `barechat_send_poll_response` now does), and an
    /// `im.barechat.story`-typed `RoomMessageEventContent` (via `room.send`,
    /// exactly what `barechat_post_story` now does) — each immediately
    /// preceded by `ensure_recipient_devices_fresh(&erin_room)`, the same
    /// call each of those three functions was just given. All three must be
    /// readable by Frank with no sync headroom on Erin's side, proving the
    /// shared fix function genuinely closes the race for these content
    /// shapes too, not just plain `m.room.message`.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn fix_beacon_poll_story_sends_after_join_without_sync_headroom() {
        let st = AccountState::shared();
        init_logging();
        let suffix = unique_suffix();
        let erin_user = format!("bc_racefix2_a_{}", suffix);
        let frank_user = format!("bc_racefix2_b_{}", suffix);
        let password = "e2ee-race-diag-pw-2!";

        let erin = register_fresh(&erin_user, password, &temp_store("racefix2_a")).await;
        let frank = register_fresh(&frank_user, password, &temp_store("racefix2_b")).await;
        let frank_id = frank.user_id().expect("frank has a user id").to_owned();

        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-e2ee-racefix2-{}", suffix));
        req.invite = vec![frank_id.clone()];
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = erin.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();

        pump_sync(&erin, 2, "racefix2-erin-post-create").await;
        frank.join_room_by_id(&room_id).await.expect("frank joins");
        pump_sync(&frank, 2, "racefix2-frank-post-join").await;
        eprintln!("[racefix2] frank joined AND synced; erin does NOT sync before sending (same race)");

        let erin_room = erin.get_room(&room_id).expect("erin has the room locally");

        // Shape 1: m.beacon (barechat_send_beacon_update's exact content type).
        ensure_recipient_devices_fresh(&st, &erin_room).await;
        let fake_beacon_info_id = EventId::parse(format!("${}:localhost", "a".repeat(43))).expect("valid fake event id");
        let beacon_content = BeaconEventContent::new(fake_beacon_info_id.clone(), "geo:1.0,2.0".to_string(), None);
        let beacon_result = erin_room.send(beacon_content).await;
        assert!(beacon_result.is_ok(), "beacon send should succeed: {:?}", beacon_result.err());

        // Shape 2: raw m.poll.response (barechat_send_poll_response's exact shape).
        ensure_recipient_devices_fresh(&st, &erin_room).await;
        let poll_content = serde_json::json!({
            "m.relates_to": { "rel_type": "m.reference", "event_id": fake_beacon_info_id.to_string() },
            "m.selections": ["answer-1"],
        });
        let poll_result = erin_room.send_raw("m.poll.response", poll_content).await;
        assert!(poll_result.is_ok(), "poll response send should succeed: {:?}", poll_result.err());

        // Shape 3: im.barechat.story-typed RoomMessageEventContent
        // (barechat_post_story's exact shape, minus the actual media upload
        // — irrelevant to the device-freshness race under test here).
        ensure_recipient_devices_fresh(&st, &erin_room).await;
        let story_msgtype = MessageType::new(
            STORY_TYPE,
            "Sent a photo story".to_string(),
            serde_json::Map::new(),
        ).expect("valid story msgtype");
        let story_result = erin_room.send(RoomMessageEventContent::new(story_msgtype)).await;
        assert!(story_result.is_ok(), "story send should succeed: {:?}", story_result.err());

        pump_sync(&frank, 6, "racefix2-frank-recv").await;

        let frank_room = frank.get_room(&room_id).expect("frank has the room locally");
        let mut opts = MessagesOptions::backward();
        opts.limit = ruma::UInt::new(10).unwrap();
        let msgs = frank_room.messages(opts).await.expect("frank fetches messages");
        let mut saw_beacon = false;
        let mut saw_poll = false;
        let mut saw_story = false;
        for ev in &msgs.chunk {
            let v: serde_json::Value = match serde_json::to_value(ev.raw().json()) {
                Ok(v) => v, Err(_) => continue,
            };
            let ty = v.pointer("/type").and_then(|b| b.as_str()).unwrap_or("");
            eprintln!("[racefix2] frank sees decrypted type={ty}");
            match ty {
                "m.beacon" | "org.matrix.msc3672.beacon" => saw_beacon = true,
                "m.poll.response" => saw_poll = true,
                "m.room.message" => {
                    if v.pointer("/content/msgtype").and_then(|m| m.as_str()) == Some(STORY_TYPE) {
                        saw_story = true;
                    }
                }
                _ => {}
            }
        }

        assert!(saw_beacon, "FIX DID NOT WORK for beacon updates: frank could not decrypt the m.beacon event");
        assert!(saw_poll, "FIX DID NOT WORK for poll responses: frank could not decrypt the m.poll.response event");
        assert!(saw_story, "FIX DID NOT WORK for story posts: frank could not decrypt the im.barechat.story event");
        eprintln!("[racefix2] === VERDICT: FIX CONFIRMED for beacon/poll/story sends ===");
    }

    /// Root-cause measurement. Not `#[should_panic]` — every assertion is a
    /// direct `eprintln!` + explicit pass/fail summary at the end so the
    /// full picture prints even if we're wrong about which step fails.
    /// Run with:
    ///   RUST_LOG=matrix_sdk_crypto=debug,matrix_sdk::encryption=trace,matrix_sdk::http_client=debug \
    ///     cargo test --lib e2ee_rootcause_diagnostic:: -- --nocapture --test-threads=1
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn keys_query_and_decryption_across_two_real_accounts() {
        init_logging();
        let suffix = unique_suffix();
        let erin_user = format!("bc_erin_{}", suffix);
        let frank_user = format!("bc_frank_{}", suffix);
        let password = "e2ee-rootcause-diag-pw-1!";

        eprintln!(
            "[diag] registering {erin_user} and {frank_user} against {}",
            test_homeserver()
        );
        let erin_store = temp_store("erin");
        let frank_store = temp_store("frank");
        let erin = register_fresh(&erin_user, password, &erin_store).await;
        let frank = register_fresh(&frank_user, password, &frank_store).await;
        let frank_id = frank.user_id().expect("frank has a user id").to_owned();
        eprintln!("[diag] erin={:?} frank={:?}", erin.user_id(), frank.user_id());

        // Exactly barechat_create_room's own path: create_room() then
        // response.enable_encryption().
        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-e2ee-rootcause-{}", suffix));
        req.invite = vec![frank_id.clone()];
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = erin.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        eprintln!("[diag] room created: {room_id}, encryption enabled");

        // Erin needs at least one sync round so her local state store
        // actually contains the room (create_room's own response doesn't
        // populate the sync-backed state store).
        pump_sync(&erin, 2, "erin-post-create").await;

        // Frank joins — exactly barechat_join_room's own path.
        frank.join_room_by_id(&room_id).await.expect("frank joins");
        pump_sync(&frank, 2, "frank-post-join").await;
        // Erin needs another sync round to observe frank's join (the m.room.member event).
        pump_sync(&erin, 2, "erin-post-join").await;

        // ---- THE MEASUREMENT: does erin's local state store already know
        // frank is a member, and does her olm machine's outgoing-request
        // queue contain (or produce) a /keys/query for him BEFORE any
        // explicit sync_members() call? ----
        let members_before = erin
            .state_store()
            .get_user_ids(&room_id, RoomMemberships::ACTIVE)
            .await
            .unwrap_or_default();
        eprintln!("[diag] erin's LOCAL state store user_ids for room (before sync_members): {:?}", members_before);

        eprintln!("[diag] === erin sending message (this triggers preshare_room_key -> claim_one_time_keys using ONLY the local state store, per matrix-sdk-0.18.0 room/mod.rs:2396) ===");
        let erin_room = erin.get_room(&room_id).expect("erin has the room locally");
        let send_result = erin_room
            .send_raw("m.room.message", serde_json::json!({"msgtype":"m.text","body":"root-cause probe 1"}))
            .await;
        match &send_result {
            Ok(r) => eprintln!("[diag] erin's first send succeeded: event_id={}", r.response.event_id),
            Err(e) => eprintln!("[diag] erin's first send FAILED: {e}"),
        }

        // Give frank a chance to receive it.
        pump_sync(&frank, 3, "frank-recv-1").await;

        // Now test the HYPOTHESIS: does an explicit sync_members() (or
        // members()) call before sending make the other device known,
        // /keys/claim fire, and decryption succeed?
        eprintln!("[diag] === testing hypothesis: erin_room.sync_members().await before a second send ===");
        let sync_members_result = erin_room.sync_members().await;
        eprintln!("[diag] erin_room.sync_members() result: {:?}", sync_members_result.as_ref().map(|_| "ok"));
        let members_after = erin
            .state_store()
            .get_user_ids(&room_id, RoomMemberships::ACTIVE)
            .await
            .unwrap_or_default();
        eprintln!("[diag] erin's LOCAL state store user_ids for room (AFTER sync_members): {:?}", members_after);

        // Check erin's crypto machine's view of frank's devices, directly,
        // both before and after an explicit /keys/query round trip
        // (`update_tracked_users` + a sync round to let
        // send_outgoing_requests actually run the resulting KeysQueryRequest).
        let devices_before_query = erin.encryption().get_user_devices(&frank_id).await;
        eprintln!("[diag] erin's OWN crypto-machine device list for frank BEFORE explicit update_tracked_users: {:?}",
            devices_before_query.as_ref().map(|d| d.devices().count()));

        // NOT calling any test-only "force tracking" shortcut here — the
        // whole point is to observe the REAL production path: does the
        // crypto machine notice frank via the ordinary state-store/sync
        // flow (member join processing marks a user dirty-tracked; the
        // next send_outgoing_requests should then emit /keys/query for
        // him) with nothing extra done beyond what barechat_create_room +
        // barechat_join_room + barechat_sync already do in production.
        let tracked = erin.encryption().tracked_users().await;
        eprintln!("[diag] erin's crypto machine tracked_users set: {:?}", tracked);
        pump_sync(&erin, 3, "erin-more-sync-rounds").await;
        let devices_after_query = erin.encryption().get_user_devices(&frank_id).await;
        eprintln!("[diag] erin's OWN crypto-machine device list for frank AFTER {} more sync rounds (no explicit tracking call): {:?}",
            3, devices_after_query.as_ref().map(|d| d.devices().count()));
        if let Ok(d) = &devices_after_query {
            for dev in d.devices() {
                eprintln!("[diag]   frank device: {} (verified={})", dev.device_id(), dev.is_verified());
            }
        }

        eprintln!("[diag] === second send, after sync_members + extra sync rounds ===");
        let send_result_2 = erin_room
            .send_raw("m.room.message", serde_json::json!({"msgtype":"m.text","body":"root-cause probe 2"}))
            .await;
        match &send_result_2 {
            Ok(r) => eprintln!("[diag] erin's second send succeeded: event_id={}", r.response.event_id),
            Err(e) => eprintln!("[diag] erin's second send FAILED: {e}"),
        }

        pump_sync(&frank, 4, "frank-recv-2").await;

        // Read back what frank actually has for both messages, and whether
        // they decrypted.
        if let Some(frank_room) = frank.get_room(&room_id) {
            let opts = MessagesOptions::backward();
            match frank_room.messages(opts).await {
                Ok(msgs) => {
                    for ev in &msgs.chunk {
                        eprintln!("[diag] frank sees timeline event: {:?}", ev.raw().deserialize_as::<serde_json::Value>().ok());
                    }
                }
                Err(e) => eprintln!("[diag] frank_room.messages() FAILED: {e}"),
            }
        } else {
            eprintln!("[diag] frank does NOT have the room locally after {} sync rounds", 3 + 4);
        }

        eprintln!("[diag] === SUMMARY ===");
        eprintln!("[diag] members_before(local state store)={:?}", members_before);
        eprintln!("[diag] members_after(local state store)={:?}", members_after);
        eprintln!("[diag] frank devices before (sync_members + extra sync rounds): {:?}", devices_before_query.as_ref().map(|d| d.devices().count()));
        eprintln!("[diag] frank devices after (sync_members + extra sync rounds): {:?}", devices_after_query.as_ref().map(|d| d.devices().count()));
    }
}
