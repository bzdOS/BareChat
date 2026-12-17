// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_HYBRID_DEVICE_SIGNATURE
// purpose: Hybrid Ed25519+SLH-DSA device/master signature carried in
//   device_keys JSON unsigned/other (variant 1). BareChat↔BareChat only;
//   Element ignores unknown unsigned fields.
// input: canonical JSON bytes of the device-key/cross-signing payload and the
//   SLH-DSA signing key seed material.
// output: signature bytes / verification result.
// sideEffects: none (pure crypto helpers).

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine as _;
use slh_dsa::{Sha2_128s, Signature as SlhSignature, SigningKey as SlhSigningKey, VerifyingKey as SlhVerifyingKey};
use slh_dsa::signature::{Signer, Verifier};


/// Domain separation for BareChat hybrid device signatures (R1: separate
/// mnemonic/domain, isolated info string; not recovery/Olm/Megolm/backup).
pub const DOMAIN_DEVICE: &[u8] = b"barechat.hybrid-device-sig.v1";
/// Domain separation for BareChat hybrid master/cross-signing signatures.
pub const DOMAIN_MASTER: &[u8] = b"barechat.hybrid-master-sig.v1";

/// Field name carried in device_keys JSON unsigned/other.
pub const FIELD_HYBRID_SIG: &str = "chat.barechat.hybrid_sig_v1";
/// Field name for the hybrid verifying key.
pub const FIELD_HYBRID_VK: &str = "chat.barechat.hybrid_vk_v1";

fn payload(domain: &[u8], message: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(domain.len() + 1 + message.len());
    out.extend_from_slice(domain);
    out.push(0);
    out.extend_from_slice(message);
    out
}

/// Generate an SLH-DSA (Sha2_128s) keypair from a 48-byte deterministic seed
/// (sk_seed||sk_prf||pk_seed, 16 bytes each for 128s n=16).
pub fn keypair_from_seed(seed: &[u8; 48]) -> (SlhSigningKey<Sha2_128s>, SlhVerifyingKey<Sha2_128s>) {
    let sk = SlhSigningKey::<Sha2_128s>::slh_keygen_internal(&seed[0..16], &seed[16..32], &seed[32..48]);
    let vk = sk.as_ref().clone();
    (sk, vk)
}

/// Sign `message` under `domain` with SLH-DSA-SHA2-128s. Returns raw signature bytes.
pub fn sign(domain: &[u8], sk: &SlhSigningKey<Sha2_128s>, message: &[u8]) -> Vec<u8> {
    let msg = payload(domain, message);
    let sig: SlhSignature<Sha2_128s> = sk.sign(&msg);
    sig.to_bytes().as_slice().to_vec()
}

/// Verify an SLH-DSA-SHA2-128s signature over `message` under `domain`.
pub fn verify(domain: &[u8], vk: &SlhVerifyingKey<Sha2_128s>, message: &[u8], sig_bytes: &[u8]) -> Result<(), String> {
    let msg = payload(domain, message);
    if sig_bytes.len() != 7856 {
        return Err(format!("hybrid sig decode: bad length {} != 7856", sig_bytes.len()));
    }
    let sig = SlhSignature::<Sha2_128s>::try_from(sig_bytes).map_err(|e| format!("hybrid sig decode: {e}"))?;
    vk.verify(&msg, &sig).map_err(|e| format!("hybrid sig verify failed: {e}"))
}

/// Encode bytes as unpadded base64 for JSON transport.
pub fn b64(bytes: &[u8]) -> String {
    B64.encode(bytes)
}

/// Decode unpadded/standard base64 from JSON transport.
pub fn b64dec(s: &str) -> Result<Vec<u8>, String> {
    B64.decode(s).map_err(|e| format!("hybrid b64 decode: {e}"))
}

/// Verify a hybrid signature carried as (vk_b64, sig_b64) over `message` under
/// `domain`. Missing or broken data is an error (BareChat↔BareChat mandatory).
pub fn verify_b64(domain: &[u8], vk_b64: &str, sig_b64: &str, message: &[u8]) -> Result<(), String> {
    let vk_bytes = b64dec(vk_b64)?;
    let sig_bytes = b64dec(sig_b64)?;
    let vk = SlhVerifyingKey::<Sha2_128s>::try_from(vk_bytes.as_slice()).map_err(|e| format!("hybrid vk decode: {e}"))?;
    verify(domain, &vk, message, &sig_bytes)
}
// END_HYBRID_DEVICE_SIGNATURE

