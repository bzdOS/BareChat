// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
//! Optional BareChat-only hybrid (Ed25519 + SLH-DSA) signature hook for the
//! vendored Matrix SDK.
//!
//! The SDK knows nothing about SLH-DSA or the BareChat seed; barechat_core
//! registers an implementation via [`set_hybrid_hook`]. With no hook
//! registered (upstream/Element builds and the vendor test suite) every
//! call-site is a no-op and foreign devices pass through untouched.

// START_HYBRID_HOOK
// purpose: Optional BareChat-only hybrid (Ed25519 + SLH-DSA) signature hook.
//   The vendored SDK knows nothing about SLH-DSA or the BareChat seed;
//   barechat_core registers an implementation. With no hook registered
//   (upstream/Element builds and every existing test) the call-sites are
//   no-ops and foreign devices pass through untouched.
// input: typed DeviceKeys at the outgoing-sign and incoming-verify points.
// output: the hook may attach hybrid fields to `unsigned`, or reject an
//   incoming BareChat-marked device via Err.
// sideEffects: none in the default no-op impl; the registered core impl does
//   pure signing/verification and the SLH seed never enters the vendor crate.

use std::sync::{Arc, OnceLock, RwLock};

use crate::types::DeviceKeys;

/// BareChat hybrid signature hook.
///
/// Every method has a default no-op / pass implementation so the vendored SDK
/// behaves exactly as upstream until barechat_core registers a hook.
pub trait HybridSigHook: Send + Sync {
    /// Called after the local [`DeviceKeys`] have been Ed25519-signed and
    /// before they are uploaded. The implementation attaches the hybrid
    /// verifying key, signature and the explicit BareChat marker into
    /// `unsigned`.
    fn on_device_keys_signed(&self, _device_keys: &mut DeviceKeys) -> Result<(), String> {
        Ok(())
    }

    /// Mandatory receive check for a queried device.
    ///
    /// Return `Ok(())` for a foreign/Element device (no BareChat marker) so it
    /// passes through untouched. Return `Err` when a BareChat-marked device has
    /// a missing or invalid hybrid signature: the receive path then rejects it
    /// instead of silently degrading it to a legacy Element device.
    fn verify_incoming_device(&self, _device_keys: &DeviceKeys) -> Result<(), String> {
        Ok(())
    }
}

static HYBRID_HOOK: OnceLock<RwLock<Option<Arc<dyn HybridSigHook>>>> = OnceLock::new();

fn slot() -> &'static RwLock<Option<Arc<dyn HybridSigHook>>> {
    HYBRID_HOOK.get_or_init(|| RwLock::new(None))
}

/// Register the BareChat hybrid hook. Called once by barechat_core once its
/// signer (backed by the separately stored seed) is initialised.
pub fn set_hybrid_hook(hook: Arc<dyn HybridSigHook>) {
    if let Ok(mut guard) = slot().write() {
        *guard = Some(hook);
    }
}

/// Remove a registered hook (tests / shutdown).
pub fn clear_hybrid_hook() {
    if let Ok(mut guard) = slot().write() {
        *guard = None;
    }
}

pub(crate) fn current() -> Option<Arc<dyn HybridSigHook>> {
    slot().read().ok().and_then(|guard| guard.clone())
}
// END_HYBRID_HOOK
