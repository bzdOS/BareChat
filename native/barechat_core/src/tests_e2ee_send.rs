// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// REQ-E2EE-021/024: zero-recipient-devices send guard. `barechat_send_message`
// (via `send_text_message_checked`, the function it now delegates to) blocks
// a send into an encrypted room whose other ACTIVE members collectively have
// zero known devices, instead of letting the underlying send succeed
// silently with nobody to share the room key to — the exact defect
// REQ-E2EE-016's investigation found and REQ-E2EE-024 catalogued two live
// ways to reach. Live against the real, external homeserver at
// 127.0.0.1:8449 (mrgd's, not ours — its behavior can't be reconfigured to
// make a test pass), same as every other e2ee_crypto audit entry's evidence.
#[cfg(test)]
mod e2ee_zero_recipient_send {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn unique_suffix() -> u128 {
        SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()
    }

    fn temp_store(label: &str) -> String {
        let dir = std::env::temp_dir().join(format!("bc_zero_recipient_{}_{}", label, unique_suffix()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    async fn register_fresh(username: &str, password: &str, store: &str) -> Client {
        let client = make_client(&test_homeserver(), Some(store), None).await.expect("make_client");
        let mut request = register_api::v3::Request::new();
        request.username = Some(username.to_owned());
        request.password = Some(password.to_owned());
        request.initial_device_display_name = Some("BareChat-zero-recipient-test".to_owned());
        register_with_uia_loop(&client, request).await.expect("register (dummy UIA)");
        client
    }

    async fn pump_sync(client: &Client, rounds: usize, label: &str) {
        let mut token: Option<String> = None;
        for i in 0..rounds {
            let settings = match &token {
                Some(t) => SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            match client.sync_once(settings).await {
                Ok(resp) => {
                    eprintln!("[zero-recipient:{label}] sync_once round {i} ok, rooms.joined={}", resp.rooms.joined.len());
                    token = Some(resp.next_batch);
                }
                Err(e) => eprintln!("[zero-recipient:{label}] sync_once round {i} FAILED: {e}"),
            }
        }
    }

    /// FALSIFICATION, direction 1 (the bug is real): a recipient who is
    /// invited into an encrypted room but whose OWN client has never
    /// synced — and therefore never called `/keys/upload` (matrix-sdk only
    /// ever uploads device keys as a side effect of `send_outgoing_requests`,
    /// itself only ever invoked from inside `sync_once`/`sync_stream` —
    /// confirmed by reading matrix-sdk-0.18.0's `client/mod.rs`) genuinely
    /// has ZERO devices on the server: not a sync-timing race, a real
    /// answer to a real `/keys/query`. Two things both have to hold for this
    /// to mean anything: (a) the RAW send primitive this project already
    /// proved "succeeds" with zero recipients (REQ-E2EE-016/024's own
    /// finding) still does so here, confirming this test reaches the actual
    /// bug and not some unrelated failure; (b) the CHECKED path this fix
    /// adds reports it as a failure instead.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn true_zero_recipient_devices_blocks_the_checked_send() {
        let st = AccountState::shared();
        let suffix = unique_suffix();
        let alice_user = format!("bc_zero_alice_{suffix}");
        let bob_user = format!("bc_zero_bob_{suffix}");
        let password = "e2ee-zero-recipient-pw-1!";

        let alice = register_fresh(&alice_user, password, &temp_store("alice")).await;
        pump_sync(&alice, 2, "alice-post-register").await;

        // Bob registers, but this process never syncs HIS client even
        // once — so his device_keys are never uploaded. Bob is a real,
        // existing account (not a typo'd MXID); he just has no usable
        // encryption key anywhere on the server yet, matching
        // REQ-E2EE-024's own scenario (1): "a recipient account that has
        // registered but whose client has never uploaded device keys".
        let bob = register_fresh(&bob_user, password, &temp_store("bob")).await;
        let bob_id = bob.user_id().expect("bob has a user id").to_owned();
        eprintln!("[zero-recipient] alice={:?} bob={:?} (bob's client will never sync)", alice.user_id(), bob_id);

        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-zero-recipient-{suffix}"));
        req.invite = vec![bob_id.clone()];
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = alice.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        // RoomMemberships::ACTIVE includes INVITE, not just JOIN
        // (matrix-sdk-base-0.18.0's own bitflag definition) — bob does not
        // need to accept the invite for this test; an invited member is
        // already a "recipient" the zero-devices check must consider.
        pump_sync(&alice, 2, "alice-post-create").await;

        let alice_room = alice.get_room(&room_id).expect("alice has the room locally");

        // Confirm this is a TRUE zero, not a race: force the live
        // /keys/query this fix's guard relies on, then measure directly.
        ensure_recipient_devices_fresh(&st, &alice_room).await;
        let bob_devices = alice.encryption().get_user_devices(&bob_id).await.map(|d| d.devices().count()).unwrap_or(0);
        eprintln!("[zero-recipient] bob's known device count after a live /keys/query: {bob_devices}");
        assert_eq!(bob_devices, 0, "bob's client never synced, so he must have zero known devices on the server — if this is nonzero the test setup is wrong, not the fix");

        let check = check_recipient_devices(&alice_room).await;
        eprintln!("[zero-recipient] check_recipient_devices: {check:?}");
        assert_eq!(check, RecipientDeviceCheck::ZeroRecipients, "one other ACTIVE member (bob, invited) with zero known devices must read as ZeroRecipients, not NoOtherMembers");

        // (a) NEGATIVE CONTROL / OLD-BEHAVIOR REPRODUCTION: the raw send
        // primitive (Room::send_raw — what every `bc_console racefix` harness
        // already uses to prove REQ-E2EE-016/018/019) has no zero-recipient
        // guard at all and must still "succeed" here — this is exactly the
        // silent failure this requirement describes, reproduced live.
        let raw_result = alice_room
            .send_raw("m.room.message", serde_json::json!({"msgtype": "m.text", "body": "zero-recipient raw probe"}))
            .await;
        match &raw_result {
            Ok(r) => eprintln!("[zero-recipient] OLD BEHAVIOR (raw send_raw, no guard) SUCCEEDED: event_id={}", r.response.event_id),
            Err(e) => eprintln!("[zero-recipient] OLD BEHAVIOR (raw send_raw) FAILED: {e}"),
        }
        assert!(raw_result.is_ok(), "OLD BEHAVIOR: Room::send_raw must still report success into a room with zero-device recipients — this is the exact silent-success bug REQ-E2EE-021/024 describe; if this now fails, something else changed and this test no longer proves what it claims");

        // (b) THE FIX: the same production entry point barechat_send_message
        // delegates to must now refuse instead of queuing.
        let checked_result = send_text_message_checked( &st,
            &alice_room,
            serde_json::json!({"msgtype": "m.text", "body": "zero-recipient checked probe"}),
        None,
        ).await;
        eprintln!("[zero-recipient] NEW BEHAVIOR (send_text_message_checked): {checked_result:?}");
        match &checked_result {
            Err(e) => assert_eq!(e, ZERO_RECIPIENT_DEVICES_ERROR, "must fail with the specific zero-recipient-devices error, not some other failure"),
            Ok(outcome) => panic!("checked send must be reported as a failure, not {outcome:?} — the zero-recipient guard did not fire"),
        }
    }

    /// FALSIFICATION, direction 2 (no false positives — a real recipient):
    /// the same flow, but bob's client actually syncs at least once before
    /// alice sends, so his device_keys really do reach the server. The
    /// checked send must proceed normally here — this is what proves the
    /// guard added above checks the right thing instead of just always
    /// refusing.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn real_recipient_devices_do_not_block_the_checked_send() {
        let st = AccountState::shared();
        let suffix = unique_suffix();
        let alice_user = format!("bc_zero_alice2_{suffix}");
        let carol_user = format!("bc_zero_carol_{suffix}");
        let password = "e2ee-zero-recipient-pw-2!";

        let alice = register_fresh(&alice_user, password, &temp_store("alice2")).await;
        let carol = register_fresh(&carol_user, password, &temp_store("carol")).await;
        let carol_id = carol.user_id().expect("carol has a user id").to_owned();

        pump_sync(&alice, 2, "alice-post-register").await;
        // Carol's own sync is what uploads HER device_keys (see the
        // previous test's doc comment) — the one thing deliberately
        // skipped in that negative case.
        pump_sync(&carol, 2, "carol-post-register").await;

        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-zero-recipient-real-{suffix}"));
        req.invite = vec![carol_id.clone()];
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = alice.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        pump_sync(&alice, 2, "alice-post-create").await;

        let alice_room = alice.get_room(&room_id).expect("alice has the room locally");

        ensure_recipient_devices_fresh(&st, &alice_room).await;
        let carol_devices = alice.encryption().get_user_devices(&carol_id).await.map(|d| d.devices().count()).unwrap_or(0);
        eprintln!("[zero-recipient] carol's known device count: {carol_devices}");
        assert!(carol_devices > 0, "carol's client DID sync, so she must have at least one known device — if this is zero the test setup is wrong");

        let check = check_recipient_devices(&alice_room).await;
        assert_eq!(check, RecipientDeviceCheck::HasRecipients);

        let result = send_text_message_checked( &st,
            &alice_room,
            serde_json::json!({"msgtype": "m.text", "body": "real recipient probe"}),
        None,
        ).await;
        eprintln!("[zero-recipient] checked send with a real recipient: {result:?}");
        assert!(result.is_ok(), "a room with a real, device-bearing recipient must NOT be blocked by the zero-recipient guard: {result:?}");
    }

    /// FALSIFICATION, direction 3 (no false positives — alone in the room):
    /// the requirement is explicit that a room where the sender is the ONLY
    /// active member is a legitimate zero-OTHER-recipients case, not an
    /// error. No second account at all here — just alice, a fresh
    /// encrypted room she created, and nobody invited.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn alone_in_the_room_is_not_reported_as_a_failure() {
        let st = AccountState::shared();
        let suffix = unique_suffix();
        let alice_user = format!("bc_zero_alone_{suffix}");
        let password = "e2ee-zero-recipient-pw-3!";

        let alice = register_fresh(&alice_user, password, &temp_store("alone")).await;
        pump_sync(&alice, 2, "alice-post-register").await;

        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-zero-recipient-alone-{suffix}"));
        // Deliberately no `invite` — alice is and stays the room's only member.
        let created = alice.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        pump_sync(&alice, 2, "alice-post-create").await;

        let alice_room = alice.get_room(&room_id).expect("alice has the room locally");

        let check = check_recipient_devices(&alice_room).await;
        eprintln!("[zero-recipient] check_recipient_devices with no one else in the room: {check:?}");
        assert_eq!(check, RecipientDeviceCheck::NoOtherMembers, "alice alone in the room must read as NoOtherMembers, never ZeroRecipients");

        let result = send_text_message_checked( &st,
            &alice_room,
            serde_json::json!({"msgtype": "m.text", "body": "solo room probe"}),
        None,
        ).await;
        eprintln!("[zero-recipient] checked send, alone in the room: {result:?}");
        assert!(result.is_ok(), "a room where the sender is the only member must never be blocked as a zero-recipient failure: {result:?}");
    }
}

// REQ-E2EE-025: known-but-unclaimable-device send guard. A recipient device
// whose device_keys ARE published (so REQ-E2EE-021/024's own
// check_recipient_devices correctly counts it as a known recipient, and its
// ZeroRecipients guard above never fires) can still never actually receive
// a room key if its one-time keys are exhausted or absent — /keys/claim
// genuinely returns nothing for it. Live against the real, external
// homeserver at 127.0.0.1:8449 (mrgd's, not ours — its behavior can't be
// reconfigured to make a test pass), same as every other e2ee_crypto audit
// entry's evidence.
#[cfg(test)]
mod e2ee_no_olm_withheld {
    use super::*;
    use std::collections::BTreeMap;
    use std::time::{SystemTime, UNIX_EPOCH};
    use ruma::api::client::keys::{claim_keys, upload_keys};

