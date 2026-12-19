// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_HYBRID_CORE_HOOK
// purpose: barechat_core implementation of the vendor HybridSigHook on top of
//   the in-lit hybrid_sig helpers. Attaches Ed25519+SLH-DSA device signatures
//   into device_keys `unsigned`, records the master cross-signing hybrid
//   signature in the key's `signatures` map, and enforces mandatory verify for
//   BareChat-marked devices on receive.
// input: typed vendor DeviceKeys / CrossSigningKey; the SLH signing key derived
//   from the BareChat-only seed (the seed never enters the vendor crate).
// output: unsigned marker/vk/sig on outgoing device keys; a BareChat signature
//   entry on outgoing master keys; Ok/Err on incoming verify.
// sideEffects: pure crypto + in-memory mutation of the unsigned/signatures
//   maps. The persistent encrypted separate-mnemonic seed store lives in
//   hybrid_seed.rs; production init registration is a later step.

use std::sync::Arc;

use matrix_sdk_crypto::hybrid_hook::{HybridSigHook, set_hybrid_hook};
use matrix_sdk_crypto::types::{CrossSigningKey, DeviceKeys};
use ruma_common::{DeviceId, DeviceKeyAlgorithm, DeviceKeyId};
use serde_json::Value;
use slh_dsa::{Sha2_128s, SigningKey as SlhSigningKey};

use crate::hybrid_sig;

/// Explicit BareChat device marker. The receive-side mandatory policy is keyed
/// off this stable marker, NOT off the presence of the signature/vk fields:
/// stripping the signature must not silently turn a BareChat device into an
/// Element device.
pub const FIELD_DEVICE_MARKER: &str = "chat.barechat.device_v1";
const MARKER_VALUE: &str = "ed25519+slh-dsa-sha2-128s";

/// Key-id algorithm of the hybrid master-key entry in the `signatures` map.
/// Element only looks up `ed25519:<device>`, so an unknown algorithm is
/// ignored there while BareChat finds it by this name.
pub const MASTER_SIG_ALGORITHM: &str = "chat.barechat.slh_dsa_v1";
/// Version tag of the encoded master signature value: `v1:<vk>:<sig>`.
const MASTER_SIG_PREFIX: &str = "v1";

/// The barechat_core hook implementation holding the hybrid signing key.
pub struct CoreHybridHook {
    sk: SlhSigningKey<Sha2_128s>,
}

impl CoreHybridHook {
    /// Build a hook from a 48-byte SLH-DSA seed (sk_seed||sk_prf||pk_seed).
    pub fn from_seed(seed: &[u8; 48]) -> Self {
        let (sk, _vk) = hybrid_sig::keypair_from_seed(seed);
        Self { sk }
    }

    /// Register this hook as the process-wide vendor hook. Production init
    /// calls this once the separate BareChat mnemonic/seed is available from
    /// the encrypted core store; until then no hook is registered.
    #[allow(dead_code)] // registration seam; activated with the encrypted seed store
    pub fn register_with_seed(seed: &[u8; 48]) {
        let hook = Arc::new(Self::from_seed(seed));
        set_hybrid_hook(hook);
    }

    /// Canonical signable core of a DeviceKeys: the same region Ed25519 signs
    /// (canonical JSON excluding `signatures` and `unsigned`). The hybrid
    /// signature binds to this stable identity core; the unsigned
    /// marker/vk/sig are carried outside it.
    fn device_payload(device_keys: &DeviceKeys) -> Result<Value, String> {
        let mut value = serde_json::to_value(device_keys)
            .map_err(|e| format!("hybrid device serialize: {e}"))?;
        if let Some(object) = value.as_object_mut() {
            object.remove("signatures");
            object.remove("unsigned");
        }
        Ok(value)
    }

    /// Canonical signable core of a CrossSigningKey: everything Ed25519 signs,
    /// which by the spec excludes `signatures`.
    fn master_payload(cross_signing_key: &CrossSigningKey) -> Result<Value, String> {
        let mut value = serde_json::to_value(cross_signing_key)
            .map_err(|e| format!("hybrid master serialize: {e}"))?;
        if let Some(object) = value.as_object_mut() {
            object.remove("signatures");
        }
        Ok(value)
    }
}

impl HybridSigHook for CoreHybridHook {
    fn on_device_keys_signed(&self, device_keys: &mut DeviceKeys) -> Result<(), String> {
        let core = Self::device_payload(device_keys)?;
        let extra = device_keys.unsigned.extra_fields_mut();

        extra.insert(
            FIELD_DEVICE_MARKER.to_string(),
            Value::String(MARKER_VALUE.to_string()),
        );

        hybrid_sig::attach_device_keys_hybrid(extra, &core, &self.sk)?;
        Ok(())
    }

