// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Hybrid X25519 + ML-KEM-768 protection for room-key backups.
//!
//! The classic `m.megolm_backup.v1.curve25519-aes-sha2` backup protects every
//! room key with a single X25519 key: whoever records the server-side blob now
//! and breaks X25519 later (a quantum computer) reads all history. This module
//! adds a "BareChat only" variant that combines the same X25519 recovery key
//! with an ML-KEM-768 (FIPS 203) encapsulation, so the recorded blob is safe
//! against a future quantum adversary as long as *either* X25519 or ML-KEM
//! holds.
//!
//! Design (see the accepted analysis for the project):
//!
//! * One 32-byte recovery key stays the source of both secrets. The X25519
//!   secret key is the recovery key itself (so old v1 blobs stay readable);
//!   the 64-byte ML-KEM-768 seed is `HKDF-SHA256(recovery,
//!   info="BareChat backup ML-KEM-768 v1")`.
//! * The ML-KEM-768 encapsulation key (1184 bytes) is published next to the
//!   X25519 public key in the backup `auth_data`.
//! * A room key is sealed with ephemeral X25519 + ML-KEM-768 encapsulation;
//!   the two shared secrets are combined with HKDF-SHA256 (salt = the whole
//!   ephemeral blob, info = "barechat backup v2") into an AES-256-CTR key, an
//!   HMAC-SHA256 key and a 16-byte IV.
//! * The wire layout reuses the three existing base64 fields:
//!   `ephemeral` = ephemeral X25519 public key (32) || ML-KEM-768 ciphertext
//!   (1088), `ciphertext` = the AES-CTR ciphertext, `mac` = the HMAC-SHA256
//!   tag. A 32-byte `ephemeral` is therefore the old v1 blob and is decoded by
//!   the unchanged v1 path.
//!
//! ML-KEM comes from the `ml-kem` crate (RustCrypto). The first choice was the
//! `aws-lc-rs` KEM already linked through rustls, but its `kem` API has no
//! seed-based key generation (`DecapsulationKey::new` takes the full expanded
//! 2400-byte key), which the one-recovery-key design needs; `ml-kem` has
//! `DecapsulationKey::from_seed`. The switch adds exactly the 9 crate names
//! listed in the task's fallback.

use aes::Aes256;
use ctr::cipher::{KeyIvInit, StreamCipher};
use hkdf::Hkdf;
use hmac::{Hmac, KeyInit, Mac};
use ml_kem::{Decapsulate, Encapsulate, KeyExport, MlKem768, TryKeyInit};
use sha2::Sha256;
use vodozemac::{Curve25519PublicKey, Curve25519SecretKey};

type Aes256Ctr = ctr::Ctr128BE<Aes256>;
type HmacSha256 = Hmac<Sha256>;

/// Length of an X25519 public key or shared secret.
pub const X25519_KEY_LEN: usize = 32;
/// Length of an ML-KEM-768 encapsulation key (FIPS 203).
pub const MLKEM768_EK_LEN: usize = 1184;
/// Length of an ML-KEM-768 ciphertext (FIPS 203).
pub const MLKEM768_CT_LEN: usize = 1088;
/// `ephemeral` length of a hybrid blob: X25519 ephemeral key + ML-KEM ciphertext.
pub const HYBRID_EPHEMERAL_LEN: usize = X25519_KEY_LEN + MLKEM768_CT_LEN;

const MLKEM_SEED_INFO: &[u8] = b"BareChat backup ML-KEM-768 v1";
const COMBINER_INFO: &[u8] = b"barechat backup v2";

/// Errors of the hybrid backup sealing.
#[derive(Debug, thiserror::Error)]
pub enum HybridError {
    /// The ML-KEM key material was rejected.
    #[error("invalid ML-KEM-768 key material")]
    Key,
    /// The X25519 key exchange produced a non-contributory shared secret.
    #[error("invalid X25519 key exchange")]
    X25519,
    /// The `ephemeral` field is not a hybrid blob.
    #[error("not a hybrid ephemeral blob: {0} bytes")]
    Ephemeral(usize),
    /// The MAC did not verify: wrong key or tampered data.
    #[error("the hybrid backup MAC did not verify")]
    Mac,
}

/// The sealed pieces, ready for the three `EncryptedSessionData` fields.
#[derive(Debug, Clone)]
pub struct HybridSealed {
    /// X25519 ephemeral public key || ML-KEM-768 ciphertext.
    pub ephemeral: Vec<u8>,
    /// AES-256-CTR ciphertext.
    pub ciphertext: Vec<u8>,
    /// HMAC-SHA256 tag over `ephemeral || ciphertext`.
    pub mac: Vec<u8>,
}

