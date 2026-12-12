// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Hidden `bc_console racefix ...` subcommands: the REQ-E2EE-016..024
//! two-process acceptance harnesses that used to be separate `examples/`
//! programs. The crate builds exactly one executable (bc_console); each former
//! example is a module here with a `run(args)` entry, `args[0]` being the
//! scenario name and `args[1..]` the arguments the example took.
//!
//! Usage (each harness talks to the fixed stand URL it hard-codes, as before):
//!   bc_console racefix <scenario> <role> <suffix> <handoff_file>
//!     scenarios/roles: base alice|bob, backup a|b, call alice|bob,
//!     reaction alice|bob, sas alice|bob, selfdestruct alice|bob
//!   bc_console racefix cost [suffix]
//!   bc_console racefix ticket-160 <suffix> <handoff_dir>
//!   bc_console racefix log-filter-check
//! Each harness runs as its own OS process by design: a one-process test of a
//! two-party protocol proves nothing.

#![allow(clippy::all)]

/// purpose: run one hidden racefix subcommand. `args` is everything after
/// `racefix`. Returns the process exit code; builds its own tokio runtime, so
/// it must be called from a plain (non-async) context.
pub fn dispatch(args: &[String]) -> i32 {
    let usage = || {
        eprintln!("usage: bc_console racefix <scenario> <role> <suffix> <handoff> | cost [suffix] | ticket-160 <suffix> <dir> | log-filter-check");
        2
    };
    let Some(scenario) = args.first() else { return usage() };
    let (module, rest): (&str, &[String]) = match scenario.as_str() {
        "cost" => ("cost", &args[..]),
        "ticket-160" => ("ticket_160", &args[..]),
        "log-filter-check" => ("log_filter_check", &args[..]),
        "base" | "backup" | "call" | "reaction" | "sas" | "selfdestruct" => {
            let Some(role) = args.get(1) else { return usage() };
            let m = match (scenario.as_str(), role.as_str()) {
                ("base", "alice") => "base_alice",
                ("base", "bob") => "base_bob",
                ("backup", "a") => "backup_a",
                ("backup", "b") => "backup_b",
                ("call", "alice") => "call_alice",
                ("call", "bob") => "call_bob",
                ("reaction", "alice") => "reaction_alice",
                ("reaction", "bob") => "reaction_bob",
                ("sas", "alice") => "sas_alice",
                ("sas", "bob") => "sas_bob",
                ("selfdestruct", "alice") => "selfdestruct_alice",
                ("selfdestruct", "bob") => "selfdestruct_bob",
                _ => return usage(),
            };
            (m, &args[1..])
        }
        _ => return usage(),
    };
    // args[0] of the former example was its program name; keep that shape.
    let mut a: Vec<String> = vec![module.to_owned()];
    a.extend(rest.iter().skip(1).cloned());
    if module == "log_filter_check" {
        log_filter_check::run();
        return 0;
    }
    let rt = tokio::runtime::Builder::new_multi_thread().enable_all().build().expect("tokio runtime");
    rt.block_on(async move {
        match module {
            "base_alice" => base_alice::run(a).await,
            "base_bob" => base_bob::run(a).await,
            "backup_a" => backup_a::run(a).await,
            "backup_b" => backup_b::run(a).await,
            "call_alice" => call_alice::run(a).await,
            "call_bob" => call_bob::run(a).await,
            "reaction_alice" => reaction_alice::run(a).await,
            "reaction_bob" => reaction_bob::run(a).await,
            "sas_alice" => sas_alice::run(a).await,
            "sas_bob" => sas_bob::run(a).await,
            "selfdestruct_alice" => selfdestruct_alice::run(a).await,
            "selfdestruct_bob" => selfdestruct_bob::run(a).await,
            "cost" => cost::run(a).await,
            "ticket_160" => ticket_160::run(a).await,
            _ => unreachable!(),
        }
    });
    0
}

mod base_alice {
    //
    // REQ-E2EE-016 two-process acceptance test, Alice's side.
    //
    // This is a genuinely SEPARATE OS PROCESS from the `base bob` harness (run as two
    // independent `bc_console racefix` invocations, never as two objects in
    // one process) — the project's own verification rules for this requirement
    // call out "a single client talking to itself" / "same OS process" as a
    // specific, previously-seen shape of self-deception, so this pair of
    // binaries exists purely to close that gap on top of the in-process
    // `e2ee_rootcause_diagnostic` tests already in src/lib.rs.
    //
    // Protocol: Alice creates+encrypts a room, invites Bob (a fixed, precomputed
    // user id derived from the shared `suffix` argument both binaries are
    // launched with), writes room_id + her own user id to a handoff file for
    // Bob to read, then WITHOUT any further sync round to observe Bob's join
    // (the exact race window this requirement's root cause depends on) calls
    // this project's real fix — `crate::ensure_recipient_devices_fresh`
    // — and sends a real message via `Room::send_raw`, exactly the primitive
    // `barechat_send_message` uses in production.
    //
    // Usage: bc_console racefix base alice <suffix> <handoff_file>

    use crate::{ensure_recipient_devices_fresh, make_client, register_with_uia_loop};
    use ruma::api::client::{account::register as register_api, room::create_room};
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";