    fn verify_incoming_device(&self, device_keys: &DeviceKeys) -> Result<(), String> {
        let extra = device_keys.unsigned.extra_fields();

        // No explicit BareChat marker: this is a foreign/Element (or legacy)
        // device. Pass through untouched; unknown unsigned fields are kept by
        // deserialization and are never enforced.
        if !extra.contains_key(FIELD_DEVICE_MARKER) {
            return Ok(());
        }

        // Marked BareChat device: hybrid vk+sig are mandatory. Missing fields
        // (e.g. a stripped signature) or an invalid signature are hard errors,
        // never a silent downgrade to Element.
        let core = Self::device_payload(device_keys)?;
        hybrid_sig::verify_device_keys_hybrid(extra, &core)
    }

    fn on_master_key_signed(
        &self,
        cross_signing_key: &mut CrossSigningKey,
        device_id: &DeviceId,
    ) -> Result<(), String> {
        let payload = Self::master_payload(cross_signing_key)?;
        let message = hybrid_sig::canonical_payload(&payload)?;
        let signature = hybrid_sig::sign(hybrid_sig::DOMAIN_MASTER, &self.sk, &message);
        let verifying_key = self.sk.as_ref().to_bytes();
        let encoded = format!(
            "{MASTER_SIG_PREFIX}:{}:{}",
            hybrid_sig::b64(verifying_key.as_slice()),
            hybrid_sig::b64(&signature),
        );

        cross_signing_key.signatures.add_signature(
            cross_signing_key.user_id.clone(),
            DeviceKeyId::from_parts(DeviceKeyAlgorithm::from(MASTER_SIG_ALGORITHM), device_id),
            matrix_sdk_crypto::types::Signature::Other(encoded),
        );

        Ok(())
    }

    fn verify_incoming_master(&self, cross_signing_key: &CrossSigningKey) -> Result<(), String> {
        let payload = Self::master_payload(cross_signing_key)?;
        let message = hybrid_sig::canonical_payload(&payload)?;

        let Some(entries) = cross_signing_key.signatures.get(&cross_signing_key.user_id) else {
            // Element/foreign master key: no signatures at all.
            return Ok(());
        };

        let hybrid_entries: Vec<String> = entries
            .iter()
            .filter(|(key_id, _)| key_id.algorithm() == DeviceKeyAlgorithm::from(MASTER_SIG_ALGORITHM))
            .filter_map(|(_, signature)| signature.as_ref().ok())
            .map(|signature| signature.to_base64())
            .collect();

        // No BareChat entry: foreign/Element master key, pass untouched.
        if hybrid_entries.is_empty() {
            return Ok(());
        }

        // Every BareChat entry present must verify: a broken one is an error,
        // never a silent downgrade.
        for encoded in &hybrid_entries {
            let (vk, sig) = parse_master_signature(encoded)?;
            hybrid_sig::verify_b64(hybrid_sig::DOMAIN_MASTER, vk, sig, &message)?;
        }
        Ok(())
    }
}

/// Split a `v1:<vk>:<sig>` master signature entry.
fn parse_master_signature(encoded: &str) -> Result<(&str, &str), String> {
    let mut parts = encoded.splitn(3, ':');
    match (parts.next(), parts.next(), parts.next()) {
        (Some(MASTER_SIG_PREFIX), Some(vk), Some(sig)) => Ok((vk, sig)),
        _ => Err(format!("hybrid master sig: unsupported encoding {encoded:?}")),
    }
}
// END_HYBRID_CORE_HOOK

#[cfg(test)]
mod tests {
    use matrix_sdk_crypto::hybrid_hook::HybridSigHook;
    use matrix_sdk_crypto::types::{CrossSigningKey, DeviceKeys};
    use ruma_common::{DeviceKeyAlgorithm, DeviceKeyId, device_id};

    use super::{CoreHybridHook, FIELD_DEVICE_MARKER, MASTER_SIG_ALGORITHM};
    use crate::hybrid_sig::{FIELD_HYBRID_SIG, FIELD_HYBRID_VK};

    fn fixed_seed() -> [u8; 48] {
        let mut s = [0u8; 48];
        for (i, b) in s.iter_mut().enumerate() {
            *b = (i as u8).wrapping_mul(7).wrapping_add(3);
        }
        s
    }

