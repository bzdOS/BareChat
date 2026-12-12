// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CRYPTO_LOCK_ORDER_TESTS
// purpose: Pin that signing a new history backup and the crypto flusher's
//   outgoing-requests pass can run at the same moment on a device whose keys
//   are not uploaded yet (every fresh login) without freezing each other.
//   Before the fix `BackupMachine::sign_backup` took the private
//   cross-signing identity and then the account, while
//   `OlmMachine::outgoing_requests` takes the account and then the private
//   identity (to sign the device keys it is about to hand out): two tasks
//   waiting for each other forever. The crypto flusher, the sync round behind
//   it (its store transaction waits for the flusher's read of the store) and
//   the login's history-backup call were all stuck, and the first sync of a
//   fresh login never finished.
// input: none (an in-memory OlmMachine; no server, no network).
// output: pass/fail per case; a freeze is reported as a failure after a
//   timeout, never as a hang of the test run.
// sideEffects: none.
#[cfg(test)]
mod crypto_lock_order {
    use matrix_sdk_crypto::{
        store::types::BackupDecryptionKey, types::requests::AnyOutgoingRequest, OlmMachine,
    };
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;
    use std::time::Duration;

    /// Rounds each side runs. A freeze needs the two critical sections to
    /// overlap once; on two threads a thousand rounds make that certain, and
    /// the run still takes only a few seconds when nothing freezes.
    const ROUNDS: usize = 1500;

    /// A device that never uploaded its keys: `outgoing_requests` has device
    /// keys to hand out, so it locks the private identity while it holds the
    /// account. Cross-signing keys exist, so both sides do real signing work
    /// under their locks.
    async fn fresh_login_machine() -> Arc<OlmMachine> {
        let machine = Arc::new(
            OlmMachine::new(ruma::user_id!("@fresh:localhost"), ruma::device_id!("FRESHDEV")).await,
        );
        machine.bootstrap_cross_signing(false).await.expect("cross-signing bootstrap");
        machine
    }

    /// The flusher side: ask for the outgoing requests again and again, the
    /// answers never marked as sent, so the device keys stay "to upload".
    /// `done` counts the finished rounds, for the report of a freeze.
    async fn flusher_side(machine: Arc<OlmMachine>, done: Arc<AtomicUsize>) {
        for _ in 0..ROUNDS {
            let requests = machine.outgoing_requests().await.expect("outgoing requests");
            assert!(
                requests.iter().any(|r| matches!(r.request(), AnyOutgoingRequest::KeysUpload(_))),
                "the device must still have its keys to upload (the state of a fresh login)"
            );
            done.fetch_add(1, Ordering::Relaxed);
            tokio::task::yield_now().await;
        }
    }

    /// The history-backup side: sign a new backup version again and again.
    async fn backup_side(machine: Arc<OlmMachine>, done: Arc<AtomicUsize>) {
        let info = BackupDecryptionKey::new().to_backup_info();
        for _ in 0..ROUNDS {
            let mut signed = info.clone();
            machine.backup_machine().sign_backup(&mut signed).await.expect("sign backup");
            done.fetch_add(1, Ordering::Relaxed);
            tokio::task::yield_now().await;
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn signing_a_backup_and_the_flushers_key_upload_do_not_freeze_each_other() {
        let machine = fresh_login_machine().await;
        let flusher_done = Arc::new(AtomicUsize::new(0));
        let backup_done = Arc::new(AtomicUsize::new(0));
        let flusher = tokio::spawn(flusher_side(machine.clone(), flusher_done.clone()));
        let backup = tokio::spawn(backup_side(machine.clone(), backup_done.clone()));
        let both = async {
            flusher.await.expect("flusher side panicked");
            backup.await.expect("backup side panicked");
        };
        if tokio::time::timeout(Duration::from_secs(60), both).await.is_err() {
            panic!(
                "frozen: sign_backup and outgoing_requests wait for each other \
                 (lock order private identity / account); flusher side stopped after {} of \
                 {ROUNDS} rounds, backup side after {} of {ROUNDS}",
                flusher_done.load(Ordering::Relaxed),
                backup_done.load(Ordering::Relaxed),
            );
        }
    }
}
// END_CRYPTO_LOCK_ORDER_TESTS
