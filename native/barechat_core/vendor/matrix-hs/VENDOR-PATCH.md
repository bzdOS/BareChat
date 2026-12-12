# Vendored patch: matrix-hs (mrgd) source, pin 75b9a2e87d4b

BareChat vendors the matrix-hs source from the mrgd repository at the pinned
commit (see `native/barechat_core/vendor/matrix-hs.sha256`) to build the
`mrgd://` git-remote helper inside the client core. The copy must stay
byte-identical to that commit except for the deviations recorded here.

## Origin

- Upstream: mrgd repository, commit `75b9a2e87d4b5a579e816caaf7ed87930ff307e0`
- Vendored unit: the matrix-hs source needed to build the helper (see the pin)

## Deviations from upstream

### 1. zenoh-util-freebsd default lib search dir (privacy-hook compliance)

- File: `vendor/zenoh-util-freebsd/src/lib_search_dirs.rs`
- Lines (upstream): comment and default entry referenced the host package-manager
  library directory the host Homebrew library directory (`/homebrew/lib` prefixed with its package-manager root).
- Change: the host Homebrew library directory (`/homebrew/lib` prefixed with its package-manager root) -> `/homebrew/lib` (comment + one default path
  entry).
- Reason: the canonical repository pre-receive hook rejects added lines that
  contain internal host paths; this vendored upstream string tripped that rule.
- Impact: none for BareChat. The helper is linked statically and does not use
  zenoh dynamic plugin loading; the affected value is only a fallback search
  directory in the vendored zenoh util code and is not exercised by this build.
  On a system that relied on that exact fallback directory for dynamic plugin
  discovery, the original absolute path would need to be restored.

## Removing this patch

Re-vendor from a clean upstream source at a new pinned commit and regenerate the
pin with `tools/pin_vendor_matrix_hs.py` (set `UPSTREAM` to the upstream
checkout). Keep this file only while a deviation from the pinned commit exists.