    // A valid Ed25519-signed DeviceKeys fixture (matrix-sdk-crypto 0.18
    // device_keys unit-test vector). unsigned is NOT covered by Ed25519, so an
    // extra unknown field is preserved and the classic signature stays valid.
    fn signed_device_keys_json() -> serde_json::Value {
        serde_json::json!({
            "algorithms": [
                "m.olm.v1.curve25519-aes-sha2",
                "m.megolm.v1.aes-sha2"
            ],
            "device_id": "BNYQQWUMXO",
            "user_id": "@example:localhost",
            "keys": {
                "curve25519:BNYQQWUMXO": "xfgbLIC5WAl1OIkpOzoxpCe8FsRDT6nch7NQsOb15nc",
                "ed25519:BNYQQWUMXO": "2/5LWJMow5zhJqakV88SIc7q/1pa8fmkfgAzx72w9G4"
            },
            "signatures": {
                "@example:localhost": {
                    "ed25519:BNYQQWUMXO": "kTwMrbsLJJM/uFGOj/oqlCaRuw7i9p/6eGrTlXjo8UJMCFAetoyWzoMcF35vSe4S6FTx8RJmqX6rM7ep53MHDQ"
                }
            },
            "unsigned": {
                "device_display_name": "Alice's mobile phone",
                "com.example.unknown_field": "element-compat-unknown-unsigned"
            }
        })
    }

    // A master key as Element would publish it: one ed25519 key and a device
    // signature, plus an unknown signature algorithm that must survive.
    fn master_key_json() -> serde_json::Value {
        serde_json::json!({
            "user_id": "@example:localhost",
            "usage": ["master"],
            "keys": {
                "ed25519:master_key": "2/5LWJMow5zhJqakV88SIc7q/1pa8fmkfgAzx72w9G4"
            },
            "signatures": {
                "@example:localhost": {
                    "ed25519:BNYQQWUMXO": "kTwMrbsLJJM/uFGOj/oqlCaRuw7i9p/6eGrTlXjo8UJMCFAetoyWzoMcF35vSe4S6FTx8RJmqX6rM7ep53MHDQ",
                    "com.example.unknown_algo:somekey": "element-compat-unknown-signature"
                }
            }
        })
    }

    fn parse_device(json: serde_json::Value) -> DeviceKeys {
        serde_json::from_value(json).expect("device keys deserialize")
    }

    fn parse_master(json: serde_json::Value) -> CrossSigningKey {
        serde_json::from_value(json).expect("master key deserialize")
    }

    #[test]
    fn foreign_element_device_without_marker_passes_and_keeps_ed25519() {
        let dk = parse_device(signed_device_keys_json());
        dk.check_self_signature()
            .expect("classic Ed25519 self-signature must verify");
        assert!(
            dk.unsigned.extra_fields().contains_key("com.example.unknown_field"),
            "unknown unsigned field must be preserved through deserialization"
        );

        let hook = CoreHybridHook::from_seed(&fixed_seed());
        hook.verify_incoming_device(&dk)
            .expect("foreign/Element device without a BareChat marker passes untouched");
    }

    #[test]
    fn barechat_device_attach_verify_roundtrip_and_ed25519_unaffected() {
        let mut dk = parse_device(signed_device_keys_json());
        let hook = CoreHybridHook::from_seed(&fixed_seed());

        hook.on_device_keys_signed(&mut dk).expect("hybrid attach");

        let extra = dk.unsigned.extra_fields();
        assert!(extra.contains_key(FIELD_DEVICE_MARKER), "marker attached");
        assert!(extra.contains_key(FIELD_HYBRID_VK), "hybrid vk attached");
        assert!(extra.contains_key(FIELD_HYBRID_SIG), "hybrid sig attached");

        // Adding hybrid fields into unsigned must not change Ed25519 coverage:
        // unsigned is excluded from canonical JSON, so Element/classic verify.
        dk.check_self_signature()
            .expect("Ed25519 self-signature still valid after hybrid unsigned attach");

        hook.verify_incoming_device(&dk)
            .expect("attached BareChat device hybrid signature verifies");
    }

    #[test]
    fn barechat_device_tampered_core_is_rejected_with_exact_string() {
        let mut dk = parse_device(signed_device_keys_json());
        let hook = CoreHybridHook::from_seed(&fixed_seed());
        hook.on_device_keys_signed(&mut dk).expect("hybrid attach");

        let mut tampered = dk.clone();
        tampered.device_id = device_id!("TAMPERED").to_owned();

        let err = hook
            .verify_incoming_device(&tampered)
            .expect_err("tampered device identity must fail hybrid verification");
        assert!(
            err.contains("hybrid sig verify failed"),
            "tamper error must be the verification-failure string, got: {err}"
        );
        eprintln!("TAMPER_RED: {err}");
    }