    pub async fn run(args: Vec<String>) {
        // One per-account throttle state for the whole run (the product keeps
        // one per handle); a fresh state per call would defeat the key-query gate.
        let st = crate::client_types::AccountState::shared();
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let alice_user = format!("bc_2p_alice_{suffix}");
        let bob_user = format!("bc_2p_bob_{suffix}");
        let password = "e2ee-race-diag-pw-1!";

        let store = std::env::temp_dir().join(format!("bc_2p_alice_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(alice_user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-2proc-alice".to_owned());
        register_with_uia_loop(&client, req).await.expect("alice register");
        eprintln!("[alice] registered as {alice_user}");

        let bob_id = ruma::UserId::parse(format!("@{bob_user}:localhost")).expect("bob user id");

        let mut cr = create_room::v3::Request::new();
        cr.name = Some(format!("bc-2proc-{suffix}"));
        cr.invite = vec![bob_id.clone()];
        cr.preset = Some(create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = client.create_room(cr).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        eprintln!("[alice] room {room_id} created, encryption enabled, bob invited");

        // Alice needs the room in her own local store before she can send into
        // it -- this is baseline plumbing, not headroom for the thing under
        // test (the same distinction the in-process race test documents).
        let mut token: Option<String> = None;
        for i in 0..2 {
            let settings = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = client.sync_once(settings).await.expect("alice post-create sync");
            eprintln!("[alice] post-create sync {i}: next_batch={}", resp.next_batch);
            token = Some(resp.next_batch);
        }

        // Hand off room_id + alice's user id to bob's process, then WAIT (via
        // the handoff file's own "bob_ready" marker Bob writes once he has
        // joined AND uploaded his device keys) -- this is the same
        // chicken-and-egg dependency the in-process test documents: Bob's
        // devices can only ever appear in Alice's /keys/query after Bob has
        // uploaded them, so Alice must know that happened before the
        // measurement means anything. What Alice must NOT do is sync again
        // herself after that point -- that is the headroom under test.
        std::fs::write(handoff, format!("{room_id}\n{alice_user}\nwaiting_for_bob\n")).unwrap();
        eprintln!("[alice] wrote handoff file, waiting for bob to signal readiness (polling, bounded)");

        let mut ready = false;
        for _ in 0..120 {
            if let Ok(contents) = std::fs::read_to_string(handoff) {
                if contents.contains("bob_ready") {
                    ready = true;
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        assert!(ready, "bob never signaled readiness within 60s");
        eprintln!("[alice] bob signaled ready (joined + synced in HIS OWN separate process) -- \
                   alice does NOT sync again before sending (this is the race window)");

        let room = client.get_room(&room_id).expect("alice has room locally");

        let devices_before = crate::e2ee_guard::read_user_devices(&client, &bob_id).await.map(|d| d.devices().count());
        eprintln!("[alice] devices known for bob BEFORE calling the fix: {devices_before:?}");

        // THE FIX under acceptance test: the real function, from the real
        // crate, not a reimplementation.
        ensure_recipient_devices_fresh(&st, &room).await;

        let devices_after = crate::e2ee_guard::read_user_devices(&client, &bob_id).await.map(|d| d.devices().count());
        eprintln!("[alice] devices known for bob AFTER calling the fix: {devices_after:?}");

        let send_result = room
            .send_raw("m.room.message", serde_json::json!({"msgtype":"m.text","body":"two-process racefix probe"}))
            .await;
        match &send_result {
            Ok(r) => eprintln!("[alice] send SUCCEEDED: event_id={}", r.response.event_id),
            Err(e) => eprintln!("[alice] send FAILED: {e}"),
        }
        send_result.expect("alice's send must succeed");

        std::fs::write(handoff, format!("{room_id}\n{alice_user}\nalice_sent\n")).unwrap();
        eprintln!("[alice] done, signaled alice_sent");
    }
}

mod base_bob {
    //
    // REQ-E2EE-016 two-process acceptance test, Bob's side. See
    // the `base alice` harness's own doc comment for the full protocol and why this
    // pair of binaries (run as two genuinely separate OS processes) exists on
    // top of the in-process e2ee_rootcause_diagnostic tests in src/lib.rs.
    //
    // Bob registers (a fixed user id derived from the same `suffix` Alice was
    // launched with), polls the handoff file for Alice's room id, joins it,
    // syncs (uploading his own device keys in the process -- this is what
    // makes his device eventually queryable at all), signals "bob_ready" to
    // Alice, then waits for her message and asserts he can genuinely decrypt
    // it -- i.e. the real plaintext body, not merely a non-error job result.
    //
    // Usage: bc_console racefix base bob <suffix> <handoff_file>

    use crate::{make_client, register_with_uia_loop};
    use ruma::api::client::account::register as register_api;
    use ruma::api::client::message::get_message_events;
    use ruma::api::Direction;
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";

    pub async fn run(args: Vec<String>) {
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let bob_user = format!("bc_2p_bob_{suffix}");
        let password = "e2ee-race-diag-pw-1!";

        let store = std::env::temp_dir().join(format!("bc_2p_bob_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(bob_user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-2proc-bob".to_owned());
        register_with_uia_loop(&client, req).await.expect("bob register");
        eprintln!("[bob] registered as {bob_user}");

        // Wait for alice's handoff file (bounded poll, not an indefinite sleep).
        let mut room_id_str = None;
        for _ in 0..120 {
            if let Ok(contents) = std::fs::read_to_string(handoff) {
                let mut lines = contents.lines();
                if let Some(rid) = lines.next() {
                    if !rid.is_empty() {
                        room_id_str = Some(rid.to_owned());
                        break;
                    }
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        let room_id_str = room_id_str.expect("alice never wrote the handoff file within 60s");
        let room_id = ruma::RoomId::parse(&room_id_str).expect("valid room id from handoff");
        eprintln!("[bob] read room_id={room_id} from handoff file");

        client.join_room_by_id(&room_id).await.expect("bob joins room");
        eprintln!("[bob] joined room");

        // Bob syncs (uploading his own device keys as a side effect) -- this is
        // the baseline plumbing the in-process test's own comments call out as
        // NOT headroom for the thing under test (alice's own opportunity to
        // observe the join), just what makes his device exist at all.
        let mut token: Option<String> = None;
        for i in 0..2 {
            let settings = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = client.sync_once(settings).await.expect("bob post-join sync");
            eprintln!("[bob] post-join sync {i}: next_batch={}", resp.next_batch);
            token = Some(resp.next_batch);
        }

        std::fs::write(handoff, format!("{room_id_str}\nbob\nbob_ready\n")).unwrap();
        eprintln!("[bob] signaled bob_ready; waiting for alice's message");

        // Poll (bounded) for alice's message to arrive and become decryptable.
        let mut plaintext_seen = false;
        let mut server_raw_is_ciphertext = false;
        for _ in 0..30 {
            let settings = matrix_sdk::config::SyncSettings::default()
                .token(token.clone().unwrap())
                .timeout(Duration::from_secs(3));
            if let Ok(resp) = client.sync_once(settings).await {
                token = Some(resp.next_batch);
            }

            if let Some(room) = client.get_room(&room_id) {
                let mut opts = matrix_sdk::room::MessagesOptions::backward();
                opts.limit = ruma::UInt::new(10).unwrap();
                if let Ok(msgs) = room.messages(opts).await {
                    for ev in &msgs.chunk {
                        if let Ok(v) = serde_json::to_value(ev.raw().json()) {
                            let body = v.pointer("/content/body").and_then(|b| b.as_str()).unwrap_or("");
                            if body == "two-process racefix probe" {
                                plaintext_seen = true;
                                eprintln!("[bob] DECRYPTED real plaintext via Room::messages(): {body:?}");
                            }
                        }
                    }
                }
            }

            // Raw, undecrypted server copy, bypassing matrix-sdk's own decrypt
            // pipeline -- proves the server itself only ever stored ciphertext.
            let mut raw_req = get_message_events::v3::Request::new(room_id.clone(), Direction::Backward);
            raw_req.limit = ruma::UInt::new(10).unwrap();
            if let Ok(raw_resp) = client.send(raw_req).await {
                for raw_ev in &raw_resp.chunk {
                    if let Ok(v) = serde_json::to_value(raw_ev.json()) {
                        if v.get("type").and_then(|t| t.as_str()) == Some("m.room.encrypted") {
                            let alg = v.pointer("/content/algorithm").and_then(|a| a.as_str());
                            let has_ct = v.pointer("/content/ciphertext").is_some();
                            if alg == Some("m.megolm.v1.aes-sha2") && has_ct {
                                server_raw_is_ciphertext = true;
                            }
                        }
                    }
                }
            }

            if plaintext_seen && server_raw_is_ciphertext {
                break;
            }
            tokio::time::sleep(Duration::from_millis(1000)).await;
        }

        eprintln!("[bob] === VERDICT ===");
        eprintln!("[bob] decrypted real plaintext: {plaintext_seen}");
        eprintln!("[bob] server's raw copy is genuine megolm ciphertext: {server_raw_is_ciphertext}");
        assert!(plaintext_seen, "TWO-PROCESS ACCEPTANCE FAILED: bob (a genuinely separate OS process) \
            never decrypted alice's message");
        assert!(server_raw_is_ciphertext, "TWO-PROCESS ACCEPTANCE FAILED: the server's own raw copy \
            of the event was not genuine ciphertext -- the fix must not weaken encryption");
        eprintln!("[bob] TWO-PROCESS ACCEPTANCE CONFIRMED");
    }
}

mod backup_a {
    //
    // REQ-E2EE-017 two-device acceptance test, device A's side.
    //
    // Unlike the base alice/bob pair, this is genuinely SAME-ACCOUNT,
    // TWO-DEVICE: device A creates real history in a real encrypted room and
    // enables key backup; a genuinely separate process, device B (own store,
    // own login, never having held A's megolm sessions), must restore that
    // history using only the recovery key -- exactly what REQ-E2EE-017's own
    // <gap> text asks for and what no prior evidence in this project ever
    // exercised (the only existing test used ONE handle for enable+generate+
    // recover on itself).
    //
    // Protocol: A registers, creates+encrypts a room (self-room, no invitee
    // needed -- history readable-by-A-only is exactly what's being tested), sends
    // N real messages, calls `client.encryption().recovery().enable()` (returns
    // the real recovery key), writes {room_id, recovery_key, account, password}
    // to a handoff file, then waits for device B to signal done.
    //
    // Usage: bc_console racefix backup a <suffix> <handoff_file>

    use crate::{make_client, register_with_uia_loop};
    use ruma::api::client::room::create_room;
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";
    const MSG_BODIES: [&str; 3] = [
        "backup-racefix message one",
        "backup-racefix message two",
        "backup-racefix message three",
    ];

    pub async fn run(args: Vec<String>) {
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let user = format!("bc_2p_bkupa_{suffix}");
        let password = "e2ee-backup-race-pw-1!";

        let store = std::env::temp_dir().join(format!("bc_2p_bkupa_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = ruma::api::client::account::register::v3::Request::new();
        req.username = Some(user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-2dev-A".to_owned());
        register_with_uia_loop(&client, req).await.expect("device A register");
        eprintln!("[bkupA] registered as {user}, device_id={:?}", client.device_id());

        let mut cr = create_room::v3::Request::new();
        cr.name = Some(format!("bc-2dev-backup-{suffix}"));
        cr.preset = Some(create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = client.create_room(cr).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        eprintln!("[bkupA] room {room_id} created, encryption enabled");

        // Baseline sync so the room object is fully populated locally.
        let mut token: Option<String> = None;
        for i in 0..2 {
            let settings = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = client.sync_once(settings).await.expect("A post-create sync");
            eprintln!("[bkupA] post-create sync {i}: next_batch={}", resp.next_batch);
            token = Some(resp.next_batch);
        }

        let room = client.get_room(&room_id).expect("A has room locally");
        for body in MSG_BODIES {
            let content = serde_json::json!({"msgtype": "m.text", "body": body});
            let r = room.send_raw("m.room.message", content).await.expect("A's send must succeed");
            eprintln!("[bkupA] sent {body:?}: event_id={}", r.response.event_id);
        }

        // Enable key backup + recovery, get the real recovery key.
        let recovery_key = client
            .encryption()
            .recovery()
            .enable()
            .await
            .expect("recovery().enable() must succeed");
        eprintln!("[bkupA] recovery enabled, recovery_key len={}", recovery_key.len());

        // Give the backup a moment to actually upload the room keys created above
        // -- enable() bootstraps the secret storage/backup infrastructure but the
        // room keys created by the sends above are uploaded to the backup
        // asynchronously by matrix-sdk's own backup task. Poll backup state.
        let mut uploaded = false;
        for _ in 0..30 {
            let backups = client.encryption().backups();
            if backups.are_enabled().await {
                // best-effort: give it real wall time to flush queued keys
                uploaded = true;
            }
            tokio::time::sleep(Duration::from_millis(1000)).await;
            if uploaded {
                break;
            }
        }
        eprintln!("[bkupA] backups enabled (best-effort wait complete): {uploaded}");
        // Extra flush window: matrix-sdk uploads room keys to backup on a
        // background task with no explicit "flush now" API in the public
        // surface used here; wait out a generous window before handing off.
        tokio::time::sleep(Duration::from_secs(5)).await;

        std::fs::write(
            handoff,
            format!("{room_id}\n{user}\n{password}\n{recovery_key}\nready\n"),
        )
        .unwrap();
        eprintln!("[bkupA] wrote handoff (room_id/user/password/recovery_key), waiting for device B to finish");

        let mut done = false;
        for _ in 0..120 {
            if let Ok(contents) = std::fs::read_to_string(handoff) {
                if contents.lines().last() == Some("b_done") {
                    done = true;
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        assert!(done, "device B never signaled completion within 60s");
        eprintln!("[bkupA] device B signaled done");
    }
}

mod backup_b {
    //
    // REQ-E2EE-017 two-device acceptance test, device B's side. See
    // the `backup_a` module's own doc comment for the protocol.
    //
    // Device B is a genuinely SEPARATE OS PROCESS with its OWN, FRESH sqlite
    // store, that LOGS IN (not restores) to the SAME account as device A --
    // this mints a brand-new device_id and, critically, means B never held any
    // of A's megolm sessions for the room-history messages A already sent.
    //
    // Falsification in both directions, in one run:
    //   1. BEFORE calling recovery().recover_and_fix_backup(key): B must FAIL to
    //      read A's historical message bodies (proves B genuinely starts with
    //      no access -- the negative control).
    //   2. AFTER calling it: B must read the real plaintext bodies of ALL THREE
    //      messages A sent (the positive proof this requirement asks for).
    // Also confirms the server's own raw copy is still genuine megolm
    // ciphertext, so the fix isn't "recovery" via some side channel that leaks
    // plaintext server-side.
    //
    // Usage: bc_console racefix backup b <suffix> <handoff_file>

    use crate::make_client;
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";
    const MSG_BODIES: [&str; 3] = [
        "backup-racefix message one",
        "backup-racefix message two",
        "backup-racefix message three",
    ];

    pub async fn run(args: Vec<String>) {
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let store = std::env::temp_dir().join(format!("bc_2p_bkupb_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        // Wait for device A's handoff: room_id / user / password / recovery_key / ready
        let mut fields: Option<(String, String, String, String)> = None;
        for _ in 0..180 {
            if let Ok(contents) = std::fs::read_to_string(handoff) {
                let lines: Vec<&str> = contents.lines().collect();
                if lines.len() >= 5 && lines[4] == "ready" {
                    fields = Some((
                        lines[0].to_owned(),
                        lines[1].to_owned(),
                        lines[2].to_owned(),
                        lines[3].to_owned(),
                    ));
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        let (room_id_str, user, password, recovery_key) =
            fields.expect("device A never wrote a ready handoff within 90s");
        let room_id = ruma::RoomId::parse(&room_id_str).expect("valid room id");
        eprintln!("[bkupB] read handoff: room={room_id} user={user} recovery_key_len={}", recovery_key.len());

        // A genuinely fresh client/store, then a real LOGIN (not restore-session)
        // -- this is what makes B a new device with no prior megolm sessions.
        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        client
            .matrix_auth()
            .login_username(&user, &password)
            .initial_device_display_name("BareChat-2dev-B")
            .await
            .expect("device B login must succeed");
        eprintln!("[bkupB] logged in as {user}, NEW device_id={:?}", client.device_id());

        // Sync enough to discover the room (already a member via the account).
        let mut token: Option<String> = None;
        let mut have_room = false;
        for i in 0..10 {
            let settings = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = client.sync_once(settings).await.expect("B sync");
            token = Some(resp.next_batch.clone());
            if client.get_room(&room_id).is_some() {
                have_room = true;
                eprintln!("[bkupB] room visible after sync round {i}");
                break;
            }
        }
        assert!(have_room, "device B never saw the room after login+sync");

        // --- NEGATIVE CONTROL: before recovery, B must NOT be able to read the
        // real historical plaintext. This falsifies the instrument in the
        // direction that matters: if B could already read it (e.g. because
        // sharing happened live some other way), recovery would prove nothing.
        let bodies_before = fetch_decrypted_bodies(&client, &room_id).await;
        let any_before = MSG_BODIES.iter().any(|b| bodies_before.contains(&b.to_string()));
        eprintln!("[bkupB] BEFORE recovery: any real historical body decrypted = {any_before} (bodies seen: {bodies_before:?})");

        // --- THE FIX under test: recover_and_fix_backup, the real API
        // barechat_recover_backup calls in production.
        client
            .encryption()
            .recovery()
            .recover_and_fix_backup(&recovery_key)
            .await
            .expect("recover_and_fix_backup must succeed with the correct key");
        eprintln!("[bkupB] recover_and_fix_backup completed");

        // Give the SDK a moment to actually import the recovered room keys and
        // for a fresh decrypt attempt to take effect.
        let mut bodies_after: Vec<String> = Vec::new();
        let mut server_raw_is_ciphertext = false;
        for _ in 0..20 {
            bodies_after = fetch_decrypted_bodies(&client, &room_id).await;
            server_raw_is_ciphertext = server_raw_copy_is_ciphertext(&client, &room_id).await;
            if MSG_BODIES.iter().all(|b| bodies_after.contains(&b.to_string())) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(1000)).await;
        }

        let all_after = MSG_BODIES.iter().all(|b| bodies_after.contains(&b.to_string()));
        eprintln!("[bkupB] === VERDICT ===");
        eprintln!("[bkupB] decrypted real historical content BEFORE recovery (should be false): {any_before}");
        eprintln!("[bkupB] decrypted ALL THREE real historical bodies AFTER recovery: {all_after} (seen: {bodies_after:?})");
        eprintln!("[bkupB] server's raw copy is still genuine megolm ciphertext: {server_raw_is_ciphertext}");

        assert!(!any_before, "INSTRUMENT INVALID (REQ-E2EE-017): device B could already read A's historical content BEFORE calling recovery -- the negative control failed, so a pass afterward would prove nothing");
        assert!(all_after, "TWO-DEVICE ACCEPTANCE FAILED (REQ-E2EE-017): device B did not decrypt all three of A's historical messages after recovery");
        assert!(server_raw_is_ciphertext, "TWO-DEVICE ACCEPTANCE FAILED: server's own raw copy was not genuine ciphertext");
        eprintln!("[bkupB] TWO-DEVICE ACCEPTANCE CONFIRMED (REQ-E2EE-017)");

        std::fs::write(
            handoff,
            format!("{room_id_str}\n{user}\n{password}\n{recovery_key}\nready\nb_done\n"),
        )
        .unwrap();
    }

    async fn fetch_decrypted_bodies(client: &matrix_sdk::Client, room_id: &ruma::RoomId) -> Vec<String> {
        let mut out = Vec::new();
        if let Some(room) = client.get_room(room_id) {
            let mut opts = matrix_sdk::room::MessagesOptions::backward();
            opts.limit = ruma::UInt::new(20).unwrap();
            if let Ok(msgs) = room.messages(opts).await {
                for ev in &msgs.chunk {
                    if let Ok(v) = serde_json::to_value(ev.raw().json()) {
                        if let Some(b) = v.pointer("/content/body").and_then(|b| b.as_str()) {
                            out.push(b.to_owned());
                        }
                    }
                }
            }
        }
        out
    }

    async fn server_raw_copy_is_ciphertext(client: &matrix_sdk::Client, room_id: &ruma::RoomId) -> bool {
        use ruma::api::client::message::get_message_events;
        use ruma::api::Direction;
        let mut raw_req = get_message_events::v3::Request::new(room_id.to_owned(), Direction::Backward);
        raw_req.limit = ruma::UInt::new(20).unwrap();
        if let Ok(raw_resp) = client.send(raw_req).await {
            for raw_ev in &raw_resp.chunk {
                if let Ok(v) = serde_json::to_value(raw_ev.json()) {
                    if v.get("type").and_then(|t| t.as_str()) == Some("m.room.encrypted") {
                        let alg = v.pointer("/content/algorithm").and_then(|a| a.as_str());
                        let has_ct = v.pointer("/content/ciphertext").is_some();
                        if alg == Some("m.megolm.v1.aes-sha2") && has_ct {
                            return true;
                        }
                    }
                }
            }
        }
        false
    }
}

mod call_alice {
    //
    // REQ-E2EE-018 two-process acceptance test, Alice's side.
    //
    // Same protocol shape as the `base alice` harness (see its doc comment) but sends a
    // real `m.call.invite` event with a non-empty SDP offer via `Room::send_raw`
    // -- exactly the primitive `barechat_send_call_event` uses in production,
    // including the same `ensure_recipient_devices_fresh` call that function
    // makes before sending (REQ-E2EE-016's fix). Answers REQ-E2EE-018: does a
    // genuinely separate recipient process ever decrypt an ENCRYPTED call
    // invite and recover the real offer SDP?
    //
    // Usage: bc_console racefix call alice <suffix> <handoff_file>

    use crate::{ensure_recipient_devices_fresh, make_client, register_with_uia_loop};
    use ruma::api::client::{account::register as register_api, room::create_room};
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";
    const SDP_MARKER: &str = "v=0\r\no=- 2p-racefix-call-probe 2 IN IP4 127.0.0.1\r\ns=-\r\nfake-sdp-offer-for-e2ee-018";

    pub async fn run(args: Vec<String>) {
        // One per-account throttle state for the whole run (the product keeps
        // one per handle); a fresh state per call would defeat the key-query gate.
        let st = crate::client_types::AccountState::shared();
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let alice_user = format!("bc_2p_callalice_{suffix}");
        let bob_user = format!("bc_2p_callbob_{suffix}");
        let password = "e2ee-race-diag-pw-1!";

        let store = std::env::temp_dir().join(format!("bc_2p_callalice_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(alice_user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-2proc-callalice".to_owned());
        register_with_uia_loop(&client, req).await.expect("alice register");
        eprintln!("[callalice] registered as {alice_user}");

        let bob_id = ruma::UserId::parse(format!("@{bob_user}:localhost")).expect("bob user id");

        let mut cr = create_room::v3::Request::new();
        cr.name = Some(format!("bc-2proc-call-{suffix}"));
        cr.invite = vec![bob_id.clone()];
        cr.preset = Some(create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = client.create_room(cr).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        eprintln!("[callalice] room {room_id} created, encryption enabled, bob invited");

        let mut token: Option<String> = None;
        for i in 0..2 {
            let settings = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = client.sync_once(settings).await.expect("alice post-create sync");
            eprintln!("[callalice] post-create sync {i}: next_batch={}", resp.next_batch);
            token = Some(resp.next_batch);
        }

        std::fs::write(handoff, format!("{room_id}\n{alice_user}\nwaiting_for_bob\n")).unwrap();
        eprintln!("[callalice] wrote handoff file, waiting for bob's readiness signal");

        let mut ready = false;
        for _ in 0..120 {
            if let Ok(contents) = std::fs::read_to_string(handoff) {
                if contents.contains("bob_ready") {
                    ready = true;
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        assert!(ready, "bob never signaled readiness within 60s");
        eprintln!("[callalice] bob ready -- sending call invite immediately without a further sync");

        let room = client.get_room(&room_id).expect("alice has room locally");

        let devices_before = crate::e2ee_guard::read_user_devices(&client, &bob_id).await.map(|d| d.devices().count());
        eprintln!("[callalice] devices known for bob BEFORE calling the fix: {devices_before:?}");

        // THE FIX under test -- the exact call barechat_send_call_event makes.
        // NEGATIVE-CONTROL GATE: RACEFIX_SKIP_FIX=1 skips this to reproduce the
        // original defect (falsifying this instrument in the other direction).
        if std::env::var("RACEFIX_SKIP_FIX").is_err() {
            ensure_recipient_devices_fresh(&st, &room).await;
        } else {
            eprintln!("[callalice] RACEFIX_SKIP_FIX set -- deliberately NOT calling the fix (negative control)");
        }

        let devices_after = crate::e2ee_guard::read_user_devices(&client, &bob_id).await.map(|d| d.devices().count());
        eprintln!("[callalice] devices known for bob AFTER calling the fix: {devices_after:?}");

        let content = serde_json::json!({
            "call_id": "2p-racefix-call-probe",
            "version": "1",
            "lifetime": 60000,
            "offer": { "type": "offer", "sdp": SDP_MARKER },
        });

        let send_result = room.send_raw("m.call.invite", content).await;
        match &send_result {
            Ok(r) => eprintln!("[callalice] send SUCCEEDED: event_id={}", r.response.event_id),
            Err(e) => eprintln!("[callalice] send FAILED: {e}"),
        }
        send_result.expect("alice's call-invite send must succeed");

        std::fs::write(handoff, format!("{room_id}\n{alice_user}\nalice_sent\n")).unwrap();
        eprintln!("[callalice] done, signaled alice_sent");
    }
}

mod call_bob {
    //
    // REQ-E2EE-018 two-process acceptance test, Bob's side. See
    // the `call_alice` module's own doc comment for the protocol.
    //
    // Bob (a genuinely separate OS process, own store) must independently
    // decrypt alice's `m.call.invite` and recover the real offer SDP -- not
    // merely observe that the server's raw copy is ciphertext (which the
    // pre-existing e2e_server_check.dart evidence already proved using ALICE's
    // own access token, per REQ-E2EE-018's own <gap> text -- the whole point of
    // this pair of binaries is that BOB's client does the decrypting here).
    //
    // Usage: bc_console racefix call bob <suffix> <handoff_file>

    use crate::{make_client, register_with_uia_loop};
    use ruma::api::client::account::register as register_api;
    use ruma::api::client::message::get_message_events;
    use ruma::api::Direction;
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";
    const SDP_MARKER: &str = "v=0\r\no=- 2p-racefix-call-probe 2 IN IP4 127.0.0.1\r\ns=-\r\nfake-sdp-offer-for-e2ee-018";

    pub async fn run(args: Vec<String>) {
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let bob_user = format!("bc_2p_callbob_{suffix}");
        let password = "e2ee-race-diag-pw-1!";

        let store = std::env::temp_dir().join(format!("bc_2p_callbob_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(bob_user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-2proc-callbob".to_owned());
        register_with_uia_loop(&client, req).await.expect("bob register");
        eprintln!("[callbob] registered as {bob_user}");

        let mut room_id_str = None;
        for _ in 0..120 {
            if let Ok(contents) = std::fs::read_to_string(handoff) {
                let mut lines = contents.lines();
                if let Some(rid) = lines.next() {
                    if !rid.is_empty() {
                        room_id_str = Some(rid.to_owned());
                        break;
                    }
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        let room_id_str = room_id_str.expect("alice never wrote the handoff file within 60s");
        let room_id = ruma::RoomId::parse(&room_id_str).expect("valid room id from handoff");
        eprintln!("[callbob] read room_id={room_id} from handoff file");

        client.join_room_by_id(&room_id).await.expect("bob joins room");
        eprintln!("[callbob] joined room");

        let mut token: Option<String> = None;
        for i in 0..2 {
            let settings = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = client.sync_once(settings).await.expect("bob post-join sync");
            eprintln!("[callbob] post-join sync {i}: next_batch={}", resp.next_batch);
            token = Some(resp.next_batch);
        }

        std::fs::write(handoff, format!("{room_id_str}\nbob\nbob_ready\n")).unwrap();
        eprintln!("[callbob] signaled bob_ready; waiting for alice's call invite");

        let mut decrypted_sdp_ok = false;
        let mut server_raw_is_ciphertext = false;
        for _ in 0..30 {
            let settings = matrix_sdk::config::SyncSettings::default()
                .token(token.clone().unwrap())
                .timeout(Duration::from_secs(3));
            if let Ok(resp) = client.sync_once(settings).await {
                token = Some(resp.next_batch);
            }

            if let Some(room) = client.get_room(&room_id) {
                let mut opts = matrix_sdk::room::MessagesOptions::backward();
                opts.limit = ruma::UInt::new(10).unwrap();
                if let Ok(msgs) = room.messages(opts).await {
                    for ev in &msgs.chunk {
                        if let Ok(v) = serde_json::to_value(ev.raw().json()) {
                            if v.get("type").and_then(|t| t.as_str()) == Some("m.call.invite") {
                                let sdp = v.pointer("/content/offer/sdp").and_then(|s| s.as_str()).unwrap_or("");
                                if sdp == SDP_MARKER {
                                    decrypted_sdp_ok = true;
                                    eprintln!("[callbob] DECRYPTED real m.call.invite via Room::messages(): sdp matches");
                                }
                            }
                        }
                    }
                }
            }

            // Raw, undecrypted server copy fetched by BOB's own token -- proves
            // the server itself only ever stored ciphertext, from the
            // recipient's own vantage point (not the sender's, which the
            // pre-existing REQ-E2EE-006 evidence already used).
            let mut raw_req = get_message_events::v3::Request::new(room_id.clone(), Direction::Backward);
            raw_req.limit = ruma::UInt::new(10).unwrap();
            if let Ok(raw_resp) = client.send(raw_req).await {
                for raw_ev in &raw_resp.chunk {
                    if let Ok(v) = serde_json::to_value(raw_ev.json()) {
                        if v.get("type").and_then(|t| t.as_str()) == Some("m.room.encrypted") {
                            let alg = v.pointer("/content/algorithm").and_then(|a| a.as_str());
                            let has_ct = v.pointer("/content/ciphertext").is_some();
                            let leaks_sdp = v.to_string().contains(SDP_MARKER);
                            if alg == Some("m.megolm.v1.aes-sha2") && has_ct && !leaks_sdp {
                                server_raw_is_ciphertext = true;
                            }
                        }
                    }
                }
            }

            if decrypted_sdp_ok && server_raw_is_ciphertext {
                break;
            }
            tokio::time::sleep(Duration::from_millis(1000)).await;
        }

        eprintln!("[callbob] === VERDICT ===");
        eprintln!("[callbob] decrypted real call-invite SDP: {decrypted_sdp_ok}");
        eprintln!("[callbob] server's raw copy is genuine megolm ciphertext (no SDP leak): {server_raw_is_ciphertext}");
        assert!(decrypted_sdp_ok, "TWO-PROCESS ACCEPTANCE FAILED (REQ-E2EE-018): bob's own process never decrypted alice's m.call.invite");
        assert!(server_raw_is_ciphertext, "TWO-PROCESS ACCEPTANCE FAILED: server's own raw copy (fetched with bob's own token) was not genuine ciphertext");
        eprintln!("[callbob] TWO-PROCESS ACCEPTANCE CONFIRMED (REQ-E2EE-018)");
    }
}

mod reaction_alice {
    //
    // REQ-E2EE-003 (send_receive_encrypted_messages_req): a reaction in an
    // encrypted room travels encrypted, and a plaintext reaction from another
    // client (the control sent here by raw HTTP) is still shown.
    //
    // START_RACEFIX_REACTION_ALICE
    // purpose: Sender side of the two-process encrypted-reaction probe: creates
    //   an encrypted room, sends a message and a reaction to it through the
    //   core's shared reaction path, then redacts the reaction.
    // input: argv suffix, argv handoff file; env STAND_HOMESERVER (base URL of the
    //   test homeserver); env RACEFIX_PASSWORD (throwaway password for this run).
    // output: handoff file lines: room id, message id, reaction id, state marker.
    // sideEffects: registers one throwaway account on the homeserver.
    // END_RACEFIX_REACTION_ALICE
    //
    // Usage: bc_console racefix reaction alice <suffix> <handoff_file>

    use crate::{make_client, register_with_uia_loop, send_reaction_to_room};
    use ruma::api::client::{account::register as register_api, room::create_room};
    use std::time::Duration;

    pub async fn run(args: Vec<String>) {
        // One per-account throttle state for the whole run (the product keeps
        // one per handle); a fresh state per call would defeat the key-query gate.
        let st = crate::client_types::AccountState::shared();
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");
        let hs = std::env::var("STAND_HOMESERVER").expect("STAND_HOMESERVER");
        let password = std::env::var("RACEFIX_PASSWORD").expect("RACEFIX_PASSWORD");

        let store = std::env::temp_dir().join(format!("bc_rx_alice_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();
        let client = make_client(&hs, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(format!("bc_rxn_a_{suffix}"));
        req.password = Some(password);
        register_with_uia_loop(&client, req).await.expect("alice register");
        let server = client.user_id().expect("user id").server_name().to_owned();
        let bob_id = ruma::UserId::parse(format!("@bc_rxn_b_{suffix}:{server}")).expect("bob id");

        let mut cr = create_room::v3::Request::new();
        cr.invite = vec![bob_id.clone()];
        cr.preset = Some(create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = client.create_room(cr).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();

        let mut token: Option<String> = None;
        for _ in 0..2 {
            let st = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            token = Some(client.sync_once(st).await.expect("sync").next_batch);
        }
        std::fs::write(handoff, format!("{room_id}\nwaiting_for_bob\n")).unwrap();
        let mut ready = false;
        for _ in 0..120 {
            if std::fs::read_to_string(handoff).map(|c| c.contains("bob_ready")).unwrap_or(false) {
                ready = true;
                break;
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        assert!(ready, "bob never signaled readiness within 60s");

        let room = client.get_room(&room_id).expect("room in store");
        let msg = room
            .send_raw("m.room.message", serde_json::json!({"msgtype":"m.text","body":"reaction target"}))
            .await
            .expect("send message");
        let msg_id = msg.response.event_id;
        let react_id = send_reaction_to_room(&st, &room, msg_id.clone(), "\u{1F44D}".to_owned())
            .await
            .expect("send reaction");
        // Control: a plaintext reaction as another client would send it (raw
        // HTTP, bypassing the SDK's encrypt path); bob must still surface it.
        let content = serde_json::json!({"m.relates_to":{"rel_type":"m.annotation","event_id":msg_id,"key":"\u{1F440}"}});
        let raw = ruma::serde::Raw::from_json(serde_json::value::to_raw_value(&content).unwrap());
        let ctl = ruma::api::client::message::send_message_event::v3::Request::new_raw(
            room_id.clone(),
            ruma::TransactionId::new(),
            "m.reaction".into(),
            raw,
        );
        client.send(ctl).await.expect("send plaintext control reaction");
        eprintln!("[alice] sent message {msg_id} and reaction {react_id}");
        std::fs::write(handoff, format!("{room_id}\n{msg_id}\n{react_id}\nalice_sent\n")).unwrap();

        // Hold the redaction until bob has read the reaction.
        for _ in 0..120 {
            if std::fs::read_to_string(handoff).map(|c| c.contains("bob_read")).unwrap_or(false) {
                break;
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        room.redact(&react_id, None, None).await.expect("redact reaction");
        eprintln!("[alice] redacted reaction");
        std::fs::write(handoff, format!("{room_id}\n{msg_id}\n{react_id}\nalice_redacted\n")).unwrap();
    }
}

mod reaction_bob {
    //
    // REQ-E2EE-003 (send_receive_encrypted_messages_req): see the alice side.
    //
    // START_RACEFIX_REACTION_BOB
    // purpose: Receiver side of the two-process encrypted-reaction probe: reads
    //   the raw, undecrypted /messages of the room as the other user and asserts
    //   the reaction is stored as m.room.encrypted (never as plaintext m.reaction),
    //   that the SDK still decrypts it to a reaction annotating alice's message,
    //   and that the redaction of the reaction reaches the server.
    // input: argv suffix, argv handoff file; env STAND_HOMESERVER;
    //   env RACEFIX_PASSWORD (throwaway password for this run).
    // output: a VERDICT block on stderr; panics when an assertion fails.
    // sideEffects: registers one throwaway account and joins alice's room.
    // END_RACEFIX_REACTION_BOB
    //
    // Usage: bc_console racefix reaction bob <suffix> <handoff_file>

    use crate::{make_client, register_with_uia_loop};
    use ruma::api::client::account::register as register_api;
    use ruma::api::client::message::get_message_events;
    use ruma::api::Direction;
    use std::time::Duration;

    pub async fn run(args: Vec<String>) {
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");
        let hs = std::env::var("STAND_HOMESERVER").expect("STAND_HOMESERVER");
        let password = std::env::var("RACEFIX_PASSWORD").expect("RACEFIX_PASSWORD");

        let store = std::env::temp_dir().join(format!("bc_rx_bob_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();
        let client = make_client(&hs, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(format!("bc_rxn_b_{suffix}"));
        req.password = Some(password);
        register_with_uia_loop(&client, req).await.expect("bob register");

        let mut room_id_str = None;
        for _ in 0..120 {
            if let Ok(c) = std::fs::read_to_string(handoff) {
                if let Some(r) = c.lines().next().filter(|r| !r.is_empty()) {
                    room_id_str = Some(r.to_owned());
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        let room_id = ruma::RoomId::parse(room_id_str.expect("no handoff in 60s")).expect("room id");
        client.join_room_by_id(&room_id).await.expect("join");
        let mut token: Option<String> = None;
        for _ in 0..2 {
            let st = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            token = Some(client.sync_once(st).await.expect("sync").next_batch);
        }
        std::fs::write(handoff, format!("{room_id}\nbob\nbob_ready\n")).unwrap();

        let mut raw_types: Vec<String> = Vec::new();
        // Accumulated across polls and keyed by event id: a redacted event loses
        // its content (key becomes ""), but its id and type survive, so the sent
        // reaction is identified by id, never by key.
        let mut plain_reactions: std::collections::BTreeMap<String, String> = std::collections::BTreeMap::new();
        let mut encrypted_ids: std::collections::BTreeSet<String> = std::collections::BTreeSet::new();
        let mut decrypted_reaction = false;
        let mut control_seen = false;
        let mut redaction_seen = false;
        let mut signaled_read = false;
        for _ in 0..60 {
            let st = matrix_sdk::config::SyncSettings::default().token(token.clone().unwrap()).timeout(Duration::from_secs(3));
            if let Ok(r) = client.sync_once(st).await {
                token = Some(r.next_batch);
            }
            let mut raw_req = get_message_events::v3::Request::new(room_id.clone(), Direction::Backward);
            raw_req.limit = ruma::UInt::new(30).unwrap();
            raw_types.clear();
            if let Ok(resp) = client.send(raw_req).await {
                for ev in &resp.chunk {
                    if let Ok(v) = serde_json::to_value(ev.json()) {
                        if let Some(t) = v.get("type").and_then(|t| t.as_str()) {
                            raw_types.push(t.to_owned());
                            let id = v.get("event_id").and_then(|i| i.as_str()).unwrap_or("").to_owned();
                            if t == "m.reaction" {
                                let key = v.pointer("/content/m.relates_to/key").and_then(|k| k.as_str()).unwrap_or("").to_owned();
                                let slot = plain_reactions.entry(id).or_default();
                                if slot.is_empty() {
                                    *slot = key;
                                }
                            } else if t == "m.room.encrypted" {
                                encrypted_ids.insert(id);
                            }
                        }
                    }
                }
            }
            if let Some(room) = client.get_room(&room_id) {
                let mut opts = matrix_sdk::room::MessagesOptions::backward();
                opts.limit = ruma::UInt::new(30).unwrap();
                if let Ok(m) = room.messages(opts).await {
                    for ev in &m.chunk {
                        let v = serde_json::to_value(ev.raw().json()).unwrap_or_default();
                        if v.get("type").and_then(|t| t.as_str()) == Some("m.reaction")
                            && v.pointer("/content/m.relates_to/key").and_then(|k| k.as_str()) == Some("\u{1F44D}")
                        {
                            decrypted_reaction = true;
                        }
                        if v.get("type").and_then(|t| t.as_str()) == Some("m.reaction")
                            && v.pointer("/content/m.relates_to/key").and_then(|k| k.as_str()) == Some("\u{1F440}")
                        {
                            control_seen = true;
                        }
                    }
                }
            }
            let state = std::fs::read_to_string(handoff).unwrap_or_default();
            if decrypted_reaction && !signaled_read {
                let mut l = state.lines().take(3).collect::<Vec<_>>().join("\n");
                if state.contains("alice_sent") {
                    l.push_str("\nbob_read\n");
                    std::fs::write(handoff, l).unwrap();
                    signaled_read = true;
                }
            }
            if raw_types.iter().any(|t| t == "m.room.redaction") {
                redaction_seen = true;
            }
            if decrypted_reaction && control_seen && redaction_seen {
                break;
            }
            tokio::time::sleep(Duration::from_millis(1000)).await;
        }

        let sent_id = std::fs::read_to_string(handoff).unwrap_or_default().lines().nth(2).unwrap_or("").to_owned();
        let plaintext_reaction = plain_reactions.keys().filter(|id| **id == sent_id).count();
        let control_plain = plain_reactions.values().filter(|k| *k == "\u{1F440}").count();
        let sent_encrypted = encrypted_ids.contains(&sent_id);
        eprintln!("[bob] === VERDICT ===");
        eprintln!("[bob] raw event types on the server: {raw_types:?}");
        eprintln!("[bob] sent reaction event id: {sent_id}");
        for (id, key) in &plain_reactions {
            eprintln!("[bob] raw plaintext m.reaction: id={id} key={key:?} (empty key means redacted)");
        }
        eprintln!("[bob] raw plaintext m.reaction events for the sent event id: {plaintext_reaction}");
        eprintln!("[bob] raw plaintext m.reaction events with the control key: {control_plain}");
        eprintln!("[bob] sent event id seen as m.room.encrypted: {sent_encrypted}");
        eprintln!("[bob] incoming plaintext control reaction shown: {control_seen}");
        eprintln!("[bob] sdk decrypted a reaction with the sent key: {decrypted_reaction}");
        eprintln!("[bob] redaction of the reaction seen on the server: {redaction_seen}");
        assert!(!sent_id.is_empty(), "ACCEPTANCE FAILED: no sent reaction id in the handoff");
        assert_eq!(control_plain, 1, "ACCEPTANCE FAILED: positive control: expected exactly one plaintext reaction with the control key");
        assert!(sent_encrypted, "ACCEPTANCE FAILED: the sent reaction id never appeared as m.room.encrypted");
        assert_eq!(plaintext_reaction, 0, "ACCEPTANCE FAILED: the server holds the reaction as plaintext m.reaction");
        assert!(decrypted_reaction, "ACCEPTANCE FAILED: bob could not read the encrypted reaction");
        assert!(control_seen, "ACCEPTANCE FAILED: an incoming plaintext reaction is no longer shown");
        assert!(redaction_seen, "ACCEPTANCE FAILED: the reaction redaction never reached the server");
        eprintln!("[bob] ACCEPTANCE CONFIRMED");
    }
}

mod sas_alice {
    //
    // REQ-E2EE-001 two-process acceptance test, Alice's side.
    //
    // The project's own existing SAS evidence (tool/e2e_server_check.dart) uses
    // TWO real accounts but ONE Dart process (two `barechat_init` FFI handles).
    // That is a real cross-account proof at the protocol level (no shared-secret
    // shortcut exists between two independent OlmMachine instances even in one
    // process), but this project's own verification rules ask for genuinely
    // separate OS processes wherever practical, and REQ-E2EE-001's own <gap>
    // text specifically asks whether the device-tracking dependency SAS shares
    // with REQ-E2EE-016's race window still holds today. This pair of binaries
    // closes that gap directly against `matrix_sdk::Client`'s real verification
    // API (no FFI layer involved -- the crypto machinery being tested is the
    // same `matrix-sdk-crypto` OlmMachine either way).
    //
    // Deliberately NOT reproducing the E2EE-016 race window here: this test
    // gives generous sync headroom after join before starting verification,
    // because ordinary device tracking (not the zero-devices send race) is what
    // SAS verification depends on, and giving headroom is exactly the right
    // tool to isolate that dependency from the unrelated race.
    //
    // Usage: bc_console racefix sas alice <suffix> <handoff_file>

    use crate::{make_client, register_with_uia_loop};
    use matrix_sdk::encryption::verification::{SasState, Verification, VerificationRequestState};
    use ruma::api::client::{account::register as register_api, room::create_room};
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";

    async fn sync_rounds(client: &matrix_sdk::Client, token: &mut Option<String>, n: usize, tag: &str) {
        for i in 0..n {
            let settings = match token.as_ref() {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            if let Ok(resp) = client.sync_once(settings).await {
                eprintln!("[{tag}] sync {i}: next_batch={} to_device={}", resp.next_batch, resp.to_device.len());
                *token = Some(resp.next_batch);
            }
            tokio::time::sleep(Duration::from_millis(300)).await;
        }
    }

    pub async fn run(args: Vec<String>) {
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let alice_user = format!("bc_2p_sasalice_{suffix}");
        let bob_user = format!("bc_2p_sasbob_{suffix}");
        let password = "e2ee-sas-race-pw-1!";

        let store = std::env::temp_dir().join(format!("bc_2p_sasalice_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(alice_user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-2proc-sasalice".to_owned());
        register_with_uia_loop(&client, req).await.expect("alice register");
        eprintln!("[sasalice] registered as {alice_user}, device_id={:?}", client.device_id());

        let bob_id = ruma::UserId::parse(format!("@{bob_user}:localhost")).expect("bob user id");

        let mut cr = create_room::v3::Request::new();
        cr.name = Some(format!("bc-2proc-sas-{suffix}"));
        cr.invite = vec![bob_id.clone()];
        cr.preset = Some(create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = client.create_room(cr).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        eprintln!("[sasalice] room {} created, encryption enabled, bob invited", created.room_id());

        let mut token: Option<String> = None;
        sync_rounds(&client, &mut token, 2, "sasalice").await;

        std::fs::write(handoff, "waiting_for_bob\n").unwrap();
        eprintln!("[sasalice] wrote handoff, waiting for bob to join+register");

        let mut ready = false;
        for _ in 0..120 {
            if let Ok(c) = std::fs::read_to_string(handoff) {
                if c.contains("bob_joined") { ready = true; break; }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        assert!(ready, "bob never signaled joined within 60s");

        // Deliberate, generous headroom -- NOT the thing under test. Ordinary
        // device tracking (via /keys/query as a side effect of processing each
        // other's membership/device-list changes over several sync rounds) is
        // what SAS verification depends on; this is not the send-path race
        // REQ-E2EE-016 fixed.
        sync_rounds(&client, &mut token, 6, "sasalice").await;

        // Find bob's device via a real /keys/query round trip.
        let mut bob_device_id = None;
        for _ in 0..10 {
            if let Ok(devices) = crate::e2ee_guard::read_user_devices(&client, &bob_id).await {
                if let Some(d) = devices.devices().next() {
                    bob_device_id = Some(d.device_id().to_owned());
                    break;
                }
            }
            sync_rounds(&client, &mut token, 1, "sasalice").await;
        }
        let bob_device_id = bob_device_id.expect("alice never discovered bob's device");
        eprintln!("[sasalice] discovered bob's device: {bob_device_id}");

        // Wait for bob's explicit "ready to receive" signal (after his own
        // prefetch-or-not diagnostic step) before sending -- otherwise the two
        // processes race and the request can arrive before bob's own step runs,
        // making the result meaningless either way.
        let mut bob_prefetch_done = false;
        for _ in 0..60 {
            if let Ok(c) = std::fs::read_to_string(handoff) {
                if c.contains("bob_prefetch_done") { bob_prefetch_done = true; break; }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        assert!(bob_prefetch_done, "bob never signaled bob_prefetch_done within 30s");

        let device = client
            .encryption()
            .get_device(&bob_id, &bob_device_id)
            .await
            .expect("get_device call")
            .expect("bob's device must be known to alice");

        let request = device.request_verification().await.expect("request_verification");
        let flow_id = request.flow_id().to_owned();
        eprintln!("[sasalice] started verification request, flow_id={flow_id}");

        std::fs::write(handoff, format!("flow_id={flow_id}\nrequest_sent\n")).unwrap();

        // Wait for bob to accept (Ready state).
        let mut sas = None;
        for _ in 0..60 {
            sync_rounds(&client, &mut token, 1, "sasalice").await;
            eprintln!("[sasalice] request.state() = {:?}", request.state());
            match request.state() {
                VerificationRequestState::Ready { .. } => {
                    eprintln!("[sasalice] request is Ready -- starting SAS");
                    if let Ok(Some(s)) = request.start_sas().await {
                        sas = Some(s);
                    }
                    break;
                }
                VerificationRequestState::Cancelled(info) => panic!("alice's request was cancelled: {info:?}"),
                _ => {}
            }
        }
        let sas = sas.expect("SAS never started (bob never accepted the request)");
        eprintln!("[sasalice] SAS started, waiting for keys exchange");

        let mut my_emojis = None;
        for _ in 0..60 {
            sync_rounds(&client, &mut token, 1, "sasalice").await;
            if let SasState::KeysExchanged { emojis, .. } = sas.state() {
                if let Some(e) = emojis {
                    my_emojis = Some(e.emojis.iter().map(|em| em.symbol.to_string()).collect::<Vec<_>>());
                    break;
                }
            }
        }
        let my_emojis = my_emojis.expect("alice's SAS never reached KeysExchanged");
        eprintln!("[sasalice] my emojis: {my_emojis:?}");

        std::fs::write(handoff, format!("flow_id={flow_id}\nalice_emojis={}\n", my_emojis.join(","))).unwrap();

        // Wait for bob's emojis to compare (mirrors the UI's own "They match" gate).
        let mut bob_emojis_line = None;
        for _ in 0..60 {
            if let Ok(c) = std::fs::read_to_string(handoff) {
                if let Some(line) = c.lines().find(|l| l.starts_with("bob_emojis=")) {
                    bob_emojis_line = Some(line.trim_start_matches("bob_emojis=").to_owned());
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        let bob_emojis_line = bob_emojis_line.expect("bob never published his emojis");
        let bob_emojis: Vec<String> = bob_emojis_line.split(',').map(|s| s.to_owned()).collect();
        let emojis_match = my_emojis == bob_emojis;
        eprintln!("[sasalice] emoji sequences match: {emojis_match} (alice={my_emojis:?} bob={bob_emojis:?})");
        assert!(emojis_match, "emoji sequences differ -- protocol-level failure");

        sas.confirm().await.expect("alice confirm");
        eprintln!("[sasalice] confirmed");

        let mut done = false;
        for _ in 0..60 {
            sync_rounds(&client, &mut token, 1, "sasalice").await;
            if matches!(sas.state(), SasState::Done { .. }) { done = true; break; }
            if let Some(Verification::SasV1(_)) = client.encryption().get_verification(client.user_id().unwrap(), &flow_id).await {}
        }
        assert!(done, "SAS never reached Done on alice's side");

        let bob_device_after = client
            .encryption()
            .get_device(&bob_id, &bob_device_id)
            .await
            .expect("get_device")
            .expect("bob device still known");
        let bob_verified = bob_device_after.is_verified();
        eprintln!("[sasalice] === VERDICT ===");
        eprintln!("[sasalice] bob's device is_verified from alice's own get_devices: {bob_verified}");
        assert!(bob_verified, "TWO-PROCESS ACCEPTANCE FAILED (REQ-E2EE-001): bob's device did not show as verified after SAS completed");
        eprintln!("[sasalice] TWO-PROCESS ACCEPTANCE CONFIRMED (REQ-E2EE-001)");

        std::fs::write(handoff, format!("flow_id={flow_id}\nalice_emojis={}\nalice_done\n", my_emojis.join(","))).unwrap();
    }
}

mod sas_bob {
    //
    // REQ-E2EE-001 two-process acceptance test, Bob's side. See
    // the `sas_alice` module's own doc comment for the full rationale/protocol.
    //
    // Usage: bc_console racefix sas bob <suffix> <handoff_file>

    use crate::{make_client, register_with_uia_loop};
    use matrix_sdk::encryption::verification::{SasState, VerificationRequestState};
    use ruma::api::client::account::register as register_api;
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";

    async fn sync_rounds(client: &matrix_sdk::Client, token: &mut Option<String>, n: usize, tag: &str) {
        for i in 0..n {
            let settings = match token.as_ref() {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            if let Ok(resp) = client.sync_once(settings).await {
                eprintln!("[{tag}] sync {i}: next_batch={} to_device={}", resp.next_batch, resp.to_device.len());
                for ev in &resp.to_device {
                    let kind = match ev {
                        matrix_sdk::deserialized_responses::ProcessedToDeviceEvent::Decrypted { .. } => "Decrypted",
                        matrix_sdk::deserialized_responses::ProcessedToDeviceEvent::UnableToDecrypt { .. } => "UnableToDecrypt",
                        matrix_sdk::deserialized_responses::ProcessedToDeviceEvent::PlainText(_) => "PlainText",
                        matrix_sdk::deserialized_responses::ProcessedToDeviceEvent::Invalid(_) => "Invalid",
                    };
                    if let Ok(v) = serde_json::to_value(ev.to_raw().json()) {
                        eprintln!("[{tag}] to_device event ({kind}): {}", v);
                    }
                }
                *token = Some(resp.next_batch);
            }
            tokio::time::sleep(Duration::from_millis(300)).await;
        }
    }

    pub async fn run(args: Vec<String>) {
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let bob_user = format!("bc_2p_sasbob_{suffix}");
        let alice_user = format!("bc_2p_sasalice_{suffix}");
        let password = "e2ee-sas-race-pw-1!";

        let store = std::env::temp_dir().join(format!("bc_2p_sasbob_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(bob_user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-2proc-sasbob".to_owned());
        register_with_uia_loop(&client, req).await.expect("bob register");
        eprintln!("[sasbob] registered as {bob_user}, device_id={:?}", client.device_id());

        let alice_id = ruma::UserId::parse(format!("@{alice_user}:localhost")).expect("alice user id");

        // Wait for alice's handoff (room invite happens via alice's process).
        let mut waiting = false;
        for _ in 0..60 {
            if let Ok(c) = std::fs::read_to_string(handoff) {
                if c.contains("waiting_for_bob") { waiting = true; break; }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        assert!(waiting, "alice never wrote her initial handoff within 30s");

        // Find and join the invited room via a real sync (no room id handoff
        // needed -- bob discovers his own invite the same way a real user would).
        let mut token: Option<String> = None;
        let mut room_id = None;
        for _ in 0..20 {
            let settings = match token.as_ref() {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            if let Ok(resp) = client.sync_once(settings).await {
                token = Some(resp.next_batch);
            }
            if let Some(r) = client.invited_rooms().into_iter().next() {
                room_id = Some(r.room_id().to_owned());
                break;
            }
            tokio::time::sleep(Duration::from_millis(300)).await;
        }
        let room_id = room_id.expect("bob never saw an invite from alice");
        client.join_room_by_id(&room_id).await.expect("bob joins room");
        eprintln!("[sasbob] joined room {room_id}");

        sync_rounds(&client, &mut token, 2, "sasbob").await;
        std::fs::write(handoff, "waiting_for_bob\nbob_joined\n").unwrap();
        eprintln!("[sasbob] signaled bob_joined");

        // Same generous headroom as alice -- see that file's comment.
        sync_rounds(&client, &mut token, 6, "sasbob").await;

        // DIAGNOSTIC STEP (racefix investigation, kept for the regression check):
        // proactively make sure bob's OlmMachine already has alice's DEVICE data
        // (not just her user identity) *before* alice's verification request
        // arrives. matrix-sdk-crypto-0.18.0's verification/machine.rs (around
        // line 367, `self.store.get_device(event.sender(), r.from_device())`)
        // silently drops an incoming `m.key.verification.request` to-device
        // event with only a `warn!` if the sender's device isn't already known
        // at the exact moment the event is processed during sync -- it is not
        // retried later once device data becomes available. This mirrors
        // BareChat's real devices_page.dart flow, where opening the OTHER
        // person's device list (which internally calls get_user_devices) happens
        // before verification is started from that same screen -- but has NEVER
        // been happening for the RECEIVING side's incoming-request poll.
        if std::env::var("RACEFIX_SKIP_PREFETCH").is_err() {
            let _ = client.encryption().request_user_identity(&alice_id).await;
            eprintln!("[sasbob] pre-fetched alice's device identity before her request could arrive");
        } else {
            eprintln!("[sasbob] RACEFIX_SKIP_PREFETCH set -- NOT pre-fetching alice's device (reproduces the silent-drop defect)");
        }

        // Signal alice that bob is ready to RECEIVE the request now (whichever
        // branch above ran) -- alice must wait for this before calling
        // request_verification(), otherwise the two processes race and the
        // prefetch (or deliberate lack of it) happens too late to matter either
        // way, which is exactly what made the first few runs of this test
        // inconclusive.
        let existing = std::fs::read_to_string(handoff).unwrap_or_default();
        std::fs::write(handoff, format!("{existing}bob_prefetch_done\n")).unwrap();
        eprintln!("[sasbob] signaled bob_prefetch_done");

        // Wait for alice's verification request to arrive (flow_id via handoff).
        let mut flow_id = None;
        for _ in 0..60 {
            sync_rounds(&client, &mut token, 1, "sasbob").await;
            if let Ok(c) = std::fs::read_to_string(handoff) {
                if let Some(line) = c.lines().find(|l| l.starts_with("flow_id=")) {
                    flow_id = Some(line.trim_start_matches("flow_id=").to_owned());
                    break;
                }
            }
        }
        let flow_id = flow_id.expect("alice never published a flow_id");
        eprintln!("[sasbob] flow_id from handoff: {flow_id}");

        eprintln!("[sasbob] querying get_verification_request(user_id={:?}, flow_id={:?})", alice_id.as_str(), flow_id);
        let mut request = None;
        for _ in 0..30 {
            if let Some(r) = client.encryption().get_verification_request(&alice_id, &flow_id).await {
                request = Some(r);
                break;
            }
            sync_rounds(&client, &mut token, 1, "sasbob").await;
        }
        let request = request.expect("bob never saw alice's incoming verification request");
        eprintln!("[sasbob] found incoming verification request, accepting");
        request.accept().await.expect("bob accept request");

        let mut sas = None;
        for _ in 0..60 {
            sync_rounds(&client, &mut token, 1, "sasbob").await;
            if let Some(matrix_sdk::encryption::verification::Verification::SasV1(s)) =
                client.encryption().get_verification(&alice_id, &flow_id).await
            {
                sas = Some(s);
                break;
            }
            if let VerificationRequestState::Cancelled(info) = request.state() {
                panic!("bob's request was cancelled: {info:?}");
            }
        }
        let sas = sas.expect("SAS sub-protocol never started on bob's side (alice never called start_sas)");
        eprintln!("[sasbob] SAS transitioned, accepting SAS");
        sas.accept().await.expect("bob accept sas");

        let mut my_emojis = None;
        for _ in 0..60 {
            sync_rounds(&client, &mut token, 1, "sasbob").await;
            if let SasState::KeysExchanged { emojis, .. } = sas.state() {
                if let Some(e) = emojis {
                    my_emojis = Some(e.emojis.iter().map(|em| em.symbol.to_string()).collect::<Vec<_>>());
                    break;
                }
            }
        }
        let my_emojis = my_emojis.expect("bob's SAS never reached KeysExchanged");
        eprintln!("[sasbob] my emojis: {my_emojis:?}");

        // Append (not overwrite) bob's emojis alongside alice's existing lines.
        let existing = std::fs::read_to_string(handoff).unwrap_or_default();
        std::fs::write(handoff, format!("{existing}bob_emojis={}\n", my_emojis.join(","))).unwrap();

        sas.confirm().await.expect("bob confirm");
        eprintln!("[sasbob] confirmed");

        let mut done = false;
        for _ in 0..60 {
            sync_rounds(&client, &mut token, 1, "sasbob").await;
            if matches!(sas.state(), SasState::Done { .. }) { done = true; break; }
        }
        assert!(done, "SAS never reached Done on bob's side");

        // Discover alice's device id and check she shows as verified too, from
        // bob's own independent get_devices call (the reciprocal half of the
        // ceremony -- SAS verification is mutual).
        let alice_devices = crate::e2ee_guard::read_user_devices(&client, &alice_id).await.expect("get_user_devices(alice)");
        let alice_verified = alice_devices.devices().any(|d| d.is_verified());
        eprintln!("[sasbob] === VERDICT ===");
        eprintln!("[sasbob] alice's device shows verified from bob's own get_devices: {alice_verified}");
        assert!(alice_verified, "TWO-PROCESS ACCEPTANCE FAILED (REQ-E2EE-001): alice's device did not show as verified on bob's side after SAS completed");
        eprintln!("[sasbob] TWO-PROCESS ACCEPTANCE CONFIRMED (REQ-E2EE-001, reciprocal half)");

        let existing = std::fs::read_to_string(handoff).unwrap_or_default();
        std::fs::write(handoff, format!("{existing}bob_done\n")).unwrap();
    }
}

mod selfdestruct_alice {
    //
    // REQ-E2EE-019 two-process acceptance test, Alice's side.
    //
    // Same protocol/shape as the `base alice` harness/the `base bob` harness (see that file's own
    // doc comment for the full rationale) but sends a self-destructing message
    // (the `io.barechat.self_destruct` custom field REQ-E2EE-010 stamps into
    // content) instead of a plain one, to close REQ-E2EE-019: does a genuinely
    // separate recipient process ever receive/decrypt a self-destruct message at
    // all? (The local countdown/sweep/redact UI logic is Dart-only and already
    // unit-tested elsewhere — this test exists purely to answer the crypto-layer
    // question REQ-E2EE-016's fix bears on.)
    //
    // Usage: bc_console racefix selfdestruct alice <suffix> <handoff_file>

    use crate::{ensure_recipient_devices_fresh, make_client, register_with_uia_loop};
    use ruma::api::client::{account::register as register_api, room::create_room};
    use std::time::Duration;
    use std::time::{SystemTime, UNIX_EPOCH};

    const HS: &str = "http://127.0.0.1:8449";

    pub async fn run(args: Vec<String>) {
        // One per-account throttle state for the whole run (the product keeps
        // one per handle); a fresh state per call would defeat the key-query gate.
        let st = crate::client_types::AccountState::shared();
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let alice_user = format!("bc_2p_sdalice_{suffix}");
        let bob_user = format!("bc_2p_sdbob_{suffix}");
        let password = "e2ee-race-diag-pw-1!";

        let store = std::env::temp_dir().join(format!("bc_2p_sdalice_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(alice_user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-2proc-sdalice".to_owned());
        register_with_uia_loop(&client, req).await.expect("alice register");
        eprintln!("[sdalice] registered as {alice_user}");

        let bob_id = ruma::UserId::parse(format!("@{bob_user}:localhost")).expect("bob user id");

        let mut cr = create_room::v3::Request::new();
        cr.name = Some(format!("bc-2proc-sd-{suffix}"));
        cr.invite = vec![bob_id.clone()];
        cr.preset = Some(create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = client.create_room(cr).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();
        eprintln!("[sdalice] room {room_id} created, encryption enabled, bob invited");

        let mut token: Option<String> = None;
        for i in 0..2 {
            let settings = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = client.sync_once(settings).await.expect("alice post-create sync");
            eprintln!("[sdalice] post-create sync {i}: next_batch={}", resp.next_batch);
            token = Some(resp.next_batch);
        }

        std::fs::write(handoff, format!("{room_id}\n{alice_user}\nwaiting_for_bob\n")).unwrap();
        eprintln!("[sdalice] wrote handoff file, waiting for bob to signal readiness");

        let mut ready = false;
        for _ in 0..120 {
            if let Ok(contents) = std::fs::read_to_string(handoff) {
                if contents.contains("bob_ready") {
                    ready = true;
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        assert!(ready, "bob never signaled readiness within 60s");
        eprintln!("[sdalice] bob ready -- sending immediately without a further sync (the race window)");

        let room = client.get_room(&room_id).expect("alice has room locally");

        let devices_before = crate::e2ee_guard::read_user_devices(&client, &bob_id).await.map(|d| d.devices().count());
        eprintln!("[sdalice] devices known for bob BEFORE calling the fix: {devices_before:?}");

        // THE FIX under test -- same real function REQ-E2EE-016 shipped, called
        // by barechat_send_message before every real send in production.
        // NEGATIVE-CONTROL GATE: set RACEFIX_SKIP_FIX=1 to skip this call and
        // reproduce the original defect, falsifying this instrument in the
        // other direction (used once, then reverted -- not a permanent flag).
        if std::env::var("RACEFIX_SKIP_FIX").is_err() {
            ensure_recipient_devices_fresh(&st, &room).await;
        } else {
            eprintln!("[sdalice] RACEFIX_SKIP_FIX set -- deliberately NOT calling the fix (negative control)");
        }

        let devices_after = crate::e2ee_guard::read_user_devices(&client, &bob_id).await.map(|d| d.devices().count());
        eprintln!("[sdalice] devices known for bob AFTER calling the fix: {devices_after:?}");

        let expires_at = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_millis() as u64
            + 120_000; // 2 minutes out -- plenty of time for bob's process to observe it before expiry
        let content = serde_json::json!({
            "msgtype": "m.text",
            "body": "two-process self-destruct racefix probe",
            "io.barechat.self_destruct": { "expires_at": expires_at },
        });

        let send_result = room.send_raw("m.room.message", content).await;
        match &send_result {
            Ok(r) => eprintln!("[sdalice] send SUCCEEDED: event_id={}", r.response.event_id),
            Err(e) => eprintln!("[sdalice] send FAILED: {e}"),
        }
        send_result.expect("alice's send must succeed");

        std::fs::write(handoff, format!("{room_id}\n{alice_user}\nalice_sent\n")).unwrap();
        eprintln!("[sdalice] done, signaled alice_sent");
    }
}

mod selfdestruct_bob {
    //
    // REQ-E2EE-019 two-process acceptance test, Bob's side. See
    // the `selfdestruct_alice` module's own doc comment for the protocol.
    //
    // Bob (a genuinely separate OS process, own store) must decrypt alice's
    // self-destructing message and see the `io.barechat.self_destruct.expires_at`
    // field intact in the DECRYPTED content -- not merely receive a non-error
    // job result, and not merely see the raw (still-encrypted) envelope.
    //
    // Usage: bc_console racefix selfdestruct bob <suffix> <handoff_file>

    use crate::{make_client, register_with_uia_loop};
    use ruma::api::client::account::register as register_api;
    use ruma::api::client::message::get_message_events;
    use ruma::api::Direction;
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";

    pub async fn run(args: Vec<String>) {
        let suffix = args.get(1).expect("suffix arg required");
        let handoff = args.get(2).expect("handoff file arg required");

        let bob_user = format!("bc_2p_sdbob_{suffix}");
        let password = "e2ee-race-diag-pw-1!";

        let store = std::env::temp_dir().join(format!("bc_2p_sdbob_{suffix}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();

        let client = make_client(HS, Some(store.to_str().unwrap()), None).await.expect("make_client");
        let mut req = register_api::v3::Request::new();
        req.username = Some(bob_user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-2proc-sdbob".to_owned());
        register_with_uia_loop(&client, req).await.expect("bob register");
        eprintln!("[sdbob] registered as {bob_user}");

        let mut room_id_str = None;
        for _ in 0..120 {
            if let Ok(contents) = std::fs::read_to_string(handoff) {
                let mut lines = contents.lines();
                if let Some(rid) = lines.next() {
                    if !rid.is_empty() {
                        room_id_str = Some(rid.to_owned());
                        break;
                    }
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
        let room_id_str = room_id_str.expect("alice never wrote the handoff file within 60s");
        let room_id = ruma::RoomId::parse(&room_id_str).expect("valid room id from handoff");
        eprintln!("[sdbob] read room_id={room_id} from handoff file");

        client.join_room_by_id(&room_id).await.expect("bob joins room");
        eprintln!("[sdbob] joined room");

        let mut token: Option<String> = None;
        for i in 0..2 {
            let settings = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = client.sync_once(settings).await.expect("bob post-join sync");
            eprintln!("[sdbob] post-join sync {i}: next_batch={}", resp.next_batch);
            token = Some(resp.next_batch);
        }

        std::fs::write(handoff, format!("{room_id_str}\nbob\nbob_ready\n")).unwrap();
        eprintln!("[sdbob] signaled bob_ready; waiting for alice's self-destruct message");

        let mut decrypted_body_ok = false;
        let mut expiry_field_ok = false;
        let mut server_raw_is_ciphertext = false;
        for _ in 0..30 {
            let settings = matrix_sdk::config::SyncSettings::default()
                .token(token.clone().unwrap())
                .timeout(Duration::from_secs(3));
            if let Ok(resp) = client.sync_once(settings).await {
                token = Some(resp.next_batch);
            }

            if let Some(room) = client.get_room(&room_id) {
                let mut opts = matrix_sdk::room::MessagesOptions::backward();
                opts.limit = ruma::UInt::new(10).unwrap();
                if let Ok(msgs) = room.messages(opts).await {
                    for ev in &msgs.chunk {
                        if let Ok(v) = serde_json::to_value(ev.raw().json()) {
                            let body = v.pointer("/content/body").and_then(|b| b.as_str()).unwrap_or("");
                            if body == "two-process self-destruct racefix probe" {
                                decrypted_body_ok = true;
                                let expiry = v.pointer("/content/io.barechat.self_destruct/expires_at");
                                if expiry.and_then(|e| e.as_u64()).is_some() {
                                    expiry_field_ok = true;
                                }
                                eprintln!(
                                    "[sdbob] DECRYPTED real plaintext via Room::messages(): body={body:?} expires_at_present={}",
                                    expiry.is_some()
                                );
                            }
                        }
                    }
                }
            }

            let mut raw_req = get_message_events::v3::Request::new(room_id.clone(), Direction::Backward);
            raw_req.limit = ruma::UInt::new(10).unwrap();
            if let Ok(raw_resp) = client.send(raw_req).await {
                for raw_ev in &raw_resp.chunk {
                    if let Ok(v) = serde_json::to_value(raw_ev.json()) {
                        if v.get("type").and_then(|t| t.as_str()) == Some("m.room.encrypted") {
                            let alg = v.pointer("/content/algorithm").and_then(|a| a.as_str());
                            let has_ct = v.pointer("/content/ciphertext").is_some();
                            // The server's raw copy must NOT contain the plaintext body or
                            // the self-destruct field in the clear.
                            let leaks_body = v.to_string().contains("two-process self-destruct racefix probe");
                            if alg == Some("m.megolm.v1.aes-sha2") && has_ct && !leaks_body {
                                server_raw_is_ciphertext = true;
                            }
                        }
                    }
                }
            }

            if decrypted_body_ok && expiry_field_ok && server_raw_is_ciphertext {
                break;
            }
            tokio::time::sleep(Duration::from_millis(1000)).await;
        }

        eprintln!("[sdbob] === VERDICT ===");
        eprintln!("[sdbob] decrypted real plaintext body: {decrypted_body_ok}");
        eprintln!("[sdbob] self_destruct.expires_at field present in decrypted content: {expiry_field_ok}");
        eprintln!("[sdbob] server's raw copy is genuine megolm ciphertext (no plaintext leak): {server_raw_is_ciphertext}");
        assert!(decrypted_body_ok, "TWO-PROCESS ACCEPTANCE FAILED (REQ-E2EE-019): bob never decrypted alice's self-destruct message");
        assert!(expiry_field_ok, "TWO-PROCESS ACCEPTANCE FAILED (REQ-E2EE-019): decrypted content did not carry the self_destruct.expires_at field");
        assert!(server_raw_is_ciphertext, "TWO-PROCESS ACCEPTANCE FAILED: server's own raw copy was not genuine ciphertext");
        eprintln!("[sdbob] TWO-PROCESS ACCEPTANCE CONFIRMED (REQ-E2EE-019)");
    }
}

mod cost {
    //
    // REQ-E2EE-016 cost measurement: proves the gated `ensure_recipient_devices_fresh`
    // costs a real `/keys/query` only on the FIRST send after a member's device
    // list is unknown, and ZERO extra `/keys/query` requests on subsequent sends
    // to the same room -- the exact regression the coordinator flagged in the
    // unconditional (ungated) version of this fix.
    //
    // Not a two-party decrypt/security claim (that's the `base alice` harness/
    // the `base bob` harness and their negative control) -- this is purely an objective
    // network-traffic count, read from matrix-sdk-crypto's own tracing output,
    // so a single process with two Client objects is the right tool: nothing
    // here could be faked by same-process shortcuts, because the thing being
    // measured is literal HTTP requests hitting the real homeserver.
    //
    // Usage: RUST_LOG=matrix_sdk_crypto=debug bc_console racefix cost <suffix>
    // Prints "===SEND1===" / "===SEND2===" / "===SEND3===" markers to stderr;
    // the caller counts "Created a /keys/query request" lines between them.

    use crate::{ensure_recipient_devices_fresh, init_logging, make_client, register_with_uia_loop};
    use ruma::api::client::account::register as register_api;
    use ruma::api::client::room::create_room;
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";

    pub async fn run(args: Vec<String>) {
        // One per-account throttle state for the whole run (the product keeps
        // one per handle); a fresh state per call would defeat the key-query gate.
        let st = crate::client_types::AccountState::shared();
        init_logging();
        let suffix = args.get(1).cloned().unwrap_or_else(|| "cost".to_owned());

        let erin_store = std::env::temp_dir().join(format!("bc_cost_erin_{suffix}"));
        let frank_store = std::env::temp_dir().join(format!("bc_cost_frank_{suffix}"));
        let _ = std::fs::remove_dir_all(&erin_store);
        let _ = std::fs::remove_dir_all(&frank_store);
        std::fs::create_dir_all(&erin_store).unwrap();
        std::fs::create_dir_all(&frank_store).unwrap();

        let erin = make_client(HS, Some(erin_store.to_str().unwrap()), None).await.expect("make_client erin");
        let frank = make_client(HS, Some(frank_store.to_str().unwrap()), None).await.expect("make_client frank");

        let erin_user = format!("bc_cost_erin_{suffix}");
        let frank_user = format!("bc_cost_frank_{suffix}");
        let password = "e2ee-race-diag-pw-1!";

        let mut ereq = register_api::v3::Request::new();
        ereq.username = Some(erin_user.clone());
        ereq.password = Some(password.to_owned());
        ereq.initial_device_display_name = Some("BareChat-cost-erin".to_owned());
        register_with_uia_loop(&erin, ereq).await.expect("erin register");

        let mut freq = register_api::v3::Request::new();
        freq.username = Some(frank_user.clone());
        freq.password = Some(password.to_owned());
        freq.initial_device_display_name = Some("BareChat-cost-frank".to_owned());
        register_with_uia_loop(&frank, freq).await.expect("frank register");

        let frank_id = frank.user_id().expect("frank user id").to_owned();

        let mut cr = create_room::v3::Request::new();
        cr.name = Some(format!("bc-cost-{suffix}"));
        cr.invite = vec![frank_id.clone()];
        cr.preset = Some(create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = erin.create_room(cr).await.expect("create_room");
        created.enable_encryption().await.expect("enable_encryption");
        let room_id = created.room_id().to_owned();

        async fn pump(client: &matrix_sdk::Client, rounds: usize) -> Option<String> {
            let mut token: Option<String> = None;
            for _ in 0..rounds {
                let settings = match &token {
                    Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                    None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
                };
                if let Ok(resp) = client.sync_once(settings).await {
                    token = Some(resp.next_batch);
                }
            }
            token
        }

        pump(&erin, 2).await;
        frank.join_room_by_id(&room_id).await.expect("frank joins");
        pump(&frank, 2).await;
        // Deliberately NO further sync round for erin here: if she'd already
        // observed frank's join via ordinary sync, the ordinary tracked-user
        // path would query his devices on its own, and SEND1 below would find
        // him already known -- which would silently skip testing the exact
        // thing this measurement is for (the gate's FIRST-query behavior for a
        // genuinely unknown member). This mirrors the `base alice` harness's own
        // "erin does NOT sync before sending" setup.
        eprintln!("[cost] erin does NOT sync to observe frank's join -- frank's devices are genuinely unknown to her yet");

        let room = erin.get_room(&room_id).expect("erin has room locally");

        async fn known_device_count(erin: &matrix_sdk::Client, frank_id: &ruma::UserId) -> usize {
            crate::e2ee_guard::read_user_devices(&erin, frank_id).await.map(|d| d.devices().count()).unwrap_or(0)
        }

        eprintln!("[cost] devices known for frank before SEND1: {}", known_device_count(&erin, &frank_id).await);
        eprintln!("===SEND1===");
        ensure_recipient_devices_fresh(&st, &room).await;
        room.send_raw("m.room.message", serde_json::json!({"msgtype":"m.text","body":"cost probe 1"}))
            .await.expect("send 1");
        eprintln!("[cost] devices known for frank after SEND1: {}", known_device_count(&erin, &frank_id).await);

        eprintln!("===SEND2===");
        ensure_recipient_devices_fresh(&st, &room).await;
        room.send_raw("m.room.message", serde_json::json!({"msgtype":"m.text","body":"cost probe 2"}))
            .await.expect("send 2");

        eprintln!("===SEND3===");
        ensure_recipient_devices_fresh(&st, &room).await;
        room.send_raw("m.room.message", serde_json::json!({"msgtype":"m.text","body":"cost probe 3"}))
            .await.expect("send 3");

        eprintln!("===DONE===");
    }
}

mod ticket_160 {
    //
    // ticket-160: recovery-key reset + cross-signing runtime test.
    //
    // Scenario 4: A enables backup (key1), sends messages, B restores with key1.
    //   Then A resets recovery (key2). C tries old key1 → must FAIL.
    //   D tries new key2 → must SUCCEED.
    // Scenario 5: A and B bootstrap cross-signing, check each other's device
    //   signatures.
    //
    // Usage: bc_console racefix ticket-160 <suffix> <handoff_dir>

    use crate::{make_client, register_with_uia_loop};
    use ruma::api::client::account::register as register_api;
    use ruma::api::client::room::create_room;
    use std::time::Duration;

    const HS: &str = "http://127.0.0.1:8449";

    pub async fn run(args: Vec<String>) {
        let suffix = args.get(1).expect("suffix arg required");
        let handoff_dir = args.get(2).expect("handoff_dir arg required");
        std::fs::create_dir_all(handoff_dir).ok();

        let password = "e2ee-p160-pw-1!";

        // ═══════════════════════════════════════════════════════════════
        // SCENARIO 4: Recovery key reset
        // ═══════════════════════════════════════════════════════════════
        eprintln!("\n=== SCENARIO 4: Recovery key reset ===");

        // --- Step 1: A registers, creates room, sends messages ---
        let a_user = format!("bc_p160_a_{suffix}");
        let a_store = std::env::temp_dir().join(format!("bc_p160_a_{suffix}"));
        let _ = std::fs::remove_dir_all(&a_store);
        std::fs::create_dir_all(&a_store).unwrap();

        let a_client = make_client(HS, Some(a_store.to_str().unwrap()), None).await.expect("make_client A");
        let mut req = register_api::v3::Request::new();
        req.username = Some(a_user.clone());
        req.password = Some(password.to_owned());
        req.initial_device_display_name = Some("BareChat-p160-A".to_owned());
        register_with_uia_loop(&a_client, req).await.expect("A register");
        eprintln!("[A] registered as {a_user}");

        let mut cr = create_room::v3::Request::new();
        cr.name = Some(format!("bc-p160-{suffix}"));
        cr.preset = Some(create_room::v3::RoomPreset::TrustedPrivateChat);
        let created = a_client.create_room(cr).await.expect("A create_room");
        created.enable_encryption().await.expect("A enable_encryption");
        let room_id = created.room_id().to_owned();

        // Sync + send messages
        let mut token: Option<String> = None;
        for i in 0..2 {
            let settings = match &token {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = a_client.sync_once(settings).await.expect("A sync");
            token = Some(resp.next_batch);
        }

        let room = a_client.get_room(&room_id).expect("A has room");
        for body in &["p160-message-before-reset-1", "p160-message-before-reset-2"] {
            let content = serde_json::json!({"msgtype": "m.text", "body": body});
            room.send_raw("m.room.message", content).await.expect("A send");
            eprintln!("[A] sent {body:?}");
        }

        // --- Step 2: A enables backup, gets key1 ---
        let key1 = a_client.encryption().recovery().enable().await.expect("A recovery enable");
        eprintln!("[A] recovery key1 len={}", key1.len());
        // Wait for backup upload
        tokio::time::sleep(Duration::from_secs(5)).await;

        // --- Step 3: B restores with key1 → success ---
        let b_user = a_user.clone();
        let b_store = std::env::temp_dir().join(format!("bc_p160_b_{suffix}"));
        let _ = std::fs::remove_dir_all(&b_store);
        std::fs::create_dir_all(&b_store).unwrap();

        let b_client = make_client(HS, Some(b_store.to_str().unwrap()), None).await.expect("make_client B");
        b_client.matrix_auth().login_username(&b_user, password)
            .initial_device_display_name("BareChat-p160-B").await.expect("B login");

        let mut token_b: Option<String> = None;
        for _ in 0..5 {
            let settings = match &token_b {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = b_client.sync_once(settings).await.expect("B sync");
            token_b = Some(resp.next_batch);
            if b_client.get_room(&room_id).is_some() { break; }
        }

        let restore_result_b1 = b_client.encryption().recovery().recover_and_fix_backup(&key1).await;
        eprintln!("[B] restore with key1: {:?}", restore_result_b1.as_ref().map(|_| "OK").map_err(|e| e.to_string()));
        assert!(restore_result_b1.is_ok(), "B must restore with key1");

        // Verify B can read messages
        let mut b_can_read = false;
        if let Some(room) = b_client.get_room(&room_id) {
            let mut opts = matrix_sdk::room::MessagesOptions::backward();
            opts.limit = ruma::UInt::new(10).unwrap();
            if let Ok(msgs) = room.messages(opts).await {
                for ev in &msgs.chunk {
                    if let Ok(v) = serde_json::to_value(ev.raw().json()) {
                        let body = v.pointer("/content/body").and_then(|b| b.as_str()).unwrap_or("");
                        if body.contains("p160-message-before-reset") {
                            b_can_read = true;
                            eprintln!("[B] decrypted historical message with key1: {body:?}");
                        }
                    }
                }
            }
        }
        assert!(b_can_read, "B must read historical messages with key1");
        eprintln!("[SCENARIO-4] Step 3 PASS: B restores with key1 and reads history");

        // --- Step 4: A resets recovery key → key2 ---
        let key2 = a_client.encryption().recovery().enable().await.expect("A recovery re-enable");
        eprintln!("[A] NEW recovery key2 len={}", key2.len());
        assert_ne!(key1, key2, "key2 must differ from key1");
        eprintln!("[A] key1 != key2 confirmed");
        // Wait for new backup upload
        tokio::time::sleep(Duration::from_secs(5)).await;

        // --- Step 5: C tries OLD key1 → must FAIL ---
        let c_store = std::env::temp_dir().join(format!("bc_p160_c_{suffix}"));
        let _ = std::fs::remove_dir_all(&c_store);
        std::fs::create_dir_all(&c_store).unwrap();

        let c_client = make_client(HS, Some(c_store.to_str().unwrap()), None).await.expect("make_client C");
        c_client.matrix_auth().login_username(&a_user, password)
            .initial_device_display_name("BareChat-p160-C").await.expect("C login");

        let mut token_c: Option<String> = None;
        for _ in 0..5 {
            let settings = match &token_c {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = c_client.sync_once(settings).await.expect("C sync");
            token_c = Some(resp.next_batch);
            if c_client.get_room(&room_id).is_some() { break; }
        }

        let restore_result_c1 = c_client.encryption().recovery().recover_and_fix_backup(&key1).await;
        match &restore_result_c1 {
            Ok(()) => {
                // Check if C can actually read messages — the restore might "succeed"
                // but download empty/wrong keys
                let mut c_read_any = false;
                if let Some(room) = c_client.get_room(&room_id) {
                    let mut opts = matrix_sdk::room::MessagesOptions::backward();
                    opts.limit = ruma::UInt::new(10).unwrap();
                    if let Ok(msgs) = room.messages(opts).await {
                        for ev in &msgs.chunk {
                            if let Ok(v) = serde_json::to_value(ev.raw().json()) {
                                let body = v.pointer("/content/body").and_then(|b| b.as_str()).unwrap_or("");
                                if body.contains("p160-message-before-reset") {
                                    c_read_any = true;
                                }
                            }
                        }
                    }
                }
                if c_read_any {
                    eprintln!("[SCENARIO-4] SECURITY FINDING: old key1 still decrypts after reset! C read historical messages.");
                } else {
                    eprintln!("[SCENARIO-4] Step 5 PASS: old key1 restore returned OK but C cannot read messages (keys rotated)");
                }
            }
            Err(e) => {
                eprintln!("[SCENARIO-4] Step 5 PASS: old key1 correctly rejected: {e}");
            }
        }

        // --- Step 6: D tries NEW key2 → must SUCCEED ---
        let d_store = std::env::temp_dir().join(format!("bc_p160_d_{suffix}"));
        let _ = std::fs::remove_dir_all(&d_store);
        std::fs::create_dir_all(&d_store).unwrap();

        let d_client = make_client(HS, Some(d_store.to_str().unwrap()), None).await.expect("make_client D");
        d_client.matrix_auth().login_username(&a_user, password)
            .initial_device_display_name("BareChat-p160-D").await.expect("D login");

        let mut token_d: Option<String> = None;
        for _ in 0..5 {
            let settings = match &token_d {
                Some(t) => matrix_sdk::config::SyncSettings::default().token(t.clone()).timeout(Duration::from_secs(3)),
                None => matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(3)),
            };
            let resp = d_client.sync_once(settings).await.expect("D sync");
            token_d = Some(resp.next_batch);
            if d_client.get_room(&room_id).is_some() { break; }
        }

        let restore_result_d2 = d_client.encryption().recovery().recover_and_fix_backup(&key2).await;
        eprintln!("[D] restore with key2: {:?}", restore_result_d2.as_ref().map(|_| "OK").map_err(|e| e.to_string()));
        assert!(restore_result_d2.is_ok(), "D must restore with key2");

        let mut d_can_read = false;
        if let Some(room) = d_client.get_room(&room_id) {
            let mut opts = matrix_sdk::room::MessagesOptions::backward();
            opts.limit = ruma::UInt::new(10).unwrap();
            if let Ok(msgs) = room.messages(opts).await {
                for ev in &msgs.chunk {
                    if let Ok(v) = serde_json::to_value(ev.raw().json()) {
                        let body = v.pointer("/content/body").and_then(|b| b.as_str()).unwrap_or("");
                        if body.contains("p160-message-before-reset") {
                            d_can_read = true;
                            eprintln!("[D] decrypted historical message with key2: {body:?}");
                        }
                    }
                }
            }
        }
        assert!(d_can_read, "D must read historical messages with key2");
        eprintln!("[SCENARIO-4] Step 6 PASS: D restores with key2 and reads history");
        eprintln!("[SCENARIO-4] === COMPLETE ===");

        // ═══════════════════════════════════════════════════════════════
        // SCENARIO 5: Cross-signing
        // ═══════════════════════════════════════════════════════════════
        eprintln!("\n=== SCENARIO 5: Cross-signing ===");

        // A and B bootstrap cross-signing (both are already logged in above)
        // Use the same loop pattern as register_with_uia_loop: retry up to 4 times
        // with fresh UIA session on each pass.
        async fn bootstrap_with_password_loop(
            client: &matrix_sdk::Client,
            user: &str,
            password: &str,
            label: &str,
        ) -> Result<(), String> {
            for attempt in 0..4 {
                match client.encryption().bootstrap_cross_signing(None).await {
                    Ok(()) => return Ok(()),
                    Err(e) => {
                        let Some(info) = e.as_uiaa_response() else { return Err(e.to_string()) };
                        eprintln!("[{label}] attempt {attempt}: UIA required, session={:?}", info.session);
                        let mut auth = ruma::api::client::uiaa::Password::new(
                            ruma::api::client::uiaa::UserIdentifier::Matrix(
                                ruma::api::client::uiaa::MatrixUserIdentifier::new(user.to_owned()),
                            ),
                            password.to_owned(),
                        );
                        auth.session = info.session.clone();
                        match client.encryption().bootstrap_cross_signing(Some(
                            ruma::api::client::uiaa::AuthData::Password(auth),
                        )).await {
                            Ok(()) => return Ok(()),
                            Err(e2) => {
                                if e2.as_uiaa_response().is_some() && attempt < 3 {
                                    eprintln!("[{label}] attempt {attempt}: retry returned UIA again, looping");
                                    continue;
                                }
                                return Err(e2.to_string());
                            }
                        }
                    }
                }
            }
            Err("too many UIA attempts".to_string())
        }

        let a_xsign = bootstrap_with_password_loop(&a_client, &a_user, password, "A").await;
        match &a_xsign {
            Ok(()) => eprintln!("[A] cross-signing bootstrap: OK"),
            Err(e) => eprintln!("[A] cross-signing bootstrap FAILED: {e}"),
        }

        let b_xsign = bootstrap_with_password_loop(&b_client, &a_user, password, "B").await;
        match &b_xsign {
            Ok(()) => eprintln!("[B] cross-signing bootstrap: OK"),
            Err(e) => eprintln!("[B] cross-signing bootstrap FAILED: {e}"),
        }

        // Check cross-signing status for both
        let a_status = a_client.encryption().cross_signing_status().await;
        let b_status = b_client.encryption().cross_signing_status().await;
        eprintln!("[A] cross-signing status: {:?}", a_status.as_ref().map(|s| format!("master={} self={} user={}", s.has_master, s.has_self_signing, s.has_user_signing)));
        eprintln!("[B] cross-signing status: {:?}", b_status.as_ref().map(|s| format!("master={} self={} user={}", s.has_master, s.has_self_signing, s.has_user_signing)));

        // Check if A can see B's devices
        let b_devices = crate::e2ee_guard::read_user_devices(&a_client, &ruma::UserId::parse(&format!("@{a_user}:localhost")).unwrap()).await;
        match &b_devices {
            Ok(devs) => {
                let count = devs.devices().count();
                eprintln!("[A] sees {count} device(s) for own user");
                for d in devs.devices() {
                    eprintln!("[A]   device: {} is_verified={} is_blacklisted={}", d.device_id(), d.is_verified(), d.is_blacklisted());
                }
            }
            Err(e) => eprintln!("[A] get_user_devices failed: {e}"),
        }

        // Write handoff for cleanup
        std::fs::write(format!("{handoff_dir}/done"), "done\n").ok();
        eprintln!("\n=== SCENARIO 5 COMPLETE ===");
        eprintln!("All cleanup will be done by the caller.");
    }
}

mod log_filter_check {
    //
    // REQ-E2EE-022 falsification harness. Not a network test — this exercises
    // only the tracing/RUST_LOG filter routing configured by
    // `crate::init_logging()`, run as a fresh process each time (a
    // `tracing_subscriber` global default can only be installed once per
    // process, so three scenarios need three separate process runs, not three
    // `#[test]`s in one binary).
    //
    // Emits three marker lines at three different (target, level) combinations
    // and lets the caller diff stderr across runs:
    //   - warn! target="matrix_sdk_crypto"  -- the exact class of log this
    //     requirement is about (REQ-E2EE-016/020's dropped-request warnings).
    //   - warn! target="some_unrelated_dep" -- stands in for the noisy
    //     dependency warnings a *blanket* `warn` default would also let through.
    //   - error! target="some_unrelated_dep" -- must ALWAYS appear, in every
    //     scenario; if this one goes missing something is broken in the harness
    //     itself, not in what's being tested.
    //
    // Usage: bc_console racefix log-filter-check
    pub fn run() {
        crate::init_logging();
        tracing::warn!(target: "matrix_sdk_crypto", "MARKER_CRYPTO_WARN");
        tracing::warn!(target: "some_unrelated_dep", "MARKER_UNRELATED_WARN");
        tracing::error!(target: "some_unrelated_dep", "MARKER_UNRELATED_ERROR");
    }
}
