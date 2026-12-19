# Vendored patch: matrix-sdk-sqlite 0.21.0

BareChat carries a vendored copy of `matrix-sdk-sqlite` 0.21.0 (bumped from 0.18.0).

## Origin
- Crate: `matrix-sdk-sqlite` 0.21.0, crates.io, Apache-2.0. Vendored from local cargo registry cache, offline.

## Patches
No BareChat-specific logic patches required for this bump. Vendored to pin the exact source alongside patched matrix-sdk/matrix-sdk-crypto 0.21.0 and to keep path overrides coherent.

## libolm-compat
0.21 dropped vodozemac `libolm-compat` (not used by this crate directly).

## Removing this override
Delete `[patch.crates-io]` entry and this directory when no local patch is needed.
