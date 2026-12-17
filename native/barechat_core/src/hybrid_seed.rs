// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_HYBRID_SEED
// purpose: the 48-byte SLH-DSA signing seed of the BareChat hybrid signature,
//   per decision Р1: it comes from its OWN mnemonic (never derived from the
//   recovery key), is stretched with HKDF-SHA256 under a dedicated info string
//   (the signature domains DOMAIN_DEVICE/DOMAIN_MASTER are not reused for
//   this), and is persisted encrypted at rest under the same store key that
//   encrypts the Matrix store.
// input: the separate signing mnemonic, the store key (32 bytes), the store
//   directory path.
// output: 48-byte seed (sk_seed||sk_prf||pk_seed for keypair_from_seed); a
//   decrypted seed or None when the file does not exist.
// sideEffects: writes/reads one file `hybrid-signing-seed.bin` inside the
//   store directory (so barechat_wipe_store removes it on logout).

use std::path::{Path, PathBuf};

use hkdf::Hkdf;
use sha2::Sha256;

/// SLH-DSA-SHA2-128s seed length: sk_seed || sk_prf || pk_seed (16 bytes each).
pub const SEED_LEN: usize = 48;
/// HKDF info string of the hybrid signing seed. Distinct from every other
/// BareChat domain (signature domains, wallet, recovery).
pub const SEED_DERIVATION_INFO: &[u8] = b"barechat.hybrid-signing-seed.v1";
const SEED_DERIVATION_SALT: &[u8] = b"barechat.hybrid-signing-seed.salt.v1";
/// File name inside the store directory.
pub const SEED_FILE_NAME: &str = "hybrid-signing-seed.bin";
const NONCE_LEN: usize = 12;
const TAG_LEN: usize = 16;

/// The seed file that belongs to a store directory.
pub fn seed_path_for_store(db_path: &Path) -> PathBuf {
    db_path.join(SEED_FILE_NAME)
}

/// Derive the 48-byte SLH-DSA seed from the separate signing mnemonic.
///
/// The mnemonic is normalized (lowercase, single spaces) so a different
/// spacing/casing of the same words gives the same seed. HKDF-SHA256 with a
/// dedicated salt and info string keeps this domain apart from the wallet and
/// the recovery key.
pub fn derive_seed_from_mnemonic(mnemonic: &str) -> Result<[u8; SEED_LEN], String> {
    let normalized = mnemonic
        .split_whitespace()
        .map(str::to_lowercase)
        .collect::<Vec<_>>()
        .join(" ");
    if normalized.is_empty() {
        return Err("hybrid seed: empty mnemonic".to_string());
    }
    let hkdf = Hkdf::<Sha256>::new(Some(SEED_DERIVATION_SALT), normalized.as_bytes());
    let mut seed = [0u8; SEED_LEN];
    hkdf.expand(SEED_DERIVATION_INFO, &mut seed)
        .map_err(|e| format!("hybrid seed derive: {e}"))?;
    Ok(seed)
}

/// Encrypt and persist the seed in [seed_path_for_store], under the store key.
pub fn save_seed(path: &Path, store_key: &[u8; 32], seed: &[u8; SEED_LEN]) -> Result<(), String> {
    use chacha20poly1305::{
        aead::{Aead, AeadCore, KeyInit, OsRng},
        ChaCha20Poly1305, Key,
    };

    let cipher = ChaCha20Poly1305::new(Key::from_slice(store_key));
    let nonce = ChaCha20Poly1305::generate_nonce(&mut OsRng);
    let ciphertext = cipher
        .encrypt(&nonce, seed.as_slice())
        .map_err(|_| "hybrid seed encrypt failed".to_string())?;
    let mut blob = Vec::with_capacity(NONCE_LEN + ciphertext.len());
    blob.extend_from_slice(&nonce);
    blob.extend_from_slice(&ciphertext);
    std::fs::write(path, blob).map_err(|e| format!("hybrid seed write {}: {e}", path.display()))
}

