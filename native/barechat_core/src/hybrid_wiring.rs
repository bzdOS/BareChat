// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_HYBRID_CORE_HOOK
// purpose: barechat_core implementation of the vendor HybridSigHook on top of
//   the in-lit hybrid_sig helpers. Attaches Ed25519+SLH-DSA device signatures
//   into device_keys `unsigned` and enforces mandatory verify for
//   BareChat-marked devices on receive.
// input: typed vendor DeviceKeys; the SLH signing key derived from the
//   BareChat-only seed (the seed never enters the vendor crate).
// output: unsigned marker/vk/sig on outgoing keys; Ok/Err on incoming verify.
// sideEffects: pure crypto + in-memory mutation of the unsigned map. The
//   persistent encrypted separate-mnemonic seed store and production init
//   registration are a later step; until then no global hook is registered and
//   no ephemeral hybrid identity is invented.

use std::sync::Arc;

use matrix_sdk_crypto::hybrid_hook::{HybridSigHook, set_hybrid_hook};
use matrix_sdk_crypto::types::DeviceKeys;
use serde_json::Value;
use slh_dsa::{Sha2_128s, SigningKey as SlhSigningKey};

use crate::hybrid_sig;

/// Explicit BareChat device marker. The receive-side mandatory policy is keyed
/// off this stable marker, NOT off the presence of the signature/vk fields:
/// stripping the signature must not silently turn a BareChat device into an
/// Element device.
pub const FIELD_DEVICE_MARKER: &str = "chat.barechat.device_v1";
const MARKER_VALUE: &str = "ed25519+slh-dsa-sha2-128s";

/// The barechat_core hook implementation holding the device hybrid signing key.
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
    fn signable_core(device_keys: &DeviceKeys) -> Result<Value, String> {
        let mut value = serde_json::to_value(device_keys)
            .map_err(|e| format!("hybrid device serialize: {e}"))?;
        if let Some(object) = value.as_object_mut() {
            object.remove("signatures");
            object.remove("unsigned");
        }
        Ok(value)
    }
}

impl HybridSigHook for CoreHybridHook {
    fn on_device_keys_signed(&self, device_keys: &mut DeviceKeys) -> Result<(), String> {
        let core = Self::signable_core(device_keys)?;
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
        let core = Self::signable_core(device_keys)?;
        hybrid_sig::verify_device_keys_hybrid(extra, &core)
    }
}
// END_HYBRID_CORE_HOOK
// END_HYBRID_CORE_HOOK

#[cfg(test)]
mod tests {
    use matrix_sdk_crypto::hybrid_hook::HybridSigHook;
    use matrix_sdk_crypto::types::DeviceKeys;

    use super::{CoreHybridHook, FIELD_DEVICE_MARKER};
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

    fn parse(json: serde_json::Value) -> DeviceKeys {
        serde_json::from_value(json).expect("device keys deserialize")
    }

    #[test]
    fn foreign_element_device_without_marker_passes_and_keeps_ed25519() {
        let dk = parse(signed_device_keys_json());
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
        let mut dk = parse(signed_device_keys_json());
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
        let mut dk = parse(signed_device_keys_json());
        let hook = CoreHybridHook::from_seed(&fixed_seed());
        hook.on_device_keys_signed(&mut dk).expect("hybrid attach");

        let mut tampered = dk.clone();
        tampered.device_id = ruma::device_id!("TAMPERED").to_owned();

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
        let mut dk = parse(signed_device_keys_json());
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
}