#[cfg(test)]
mod tests {
    use super::*;

    fn fixed_seed() -> [u8; 48] {
        let mut s = [0u8; 48];
        for (i, b) in s.iter_mut().enumerate() { *b = (i as u8).wrapping_mul(7).wrapping_add(3); }
        s
    }

    #[test]
    fn hybrid_device_signature_roundtrip() {
        let seed = fixed_seed();
        let (sk, vk) = keypair_from_seed(&seed);
        let msg = b"device-keys-canonical-payload";
        let sig = sign(DOMAIN_DEVICE, &sk, msg);
        assert_eq!(sig.len(), 7856, "Sha2_128s signature size");
        let vk_bytes = vk.to_bytes();
        assert_eq!(vk_bytes.as_slice().len(), 32, "Sha2_128s verifying key size");
        verify(DOMAIN_DEVICE, &vk, msg, &sig).expect("valid hybrid signature must verify");
    }

    #[test]
    fn hybrid_device_signature_tamper_is_rejected() {
        let seed = fixed_seed();
        let (sk, vk) = keypair_from_seed(&seed);
        let msg = b"device-keys-canonical-payload";
        let mut sig = sign(DOMAIN_DEVICE, &sk, msg);
        sig[0] ^= 0x01;
        let err = verify(DOMAIN_DEVICE, &vk, msg, &sig).expect_err("tampered hybrid signature must be rejected");
        assert!(err.contains("hybrid sig verify failed"), "tamper error must name verification failure: {err}");
        eprintln!("TAMPER_RED: {err}");
    }

    #[test]
    fn hybrid_master_signature_domain_separated() {
        let seed = fixed_seed();
        let (sk, vk) = keypair_from_seed(&seed);
        let msg = b"master-key-payload";
        let sig = sign(DOMAIN_MASTER, &sk, msg);
        verify(DOMAIN_MASTER, &vk, msg, &sig).expect("master domain verifies");
        let err = verify(DOMAIN_DEVICE, &vk, msg, &sig).expect_err("cross-domain must fail");
        assert!(err.contains("hybrid sig verify failed"));
    }
}

/// Attach hybrid signature fields to a JSON object map (unsigned/other).
pub fn attach_to_map(map: &mut serde_json::Map<String, serde_json::Value>, domain: &[u8], sk: &SlhSigningKey<Sha2_128s>, message: &[u8]) {
    let (sig, vk) = {
        let sig = sign(domain, sk, message);
        let vk = sk.as_ref().to_bytes();
        (sig, vk.as_slice().to_vec())
    };
    map.insert(FIELD_HYBRID_SIG.to_string(), serde_json::Value::String(b64(&sig)));
    map.insert(FIELD_HYBRID_VK.to_string(), serde_json::Value::String(b64(&vk)));
}

/// Verify hybrid signature fields from a JSON object map. Missing = error.
pub fn verify_from_map(map: &serde_json::Map<String, serde_json::Value>, domain: &[u8], message: &[u8]) -> Result<(), String> {
    let vk = map.get(FIELD_HYBRID_VK).and_then(|v| v.as_str()).ok_or_else(|| "hybrid sig missing: no verifying key".to_string())?;
    let sig = map.get(FIELD_HYBRID_SIG).and_then(|v| v.as_str()).ok_or_else(|| "hybrid sig missing: no signature".to_string())?;
    verify_b64(domain, vk, sig, message)
}

/// Canonical JSON bytes for signing a device_keys/master-key payload.
/// We sign the canonical JSON (serde_json::to_vec over the value) so the
/// signature binds to the payload content; callers pass the unsigned payload.
pub fn canonical_payload(value: &serde_json::Value) -> Result<Vec<u8>, String> {
    serde_json::to_vec(value).map_err(|e| format!("hybrid canonical json: {e}"))
}

/// Attach hybrid signature to a device_keys JSON object (variant 1: unsigned/other).
/// The signature is placed inside `unsigned` so it is not covered by Ed25519
/// (and Element ignores unknown unsigned fields). The signed message is the
/// canonical JSON of the payload WITHOUT the hybrid fields.
pub fn attach_device_keys_hybrid(unsigned: &mut serde_json::Map<String, serde_json::Value>, device_keys_payload: &serde_json::Value, sk: &SlhSigningKey<Sha2_128s>) -> Result<(), String> {
    let msg = canonical_payload(device_keys_payload)?;
    attach_to_map(unsigned, DOMAIN_DEVICE, sk, &msg);
    Ok(())
}

