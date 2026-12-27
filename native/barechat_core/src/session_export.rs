// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── session info ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_access_token(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    match client_or_int(bc).ok().and_then(|c| c.access_token()) {
        Some(t) => CString::new(t).unwrap_or_default().into_raw(),
        None => std::ptr::null_mut(),
    }
}

// ──────────────── session export/reimport (REQ-ROOM-025) ────────────────
//
// Scope decision (see REQ-ROOM-025): "session" here means exactly what session.json already stores —
// homeserver + MatrixSession (user_id, device_id, access_token,
// refresh_token; see save_session/load_session above) — NOT a full
// account-data/message-history export, and NOT MSC4108 QR-code/rendezvous
// login (this codebase has no existing QR/rendezvous infrastructure to
// build that on top of). The goal is letting a user move an
// already-logged-in session to another device/reinstall without
// re-entering credentials, via a simple "export an encrypted file, import
// it elsewhere" mechanism.
//
// An exported session file is at least as sensitive as the access token
// itself (whoever has it can act as this device), so it is ALWAYS
// encrypted at rest with a user-supplied passphrase — never plaintext,
// never just base64:
//   - PBKDF2-HMAC-SHA256 (600_000 iterations — OWASP's 2023 minimum
//     recommendation for PBKDF2-SHA256) derives a 256-bit key from the
//     passphrase + a random 16-byte salt.
//   - ChaCha20Poly1305 (a random 96-bit nonce per export) authenticated-
//     encrypts the serialized SavedSession — the exact same bytes
//     save_session/load_session already read and write as session.json, so
//     a decrypted export is byte-for-byte restorable via the existing
//     save_session helper (see barechat_import_session below).
// Both primitives are already transitive dependencies of matrix-sdk-
// crypto's own vodozemac dependency (`cargo tree -p matrix-sdk-crypto`
// shows chacha20poly1305/pbkdf2/sha2/base64 at these exact resolved
// versions) — pinned as direct dependencies in Cargo.toml at those same
// versions, so this introduces no new crypto backend.
//
// What this deliberately does NOT carry over: E2EE room-key/crypto-store
// state (the sqlite store's crypto tables — Olm/Megolm sessions, device
// identity keys). A session restored this way keeps the SAME device_id but
// starts with an empty local crypto store, so previously-encrypted room
// history won't decrypt until new keys arrive (key backup/re-verification —
// unchanged from what already happens today if a device's local store is
// ever lost). Room names/topics and other room state are plain
// (unencrypted) state events even in encrypted rooms, so they sync and
// display correctly regardless of crypto-store continuity — exactly what
// REQ-ROOM-025's own <verify> clause asks this to prove ("verify room names
// are preserved with correct encoding").

pub(crate) const SESSION_EXPORT_FORMAT: &str = "barechat-session-export-v1";
pub(crate) const SESSION_EXPORT_KDF: &str = "pbkdf2-hmac-sha256";
pub(crate) const SESSION_EXPORT_ITERATIONS: u32 = 600_000;
pub(crate) const SESSION_EXPORT_SALT_LEN: usize = 16;
/// The rounds an imported file may ask for. Every version wrote
/// [SESSION_EXPORT_ITERATIONS]; fewer would be a weakened file, far more one
/// made to hang the import.
const SESSION_IMPORT_ITERATIONS: std::ops::RangeInclusive<u32> = SESSION_EXPORT_ITERATIONS..=10_000_000;

/// On-disk/on-wire shape of an exported session file. Every binary field is
/// base64 (standard alphabet) so the whole thing is a plain JSON text file —
/// easy to inspect, and trivial for file_picker's save/pick-file APIs (which
/// this project already uses for theme export/import, see
/// lib/barechat/ui/theme_settings.dart) to write/read as a `.bcsession` file.
#[derive(serde::Serialize, serde::Deserialize)]
pub(crate) struct SessionExportFile {
    pub(crate) format: String,
    pub(crate) kdf: String,
    pub(crate) kdf_iterations: u32,
    pub(crate) salt: String,
    pub(crate) nonce: String,
    pub(crate) ciphertext: String,
}

/// PBKDF2-HMAC-SHA256(passphrase, salt, iterations) -> 256-bit AEAD key.
pub(crate) fn derive_export_key(passphrase: &str, salt: &[u8], iterations: u32) -> [u8; 32] {
    let mut key = [0u8; 32];
    pbkdf2::pbkdf2_hmac::<sha2::Sha256>(passphrase.as_bytes(), salt, iterations, &mut key);
    key
}

/// Encrypt `saved` (homeserver + MatrixSession) into a `SessionExportFile`,
/// serialized as JSON text. Never returns the plaintext session in the
/// error path — encryption itself (`ChaCha20Poly1305::encrypt`) essentially
/// cannot fail for a fresh key/nonce, but serialization theoretically could.
pub(crate) fn encrypt_saved_session(saved: &SavedSession, passphrase: &str) -> Result<String, String> {
    use chacha20poly1305::{aead::{Aead, AeadCore, KeyInit, OsRng, rand_core::RngCore}, ChaCha20Poly1305, Key};
    let plaintext = serde_json::to_vec(saved).map_err(|e| e.to_string())?;
    let mut salt = [0u8; SESSION_EXPORT_SALT_LEN];
    OsRng.fill_bytes(&mut salt);
    let key_bytes = derive_export_key(passphrase, &salt, SESSION_EXPORT_ITERATIONS);
    let cipher = ChaCha20Poly1305::new(Key::from_slice(&key_bytes));
    let nonce = ChaCha20Poly1305::generate_nonce(&mut OsRng);
    let ciphertext = cipher
        .encrypt(&nonce, plaintext.as_ref())
        .map_err(|_| "Encryption failed".to_string())?;
    let file = SessionExportFile {
        format: SESSION_EXPORT_FORMAT.to_owned(),
        kdf: SESSION_EXPORT_KDF.to_owned(),
        kdf_iterations: SESSION_EXPORT_ITERATIONS,
        salt: BASE64_STANDARD.encode(salt),
        nonce: BASE64_STANDARD.encode(nonce),
        ciphertext: BASE64_STANDARD.encode(ciphertext),
    };
    serde_json::to_string(&file).map_err(|e| e.to_string())
}

