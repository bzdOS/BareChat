// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;
use crate::session_model::{RestoreFailKind, SessionEvent};

/// Report what kind of store already exists at `db_path`, so the caller can
/// pick the right `barechat_init` arguments instead of guessing.
///
/// Returns JSON: `{"exists": bool, "encrypted": bool, "needs_migration": bool}`
///
///   * `{exists: false}` — nothing here yet. Generate a key and pass it;
///     the store is created encrypted.
///   * `{exists: true, encrypted: true}` — pass the key that created it.
///     Passing none (or the wrong one) fails to open, loudly.
///   * `{exists: true, encrypted: false, needs_migration: true}` — a store
///     from a build that predates at-rest encryption. It CANNOT be upgraded
///     in place: matrix-sdk's `get_or_create_store_cipher` would find no
///     cipher row, create one, and then hash keys and encrypt values that
///     every existing row was written without — silently orphaning the lot.
///     The caller must decide (discard and re-login, or keep it unencrypted
///     for now) — which is a user-visible choice about losing local history
///     and the device's crypto identity, not something to do behind their
///     back.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_store_state(db_path: *const c_char) -> *mut c_char {
    let path = if db_path.is_null() { "" } else { unsafe { cstr(db_path) } };
    if path.is_empty() {
        return to_c_string(
            &serde_json::json!({"exists": false, "encrypted": false, "needs_migration": false})
                .to_string(),
        );
    }
    let (exists, encrypted) = store_state(path);
    to_c_string(
        &serde_json::json!({
            "exists": exists,
            "encrypted": encrypted,
            "needs_migration": exists && !encrypted,
        })
        .to_string(),
    )
}

/// REQ-AUTH-XXX (relogin-after-logout): the on-disk matrix-sdk store at
/// [db_path] is a sqlite *directory* (state, crypto, event-cache, media —
/// one `.sql` file each, plus `-shm`/`-wal` siblings) plus the at-rest
/// encryption marker we wrote in [write_store_marker]. When the user
/// logs out and signs into a DIFFERENT account on the same install,
/// re-using the same store would carry the previous account's crypto
/// identity (user_id + device_id) forward, and matrix-rust-sdk's open
/// would fail with "the account in the store doesn't match the account in
/// the constructor" — every relogin test on a shared device
/// (REQ-E2EE-016/REQ-AUTH-006) hit that exact error. This helper removes
/// every file the store is known to consist of so a fresh login can
/// re-create the directory from scratch with the new account's identity.
///
/// Returns 0 on success, 1 if [db_path] was empty/NULL (treated as a
/// no-op — wiping "nothing" is not an error, only wiping the wrong thing
/// would be). Files that are missing or unreadable individually are
/// ignored — the whole point is "best-effort, leave nothing behind that
/// could still match the previous account".
#[unsafe(no_mangle)]
pub extern "C" fn barechat_wipe_store(db_path: *const c_char) -> i32 {
    let path = if db_path.is_null() { "" } else { unsafe { cstr(db_path) } };
    if path.is_empty() {
        return 1;
    }
    wait_teardown(Some(path));
    let dir = Path::new(path);
    if dir.is_dir() {
        // Walk top-level only: matrix-sdk only writes into the immediate
        // store directory, so anything nested is either a sibling store
        // (different account) we must NOT touch, or a log/temp file from
        // a crashed previous open that we should. Removing the whole tree
        // recursively would also clobber the per-userId split BareChat
        // uses for multi-account installs (account_manager.dart's
        // _dbFor), so this is intentionally shallow.
        if let Ok(entries) = std::fs::read_dir(dir) {
            for entry in entries.flatten() {
                let p = entry.path();
                let _ = if p.is_dir() {
                    std::fs::remove_dir_all(&p)
                } else {
                    std::fs::remove_file(&p)
                };
            }
        }
        // Remove the now-empty store directory itself so the next open
        // re-creates it cleanly. Ignore NotFound / NotADirectory here:
        // a concurrent logout that already removed it is a success, not
        // a failure.
        let _ = std::fs::remove_dir(dir);
    } else if dir.is_file() {
        let _ = std::fs::remove_file(dir);
    }
    // Stale encryption marker, if it lived outside the directory we just
    // removed, has to go too: see write_store_marker for the exact
    // path-derivation rule.
    let marker = store_marker_path(path);
    let _ = std::fs::remove_file(&marker);
    0
}

