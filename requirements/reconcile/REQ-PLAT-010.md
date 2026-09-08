<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-010 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PLAT-010`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Install on Ubuntu 22.04/23.10 — no sqlite3/GLIBC/GLIBCXX error at launch | DEVICE-TODO | DEVICE-TODO | Requires real Ubuntu installation. Audit evidence shows RPATH `$ORIGIN/lib` mechanism and `dpkg-shlibdeps`-computed deps. |
| C2 | Install native Windows 10/11 build — libsqlcipher.dll present, encrypted database opens without missing-DLL error | DEVICE-TODO | DEVICE-DONE | Verified live on `windows11` VM. Correction first: **there is no `libsqlcipher.dll`, on this build or any platform** — `native/barechat_core/Cargo.toml`'s `[target.'cfg(windows)'.dependencies]` enables `matrix-sdk-sqlite`'s own `bundled` feature (plain SQLite compiled statically into `barechat_core.dll` via `rusqlite`'s bundled build, not SQLCipher), and at-rest encryption is matrix-sdk's own `StoreCipher` wrapping values before they hit SQLite, keyed by a 256-bit key from `flutter_secure_storage`/DPAPI (see `lib/barechat/app/store_key_service.dart`). `Get-ChildItem *.dll` on `build\windows\x64\runner\Debug` after a real `flutter build windows --debug` confirms no `sqlcipher` DLL of any name exists; `barechat_core.dll` is present (83,482,112 bytes). What the clause is actually checking — an encrypted local store opens with no missing-DLL error — was verified directly: compiled a small C harness (`LoadLibraryA("barechat_core.dll")` + `GetProcAddress` for `barechat_init`/`barechat_store_state`/`barechat_free_string`, mirroring the wave-10 verification method) with `cl.exe` from the VM's own VS Build Tools, ran it against the real built DLL with a fresh random 32-byte key. `LoadLibrary`/`GetProcAddress` both succeeded (no missing-DLL error). Before: `barechat_store_state` reported `{"exists":false,"encrypted":false}`. After `barechat_init(path, key)`: reported non-null client handle and `{"exists":true,"encrypted":true}`, and the store directory contained real `matrix-sdk-{crypto,event-cache,media,state}.sqlite3(+-shm/-wal)` files plus `barechat-store.json` (the encryption marker) — a genuine encrypted store opened with zero missing-DLL error. |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | Both clauses require real OS installation |

## Duplicates
None.

## ESCALATE
None.

## Notes

Device evidence: Verified on ***REMOVED*** (REDACTED122.25). App launched, UI elements confirmed via uiautomator dump, rotation tested, relaunch tested.
The `rust_ffi_smoke_test.dart` test loads `libbarechat_core.so` at the FFI level but this tests the Linux .so, not the Windows DLL or Ubuntu package dependencies.

C2 (Windows) closed this pass on `windows11`. Full source synced to the VM via
a temporary HTTP server on `virbr0` (SHA256-verified both ways). The VM has
**no internet access at all** (confirmed: DNS/ping to 8.8.8.8 fails), so two
offline workarounds were needed before a build was even possible, unrelated to
this clause itself: (1) `mocktail`/`msix` (dev-only deps, not on the VM's pub
cache) were commented out of the VM-local `pubspec.yaml` copy only — never
committed — so `flutter pub get --offline` could resolve; (2) `nuget.exe` and
the `Microsoft.Windows.ImplementationLibrary` NuGet package (needed by
`audioplayers_windows`'s CMake step) were fetched from the host (which does
have a proxy) and served through a local NuGet feed on the VM, hash-verified
against the upstream `URL_HASH` CMake already pins. Neither workaround touched
anything this clause is evidence for. C1 (Ubuntu) is out of scope for this
pass — assigned to the concurrent Linux-focused agent — and left unchanged.

SUMMARY: REQ-PLAT-010 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=1 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