/// Reverse of [encrypt_saved_session]. Every failure mode (malformed JSON,
/// unrecognized format, corrupt base64, wrong passphrase — AEAD decryption
/// fails closed, it never silently returns garbage) collapses to a short,
/// user-facing message; none of them ever include the raw crypto error text
/// (which could leak ciphertext/key material into logs).
pub(crate) fn decrypt_session_export(export_json: &str, passphrase: &str) -> Result<SavedSession, String> {
    use chacha20poly1305::{aead::{Aead, KeyInit}, ChaCha20Poly1305, Key, Nonce};
    let file: SessionExportFile = serde_json::from_str(export_json)
        .map_err(|_| "Not a valid BareChat session export file".to_string())?;
    if file.format != SESSION_EXPORT_FORMAT {
        return Err("Unrecognized session export format".to_string());
    }
    let salt = BASE64_STANDARD.decode(&file.salt).map_err(|_| "Corrupt export file".to_string())?;
    let nonce_bytes = BASE64_STANDARD.decode(&file.nonce).map_err(|_| "Corrupt export file".to_string())?;
    let ciphertext = BASE64_STANDARD.decode(&file.ciphertext).map_err(|_| "Corrupt export file".to_string())?;
    if nonce_bytes.len() != 12 || !SESSION_IMPORT_ITERATIONS.contains(&file.kdf_iterations) {
        return Err("Corrupt export file".to_string());
    }
    let key_bytes = derive_export_key(passphrase, &salt, file.kdf_iterations);
    let cipher = ChaCha20Poly1305::new(Key::from_slice(&key_bytes));
    let nonce = Nonce::from_slice(&nonce_bytes);
    let plaintext = cipher
        .decrypt(nonce, ciphertext.as_ref())
        .map_err(|_| "Incorrect passphrase, or the file is corrupted".to_string())?;
    serde_json::from_slice(&plaintext).map_err(|_| "Corrupt export file".to_string())
}

/// The floor under an export passphrase: whoever holds the file can guess at
/// it offline for as long as they like, and 600k PBKDF2 rounds do not save a
/// short or uniform one. Asked of NEW files only; importing takes any
/// passphrase, so files made before this floor still open.
pub(crate) fn export_passphrase_is_weak(passphrase: &str) -> bool {
    let distinct: std::collections::HashSet<char> = passphrase.chars().collect();
    passphrase.chars().count() < 12
        || distinct.len() < 5
        || passphrase.chars().all(|c| c.is_ascii_digit())
}

/// Write `text` into a NEW file only its owner can read. An existing path (a
/// planted link included) is refused rather than reused with its own mode, and
/// a partly written file is removed. On Windows the file takes the access list
/// of the user's folder it is created in.
fn write_private_file(path: &str, text: &str) -> std::io::Result<()> {
    use std::io::Write;
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut file = options.open(path)?;
    let written = file.write_all(text.as_bytes()).and_then(|()| file.sync_all());
    if written.is_err() {
        let _ = std::fs::remove_file(path);
    }
    written
}

/// Export the currently logged-in session into a passphrase-encrypted file at
/// `path` (see module doc comment above), created by the core so that it is
/// private from its first byte. A weak passphrase is refused with `kind`
/// `weak_passphrase`. Reads the LIVE client's session
/// (`client.matrix_auth().session()`) rather than whatever happens to be on
/// disk at this instant, so this can never race a just-completed login/
/// token-refresh that spawn_session_listener hasn't flushed to
/// session.json yet.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_export_session(
    handle: *mut BareChatClient,
    passphrase: *const c_char,
    path: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let passphrase = ffi_core::cstr_arg!(bc, passphrase);
    let path = ffi_core::cstr_arg!(bc, path);
    if export_passphrase_is_weak(passphrase) {
        return to_c_string(&serde_json::json!({
            "error": "The passphrase is too weak",
            "kind": "weak_passphrase",
        }).to_string());
    }
    let client = match client_or_int(bc) {
        Ok(c) => c,
        Err(_) => return to_c_string(&serde_json::json!({"error": "Not logged in"}).to_string()),
    };
    let session = match client.matrix_auth().session() {
        Some(s) => s,
        None => return to_c_string(&serde_json::json!({"error": "No active session to export"}).to_string()),
    };
    let saved = SavedSession { homeserver: client.homeserver().to_string(), session };
    let written = encrypt_saved_session(&saved, passphrase).and_then(|json| {
        write_private_file(path, &json).map_err(|e| format!("Could not write the file: {e}"))
    });
    match written {
        Ok(()) => to_c_string(&serde_json::json!({"ok": true}).to_string()),
        Err(e) => to_c_string(&serde_json::json!({"error": e}).to_string()),
    }
}