/// Read and decrypt the seed, or `None` when no seed file exists yet.
/// A wrong store key or a corrupted file is an error, never a silent default.
pub fn load_seed(path: &Path, store_key: &[u8; 32]) -> Result<Option<[u8; SEED_LEN]>, String> {
    use chacha20poly1305::{
        aead::{Aead, KeyInit},
        ChaCha20Poly1305, Key, Nonce,
    };

    let blob = match std::fs::read(path) {
        Ok(blob) => blob,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(format!("hybrid seed read {}: {e}", path.display())),
    };
    if blob.len() != NONCE_LEN + SEED_LEN + TAG_LEN {
        return Err(format!("hybrid seed: unexpected file length {}", blob.len()));
    }
    let (nonce, ciphertext) = blob.split_at(NONCE_LEN);
    let cipher = ChaCha20Poly1305::new(Key::from_slice(store_key));
    let plaintext = cipher
        .decrypt(Nonce::from_slice(nonce), ciphertext)
        .map_err(|_| "hybrid seed: wrong store key or corrupted file".to_string())?;
    let seed: [u8; SEED_LEN] = plaintext
        .try_into()
        .map_err(|_| "hybrid seed: corrupted plaintext length".to_string())?;
    Ok(Some(seed))
}

/// Register the vendor hybrid hook if this store has a provisioned seed.
/// Returns whether a hook was registered. No seed file = no hook, which is
/// exactly the upstream/Element behaviour.
pub fn register_hook_from_store(db_path: &Path, store_key: &[u8; 32]) -> Result<bool, String> {
    match load_seed(&seed_path_for_store(db_path), store_key)? {
        Some(seed) => {
            crate::hybrid_wiring::CoreHybridHook::register_with_seed(&seed);
            Ok(true)
        }
        None => Ok(false),
    }
}
// END_HYBRID_SEED

#[cfg(test)]
mod tests {
    use super::*;

    const STORE_KEY: [u8; 32] = [7u8; 32];

    fn temp_path(label: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("barechat-hybrid-seed-{label}-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("temp dir");
        dir.join(SEED_FILE_NAME)
    }

    #[test]
    fn mnemonic_derivation_is_deterministic_and_normalized() {
        let a = derive_seed_from_mnemonic("alpha bravo charlie").expect("derive");
        let b = derive_seed_from_mnemonic("  Alpha   Bravo  CHARLIE ").expect("derive");
        assert_eq!(a, b, "casing and spacing of the same words give the same seed");
        let other = derive_seed_from_mnemonic("alpha bravo delta").expect("derive");
        assert_ne!(a, other, "a different mnemonic gives a different seed");
        assert_ne!(a, [0u8; SEED_LEN], "seed is not the all-zero default");
        assert!(derive_seed_from_mnemonic("   ").is_err(), "empty mnemonic is refused");
    }

    #[test]
    fn encrypted_seed_file_roundtrip_and_wrong_key_fails_closed() {
        let path = temp_path("roundtrip");
        let _ = std::fs::remove_file(&path);
        let seed = derive_seed_from_mnemonic("alpha bravo charlie").expect("derive");

        assert_eq!(load_seed(&path, &STORE_KEY).expect("missing file is None"), None);
        save_seed(&path, &STORE_KEY, &seed).expect("save");
        assert_eq!(load_seed(&path, &STORE_KEY).expect("load"), Some(seed));

        let wrong_key = [9u8; 32];
        let err = load_seed(&path, &wrong_key).expect_err("wrong key must be an error");
        assert!(err.contains("wrong store key or corrupted"), "got: {err}");

        let _ = std::fs::remove_file(&path);
        let _ = std::fs::remove_dir(path.parent().expect("parent"));
    }

    #[test]
    fn seed_file_is_not_the_plaintext_seed() {
        let path = temp_path("ciphertext");
        let _ = std::fs::remove_file(&path);
        let seed = derive_seed_from_mnemonic("alpha bravo charlie").expect("derive");
        save_seed(&path, &STORE_KEY, &seed).expect("save");
        let blob = std::fs::read(&path).expect("read");
        assert!(
            !blob.windows(SEED_LEN).any(|w| w == seed),
            "the stored blob must not contain the plaintext seed"
        );
        let _ = std::fs::remove_file(&path);
        let _ = std::fs::remove_dir(path.parent().expect("parent"));
    }
}