    fn unique_suffix() -> u128 {
        SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()
    }

    fn temp_store(label: &str) -> String {
        let dir = std::env::temp_dir().join(format!("bc_no_olm_{}_{}", label, unique_suffix()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    async fn register_fresh(username: &str, password: &str, store: &str) -> Client {
        let client = make_client(&test_homeserver(), Some(store), None).await.expect("make_client");
        let mut request = register_api::v3::Request::new();
        request.username = Some(username.to_owned());
        request.password = Some(password.to_owned());
        request.initial_device_display_name = Some("BareChat-no-olm-test".to_owned());
        register_with_uia_loop(&client, request).await.expect("register (dummy UIA)");
        client
    }

    async fn pump_sync(client: &Client, rounds: usize, label: &str) {
        let mut token: Option<String> = None;
        for i in 0..rounds {
            let settings = match &token {
                Some(t) => SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            match client.sync_once(settings).await {
                Ok(resp) => {
                    eprintln!("[no-olm:{label}] sync_once round {i} ok, rooms.joined={}", resp.rooms.joined.len());
                    token = Some(resp.next_batch);
                }
                Err(e) => eprintln!("[no-olm:{label}] sync_once round {i} FAILED: {e}"),
            }
        }
    }

    /// Manually publishes real, self-signed `device_keys` for `client`'s own
    /// (real, server-assigned) device — via a raw, direct `POST
    /// /keys/upload` this test builds itself, NEVER going through
    /// `client.sync_once`/`send_outgoing_requests` (the only path a real
    /// matrix-sdk client ever uses to upload keys, per this file's own doc
    /// comment on `ensure_recipient_devices_fresh`) — and DELIBERATELY
    /// uploads zero one-time keys alongside them: `upload_keys::v3::Request`
    /// defaults `one_time_keys` to an empty map, which this never
    /// overwrites. This constructs, live, exactly the device this
    /// requirement's own verify text describes: "a device that uploaded
    /// zero one-time keys from the start" — device_keys published (so a
    /// normal /keys/query sees it) with no claimable one-time key ever
    /// existing for it, no race or timing involved.
    ///
    /// The signing itself uses `matrix_sdk_crypto::Account::with_device_id`
    /// — a REAL crypto identity (genuine Ed25519/Curve25519 keys, a genuine
    /// self-signature over the canonicalized `device_keys` object, exactly
    /// what a real client would produce) for `client`'s own already-
    /// registered device_id, entirely independent of `client`'s own (never
    /// initialized, since it never syncs) OlmMachine. This is possible
    /// without vendoring anything because `Account`/`Account::device_keys`
    /// are both genuinely public matrix-sdk-crypto API, not `_for_testing`.
    async fn publish_device_keys_with_zero_one_time_keys(client: &Client) {
        let user_id = client.user_id().expect("registered client has a user id").to_owned();
        let device_id = client.device_id().expect("registered client has a device id").to_owned();
        let account = matrix_sdk_crypto::Account::with_device_id(&user_id, &device_id);
        let device_keys = account.device_keys();
        // `Account::device_keys()` returns matrix-sdk-crypto's OWN
        // `types::DeviceKeys`, a distinct Rust type from
        // `ruma::encryption::DeviceKeys` that `upload_keys::v3::Request`
        // expects — but both serialize to the exact same Matrix wire shape
        // (matrix-sdk-crypto's own type exists only to round-trip the same
        // `/keys/upload` JSON), so round-tripping through JSON via `Raw`
        // (an opaque JSON wrapper, not a structurally-checked cast) is
        // exact and safe here, not a lossy conversion.
        let device_keys_json = serde_json::to_string(&device_keys).expect("device_keys always serializes");
        let mut request = upload_keys::v3::Request::new();
        request.device_keys = Some(
            ruma::serde::Raw::<ruma::encryption::DeviceKeys>::from_json_string(device_keys_json)
                .expect("device_keys JSON always round-trips into Raw"),
        );
        // `request.one_time_keys` stays the default empty map: deliberately
        // no one-time keys uploaded, ever, for this device.
        let response = client.send(request).await.expect("raw /keys/upload must succeed");
        eprintln!(
            "[no-olm] uploaded device_keys for {user_id}/{device_id} with zero one-time keys; server's own count report: {:?}",
            response.one_time_key_counts
        );
    }

    /// Same as `publish_device_keys_with_zero_one_time_keys`, but publishes
    /// the client's OWN actual device keys (read from its OlmMachine store)
    /// instead of a freshly-minted account's — so the published keys are the
    /// same keys the client's own sync later uploads. The recovery scenario
    /// needs this: the claim's signature check runs against the published
    /// device keys, and a freshly-minted key would never match the client's
    /// real one-time keys' signature.
    async fn publish_actual_device_keys_with_zero_one_time_keys(client: &Client) {
        let device_keys = client.encryption().get_own_device().await
            .expect("get_own_device")
            .expect("client has a device")
            .as_device_keys()
            .clone();
        let device_keys_json = serde_json::to_string(&device_keys).expect("device_keys always serializes");
        let mut request = upload_keys::v3::Request::new();
        request.device_keys = Some(
            ruma::serde::Raw::<ruma::encryption::DeviceKeys>::from_json_string(device_keys_json)
                .expect("device_keys JSON always round-trips into Raw"),
        );
        let response = client.send(request).await.expect("raw /keys/upload must succeed");
        eprintln!(
            "[no-olm] uploaded ACTUAL device_keys with zero one-time keys; server's own count report: {:?}",
            response.one_time_key_counts
        );
    }

    /// REQ-E2EE-026's own decision rule, falsified WITHOUT a homeserver.
    ///
    /// The live scenarios below pin what the two vectors MEAN (a real
    /// withheld-code send, a real recovery); these pin the DECISION itself, so
    /// a regression in the pairing logic fails on a plain `cargo test` instead
    /// of hiding behind `#[ignore]` until someone happens to have a
    /// homeserver. Criterion 1 of the task — "a second send to a device with
    /// no claimable OTK must Err, not Ok(Sent)" — reduces exactly to this
    /// case: the latch is already `true` (stale, from message #1, which is why
    /// REQ-E2EE-025's diff stays silent) and no session exists.
    #[test]
    fn req_e2ee_026_repeated_send_to_latch_true_sessionless_device_is_withheld() {
        assert!(
            withheld_device_without_olm_session(&[true], &[false]),
            "the core case: a known device whose no-olm latch is already true and which has no Olm session means this send's room key reached nobody — the send must be reported as withheld",
        );
    }

    /// NEGATIVE CONTROL (no false positives — criterion 2, "claimable OTK =>
    /// Ok"): the same device that has since recovered holds a session, so the
    /// latch being sticky-`true` must NOT by itself withhold the send. This is
    /// the assertion that keeps the fix from becoming "flag every device that
    /// ever withheld a code", which would break every legitimate send to a
    /// recovered device.
    #[test]
    fn req_e2ee_026_recovered_latch_true_device_with_session_is_not_flagged() {
        assert!(
            !withheld_device_without_olm_session(&[true], &[true]),
            "a latched device that has since recovered (a session exists) must read as ordinary success — flagging it is exactly the false positive this fix exists to avoid",
        );
    }

    /// NEGATIVE CONTROL, scoping: a device that has never withheld a code
    /// (`withheld = false`) but has no session yet — a brand-new device, or one
    /// this client has never shared a room key with — must NOT be flagged. The
    /// room key may be perfectly deliverable to it (claimable one-time keys),
    /// and "no session yet" says nothing about whether this send will create
    /// one.
    #[test]
    fn req_e2ee_026_unlatched_sessionless_device_is_not_flagged() {
        assert!(
            !withheld_device_without_olm_session(&[false], &[false]),
            "a device that has never withheld a code must never be flagged just because no session exists yet — that would break ordinary first contact",
        );
    }

    /// The mixed case: several devices, only one of which is both latched and
    /// sessionless. The pairing is index-wise, so a sessionless-but-unlatched
    /// device at a DIFFERENT index must not mask the real offender — and,
    /// equally, a latched-but-recovered device must not mask it either.
    #[test]
    fn req_e2ee_026_pairing_is_index_wise_across_mixed_devices() {
        // withheld = [false, true, true], has_session = [false, false, true]
        // device 0: never latched, no session -> not the offender
        // device 1: latched, no session       -> the offender
        // device 2: latched, has session      -> recovered, not the offender
        assert!(
            withheld_device_without_olm_session(&[false, true, true], &[false, false, true]),
            "a single latched-and-sessionless device among healthy ones must still withhold the send",
        );
        // Same vectors with ONLY the offender recovered: nothing should be flagged.
        assert!(
            !withheld_device_without_olm_session(&[false, true, true], &[true, true, true]),
            "when the previously-offending device recovered, the same send must read as ordinary success",
        );
    }

    /// Degenerate inputs resolve to "not flagged" rather than panicking or
    /// accidentally reporting a failure: no devices at all, and mismatched
    /// vectors (which cannot be trusted to pair up index-wise, since both are
    /// built over the same `known_recipient_devices` snapshot — a mismatch
    /// would mean the pairing itself is unsound).
    #[test]
    fn req_e2ee_026_degenerate_inputs_are_not_flagged() {
        assert!(
            !withheld_device_without_olm_session(&[], &[]),
            "an empty device set (sender alone in the room) must never be flagged",
        );
        assert!(
            !withheld_device_without_olm_session(&[true, true], &[false]),
            "length-mismatched vectors cannot be paired index-wise, so the check must decline to flag rather than pair them wrongly",
        );
    }

    /// FALSIFICATION, direction 1 (the bug is real, and REQ-E2EE-021/024's
    /// own guard cannot catch it): bob's device_keys are genuinely published
    /// (a live /keys/query sees exactly one known device — unlike
    /// REQ-E2EE-024's own true-zero-devices scenario), but he uploaded zero
    /// one-time keys, confirmed via a live, independent /keys/claim that
    /// really does come back empty for his device. The checked send must
    /// report this as a failure rather than ordinary success.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn known_device_with_no_claimable_one_time_keys_is_not_reported_as_ordinary_success() {
        let st = AccountState::shared();
        let suffix = unique_suffix();
        let alice_user = format!("bc_noolm_alice_{suffix}");
        let bob_user = format!("bc_noolm_bob_{suffix}");
        let password = "e2ee-no-olm-pw-1!";

        let alice = register_fresh(&alice_user, password, &temp_store("alice")).await;
        pump_sync(&alice, 2, "alice-post-register").await;

        // Bob registers a real account and gets a real device_id, but his
        // Client never syncs (same non-negotiable as REQ-E2EE-024's own
        // test: sync is the only path that would otherwise upload real
        // device keys AND one-time keys together). We publish HIS
        // device_keys ourselves, deliberately without one-time keys.
        let bob = register_fresh(&bob_user, password, &temp_store("bob")).await;
        let bob_id = bob.user_id().expect("bob has a user id").to_owned();
        let bob_device_id = bob.device_id().expect("bob has a device id").to_owned();
        publish_device_keys_with_zero_one_time_keys(&bob).await;
        eprintln!("[no-olm] alice={:?} bob={:?}/{:?} (device_keys published, zero OTKs, bob's client never syncs)", alice.user_id(), bob_id, bob_device_id);

        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-no-olm-{suffix}"));
        req.invite = vec![bob_id.clone()];
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = alice.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        pump_sync(&alice, 2, "alice-post-create").await;

        let alice_room = alice.get_room(&room_id).expect("alice has the room locally");

        // Force the live /keys/query REQ-E2EE-016's own fix relies on, then
        // measure directly: bob must now be a KNOWN device (unlike
        // REQ-E2EE-024's true-zero-devices scenario).
        ensure_recipient_devices_fresh(&st, &alice_room).await;
        let bob_devices = alice.encryption().get_user_devices(&bob_id).await.map(|d| d.devices().count()).unwrap_or(0);
        eprintln!("[no-olm] bob's known device count after a live /keys/query: {bob_devices}");
        assert_eq!(bob_devices, 1, "bob's device_keys were published, so he must read as exactly one known device — if this is 0 this test collapsed into REQ-E2EE-024's already-covered scenario, not a new one; if >1 the test setup is wrong");

        let check = check_recipient_devices(&alice_room).await;
        eprintln!("[no-olm] check_recipient_devices: {check:?}");
        assert_eq!(check, RecipientDeviceCheck::HasRecipients, "REQ-E2EE-021/024's own device-count check must NOT catch this case — that is exactly the gap REQ-E2EE-025 closes; if this is ZeroRecipients the test collapsed into the already-covered case");

        // Independently confirm, via alice's own raw /keys/claim, that the
        // server genuinely has nothing to give out for bob's device — a
        // live measurement, not an assumption, exactly what this
        // requirement's own verify text demands before asserting on the
        // app's behavior.
        let mut device_map = BTreeMap::new();
        device_map.insert(bob_device_id.clone(), ruma::OneTimeKeyAlgorithm::SignedCurve25519);
        let mut claim_map = BTreeMap::new();
        claim_map.insert(bob_id.clone(), device_map);
        let claim_response = alice.send(claim_keys::v3::Request::new(claim_map)).await.expect("raw /keys/claim must succeed as an HTTP call, even if it claims nothing");
        let bob_claimed = claim_response.one_time_keys.get(&bob_id).and_then(|m| m.get(&bob_device_id));
        eprintln!("[no-olm] raw /keys/claim for bob's device: {bob_claimed:?}");
        assert!(bob_claimed.map(|m| m.is_empty()).unwrap_or(true), "bob's device must have genuinely zero claimable one-time keys on the real server — if this is Some(non-empty) the test setup is wrong (bob's device does have a key), not the fix");

        // THE FIX: the same production entry point barechat_send_message
        // delegates to must now report this as a failure, not ordinary
        // success — even though check_recipient_devices (correctly, per its
        // own scope) saw a known device and let the send proceed.
        let checked_result = send_text_message_checked( &st,
            &alice_room,
            serde_json::json!({"msgtype": "m.text", "body": "no-olm checked probe #1"}),
        None,
        ).await;
        eprintln!("[no-olm] NEW BEHAVIOR (send_text_message_checked), message #1: {checked_result:?}");
        match &checked_result {
            Err(e) => assert_eq!(e, NO_OLM_WITHHELD_DEVICES_ERROR, "must fail with the specific no-olm-withheld error, not some other failure"),
            Ok(outcome) => panic!("checked send must be reported as a failure, not {outcome:?} — bob's device never actually got the room key"),
        }

        // Independent corroboration: bob's device really was marked as
        // having received the m.no_olm withheld code by the send that just
        // happened — the exact public signal the fix reads.
        let bob_withheld_after = alice.encryption().get_user_devices(&bob_id).await.ok()
            .and_then(|d| d.get(&bob_device_id))
            .map(|d| d.was_withheld_code_sent())
            .unwrap_or(false);
        assert!(bob_withheld_after, "bob's device should have Device::was_withheld_code_sent() == true after the send that just tried to reach it");

        // REQ-E2EE-026 (closes the residual gap REQ-E2EE-025's own doc
        // comment documents): the `was_withheld_code_sent` flag is still a
        // sticky, never-cleared latch — the pre-send snapshot reads `true`
        // for bob (stale from message #1), so REQ-E2EE-025's diff stays
        // silent here by design. What is new is the live, non-stale question
        // asked alongside it: no Olm session exists for bob's device (his
        // one-time-key situation never changed), so this send's room key
        // reached nobody — the repeated silent failure this requirement is
        // about — and it must be reported, not called ordinary success.
        let second_result = send_text_message_checked( &st,
            &alice_room,
            serde_json::json!({"msgtype": "m.text", "body": "no-olm checked probe #2 (repeated undelivered send)"}),
        None,
        ).await;
        eprintln!("[no-olm] REQ-E2EE-026, message #2 (same still-unreachable device): {second_result:?}");
        match &second_result {
            Err(e) => assert_eq!(e, NO_OLM_WITHHELD_DEVICES_ERROR, "the repeated send to the still-unreachable device must fail with the specific no-olm-withheld error, not some other failure"),
            Ok(outcome) => panic!("REQ-E2EE-026: the second message to the still-unreachable device must be reported as a failure, not {outcome:?} — this is exactly the silent-success defect the requirement is about"),
        }
    }

    /// REQ-E2EE-026 FALSIFICATION, direction 2 (no false positives — a device
    /// that RECOVERS between two sends): after message #1 flags bob's device
    /// (zero one-time keys, latch set), bob's own client syncs — uploading
    /// real device_keys and one-time keys together, the ordinary path his
    /// client never took. Alice's SECOND send must then proceed as ordinary
    /// success: a session for bob's device exists, the room key genuinely
    /// reaches him, and flagging the send would be exactly the false positive
    /// REQ-E2EE-025's conservative design was built to avoid.
    ///
    /// The session is established by alice claiming bob's fresh one-time keys
    /// through the now-public OlmMachine API (the same genuine claim the send
    /// path performs), not by bob initiating contact: this homeserver does not
    /// deliver to-device messages between the two test clients (measured:
    /// alice receives 0 to-device events after bob's own send). matrix-sdk's
    /// claim-backoff (first failure = 15s, see the vendored crate's
    /// `FailuresCache`) suppresses the claim until it expires, so the test
    /// waits for that expiry — measured, not assumed.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn recovered_device_between_sends_is_not_flagged() {
        let st = AccountState::shared();
        let suffix = unique_suffix();
        let alice_user = format!("bc_noolm_alice3_{suffix}");
        let bob_user = format!("bc_noolm_bob3_{suffix}");
        let password = "e2ee-no-olm-pw-3!";

        let alice = register_fresh(&alice_user, password, &temp_store("alice3")).await;
        pump_sync(&alice, 2, "alice-post-register").await;

        let bob = register_fresh(&bob_user, password, &temp_store("bob3")).await;
        let bob_id = bob.user_id().expect("bob has a user id").to_owned();
        let bob_device_id = bob.device_id().expect("bob has a device id").to_owned();
        publish_actual_device_keys_with_zero_one_time_keys(&bob).await;

        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-no-olm-recover-{suffix}"));
        req.invite = vec![bob_id.clone()];
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = alice.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        pump_sync(&alice, 2, "alice-post-create").await;

        let alice_room = alice.get_room(&room_id).expect("alice has the room locally");
        ensure_recipient_devices_fresh(&st, &alice_room).await;

        // Message #1: bob is unreachable (zero OTKs) → Err, latch set, and
        // bob's device enters matrix-sdk's claim-backoff (first failure =
        // 15s) on alice's side.
        let first_result = send_text_message_checked( &st,
            &alice_room,
            serde_json::json!({"msgtype": "m.text", "body": "no-olm recovery probe #1"}),
        None,
        ).await;
        match &first_result {
            Err(e) => assert_eq!(e, NO_OLM_WITHHELD_DEVICES_ERROR),
            Ok(outcome) => panic!("message #1 must fail while bob is unreachable, not {outcome:?}"),
        }

        // Bob recovers: his own sync uploads real device_keys AND one-time
        // keys together.
        pump_sync(&bob, 2, "bob-recovery-sync").await;

        // Force a fresh /keys/query for bob: his recovery sync uploaded his
        // client's OWN device-key set, while alice's store still holds the
        // set this test published via a raw /keys/upload (a different
        // Curve25519 key — `Account::with_device_id` mints a fresh one).
        // Without this refresh the claim's signature check runs against the
        // stale key and no session is ever created.
        alice.encryption().request_user_identity(&bob_id).await.expect("force fresh /keys/query for bob");

        // Wait for the claim-backoff to expire (first failure = 15s; 18s for
        // margin) so the claim below is allowed to claim bob's fresh keys.
        tokio::time::sleep(std::time::Duration::from_secs(18)).await;

        // Alice claims bob's fresh one-time keys directly through the
        // now-public OlmMachine API — the same genuine claim the send path
        // performs — establishing the session that recovery means. This
        // homeserver does not deliver to-device messages to the test clients
        // (measured: alice receives 0 to-device events after bob's own send),
        // so the only way a session can come into existence on alice's side
        // is her own claim.
        {
            let olm = alice.olm_machine().await;
            let claimed = match olm.as_ref() {
                Some(olm) => {
                    match olm.get_missing_sessions(std::iter::once(bob_id.as_ref())).await.expect("get_missing_sessions") {
                        Some((txn_id, request)) => {
                            let response = alice.send(request).await.expect("raw /keys/claim");
                            olm.mark_request_as_sent(&txn_id, &response).await.expect("mark_request_as_sent");
                            true
                        }
                        None => false,
                    }
                }
                None => false,
            };
            assert!(claimed, "the manual genuine claim must establish a session for bob's device — if this is false the test setup (not the fix) is wrong");
        }

        // Message #2: the session exists, so the room key genuinely reaches
        // bob — ordinary success, no flag. The latch is still `true` (it
        // never resets), which proves the Ok comes from the session
        // discriminator, not from the latch clearing.
        let second_result = send_text_message_checked( &st,
            &alice_room,
            serde_json::json!({"msgtype": "m.text", "body": "no-olm recovery probe #2 (bob recovered)"}),
        None,
        ).await;
        assert!(matches!(second_result, Ok(SendOutcome::Sent(_))), "a send to a RECOVERED device must read as ordinary success — flagging it would be the false positive REQ-E2EE-026 exists to avoid: {second_result:?}");

        // Corroboration via the same public read the fix uses: a session
        // for bob's device now exists in alice's store.
        let alice_olm = alice.olm_machine().await;
        let has_session = match alice_olm.as_ref() {
            Some(olm) => {
                let key = alice.encryption().get_user_devices(&bob_id).await.ok()
                    .and_then(|d| d.get(&bob_device_id))
                    .and_then(|dev| dev.curve25519_key());
                match key {
                    Some(key) => match olm.store().get_sessions(&key.to_base64()).await {
                        Ok(Some(sessions)) => !sessions.lock().await.is_empty(),
                        _ => false,
                    },
                    None => false,
                }
            }
            None => false,
        };
        assert!(has_session, "after bob's recovery a session for his device must exist in alice's store — if this is false the test setup (not the fix) is wrong");

        let bob_latch_after = alice.encryption().get_user_devices(&bob_id).await.ok()
            .and_then(|d| d.get(&bob_device_id))
            .map(|d| d.was_withheld_code_sent())
            .unwrap_or(false);
        assert!(bob_latch_after, "the sticky latch must still read true after message #2 (it never resets) — if this is false the test setup is wrong");
    }

    /// FALSIFICATION, direction 2 (no false positives — a real recipient
    /// with real, claimable one-time keys): the same flow, but carol's
    /// client actually syncs, uploading real device_keys AND one-time keys
    /// together. The checked send must proceed normally, and her device
    /// must NOT be marked as having received an `m.no_olm` withheld code —
    /// proving this fix's diff-based check only fires on an actual,
    /// newly-observed failure, not on every send into an encrypted room.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a local homeserver at 127.0.0.1:8449 — no recipe in repo"]
    async fn real_recipient_with_claimable_keys_does_not_block_the_checked_send() {
        let st = AccountState::shared();
        let suffix = unique_suffix();
        let alice_user = format!("bc_noolm_alice2_{suffix}");
        let carol_user = format!("bc_noolm_carol_{suffix}");
        let password = "e2ee-no-olm-pw-2!";

        let alice = register_fresh(&alice_user, password, &temp_store("alice2")).await;
        let carol = register_fresh(&carol_user, password, &temp_store("carol")).await;
        let carol_id = carol.user_id().expect("carol has a user id").to_owned();

        pump_sync(&alice, 2, "alice-post-register").await;
        // Carol's own sync is what uploads BOTH her device_keys and her
        // one-time keys together — the real, ordinary case this fix must
        // never block.
        pump_sync(&carol, 2, "carol-post-register").await;

        let mut req = create_room::v3::Request::new();
        req.name = Some(format!("bc-no-olm-real-{suffix}"));
        req.invite = vec![carol_id.clone()];
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = alice.create_room(req).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        pump_sync(&alice, 2, "alice-post-create").await;

        let alice_room = alice.get_room(&room_id).expect("alice has the room locally");

        ensure_recipient_devices_fresh(&st, &alice_room).await;
        let carol_devices = alice.encryption().get_user_devices(&carol_id).await.map(|d| d.devices().count()).unwrap_or(0);
        eprintln!("[no-olm] carol's known device count: {carol_devices}");
        assert!(carol_devices > 0, "carol's client DID sync, so she must have at least one known device — if this is zero the test setup is wrong");

        let check = check_recipient_devices(&alice_room).await;
        assert_eq!(check, RecipientDeviceCheck::HasRecipients);

        let result = send_text_message_checked( &st,
            &alice_room,
            serde_json::json!({"msgtype": "m.text", "body": "real recipient no-olm probe"}),
        None,
        ).await;
        eprintln!("[no-olm] checked send with a real, claimable-keys recipient: {result:?}");
        assert!(matches!(result, Ok(SendOutcome::Sent(_))), "a room with a real recipient whose one-time keys are genuinely claimable must NOT be blocked by the no-olm-withheld guard: {result:?}");

        let carol_withheld_id = alice.encryption().get_user_devices(&carol_id).await.ok()
            .and_then(|d| d.devices().next().map(|dev| dev.device_id().to_owned()));
        if let Some(device_id) = carol_withheld_id {
            let carol_withheld = alice.encryption().get_user_devices(&carol_id).await.ok()
                .and_then(|d| d.get(&device_id))
                .map(|d| d.was_withheld_code_sent())
                .unwrap_or(false);
            assert!(!carol_withheld, "carol's real device must NOT have received an m.no_olm withheld code — if it did, the test setup (not the fix) is wrong");
        }
    }
}

#[cfg(test)]
mod room_key_share_line_tests {
    use super::*;

    #[test]
    fn no_members_gives_empty_post() {
        assert_eq!(room_key_share_line(0, &[]), "room_key_share: devices_pre=0 members=0 post=[]");
    }

    #[test]
    fn two_members_exact_line() {
        assert_eq!(
            room_key_share_line(3, &[(1, 0, 0), (0, 2, 1)]),
            "room_key_share: devices_pre=3 members=2 post=[S1/W0/N0,S0/W2/N1]"
        );
    }

    // The signature takes only usize counts, so a user id cannot be passed
    // (it would not compile); the output after the prefix has no id chars.
    #[test]
    fn line_has_no_identifier_characters() {
        let line = room_key_share_line(7, &[(1, 2, 3), (4, 5, 6)]);
        let rest = line.strip_prefix("room_key_share:").unwrap();
        assert!(!rest.contains('@') && !rest.contains('!') && !rest.contains(':'), "{line}");
    }
}

#[cfg(test)]
mod reaction_encryption_guard {
    /// REQ-E2EE-003: a reaction in an encrypted room must travel as
    /// m.room.encrypted. The send path is matrix-sdk's
    /// `prepare_message_like_event`; upstream 0.21 skipped encryption for
    /// `m.reaction` ("Reactions are currently famously not encrypted"), so
    /// the app put an open m.reaction on the wire in an encrypted room
    /// (trunk run-618dbcd513ea: LINUX g2_wire + WINDOWS e2ee_reaction).
    /// BareChat patches that skip out (vendor VENDOR-PATCH.md item 3); this
    /// guard fails the day a vendor bump brings it back.
    #[test]
    fn reaction_is_not_exempt_from_encryption_in_the_vendored_sdk() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../vendor/matrix-sdk-0.21.0/src/room/futures.rs");
        let src = std::fs::read_to_string(&path)
            .unwrap_or_else(|e| panic!("read {}: {e}", path.display()));
        assert!(
            !src.contains("MessageLikeEventType::Reaction"),
            "the vendored matrix-sdk special-cases m.reaction again: a reaction \
             in an encrypted room would leave as cleartext (VENDOR-PATCH.md item 3)"
        );
    }
}