/// `n` cryptographically random bytes as standard base64.
///
/// The Dart shell uses this for at-rest store keys and session ids so no
/// randomness comes from Dart (REQ-E2EE-014, REQ-ARCH-001 thin shell).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_random_bytes_base64(n: u32) -> *mut c_char {
    use chacha20poly1305::aead::{OsRng, rand_core::RngCore};
    let mut rng = OsRng;
    let n = (n as usize).min(256);
    let mut bytes = vec![0u8; n];
    rng.fill_bytes(&mut bytes);
    to_c_string(&BASE64_STANDARD.encode(&bytes))
}

/// `store_key`: base64 of 32 random bytes that encrypt this store at rest, or
/// empty/NULL for an unencrypted store. See [decode_store_key] for why it is
/// a key rather than a passphrase, and [store_state] +
/// `barechat_store_state` for how a caller learns whether an existing store
/// expects one — passing a key to a store that was created without one would
/// orphan every row already in it, so the decision belongs to the caller,
/// before this call, not to a silent fallback in here. A key that is passed
/// and cannot be read gives NULL, no handle.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_init(
    db_path: *const c_char,
    store_key: *const c_char,
) -> *mut BareChatClient {
    init_logging();
    // Made here, off the UI isolate, so destroy never creates a thread.
    reaper();
    if !db_path.is_null() {
        wait_teardown(Some(unsafe { cstr(db_path) }));
    }
    let rt = Runtime::new().expect("tokio runtime");
    let mut path_opt: Option<String> = None;
    let store_key = if store_key.is_null() {
        None
    } else {
        match passed_store_key(unsafe { cstr(store_key) }) {
            Ok(key) => key,
            // No handle: nothing is opened or written under a broken key.
            Err(e) => {
                tracing::error!("init refused: {e}");
                return std::ptr::null_mut();
            }
        }
    };
    let verification: Arc<Mutex<VerificationState>> = Arc::new(Mutex::new(VerificationState::default()));
    let account = AccountState::shared();
    let client = if !db_path.is_null() {
        let path = unsafe { cstr(db_path) }.to_owned();
        if !path.is_empty() {
            path_opt = Some(path.clone());
            let _ = std::fs::create_dir_all(&path);
            crate::client_build::make_private_dir(&path);
            // The store and its key exist from the first init, saved session or
            // not: barechat_store_state reports it and the records kept beside
            // the store open with that key.
            if store_key.is_some() {
                write_store_marker(&path);
            }
            let saved = match load_session_diag(&path, store_key.as_ref()) {
                Ok(s) => Some(s),
                Err(line) => {
                    tracing::warn!("{line}");
                    None
                }
            };
            let verification = verification.clone();
            if saved.is_some() { session_event(&account, SessionEvent::RestoreStarted); }
            rt.block_on(async {
                // REQ-AUTH-013 (refresh token of an earlier real login) and the
                // rest are in the one builder, shared with make_client_for.
                // No saved session: no client to build (avoids localhost well-known).
                let homeserver = &saved.as_ref()?.homeserver;
                // A previous login is on disk: its real homeserver, so build()
                // doesn't have to discover one.
                let builder = match app_client_builder(homeserver) {
                    Ok(b) => attach_store(b, &path, store_key.as_ref()).homeserver_url(homeserver),
                    Err(e) => {
                        tracing::warn!("restore: no client path={path} error={e}");
                        session_event(&account, SessionEvent::RestoreFailed(RestoreFailKind::Other));
                        return None;
                    }
                };
                let client = match builder.build().await {
                    Ok(c) => c,
                    Err(e) => {
                        tracing::warn!("{}", restore_build_failure_line(&path, &e));
                        session_event(&account, SessionEvent::RestoreFailed(RestoreFailKind::Other));
                        return None;
                    }
                };
                // REQ-E2EE-007: see make_client's doc comment on this same
                // call — this is the OTHER real-Client construction path
                // (a restart with an already-saved session), so it needs
                // its own copy of the same one-time enablement.
                // Restore the previously persisted login, if any, so the app
                // doesn't force a re-login on every restart.
                if let Some(saved) = saved {
                    match client.restore_session(saved.session).await {
                        Ok(()) => {
                            tracing::info!("restore: ok path={}", session_file(&path).display());
                            session_event(&account, SessionEvent::RestoreOk);
                        }
                        Err(e) => {
                            tracing::warn!(
                                "restore: client restore failed path={} error={e}",
                                session_file(&path).display()
                            );
                            session_event(&account, SessionEvent::RestoreFailed(RestoreFailKind::Other));
                        }
                    }
                }
                // Subscribe only AFTER the session is restored: subscribing
                // starts the SDK's redecryptor, which needs the OlmMachine
                // (created by restore_session) at that moment, and gives up
                // for good if there is none, so a late room key would never
                // re-decrypt an event that arrived undecrypted.
                // 0.21: event_cache() returns Option; subscribe() API changed.
                if let Some(ec) = client.event_cache() { let _ = ec.subscribe_to_room_generic_updates(); }
                // REQ-CHAT-064/065: the send queue is NOT enabled here. Enabling
                // wakes every room holding persisted requests at once, on
                // whatever session they were queued for; the sync loop's first
                // round after start (`was_offline` is true then) runs the gated
                // `e2ee_guard::enable_send_queue(.., after_outage = true)`, which
                // re-asks the recipients' devices before the queue is woken.
                register_media_redaction_handler(&client, Some(path.as_str()), store_key, account.clone());
                register_probe_invalidation_handler(&client, account.clone());
                // REQ-E2EE-001: catch incoming SAS verification requests from
                // other devices — see register_verification_handler.
                register_verification_handler(&client, verification);
                Some(client)
            })
        } else { None }
    } else { None };
    if let Some(p) = &path_opt {
        // Decrypted-media at-rest hygiene: plaintext working copies never
        // survive a restart, and legacy plaintext cache files (names that are
        // not a 64-hex blob name) are removed.
        remove_all_files(&Path::new(p).join("media_plain"));
        remove_legacy_plain_cache(&Path::new(p).join("media_cache"));
    }
    let raw = Box::into_raw(Box::new(BareChatClient {
        rt,
        client,
        db_path: path_opt,
        store_key,
        last_error: Default::default(),
        sync: Arc::new(Mutex::new(SyncState { next_batch: None, result: None, error: None, status: Default::default(), wake_port: 0 })),
        sync_task: None,
        crypto_flusher: None,
        redecrypted: Arc::new(Mutex::new(Vec::new())),
        redecrypt_task: None,
        jobs: Mutex::new(HashMap::new()),
        auth: Arc::new(Mutex::new(AuthState { client: None, error: None, request_started: false })),
        auth_task: None,
        session_listener_task: None,
        notification_settings: Default::default(),
        media_upload_limit: Default::default(),
        unread: Default::default(),
        verification,
        destroyed: AtomicBool::new(false),
        account: account.clone(),
    }));
    // REQ-AUTH-013: if a session was just restored above (and it carries a
    // refresh token), start persisting whatever it rotates to from here on
    // — see spawn_session_listener's doc comment. No-op (returns
    // immediately) if `client` above is None, e.g. no db_path or nothing
    // saved yet.
    spawn_session_listener(unsafe { &mut *raw });
    raw
}