fn expand(ikm: &[u8], salt: Option<&[u8]>, info: &[u8], out: &mut [u8]) {
    Hkdf::<Sha256>::new(salt, ikm)
        .expand(info, out)
        .expect("HKDF output length is valid");
}

/// The 64-byte ML-KEM-768 seed derived from the 32-byte recovery key.
pub fn mlkem_seed(recovery: &[u8; X25519_KEY_LEN]) -> [u8; 64] {
    let mut seed = [0u8; 64];
    expand(recovery, None, MLKEM_SEED_INFO, &mut seed);
    seed
}

/// The ML-KEM-768 decapsulation key matching a recovery key.
pub fn mlkem_decapsulation_key(
    recovery: &[u8; X25519_KEY_LEN],
) -> ml_kem::DecapsulationKey<MlKem768> {
    ml_kem::DecapsulationKey::<MlKem768>::from_seed(mlkem_seed(recovery).into())
}

/// The 1184-byte ML-KEM-768 encapsulation key matching a recovery key.
pub fn mlkem_encapsulation_key(recovery: &[u8; X25519_KEY_LEN]) -> Vec<u8> {
    mlkem_decapsulation_key(recovery)
        .encapsulation_key()
        .to_bytes()
        .as_slice()
        .to_vec()
}

/// The X25519 public key matching a recovery key.
pub fn x25519_public_key(recovery: &[u8; X25519_KEY_LEN]) -> Curve25519PublicKey {
    Curve25519PublicKey::from(&Curve25519SecretKey::from_slice(recovery))
}

/// Whether an `ephemeral` blob of this length belongs to the hybrid format.
pub fn is_hybrid(ephemeral_len: usize) -> bool {
    ephemeral_len == HYBRID_EPHEMERAL_LEN
}

fn message_keys(ecdh: &[u8], mlkem_ss: &[u8], ephemeral: &[u8]) -> ([u8; 16], [u8; 32], [u8; 32]) {
    let mut ikm = Vec::with_capacity(ecdh.len() + mlkem_ss.len());
    ikm.extend_from_slice(ecdh);
    ikm.extend_from_slice(mlkem_ss);
    let mut okm = [0u8; 80];
    expand(&ikm, Some(ephemeral), COMBINER_INFO, &mut okm);
    let mut nonce = [0u8; 16];
    nonce.copy_from_slice(&okm[0..16]);
    let mut enc_key = [0u8; 32];
    enc_key.copy_from_slice(&okm[16..48]);
    let mut mac_key = [0u8; 32];
    mac_key.copy_from_slice(&okm[48..80]);
    (nonce, enc_key, mac_key)
}

fn tag(mac_key: &[u8], ephemeral: &[u8], ciphertext: &[u8]) -> Vec<u8> {
    let mut mac = HmacSha256::new_from_slice(mac_key).expect("HMAC takes any key length");
    mac.update(ephemeral);
    mac.update(ciphertext);
    mac.finalize().into_bytes().to_vec()
}

/// Seal `plaintext` to a recipient's public material: the X25519 public key
/// and the 1184-byte ML-KEM-768 encapsulation key. Only public data is needed,
/// which is what a backup machine holds.
pub fn seal_with_public_key(
    recipient_x25519: &Curve25519PublicKey,
    recipient_mlkem: &[u8],
    plaintext: &[u8],
) -> Result<HybridSealed, HybridError> {
    let ephemeral_secret = Curve25519SecretKey::new();
    let ephemeral_public = Curve25519PublicKey::from(&ephemeral_secret);
    let ecdh = ephemeral_secret
        .diffie_hellman(recipient_x25519)
        .ok_or(HybridError::X25519)?;

    let encapsulation = ml_kem::EncapsulationKey::<MlKem768>::new_from_slice(recipient_mlkem)
        .map_err(|_| HybridError::Key)?;
    let (mlkem_ct, mlkem_ss) = encapsulation.encapsulate();

    let mut ephemeral = Vec::with_capacity(HYBRID_EPHEMERAL_LEN);
    ephemeral.extend_from_slice(&ephemeral_public.to_bytes());
    ephemeral.extend_from_slice(mlkem_ct.as_slice());

    let (nonce, enc_key, mac_key) = message_keys(ecdh.as_bytes(), mlkem_ss.as_slice(), &ephemeral);

    let mut ciphertext = plaintext.to_vec();
    Aes256Ctr::new((&enc_key).into(), (&nonce).into()).apply_keystream(&mut ciphertext);

    let mac = tag(&mac_key, &ephemeral, &ciphertext);
    Ok(HybridSealed {
        ephemeral,
        ciphertext,
        mac,
    })
}

/// Seal `plaintext` for the holder of `recovery`: the public path above with
/// both public keys derived from the recovery key.
pub fn seal(
    recovery: &[u8; X25519_KEY_LEN],
    plaintext: &[u8],
) -> Result<HybridSealed, HybridError> {
    seal_with_public_key(
        &x25519_public_key(recovery),
        &mlkem_encapsulation_key(recovery),
        plaintext,
    )
}

