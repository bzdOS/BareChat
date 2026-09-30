# Vendored patch: matrix-sdk-crypto 0.18.0

BareChat carries a patched copy of `matrix-sdk-crypto` 0.18.0 because REQ-E2EE-026
needs to read whether an Olm session currently exists for a device, and the
crate exposes no public accessor for that fact.

## Origin

- Crate: `matrix-sdk-crypto` 0.18.0, `crates.io` registry
  (`registry+https://github.com/rust-lang/crates.io-index`), Apache-2.0
- Vendored from the local cargo registry cache
  (`~/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/matrix-sdk-crypto-0.18.0`),
  offline; no network involved.
- Only `src/store/mod.rs` differs from the registry copy; every other file is
  byte-identical.

## Why an upgrade is not an option

The 0.18 line is pinned project-wide (`matrix-sdk = "0.18"` pulls
`matrix-sdk-crypto` 0.18 transitively; the project also depends on it directly
for `OlmMachine`). The missing accessor is not a bug upstream would fix for us:
session existence is deliberately internal. The only public path to a session
read is `Store::get_sessions`, which is `pub(crate)`.

## The defect this serves

REQ-E2EE-026 (split out of REQ-E2EE-025): a second message sent to the same
still-unreachable device resolves `Ok(Sent)` — ordinary success — because the
`was_withheld_code_sent` latch REQ-E2EE-025's fix reads is sticky and never
resets, so the pre/post diff cannot re-detect the repeated failure. The only
live, non-stale discriminator between "device still unreachable" and "device
recovered" is whether an Olm session currently exists for the device in the
crypto store. This patch makes that read possible.

## The patch

One word: `Store::get_sessions` (`src/store/mod.rs:617`) goes from
`pub(crate)` to `pub`. No signature, behaviour, or visibility change beyond
that; the method is a pure store read with no side effects.

## Removing this override

`[patch.crates-io]` in `native/barechat_core/Cargo.toml` points at this
directory. If a future matrix-sdk-crypto release exposes session existence
publicly, delete the `[patch.crates-io]` entry and this directory together;
the registry copy will then be used unchanged.