// START_STORE_TEARDOWN
/// One handle's teardown still running: the store it holds open, and the
/// flag its thread raises when everything is closed.
type Teardown = (Option<String>, Arc<(Mutex<bool>, std::sync::Condvar)>);
static TEARDOWNS: Mutex<Vec<Teardown>> = Mutex::new(Vec::new());

type Close = Box<dyn FnOnce() + Send>;

/// purpose: The thread that starts teardown threads, made ahead of the first
///   destroy: creating a thread allocates, and under memory pressure the
///   kernel reclaims pages on the creating thread for hundreds of ms, which
///   must not be the UI isolate.
/// sideEffects: the first call starts the thread; it lives with the process.
pub(crate) fn reaper() -> &'static std::sync::mpsc::Sender<Close> {
    static REAPER: std::sync::OnceLock<std::sync::mpsc::Sender<Close>> = std::sync::OnceLock::new();
    REAPER.get_or_init(|| {
        let (send, jobs) = std::sync::mpsc::channel::<Close>();
        std::thread::spawn(move || {
            for job in jobs {
                // A thread each: a close that hangs must not hold back others.
                std::thread::spawn(job);
            }
        });
        send
    })
}

/// purpose: Closes a destroyed handle's client and runtime on a thread of its
///   own: the caller is the UI isolate, and dropping them waits for the pool
///   and for blocking tasks.
/// input: `db_path` of the store being closed; `close` does the closing.
/// sideEffects: registers the teardown so [wait_teardown] can wait for it.
fn spawn_teardown(db_path: Option<String>, close: impl FnOnce() + Send + 'static) {
    let done = Arc::new((Mutex::new(false), std::sync::Condvar::new()));
    TEARDOWNS.lock().unwrap_or_else(|p| p.into_inner()).push((db_path, done.clone()));
    let job: Close = Box::new(move || {
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(close));
        *done.0.lock().unwrap_or_else(|p| p.into_inner()) = true;
        done.1.notify_all();
        TEARDOWNS.lock().unwrap_or_else(|p| p.into_inner()).retain(|(_, d)| !Arc::ptr_eq(d, &done));
    });
    // The reaper never ends; should it be gone, the close still runs here.
    if let Err(unsent) = reaper().send(job) {
        (unsent.0)();
    }
}

