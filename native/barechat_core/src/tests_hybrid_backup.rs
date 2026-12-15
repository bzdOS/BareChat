// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Hybrid X25519 + ML-KEM-768 backup sealing, exercised through the public
//! re-exports of the vendored crypto crate (its own `#[cfg(test)]` module
//! never runs when the crate is a dependency).

use matrix_sdk_crypto::backups::{
    HYBRID_EPHEMERAL_LEN, MLKEM768_CT_LEN, MLKEM768_EK_LEN, is_hybrid, mlkem_decapsulation_key,
    mlkem_encapsulation_key, mlkem_seed, open, seal, x25519_public_key,
};
use ml_kem::{Decapsulate, Encapsulate};

const RECOVERY: [u8; 32] = [
    0x77, 0x07, 0x6D, 0x0A, 0x73, 0x18, 0xA5, 0x7D, 0x3C, 0x16, 0xC1, 0x72, 0x51, 0xB2, 0x66, 0x45,
    0xDF, 0x4C, 0x2F, 0x87, 0xEB, 0xC0, 0x99, 0x2A, 0xB1, 0x77, 0xFB, 0xA5, 0x1D, 0xB9, 0x2C, 0x2A,
];

#[test]
fn mlkem_seed_is_deterministic_and_distinct_from_the_recovery_key() {
    let seed = mlkem_seed(&RECOVERY);
    assert_eq!(seed, mlkem_seed(&RECOVERY));
    assert_ne!(&seed[..32], &RECOVERY[..]);
    let mut other = RECOVERY;
    other[0] ^= 0xff;
    assert_ne!(seed, mlkem_seed(&other));
}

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
    assert!(open(&RECOVERY, &sealed.ephemeral, &ct, &sealed.mac).is_err());
}

#[test]
fn a_v1_ephemeral_is_not_hybrid() {
    // 32 bytes is the classic PkEncryption ephemeral key: the v1 path.
    assert!(!is_hybrid(32));
    assert!(is_hybrid(HYBRID_EPHEMERAL_LEN));
}

#[test]
fn x25519_public_key_matches_the_recovery_key() {
    let pk = x25519_public_key(&RECOVERY);
    assert_eq!(pk.to_bytes().len(), 32);
    assert_eq!(pk, x25519_public_key(&RECOVERY));
}

#[test]
fn an_old_v1_backup_blob_still_decrypts_with_the_hybrid_recovery_key() {
    use matrix_sdk_crypto::{
        store::types::BackupDecryptionKey,
        vodozemac::{base64_encode, pk_encryption::PkEncryption},
    };

    let decryption = BackupDecryptionKey::from_bytes(&RECOVERY);
    // The hybrid X25519 public key IS the v1 backup key, so auth_data written
    // by an old client still matches a recovery key that now also feeds ML-KEM.
    assert_eq!(
        decryption.megolm_v1_public_key().to_base64(),
        x25519_public_key(&RECOVERY).to_base64()
    );

    let public = decryption.megolm_v1_public_key().to_base64();
    let encryption = PkEncryption::from_key(
        matrix_sdk_crypto::vodozemac::Curve25519PublicKey::from_base64(&public).unwrap(),
    );
    let plaintext =
        br#"{"algorithm":"m.megolm.v1.aes-sha2","sender_key":"abc","session_key":"AQAAA..."}"#;
    let message = encryption.encrypt(plaintext).unwrap();

    let opened = decryption
        .decrypt_v1(
            &message.ephemeral_key.to_base64(),
            &base64_encode(&message.mac),
            &base64_encode(&message.ciphertext),
        )
        .unwrap();
    assert_eq!(opened.as_bytes(), plaintext);
}