/// The reverse of [barechat_export_session]: decrypts an exported session
/// file and writes it to `db_path/session.json` in EXACTLY the shape
/// [save_session] already produces (reusing that helper directly), so a
/// plain `barechat_init(db_path)` call right after this restores the
/// session the same way restarting the app after a normal login always has
/// (`client.restore_session` — see barechat_init's own doc comment).
///
/// Deliberately takes a bare `db_path` string rather than a `handle`: this
/// has to run BEFORE any `Client`/store exists at that path — barechat_init
/// reads session.json once, at construction time — so there is no live
/// `BareChatClient` to attach to yet (the Dart caller picks a fresh,
/// not-yet-used local-storage path first, exactly like
/// AccountManager.beginAddAccount already does for a normal "add account"
/// login, then calls this, then calls `init(dbPath: ...)`).
///
/// `store_key` is the at-rest key of the store this session is being imported
/// INTO (base64, or empty for none) — not the export's own passphrase, which
/// is a separate argument. Without it the imported access token would land on
/// disk in plaintext next to an otherwise-encrypted store, and stay that way
/// until the next token rotation happened to rewrite it.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_import_session(
    db_path: *const c_char,
    export_json: *const c_char,
    passphrase: *const c_char,
    store_key: *const c_char,
) -> *mut c_char {
    let db_path = ffi_core::cstr_arg!(db_path);
    let export_json = ffi_core::cstr_arg!(export_json);
    let passphrase = ffi_core::cstr_arg!(passphrase);
    let store_key = if store_key.is_null() { "" } else { ffi_core::cstr_arg!(store_key) };
    let store_key = match passed_store_key(store_key) {
        Ok(key) => key,
        Err(e) => return to_c_string(&serde_json::json!({"error": e}).to_string()),
    };
    if db_path.is_empty() {
        return to_c_string(&serde_json::json!({"error": "No local storage path"}).to_string());
    }
    let saved = match decrypt_session_export(export_json, passphrase) {
        Ok(s) => s,
        Err(e) => return to_c_string(&serde_json::json!({"error": e}).to_string()),
    };
    // A client of this path may still be closing: never write under it.
    crate::store::wait_teardown(Some(db_path));
    if let Err(e) = std::fs::create_dir_all(db_path) {
        return to_c_string(&serde_json::json!({"error": format!("Could not prepare local storage: {e}")}).to_string());
    }
    save_session(db_path, &saved.homeserver, &saved.session, store_key.as_ref());
    to_c_string(&serde_json::json!({
        "ok": true,
        "homeserver": saved.homeserver,
        "user_id": saved.session.meta.user_id.to_string(),
    }).to_string())
}

#[cfg(test)]
mod session_export_tests {
    use super::*;
    // REQ-ROOM-025 (session export/reimport): both re-exported at the top
    // level of matrix_sdk (see its lib.rs) — SessionMeta from
    // matrix-sdk-base, SessionTokens from matrix_sdk::authentication.
    // MatrixSession (imported at crate level above) is just `{ meta:
    // SessionMeta, tokens: SessionTokens }`, so a test can build one
    // directly without a real login. Only used by tests, hence imported
    // here rather than at crate level (would otherwise warn as unused on a
    // plain non-test build).
    use matrix_sdk::{SessionMeta, SessionTokens};

    /// `Result::expect_err` requires `T: Debug` — deliberately NOT derived
    /// on `SavedSession` (it embeds `MatrixSession`, whose own `Debug` impl
    /// intentionally redacts tokens via `finish_non_exhaustive`; adding a
    /// derive here isn't worth the risk of a future field accidentally
    /// becoming Debug-printable). This does the same "must be Err" check
    /// without requiring that bound.
    fn assert_err(result: Result<SavedSession, String>, msg: &str) -> String {
        match result {
            Err(e) => e,
            Ok(_) => panic!("{msg}"),
        }
    }

    fn sample_saved_session(user: &str, device: &str, token: &str) -> SavedSession {
        SavedSession {
            // Never actually contacted by any test below — `.homeserver_url()`
            // skips homeserver discovery entirely (matrix-sdk's
            // HomeserverConfig::HomeserverUrl branch just parses the URL, no
            // network call — see client/builder/homeserver_config.rs), so
            // this can be any syntactically valid URL.
            homeserver: "http://127.0.0.1:1/".to_owned(),
            session: MatrixSession {
                meta: SessionMeta {
                    user_id: UserId::parse(user).unwrap(),
                    device_id: device.into(),
                },
                tokens: SessionTokens { access_token: token.to_owned(), refresh_token: None },
            },
        }
    }

    // ── at-rest store encryption ──────────────────────────────────────
    //
    // These cover the store key itself, the encrypted session.json that sits
    // beside the sqlite store, and store_state's legacy detection. The one
    // thing they deliberately do NOT cover is matrix-sdk's own encryption of
    // the sqlite rows: that is matrix-sdk-store-encryption's job and it has
    // its own tests, and exercising it here would mean standing up a real
    // Client (network, tokio, a multi-gigabyte dependency graph) to assert
    // something upstream already guarantees. What IS ours, and is tested, is
    // that the key reaches it in the right form and that we never hand a key
    // to a store that was created without one.