/// purpose: Waits until no teardown still holds the store at `path` (every
///   store when `None`), so it is never opened or wiped under a closing client.
pub(crate) fn wait_teardown(path: Option<&str>) {
    let waiting: Vec<_> = TEARDOWNS.lock().unwrap_or_else(|p| p.into_inner()).iter()
        .filter(|(p, _)| path.is_none() || p.as_deref() == path)
        .map(|(_, d)| d.clone())
        .collect();
    for d in waiting {
        let mut closed = d.0.lock().unwrap_or_else(|p| p.into_inner());
        while !*closed {
            closed = d.1.wait(closed).unwrap_or_else(|p| p.into_inner());
        }
    }
}

/// purpose: [wait_teardown] for the shell: returns once no destroyed handle
///   still holds the store at `db_path` (NULL or empty: any store), so its
///   files can be deleted. Blocks: call it off the UI isolate.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_wait_teardown(db_path: *const c_char) {
    let path = if db_path.is_null() { "" } else { unsafe { cstr(db_path) } };
    wait_teardown((!path.is_empty()).then_some(path));
}
// END_STORE_TEARDOWN

#[unsafe(no_mangle)]
pub extern "C" fn barechat_destroy(handle: *mut BareChatClient) {
    if handle.is_null() { return; }
    // REQ-FFI-001: idempotency guard + catch_unwind at the FFI boundary.
    //
    // Two things that used to crash here (tombstone report and repro
    // logcat from the logout crash — both 81-frame backtraces ending in
    // barechat_destroy+1478, SIGABRT):
    //
    // 1. Double-free: Dart called _destroy(_handle) twice on the same
    //    pointer (dispose() racing a deferred destroy during wipeStore).
    //    The destroyed flag makes the second call a no-op — the Box is
    //    freed exactly once.
    //
    // 2. Panic crossing the FFI boundary: dropping the matrix-sdk Client
    //    inside block_on can panic (deadpool-sync "Task has been cancelled"
    //    at sqlite-pool teardown — see Cargo.toml's vendored patch note).
    //    A panic in an extern "C" fn calls abort() → SIGABRT → process death
    //    mid-logout. catch_unwind contains it to a Rust-level error instead.
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let bc = unsafe { &mut *handle };
        if bc.destroyed.swap(true, Ordering::SeqCst) { return; }
        // Take the client out while the runtime is alive: dropping Client
        // closes its sqlite/crypto-store connections, which needs a live
        // reactor — if it stayed in the struct, field-drop order (rt before
        // client) would shut the runtime down first and client's drop would
        // panic ("no reactor running").
        let client = bc.client.take();
        let session = client.as_ref().map(|c| crate::sync_apply::session_key(c, bc.db_path.as_deref()));
        // Stop background work so nothing writes to the handle after free.
        if let Some(task) = bc.sync_task.take() { task.abort(); }
        if let Some(task) = bc.redecrypt_task.take() { task.abort(); }
        if let Some(task) = bc.auth_task.take() { task.abort(); }
        if let Some(task) = bc.session_listener_task.take() { task.abort(); }
        if let Ok(mut jobs) = bc.jobs.lock() {
            for (_, slot) in jobs.drain() { slot.task.abort(); }
        }
        // Every other field that owns a clone of the Client (or of its
        // store handle) must go down inside the runtime together with
        // `client`: the sqlite pool is only torn down cleanly while a
        // reactor is running, and the LAST Arc<ClientInner> is whichever
        // clone dies last. A clone left in a field would be dropped by the
        // Box drop below, outside block_on, and a panic during that drop
        // is a panic-in-cleanup, which aborts and which catch_unwind cannot
        // catch.
        let crypto_flusher = bc.crypto_flusher.take();
        let notification_settings = bc.notification_settings.get_mut().unwrap_or_else(|p| p.into_inner()).take();
        let auth_client = bc.auth.lock().ok().and_then(|mut a| a.client.take());
        let verification_state = bc.verification.lock().ok().map(|mut v| {
            (std::mem::take(&mut v.incoming), v.flow.take())
        });
        let owned = handle as usize;
        spawn_teardown(bc.db_path.clone(), move || {
            // Safe: destroyed flag guarantees one teardown per handle, and
            // after destroy this is the sole owning pointer.
            let bc = unsafe { Box::from_raw(owned as *mut BareChatClient) };
            bc.rt.block_on(async move {
                if let Some(session) = session { crate::sync_apply::settle(&session).await; }
                drop(crypto_flusher);
                drop(notification_settings);
                drop(auth_client);
                drop(verification_state);
                drop(client);
            });
            let plain = bc.db_path.as_ref().map(|p| Path::new(p).join("media_plain"));
            drop(bc);
            // Decrypted working copies do not outlive the session that asked
            // for them (sign-out, account switch). After the runtime is gone:
            // no decrypt job can write one back.
            if let Some(dir) = plain { remove_all_files(&dir); }
        });
    }));
}


