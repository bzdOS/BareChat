<!--
SPDX-FileCopyrightText: 2026-Present Contributors to BareChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Windows packaging and distribution

This document is the single reference for turning a Windows build of BareChat
into something a user can install. It covers what exists today, what is
deliberately not wired up yet, and why.

Read it alongside:

- [`windows/CMakeLists.txt`](CMakeLists.txt) — how the Rust core is built and where the DLL lands
- [`windows/installer/barechat.iss`](installer/barechat.iss) — the Inno Setup script
- `msix_config:` in [`../pubspec.yaml`](../pubspec.yaml) — MSIX metadata
- [`../tool/windows/build.ps1`](../tool/windows/build.ps1) — the one Windows build recipe (incremental, no `flutter clean`); in the guest it runs through `tool/windows/guest_build.py`

## Status at a glance

| Channel | State | Blocked on |
| --- | --- | --- |
| Plain zip | Ready to produce by hand | — |
| Inno Setup installer (`.exe`) | Script written, builds locally | Nothing technical; unsigned |
| MSIX (sideload) | Config written, self-signs | — |
| MSIX (Microsoft Store) | Not attempted | Store publisher account, Store-assigned identity |
| Scoop manifest | Not written | A stable public release URL |
| winget manifest | Not written | A stable public release URL + signed installer |
| CI job | **Does not exist** | See [CI](#ci) |
| Code signing | **No certificate** | See [Code signing](#code-signing) |

## Prerequisites for a Windows build machine

1. **Visual Studio 2022** with the *Desktop development with C++* workload
   (MSVC toolset + Windows SDK). Build Tools 2022 is enough — the full IDE is not
   required.
2. **Flutter 3.44.7** — the version pinned in [`../.tool_versions.yaml`](../.tool_versions.yaml).
   `flutter config --enable-windows-desktop` once.
3. **Rust stable** via [rustup](https://rustup.rs/), host triple
   `x86_64-pc-windows-msvc`.
4. **NASM** on `PATH` — `choco install nasm`. Required by vodozemac's assembly
   backend (pulled in transitively through `matrix-sdk-crypto`); without it the
   Rust build fails with an assembler-not-found error, not a Flutter error.

There is no separate `cargo build` step. `windows/CMakeLists.txt` declares a
`barechat_core_rust` custom target in `ALL`, so `flutter build windows` invokes
cargo itself, and an `install(FILES …)` rule copies `barechat_core.dll` next to
`barechat.exe` in the bundle directory.

## Building

```powershell
flutter pub get
flutter build windows --release
```

Output: `build\windows\x64\runner\Release\` — `barechat.exe`,
`barechat_core.dll`, `flutter_windows.dll`, every plugin DLL, and `data\`.
That whole directory is the app; it is relocatable and needs no installer to
run.

## Channel 1 — plain zip

The baseline, mirroring what the Linux release job already does with `tar.gz`.
Nothing to install, nothing to sign, works everywhere.

```powershell
$ver = (Select-String -Path pubspec.yaml -Pattern '^version:\s*(.+)\+').Matches.Groups[1].Value
Compress-Archive -Path build\windows\x64\runner\Release\* `
                 -DestinationPath "build\windows\BareChat-$ver-windows-x64.zip"
```

## Channel 2 — Inno Setup installer

[`installer/barechat.iss`](installer/barechat.iss) packages the same directory
into a conventional Windows installer: Start Menu entry, optional desktop
shortcut, Add/Remove Programs entry, uninstaller.

```powershell
choco install innosetup            # provides ISCC.exe
# The version is read from pubspec.yaml rather than written here: this file used
# to carry a literal, which is a second place to forget a bump. Run the check
# `bash tool/ci/check_version_consistency.sh` if you add a version somewhere.
$v = (Select-String pubspec.yaml -Pattern '^version:\s*([0-9]+\.[0-9]+\.[0-9]+)').Matches[0].Groups[1].Value
ISCC windows\installer\barechat.iss /DMyAppVersion=$v
# -> build\windows\installer\BareChat-Setup-$v.exe
```

Design decisions worth knowing before you change the script:

- **`AppId` is a fixed GUID and must never change.** Windows keys upgrade-in-place
  and Add/Remove Programs off it. A new GUID means every future version installs
  as a separate, unrelated app.
- **`PrivilegesRequired=lowest`** — per-user install, no UAC prompt. This is what
  most independently-distributed Windows chat apps do, and it keeps the installer
  usable on locked-down machines.
- **x64 only** (`ArchitecturesAllowed=x64compatible`). Flutter's Windows target
  is x64; arm64 Windows runs it under emulation.

## Channel 3 — MSIX

`msix_config:` in [`../pubspec.yaml`](../pubspec.yaml) drives the
[`msix`](https://pub.dev/packages/msix) package:

```powershell
dart run msix:create --release
```

With no `certificate_path` set, the package **self-signs**. A self-signed MSIX
can be installed only after its certificate is manually trusted on the target
machine, which makes it useful for internal testing and useless for public
distribution. Once a real certificate exists, pass it on the command line
rather than committing it:

```powershell
dart run msix:create --release `
  --certificate-path C:\path\to\cert.pfx `
  --certificate-password $env:CERT_PASSWORD
```

Store submission additionally requires a Partner Center publisher account, and
`identity_name` / `publisher` must match the values the Store assigns — the
current `im.barechat.BareChat` identity is a placeholder chosen for consistency
with the Android `applicationId`, not a Store-issued one.

## Channel 4 — Scoop and winget

Both are manifest-only channels: they do not host anything, they point at a
release asset by URL and verify its SHA-256.

- **Scoop** needs a JSON manifest (either in a personal bucket or submitted to
  `ScoopInstaller/Extras`) with `url`, `hash`, `bin`, and `shortcuts`. It can
  consume the plain zip directly, so it is the cheapest channel to add.
- **winget** needs a YAML manifest triple (version / installer / locale)
  submitted as a PR to `microsoft/winget-pkgs`. It accepts the Inno Setup
  installer, but the submission is reviewed and an unsigned installer draws
  SmartScreen warnings on install, so signing should land first.

Neither can be written until release assets live at stable, public URLs — i.e.
until the CI job below exists and has published at least one GitHub release.

## CI

**There is no Windows job.** [`../.github/workflows/release.yaml`](../.github/workflows/release.yaml)
defines `build_apk`, `build_linux`, and `deploy_playstore`;
[`../.github/workflows/build.yml`](../.github/workflows/build.yml) runs on
`ubuntu-latest` only. Windows builds have so far been produced by hand on a
Windows VM.

A `build_windows` job needs, in order:

1. `runs-on: windows-latest`
2. `subosito/flutter-action@v2` with `flutter-version-file: .tool_versions.yaml`
3. `dtolnay/rust-toolchain@stable`
4. `choco install nasm -y` (and add it to `PATH` for later steps)
5. `flutter pub get` then `flutter build windows --release`
6. Package: zip always; `ISCC` for the installer; `dart run msix:create` if a
   certificate secret is present
7. Upload the artifacts to the release, matching how `build_linux` uploads its
   `tar.gz`/`.deb`

Nothing about that is unusual — the reason it doesn't exist yet is simply that
nobody wrote it.

## Code signing

BareChat has **no code-signing certificate**. Consequences, stated plainly:

- Downloaded `.exe` installers trigger a SmartScreen "unrecognized app" warning,
  which users must click through.
- MSIX packages can only be self-signed, so they cannot be installed without
  first trusting the certificate by hand.
- winget submission is practical but unpleasant without a signature.

Options, cheapest first:

1. **[SignPath.io](https://signpath.io) free OSS subscription** — free certificate
   and signing service for qualifying open-source projects, integrated as a
   GitHub Actions step. Requires an application and review; the project must be
   genuinely public with a real repository URL.
2. **Azure Trusted Signing** — inexpensive per-month, but requires a verifiable
   legal identity (individual or organization) and a 3-year history requirement
   for individuals.
3. **A commercial OV/EV certificate** — works immediately, costs hundreds per
   year, and OV certificates still build SmartScreen reputation from zero.

Whichever is chosen, the certificate itself must live in GitHub Actions secrets
(or the signing service's own vault) and never in the repository — that is why
`msix_config:` in `pubspec.yaml` intentionally leaves `certificate_path` unset
and documents the CLI flags instead.

## Known branding inconsistency (resolved 2026-08-26)

The Windows target used to identify itself as FluffyChat in three places:

- the executable name, `fluffychat.exe` (the CMake target name)
- `windows/runner/Runner.rc` — `CompanyName "chat.fluffy"`, `ProductName "fluffychat"`,
  `FileDescription "fluffychat"`
- consequently, the properties dialog and some Task Manager columns

Every other platform uses `im.barechat` / BareChat. This was deliberately left
in place until the first public release became imminent, because fixing it
touches the CMake target name, the `.rc` resources, and every packaging
reference to `fluffychat.exe` at once, and renaming the executable breaks
upgrade paths for anyone who installed an earlier build.

That precondition (no public release yet, one now on the table per
`ROADMAP.md`'s D2) was met, and the rename landed: the CMake project/target is
now `barechat`, the window title is `BareChat`, `windows/runner/Runner.rc`
carries `CompanyName "im.barechat"` / `ProductName "barechat"` /
`FileDescription "barechat"` / `OriginalFilename "barechat.exe"`, and the
Inno Setup script (`windows/installer/barechat.iss`) now packages
`barechat.exe`. Build-verified on the `windows11` VM: a real
`flutter build windows --debug` produces
`build\windows\x64\runner\Debug\barechat.exe` (`VersionInfo` confirms
`CompanyName=im.barechat`, `ProductName=barechat`,
`OriginalFilename=barechat.exe`), which launches and shows a window titled
"BareChat" in its title bar. The `--release` config target name is identical
(`${BINARY_NAME}` from `windows/CMakeLists.txt`), so the same rename applies
there without a separate check. There is no compatibility shim for anyone who
installed a pre-rename build under the old name — none exists, since there has
been no public release.