    #[test]
    fn barechat_device_stripped_signature_fails_closed_not_downgrade() {
        let mut dk = parse_device(signed_device_keys_json());
        let hook = CoreHybridHook::from_seed(&fixed_seed());
        hook.on_device_keys_signed(&mut dk).expect("hybrid attach");

        // A relay/server strips the large hybrid signature but leaves the
        // explicit BareChat marker (and vk). This must NOT silently pass as an
        // Element device: marker present means BareChat, hybrid is mandatory.
        let mut stripped = dk.clone();
        stripped.unsigned.extra_fields_mut().remove(FIELD_HYBRID_SIG);

        let err = hook
            .verify_incoming_device(&stripped)
            .expect_err("marked BareChat device with stripped sig must be rejected, not downgraded");
        assert!(
            err.contains("hybrid sig missing"),
            "stripped signature must be a hard missing-signature error, got: {err}"
        );
    }

    #[test]
    fn foreign_element_master_key_without_barechat_entry_passes_unknown_signature_kept() {
        let master = parse_master(master_key_json());
        assert!(
            master.signatures.get(&master.user_id).expect("signatures map").contains_key(
                &DeviceKeyId::from_parts(
                    DeviceKeyAlgorithm::from("com.example.unknown_algo"),
                    device_id!("somekey")
                )
            ),
            "unknown signature algorithm must be preserved through deserialization"
        );

        let hook = CoreHybridHook::from_seed(&fixed_seed());
        hook.verify_incoming_master(&master)
            .expect("foreign/Element master key without a BareChat entry passes untouched");

        // Serialization roundtrip keeps the unknown entry for Element.
        let json = serde_json::to_value(&master).expect("serialize");
        assert!(
            json["signatures"]["@example:localhost"]["com.example.unknown_algo:somekey"]
                == "element-compat-unknown-signature"
        );
    }

    #[test]
    fn barechat_master_attach_verify_roundtrip_and_ed25519_entry_kept() {
        let mut master = parse_master(master_key_json());
        let hook = CoreHybridHook::from_seed(&fixed_seed());

        hook.on_master_key_signed(&mut master, device_id!("BNYQQWUMXO"))
            .expect("hybrid master attach");

        let entries = master.signatures.get(&master.user_id).expect("signatures map");
        assert!(
            entries.keys().any(|k| k.algorithm() == DeviceKeyAlgorithm::from(MASTER_SIG_ALGORITHM)),
            "BareChat master signature entry attached"
        );
        assert!(
            entries.keys().any(|k| k.algorithm() == DeviceKeyAlgorithm::Ed25519),
            "classic Ed25519 device signature stays in the map"
        );

        hook.verify_incoming_master(&master).expect("attached BareChat master signature verifies");
    }

    #[test]
    fn barechat_master_tampered_key_is_rejected_with_exact_string() {
        let mut master = parse_master(master_key_json());
        let hook = CoreHybridHook::from_seed(&fixed_seed());
        hook.on_master_key_signed(&mut master, device_id!("BNYQQWUMXO"))
            .expect("hybrid master attach");

        let mut tampered = master.clone();
        tampered.usage = vec![ruma_common::encryption::KeyUsage::SelfSigning];

        let err = hook
            .verify_incoming_master(&tampered)
            .expect_err("tampered master key must fail hybrid verification");
        assert!(
            err.contains("hybrid sig verify failed"),
            "tamper error must be the verification-failure string, got: {err}"
        );
        eprintln!("TAMPER_RED: {err}");
    }

    #[test]
    fn barechat_master_broken_entry_is_rejected_not_downgraded() {
        let mut master = parse_master(master_key_json());
        let hook = CoreHybridHook::from_seed(&fixed_seed());
        hook.on_master_key_signed(&mut master, device_id!("BNYQQWUMXO"))
            .expect("hybrid master attach");

        let mut broken = master.clone();
        if let Some(entries) = broken.signatures.get(&broken.user_id).cloned() {
            broken.signatures.clear();
            for (key_id, signature) in entries {
                if key_id.algorithm() == DeviceKeyAlgorithm::from(MASTER_SIG_ALGORITHM) {
                    broken.signatures.add_signature(
                        broken.user_id.clone(),
                        key_id,
                        matrix_sdk_crypto::types::Signature::Other("v1:notbase64:notbase64".to_string()),
                    );
                } else if let Some(ed) = signature.as_ref().ok().and_then(|s| s.ed25519()) {
                    broken.signatures.add_signature(
                        broken.user_id.clone(),
                        key_id,
                        ed,
                    );
                }
            }
        }

        let err = hook
            .verify_incoming_master(&broken)
            .expect_err("broken BareChat master entry must be rejected, not downgraded");
        assert!(
            err.contains("hybrid"),
            "broken entry must be a hybrid error, got: {err}"
        );
    }
}