/// Open a hybrid blob sealed to `recovery`.
pub fn open(
    recovery: &[u8; X25519_KEY_LEN],
    ephemeral: &[u8],
    ciphertext: &[u8],
    mac: &[u8],
) -> Result<Vec<u8>, HybridError> {
    if !is_hybrid(ephemeral.len()) {
        return Err(HybridError::Ephemeral(ephemeral.len()));
    }
    let (ephemeral_public, mlkem_ct) = ephemeral.split_at(X25519_KEY_LEN);
    let ephemeral_public =
        Curve25519PublicKey::from_slice(ephemeral_public).map_err(|_| HybridError::Key)?;
    let secret = Curve25519SecretKey::from_slice(recovery);
    let ecdh = secret
        .diffie_hellman(&ephemeral_public)
        .ok_or(HybridError::X25519)?;

    let decapsulation = mlkem_decapsulation_key(recovery);
    let mlkem_ct = ml_kem::Ciphertext::<MlKem768>::try_from(mlkem_ct)
        .map_err(|_| HybridError::Ephemeral(ephemeral.len()))?;
    let mlkem_ss = decapsulation.decapsulate(&mlkem_ct);

    let (nonce, enc_key, mac_key) = message_keys(ecdh.as_bytes(), mlkem_ss.as_slice(), ephemeral);

    let mut verifier = HmacSha256::new_from_slice(&mac_key).expect("HMAC takes any key length");
    verifier.update(ephemeral);
    verifier.update(ciphertext);
    verifier.verify_slice(mac).map_err(|_| HybridError::Mac)?;

    let mut plaintext = ciphertext.to_vec();
    Aes256Ctr::new((&enc_key).into(), (&nonce).into()).apply_keystream(&mut plaintext);
    Ok(plaintext)
}

#[cfg(test)]
mod tests {
    use super::*;

    const RECOVERY: [u8; 32] = [
        0x77, 0x07, 0x6D, 0x0A, 0x73, 0x18, 0xA5, 0x7D, 0x3C, 0x16, 0xC1, 0x72, 0x51, 0xB2, 0x66,
        0x45, 0xDF, 0x4C, 0x2F, 0x87, 0xEB, 0xC0, 0x99, 0x2A, 0xB1, 0x77, 0xFB, 0xA5, 0x1D, 0xB9,
        0x2C, 0x2A,
    ];

    #[test]
    fn mlkem_encapsulation_round_trips() {
        let decapsulation = mlkem_decapsulation_key(&RECOVERY);
        let encapsulation = decapsulation.encapsulation_key();
        let (ciphertext, sent) = encapsulation.encapsulate();
        let received = decapsulation.decapsulate(&ciphertext);
        assert_eq!(sent.as_slice(), received.as_slice());
        assert_eq!(mlkem_encapsulation_key(&RECOVERY).len(), MLKEM768_EK_LEN);
        assert_eq!(ciphertext.as_slice().len(), MLKEM768_CT_LEN);
    }

    #[test]
    fn hybrid_blob_round_trips() {
        let plaintext = br#"{"algorithm":"m.megolm.v1.aes-sha2","session_key":"AQAAA..."}"#;
        let sealed = seal(&RECOVERY, plaintext).unwrap();
        assert_eq!(sealed.ephemeral.len(), HYBRID_EPHEMERAL_LEN);
        assert!(is_hybrid(sealed.ephemeral.len()));
        let opened = open(
            &RECOVERY,
            &sealed.ephemeral,
            &sealed.ciphertext,
            &sealed.mac,
        )
        .unwrap();
        assert_eq!(opened, plaintext);
    }

    #[test]
    fn a_different_recovery_key_cannot_open() {
        let sealed = seal(&RECOVERY, b"room key").unwrap();
        let mut other = RECOVERY;
        other[0] ^= 0xff;
        assert!(open(&other, &sealed.ephemeral, &sealed.ciphertext, &sealed.mac).is_err());
    }

    #[test]
    fn a_tampered_ciphertext_fails_the_mac() {
        let sealed = seal(&RECOVERY, b"room key").unwrap();
        let mut ct = sealed.ciphertext.clone();
        ct[0] ^= 0x01;
        matches!(
            open(&RECOVERY, &sealed.ephemeral, &ct, &sealed.mac),
            Err(HybridError::Mac)
        );
    }

    #[test]
    fn a_v1_ephemeral_is_not_hybrid() {
        // 32 bytes is the classic PkEncryption ephemeral key: the v1 path.
        assert!(!is_hybrid(X25519_KEY_LEN));
        assert!(is_hybrid(HYBRID_EPHEMERAL_LEN));
    }
}