    fn temp_store_dir(tag: &str) -> String {
        let dir = std::env::temp_dir().join(format!("bc_store_enc_{tag}_{}", line!()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    fn test_key(fill: u8) -> [u8; 32] {
        [fill; 32]
    }

    #[test]
    fn decode_store_key_accepts_exactly_32_bytes() {
        let key = test_key(7);
        let encoded = BASE64_STANDARD.encode(key);
        assert_eq!(decode_store_key(&encoded), Some(key));
    }

    #[test]
    fn decode_store_key_rejects_anything_but_32_bytes() {
        // Silently padding or truncating a wrong-length key would produce a
        // store openable by a key the caller never chose, so every one of
        // these must be a hard None rather than a best effort.
        assert_eq!(decode_store_key(""), None, "empty means 'no encryption', not a key");
        assert_eq!(decode_store_key(&BASE64_STANDARD.encode([0u8; 16])), None, "too short");
        assert_eq!(decode_store_key(&BASE64_STANDARD.encode([0u8; 64])), None, "too long");
        assert_eq!(decode_store_key("not base64 at all !!"), None, "not decodable");
    }

    #[test]
    fn session_at_rest_roundtrips_under_the_same_key() {
        let saved = sample_saved_session("@alice:example.org", "DEVICE1", "tok_secret_at_rest");
        let key = test_key(1);
        let text = encrypt_session_at_rest(&saved, &key).unwrap();
        let back = decrypt_session_at_rest(&text, &key).expect("same key must decrypt");
        assert_eq!(back.session.tokens.access_token, "tok_secret_at_rest");
        assert_eq!(back.session.meta.device_id.as_str(), "DEVICE1");
        assert_eq!(back.homeserver, saved.homeserver);
    }

    // covers: REQ-E2EE-014 C1
    #[test]
    fn session_at_rest_hides_the_access_token_on_disk() {
        // The whole point: the file must not contain the token, the user id,
        // or anything else lifted straight out of the plaintext.
        let saved = sample_saved_session("@alice:example.org", "DEVICE1", "tok_needle_12345");
        let text = encrypt_session_at_rest(&saved, &test_key(2)).unwrap();
        assert!(!text.contains("tok_needle_12345"), "token leaked into the encrypted file");
        assert!(!text.contains("@alice:example.org"), "user id leaked into the encrypted file");
        assert!(text.contains(SESSION_AT_REST_FORMAT), "format tag must be readable");
    }

    // covers: REQ-E2EE-014 C3
    #[test]
    fn session_at_rest_fails_closed_on_the_wrong_key() {
        let saved = sample_saved_session("@alice:example.org", "DEVICE1", "tok_secret");
        let text = encrypt_session_at_rest(&saved, &test_key(3)).unwrap();
        // AEAD authentication: a wrong key is rejected, never decrypted into
        // plausible-looking garbage that would then be "restored".
        assert!(decrypt_session_at_rest(&text, &test_key(4)).is_none());
    }

    #[test]
    fn the_two_encrypted_session_formats_do_not_accept_each_others_files() {
        // A user-facing export (passphrase, 600k PBKDF2) and an at-rest
        // session (raw key, no KDF) are both "an encrypted SavedSession" and
        // could easily be confused. Distinct format tags mean each reader
        // rejects the other's file immediately instead of failing somewhere
        // deeper with a misleading "wrong passphrase".
        let saved = sample_saved_session("@alice:example.org", "DEVICE1", "tok_secret");
        let key = test_key(5);
        let at_rest = encrypt_session_at_rest(&saved, &key).unwrap();
        let export = encrypt_saved_session(&saved, "a typed passphrase").unwrap();

        assert!(decrypt_session_at_rest(&export, &key).is_none(), "at-rest reader took an export");
        assert_err(
            decrypt_session_export(&at_rest, "a typed passphrase"),
            "export reader took an at-rest file",
        );
    }

    #[test]
    fn save_and_load_session_roundtrip_encrypted() {
        let dir = temp_store_dir("roundtrip");
        let saved = sample_saved_session("@alice:example.org", "DEVICE1", "tok_on_disk");
        let key = test_key(6);

        save_session(&dir, &saved.homeserver, &saved.session, Some(&key));

        let raw = std::fs::read_to_string(session_file(&dir)).unwrap();
        assert!(!raw.contains("tok_on_disk"), "session.json still holds the token in the clear");

        let loaded = load_session(&dir, Some(&key)).expect("must load with the right key");
        assert_eq!(loaded.session.tokens.access_token, "tok_on_disk");

        let _ = std::fs::remove_dir_all(&dir);
    }

    // covers: REQ-E2EE-014 C4
    #[test]
    fn a_plaintext_session_from_an_older_build_still_loads_with_a_key() {
        // Upgrade path: a store written before at-rest encryption existed has
        // a plaintext session.json. Refusing it would log the user out on
        // upgrade for no reason, so load_session accepts both shapes.
        let dir = temp_store_dir("legacy_session");
        let saved = sample_saved_session("@alice:example.org", "DEVICE1", "tok_legacy");
        save_session(&dir, &saved.homeserver, &saved.session, None);

        let loaded = load_session(&dir, Some(&test_key(8))).expect("plaintext must still load");
        assert_eq!(loaded.session.tokens.access_token, "tok_legacy");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_encrypted_session_without_a_key_returns_none_rather_than_a_broken_session() {
        let dir = temp_store_dir("no_key");
        let saved = sample_saved_session("@alice:example.org", "DEVICE1", "tok_secret");
        save_session(&dir, &saved.homeserver, &saved.session, Some(&test_key(9)));

        assert!(load_session(&dir, None).is_none());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn store_state_reports_a_fresh_directory_as_absent() {
        let dir = temp_store_dir("fresh");
        assert_eq!(store_state(&dir), (false, false));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn init_without_a_saved_session_leaves_an_encrypted_store() {
        let dir = temp_store_dir("init_no_session");
        std::fs::remove_dir_all(&dir).unwrap();
        let db = std::ffi::CString::new(dir.clone()).unwrap();
        let key = std::ffi::CString::new(BASE64_STANDARD.encode(test_key(3))).unwrap();
        let handle = crate::barechat_init(db.as_ptr(), key.as_ptr());
        assert!(!handle.is_null());
        assert_eq!(store_state(&dir), (true, true));
        crate::barechat_destroy(handle);
        crate::store::wait_teardown(Some(&dir));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn store_state_reports_a_marked_store_as_encrypted() {
        let dir = temp_store_dir("marked");
        write_store_marker(&dir);
        assert_eq!(store_state(&dir), (true, true));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_marker_cut_short_is_not_a_store_without_encryption() {
        let dir = temp_store_dir("cut_marker");
        std::fs::write(Path::new(&dir).join(matrix_sdk::STATE_STORE_DATABASE_NAME), b"db").unwrap();
        for text in ["", "{\"sche"] {
            std::fs::write(store_marker_path(&dir), text).unwrap();
            assert_eq!(store_state(&dir), (true, true), "{text:?}");
        }
        write_store_marker(&dir);
        let whole = std::fs::read_to_string(store_marker_path(&dir)).unwrap();
        assert!(whole.contains(STORE_MARKER_SCHEME), "the next open repairs it: {whole}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_store_asked_about_while_it_is_opened_again_is_encrypted_all_along() {
        let dir = temp_store_dir("marker_race");
        let key = std::ffi::CString::new(BASE64_STANDARD.encode(test_key(3))).unwrap();
        write_store_marker(&dir);
        let done = std::sync::atomic::AtomicBool::new(false);
        std::thread::scope(|s| {
            for _ in 0..2 {
                s.spawn(|| {
                    while !done.load(std::sync::atomic::Ordering::Relaxed) {
                        let text = std::fs::read_to_string(store_marker_path(&dir)).unwrap_or_default();
                        assert!(text.contains(STORE_MARKER_SCHEME), "read while it was written: {text:?}");
                        assert_eq!(store_state(&dir), (true, true));
                    }
                });
            }
            let opened = std::panic::catch_unwind(|| {
                let db = std::ffi::CString::new(dir.clone()).unwrap();
                for _ in 0..30 {
                    crate::barechat_destroy(crate::barechat_init(db.as_ptr(), key.as_ptr()));
                    for _ in 0..200 { write_store_marker(&dir); }
                }
            });
            done.store(true, std::sync::atomic::Ordering::Relaxed);
            opened.unwrap();
        });
        crate::store::wait_teardown(Some(&dir));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn store_state_flags_a_pre_encryption_store_as_needing_migration() {
        // THE case this whole mechanism exists for. A database with no marker
        // is a store from a build that predates at-rest encryption. Opening
        // it with a key would make matrix-sdk create a fresh store cipher and
        // then hash/encrypt around rows written without one — orphaning them
        // silently. store_state must report (exists, NOT encrypted) so the
        // caller stops and decides.
        let dir = temp_store_dir("legacy_db");
        std::fs::write(
            Path::new(&dir).join(matrix_sdk::STATE_STORE_DATABASE_NAME),
            b"not really sqlite, only its presence matters here",
        )
        .unwrap();

        assert_eq!(store_state(&dir), (true, false));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_stale_marker_scheme_is_not_treated_as_encrypted() {
        // A marker written by a future build with a different at-rest scheme
        // must not be read as "encrypted under the scheme I know", or we
        // would hand a v1 key to a v2 store.
        let dir = temp_store_dir("future_scheme");
        std::fs::write(
            store_marker_path(&dir),
            serde_json::to_string(&StoreMarker { scheme: "store-cipher-key-v99".to_owned() })
                .unwrap(),
        )
        .unwrap();

        let (_, encrypted) = store_state(&dir);
        assert!(!encrypted, "an unknown scheme must not pass as the current one");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn encrypt_decrypt_roundtrip_with_correct_passphrase() {
        let saved = sample_saved_session("@alice:example.org", "DEVICE1", "tok_abc123_secret");
        let exported = encrypt_saved_session(&saved, "correct horse battery staple").unwrap();

        // The access token must never appear in the clear anywhere in the
        // exported file — proves this is real encryption, not base64/no-op.
        assert!(!exported.contains("tok_abc123_secret"));
        assert!(!exported.to_lowercase().contains("alice"));

        let restored = decrypt_session_export(&exported, "correct horse battery staple")
            .expect("correct passphrase must decrypt");
        assert_eq!(restored.homeserver, saved.homeserver);
        assert_eq!(restored.session.meta.user_id, saved.session.meta.user_id);
        assert_eq!(restored.session.meta.device_id, saved.session.meta.device_id);
        assert_eq!(restored.session.tokens.access_token, saved.session.tokens.access_token);
    }

    #[test]
    fn decrypt_fails_with_wrong_passphrase() {
        let saved = sample_saved_session("@bob:example.org", "DEVICE2", "tok_xyz789_secret");
        let exported = encrypt_saved_session(&saved, "right passphrase").unwrap();

        let err = assert_err(
            decrypt_session_export(&exported, "wrong passphrase"),
            "wrong passphrase must not decrypt",
        );
        assert!(err.to_lowercase().contains("passphrase"));
    }

    #[test]
    fn decrypt_rejects_malformed_or_foreign_json() {
        let err = assert_err(
            decrypt_session_export(r#"{"not":"a session export"}"#, "whatever"),
            "a JSON object missing every expected field must not parse as a valid export",
        );
        assert!(!err.is_empty());

        let err2 = assert_err(
            decrypt_session_export("not even json", "whatever"),
            "non-JSON input must be rejected, not panic",
        );
        assert!(!err2.is_empty());
    }

    #[test]
    fn decrypt_rejects_tampered_ciphertext() {
        // AEAD authentication must catch bit-flipped ciphertext (not just
        // "wrong passphrase") — otherwise a corrupted file could silently
        // decrypt to garbage instead of failing closed.
        let saved = sample_saved_session("@eve:example.org", "DEVICE3", "tok_tamper_secret");
        let exported = encrypt_saved_session(&saved, "some passphrase").unwrap();
        let mut file: SessionExportFile = serde_json::from_str(&exported).unwrap();
        let mut ciphertext = BASE64_STANDARD.decode(&file.ciphertext).unwrap();
        ciphertext[0] ^= 0xFF;
        file.ciphertext = BASE64_STANDARD.encode(ciphertext);
        let tampered = serde_json::to_string(&file).unwrap();

        assert_err(
            decrypt_session_export(&tampered, "some passphrase"),
            "tampered ciphertext must fail AEAD authentication",
        );
    }

    /// REQ-ROOM-025's own <verify> clause: "Export and reimport session;
    /// verify room names are preserved with correct encoding." Room
    /// names/state sync correctly purely because the restored session can
    /// authenticate and sync at all — this proves the restore half of that
    /// end-to-end (export -> decrypt -> save_session -> the exact same
    /// barechat_init restore path -> a Client that reports the right
    /// identity), without needing a live homeserver: `.homeserver_url()`
    /// skips discovery entirely (see sample_saved_session's doc comment),
    /// so both the "original" and "restored" clients below build offline.
    #[tokio::test]
    async fn export_import_round_trip_restores_a_working_session() {
        let saved = sample_saved_session("@carol:example.org", "ORIGDEVICE", "tok_roundtrip_secret");
        let passphrase = "a horse a horse my kingdom for a horse";
        let exported = encrypt_saved_session(&saved, passphrase).unwrap();

        let target_dir = std::env::temp_dir().join(format!("bc_session_import_test_{}", line!()));
        let _ = std::fs::remove_dir_all(&target_dir);
        let target_path = target_dir.to_str().unwrap().to_owned();

        // Exactly what barechat_import_session does: decrypt, then persist
        // via the same save_session helper barechat_login/register/refresh
        // already use.
        let decrypted = decrypt_session_export(&exported, passphrase).expect("decrypt with correct passphrase");
        std::fs::create_dir_all(&target_path).unwrap();
        save_session(&target_path, &decrypted.homeserver, &decrypted.session, None);

        // Exactly what barechat_init does on a restart with a saved session:
        // load_session, then build with homeserver_url + restore_session.
        let loaded = load_session(&target_path, None).expect("session.json should exist and parse after import");
        assert_eq!(loaded.homeserver, saved.homeserver);

        let client = Client::builder()
            .homeserver_url(&loaded.homeserver)
            .sqlite_store(Path::new(&target_path), None)
            .handle_refresh_tokens()
            .build()
            .await
            .expect("build must succeed offline (homeserver_url skips discovery)");
        client.restore_session(loaded.session).await.expect("restore_session must succeed");

        assert_eq!(client.user_id(), Some(saved.session.meta.user_id.as_ref()));
        assert_eq!(client.access_token().as_deref(), Some(saved.session.tokens.access_token.as_str()));

        drop(client);
        let _ = std::fs::remove_dir_all(&target_path);
    }

    /// A hand-rolled mock homeserver capable of answering an actual
    /// `/_matrix/client/v3/sync` request — extends the exact same raw-TCP
    /// HTTP/1.1 technique `make_client_tests::serve_forever` already
    /// established (see its own doc comment, above in this file, for the
    /// hard-won lessons about keep-alive connections and
    /// `ClientBuilder::build()`'s own probing behavior) rather than a
    /// different one. This is what closes REQ-ROOM-025's remaining gap: an
    /// imported session actually completing a `/sync` round trip against a
    /// real (if mock) HTTP endpoint and getting real room state back, not
    /// just an offline identity check.
    ///
    /// Unlike `make_client_tests`' server — which only ever sees simple GETs
    /// with no body (well-known/versions probes) — a fresh
    /// e2e-encryption-enabled `Client` restoring a brand-new, empty crypto
    /// store also sends a `POST /_matrix/client/v3/keys/upload` (uploading
    /// this "device"'s identity/one-time keys) as part of `sync_once`'s own
    /// `send_outgoing_requests()` call, found empirically while developing
    /// this test rather than from documentation. That request DOES carry a
    /// `Content-Length` body that must be fully drained before the next
    /// request on the same keep-alive connection can be parsed correctly —
    /// skipping it would corrupt the framing of whatever request comes next
    /// on that connection, which might be the very `/sync` call this test
    /// cares about. Any path this mock doesn't specifically recognize (e.g.
    /// that `keys/upload` call) gets a harmless `{}`: matrix-sdk logs, but
    /// never propagates, a deserialization failure there, since it's
    /// wrapped in `if let Err(e) = ...send_outgoing_requests().await {
    /// error!(...) }` (see `Client::sync_once`'s own source).
    mod mock_sync_server {
        use std::sync::Arc;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        /// Accepts connections in a loop until the listener itself is
        /// dropped/aborted, handing each one to [handle_connection] with its
        /// own clone of `sync_body` (the canned JSON to answer any
        /// `/_matrix/client/{v3,r0}/sync` request with, regardless of query
        /// string).
        pub async fn serve_forever(listener: TcpListener, sync_body: Arc<str>) {
            loop {
                let (socket, _) = match listener.accept().await {
                    Ok(x) => x,
                    Err(_) => return,
                };
                let sync_body = sync_body.clone();
                tokio::spawn(handle_connection(socket, sync_body));
            }
        }

        /// Serves every request on a single accepted connection with
        /// HTTP/1.1 keep-alive, in a loop, until the client itself closes
        /// it. Correctly frames each request (reads exactly
        /// `Content-Length` body bytes, not just the header block) so a
        /// POST with a body (e.g. `keys/upload`) followed by a GET (the
        /// actual `/sync`) on the same connection doesn't desynchronize
        /// request parsing.
        async fn handle_connection(mut socket: tokio::net::TcpStream, sync_body: Arc<str>) {
            let mut buf = vec![0u8; 8192];
            let mut pending = String::new();
            loop {
                // Read (accumulating across reads) until a full request's
                // headers have arrived, reusing any leftover bytes already
                // buffered from a previous iteration first.
                let header_end = loop {
                    if let Some(idx) = pending.find("\r\n\r\n") {
                        break idx + 4;
                    }
                    match socket.read(&mut buf).await {
                        Ok(0) => return, // client closed the connection — done
                        Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        Err(_) => return,
                    }
                };
                let headers = pending[..header_end].to_string();
                let content_length: usize = headers
                    .lines()
                    .find_map(|l| {
                        l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned())
                    })
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(0);
                // Keep reading until the full body (if any) has arrived too
                // — required to correctly frame the NEXT request pipelined
                // on this same keep-alive connection.
                while pending.len() < header_end + content_length {
                    match socket.read(&mut buf).await {
                        Ok(0) => return,
                        Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        Err(_) => return,
                    }
                }
                let path = headers
                    .lines()
                    .next()
                    .and_then(|line| line.split_whitespace().nth(1))
                    .unwrap_or("")
                    .to_string();
                pending.drain(..header_end + content_length); // keep any bytes of a pipelined next request

                // Any path other than the actual sync endpoint gets the same
                // minimal valid `/_matrix/client/versions` body
                // `make_client_tests::handle_connection` already uses as its
                // own fallback. Found necessary empirically: `Client::send`
                // itself (not just the swallowed-error
                // `send_outgoing_requests()` crypto path) fetches and caches
                // `/_matrix/client/versions` before routing ANY typed
                // request — including the `/sync` call this test cares
                // about — to decide which spec-version path to use, so a
                // bare `{}` there surfaced as a real, propagated
                // `sync_once` failure ("missing field `versions`"), not a
                // silently-logged one.
                let body: &str = if path.starts_with("/_matrix/client/v3/sync")
                    || path.starts_with("/_matrix/client/r0/sync")
                {
                    &sync_body
                } else {
                    "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}"
                };
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n",
                    body.len()
                );
                if socket.write_all(response.as_bytes()).await.is_err() { return; }
                if socket.write_all(body.as_bytes()).await.is_err() { return; }
                if socket.flush().await.is_err() { return; }
            }
        }
    }

    /// REQ-ROOM-025's own `<verify>` clause, the rest of it: closes exactly
    /// the gap `export_import_round_trip_restores_a_working_session` (above)
    /// documented as still open — that test proves a reimported session has
    /// the right IDENTITY offline, but never exercises a real `/sync`
    /// network round trip, so it never directly proved "the restored
    /// session can actually sync". This test reuses the identical export ->
    /// decrypt -> `save_session` -> `load_session` -> `.homeserver_url(...)
    /// .restore_session(...)` sequence, but this time points
    /// `.homeserver_url()` at a real listening socket (this test's own mock
    /// server, [mock_sync_server]) instead of an unreachable placeholder,
    /// then calls `client.sync_once()` — the exact same underlying
    /// matrix-sdk primitive both `barechat_sync` and `barechat_sync_start`
    /// call in production (see either's doc comment) — against it, and
    /// asserts the resulting client's local room state actually contains
    /// the joined room with the correct name, sourced from a real `/sync`
    /// HTTP response body rather than anything constructed in-process.
    /// Bounded by an explicit `tokio::time::timeout`, same defensive pattern
    /// as `make_client_tests`, so a wrong assumption about the request flow
    /// is a clean, fast failure rather than a hang.
    #[tokio::test]
    async fn export_import_round_trip_can_sync_after_reimport() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let self_url = format!("http://{}", listener.local_addr().expect("local_addr"));

        let room_id_str = "!syncedroom:localhost";
        // Deliberately non-ASCII (Latin-1 supplement + CJK + an emoji outside
        // the BMP, i.e. a real 4-byte UTF-8 sequence/surrogate pair) — this
        // ID's own `<verify>` clause specifically calls out "room names are
        // preserved with correct encoding", not just "preserved", so a
        // plain-ASCII name would leave that half of the claim unexercised.
        let room_name = "Réimported Room 日本語 🎉";
        let sync_body: std::sync::Arc<str> = serde_json::json!({
            "next_batch": "s_mock_after_reimport_1",
            "rooms": {
                "join": {
                    room_id_str: {
                        "state": {
                            "events": [{
                                "content": { "name": room_name },
                                "event_id": "$mockroomname1:localhost",
                                "origin_server_ts": 1_700_000_000_000i64,
                                "sender": "@dave:example.org",
                                "state_key": "",
                                "type": "m.room.name",
                            }],
                        },
                    },
                },
            },
        })
        .to_string()
        .into();

        let server = tokio::spawn(mock_sync_server::serve_forever(listener, sync_body));

        // Exactly export_import_round_trip_restores_a_working_session's own
        // setup, except the exported session points at this test's own mock
        // server instead of the unreachable placeholder — `.homeserver_url()`
        // parses whatever URL it's given without validating reachability
        // (see sample_saved_session's doc comment), so pointing it at a real
        // socket here doesn't change anything about that step; it only
        // matters once `sync_once` actually tries to talk to it below.
        let mut saved = sample_saved_session("@dave:example.org", "SYNCDEVICE", "tok_sync_secret");
        saved.homeserver = self_url;
        let passphrase = "a horse a horse my kingdom for a synced horse";
        let exported = encrypt_saved_session(&saved, passphrase).unwrap();

        let target_dir = std::env::temp_dir().join(format!("bc_session_sync_import_test_{}", line!()));
        let _ = std::fs::remove_dir_all(&target_dir);
        let target_path = target_dir.to_str().unwrap().to_owned();

        let decrypted = decrypt_session_export(&exported, passphrase).expect("decrypt with correct passphrase");
        std::fs::create_dir_all(&target_path).unwrap();
        save_session(&target_path, &decrypted.homeserver, &decrypted.session, None);

        let loaded = load_session(&target_path, None).expect("session.json should exist and parse after import");

        let client = Client::builder()
            .homeserver_url(&loaded.homeserver)
            .sqlite_store(Path::new(&target_path), None)
            .handle_refresh_tokens()
            .build()
            .await
            .expect("build must succeed offline (homeserver_url skips discovery)");
        client.restore_session(loaded.session).await.expect("restore_session must succeed");

        // 45s rather than make_client_tests' 20s: unlike that test's plain
        // well-known/versions probes, this `sync_once()` call also drives a
        // brand-new e2e-encryption Olm machine's own outgoing requests
        // (device/one-time key generation and signing) before the actual
        // `/sync` round trip — real CPU-bound crypto work, not just network
        // I/O, so this bound has to cover that too on a CPU-contended host.
        // Found empirically to occasionally exceed 20s purely from host
        // load (this project's own documented "heavily shared machine"
        // flakiness pattern — see REQ-ROOM-025's own audit evidence for a
        // prior instance), not from any actual hang.
        let sync_result = tokio::time::timeout(
            std::time::Duration::from_secs(45),
            client.sync_once(SyncSettings::default()),
        )
        .await;
        server.abort();

        let sync_response = sync_result
            .expect(
                "sync_once did not finish within 45s against the mock homeserver — it likely \
                 expects more/different HTTP traffic than this mock provides",
            )
            .expect("sync_once should succeed against the mock homeserver");

        let room_id = RoomId::parse(room_id_str).expect("valid mock room id");
        assert!(
            sync_response.rooms.joined.contains_key(&room_id),
            "the sync response should report the mock room as joined"
        );
        let room = client.get_room(&room_id).expect(
            "the client's local room state should contain the joined room after sync_once — \
             this is the actual proof that a reimported session can sync, not just that it has \
             the right identity",
        );
        assert_eq!(
            room.name().as_deref(),
            Some(room_name),
            "the room's name should be populated from the m.room.name state event the mock \
             server's /sync response carried"
        );

        drop(client);
        let _ = std::fs::remove_dir_all(&target_path);
    }

    /// The room JSON carries the summary's invited count next to the joined
    /// one, so a room creator whose invitee has not joined yet can show it.
    #[tokio::test]
    async fn room_json_reports_invited_member_count_from_sync_summary() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let self_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let room_id_str = "!invitedroom:localhost";
        let sync_body: std::sync::Arc<str> = serde_json::json!({
            "next_batch": "s_mock_invited_1",
            "rooms": {
                "join": {
                    room_id_str: {
                        "summary": {
                            "m.joined_member_count": 1,
                            "m.invited_member_count": 2,
                        },
                    },
                },
            },
        })
        .to_string()
        .into();
        let server = tokio::spawn(mock_sync_server::serve_forever(listener, sync_body));

        let mut saved = sample_saved_session("@dave:example.org", "INVDEVICE", "tok_inv_secret");
        saved.homeserver = self_url;
        let target_dir = std::env::temp_dir().join(format!("bc_room_json_invited_test_{}", line!()));
        let _ = std::fs::remove_dir_all(&target_dir);
        let target_path = target_dir.to_str().unwrap().to_owned();
        std::fs::create_dir_all(&target_path).unwrap();
        save_session(&target_path, &saved.homeserver, &saved.session, None);
        let loaded = load_session(&target_path, None).expect("session.json should exist");
        let client = Client::builder()
            .homeserver_url(&loaded.homeserver)
            .sqlite_store(Path::new(&target_path), None)
            .handle_refresh_tokens()
            .build()
            .await
            .expect("build must succeed offline");
        client.restore_session(loaded.session).await.expect("restore_session must succeed");
        let synced = tokio::time::timeout(
            std::time::Duration::from_secs(45),
            client.sync_once(SyncSettings::default()),
        )
        .await;
        server.abort();
        synced.expect("sync_once timed out").expect("sync_once should succeed");

        let room = client.get_room(&RoomId::parse(room_id_str).unwrap()).expect("room after sync");
        let rj = room_to_json(&room);
        assert_eq!(rj["member_count"], 1);
        assert_eq!(rj["invited_member_count"], 2);

        drop(client);
        let _ = std::fs::remove_dir_all(&target_path);
    }
}