#[cfg(test)]
mod store_key_tests {
    use super::*;
    use base64::Engine as _;
    use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;

    // REQ-E2EE-014: at-rest store key bytes come from the core CSPRNG, not Dart.
    #[test]
    fn req_e2ee_014_random_bytes_base64_returns_requested_length() {
        let ptr = barechat_random_bytes_base64(32);
        let s = unsafe { std::ffi::CStr::from_ptr(ptr) }.to_str().unwrap().to_owned();
        unsafe { crate::ffi_util::barechat_free_string(ptr) };
        let bytes = BASE64_STANDARD.decode(&s).unwrap();
        assert_eq!(bytes.len(), 32);
    }

    // REQ-E2EE-014: two draws differ (CSPRNG, not a fixed seed).
    #[test]
    fn req_e2ee_014_random_bytes_base64_differs_across_calls() {
        let a = {
            let p = barechat_random_bytes_base64(32);
            let v = unsafe { std::ffi::CStr::from_ptr(p) }.to_str().unwrap().to_owned();
            unsafe { crate::ffi_util::barechat_free_string(p) };
            v
        };
        let b = {
            let p = barechat_random_bytes_base64(32);
            let v = unsafe { std::ffi::CStr::from_ptr(p) }.to_str().unwrap().to_owned();
            unsafe { crate::ffi_util::barechat_free_string(p) };
            v
        };
        assert_ne!(a, b);
    }
}