/// Verify hybrid signature from a device_keys JSON `unsigned` map (variant 1).
/// Mandatory for BareChat↔BareChat: missing or broken signature is an error.
pub fn verify_device_keys_hybrid(unsigned: &serde_json::Map<String, serde_json::Value>, device_keys_payload: &serde_json::Value) -> Result<(), String> {
    let msg = canonical_payload(device_keys_payload)?;
    verify_from_map(unsigned, DOMAIN_DEVICE, &msg)
}

/// Attach hybrid signature to a master cross-signing key JSON object (variant 1).
pub fn attach_master_key_hybrid(other: &mut serde_json::Map<String, serde_json::Value>, master_key_payload: &serde_json::Value, sk: &SlhSigningKey<Sha2_128s>) -> Result<(), String> {
    let msg = canonical_payload(master_key_payload)?;
    attach_to_map(other, DOMAIN_MASTER, sk, &msg);
    Ok(())
}

/// Verify hybrid signature from a master cross-signing key JSON map (variant 1).
/// Mandatory for BareChat↔BareChat: missing or broken signature is an error.
pub fn verify_master_key_hybrid(other: &serde_json::Map<String, serde_json::Value>, master_key_payload: &serde_json::Value) -> Result<(), String> {
    let msg = canonical_payload(master_key_payload)?;
    verify_from_map(other, DOMAIN_MASTER, &msg)
}

#[cfg(test)]
mod tests2 {
    use super::*;

    fn fixed_seed() -> [u8; 48] {
        let mut s = [0u8; 48];
        for (i, b) in s.iter_mut().enumerate() { *b = (i as u8).wrapping_mul(7).wrapping_add(3); }
        s
    }

    #[test]
    fn hybrid_device_signature_missing_is_rejected() {
        let map = serde_json::Map::new();
        let err = verify_from_map(&map, DOMAIN_DEVICE, b"payload").expect_err("missing hybrid signature must be rejected");
        assert!(err.contains("hybrid sig missing"), "missing error: {err}");
    }

    #[test]
    fn hybrid_device_signature_attach_verify_roundtrip() {
        let seed = fixed_seed();
        let (sk, _vk) = keypair_from_seed(&seed);
        let mut map = serde_json::Map::new();
        let msg = b"canonical-device-keys";
        attach_to_map(&mut map, DOMAIN_DEVICE, &sk, msg);
        verify_from_map(&map, DOMAIN_DEVICE, msg).expect("attached hybrid signature must verify");
    }

    #[test]
    fn hybrid_device_keys_json_roundtrip_and_tamper() {
        let seed = fixed_seed();
        let (sk, _vk) = keypair_from_seed(&seed);
        let payload = serde_json::json!({"user_id":"@a:hs","device_id":"DEV","keys":{"ed25519:DEV":"abc"}});
        let mut unsigned = serde_json::Map::new();
        attach_device_keys_hybrid(&mut unsigned, &payload, &sk).expect("attach");
        verify_device_keys_hybrid(&unsigned, &payload).expect("verify ok");
        // tamper payload -> must fail (signature binds to payload)
        let tampered = serde_json::json!({"user_id":"@a:hs","device_id":"DEV","keys":{"ed25519:DEV":"abc2"}});
        let err = verify_device_keys_hybrid(&unsigned, &tampered).expect_err("tampered payload must be rejected");
        assert!(err.contains("hybrid sig verify failed"), "tamper: {err}");
    }

    #[test]
    fn hybrid_master_key_json_missing_and_wrong_domain() {
        let seed = fixed_seed();
        let (sk, _vk) = keypair_from_seed(&seed);
        let payload = serde_json::json!({"user_id":"@a:hs","usage":["master"],"keys":{"ed25519:K":"xyz"}});
        let mut other = serde_json::Map::new();
        attach_master_key_hybrid(&mut other, &payload, &sk).expect("attach");
        verify_master_key_hybrid(&other, &payload).expect("verify ok");
        // missing
        let err = verify_master_key_hybrid(&serde_json::Map::new(), &payload).expect_err("missing must fail");
        assert!(err.contains("hybrid sig missing"));
        // device verifier must reject master-signed payload (domain separation)
        let err2 = verify_device_keys_hybrid(&other, &payload).expect_err("domain mismatch must fail");
        assert!(err2.contains("hybrid sig"));
    }
}

