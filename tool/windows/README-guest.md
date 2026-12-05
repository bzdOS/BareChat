<!--
SPDX-FileCopyrightText: 2026-Present Contributors to BareChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Guest commands (Windows guest, run from the Linux host)

Repeated actions on the Windows guest are commands, not one-liners. Each prints
a single last line, `OK guest_x: ...` or `FAIL guest_x: <reason>`, and exits 0
or 1. They use the qemu guest agent only (through `guest_agent.py`).

Environment, no defaults on purpose:

- `BC_GUEST_DOMAIN` - libvirt domain of the guest (required).
- `BC_GUEST_RUN_AS` - `DOMAIN\user` logged on in session 1 (only `guest_launch`,
  or pass `--run-as`).
- `BC_GUEST_TMP` - guest scratch directory (default `E:\bc-guest\tmp`; session-1 scripts get TEMP/TMP = `E:\bc-guest\usertemp`).

Commands:

- `guest_push.py` - send only what differs, verify all by sha256 in the guest.
  `guest_push.py --repo GITDIR --rev origin/master --guest-dir C:\tree [--paths lib tool]`
  (tree read from git objects, prints the real commit sha) and/or
  `guest_push.py --core-store STORE --core-id ID --target x86_64-pc-windows-gnu --guest-store C:\store`.
- `guest_launch.py` - start the app in session 1, photograph the window, close
  it with WM_CLOSE: `guest_launch.py --exe C:\...\barechat.exe --frame shot.png [--wait 10] [--close]`.
  Refuses if another instance runs.
- `guest_crashes.py` - Application log 1000/1001 for an exe since a guest-clock
  time; the verdict counts crashed processes, not events (`FAIL guest_crashes:
  2 crashed processes (4 events) since ...`): `guest_crashes.py --since "2026-11-15 08:30:00" [--until "..."] [--exe barechat.exe]`.
- `guest_deps.py` - `dumpbin /dependents` over a build directory, FAIL on any
  dependency that is neither a Windows system DLL nor in the directory;
  `--pid N` also checks the modules a live process loaded:
  `guest_deps.py --dir C:\...\Release [--pid N]`.
- `guest_close_loop.py` - start the app N times in session 1 and close it with
  WM_CLOSE each time (waits for the process to be gone before every start, 60 s
  limit), then checks the crash log for the whole run; one line,
  `CLOSE-LOOP OK n=10 crashes=0 exe=... ver=...` or `CLOSE-LOOP FAIL iteration=K: ...`:
  `guest_close_loop.py --exe C:\...\barechat.exe --count 10 [--settle 10] [--run-as DOMAIN\user]`.
- `guest_build.py` - one command for an incremental Release build and zip of a
  revision in the guest: push tree and core (unchanged files are not rewritten,
  so their mtimes stay and nothing rebuilds for them), run `build.ps1
  -AllowUpToDate` in one permanent directory (`--guest-dir`, default
  `C:/bc-gb`), check the files (the revision's sha inside `data\app.so`; exe and
  `app.so` written after the start unless nothing changed, then the sha alone is
  the witness), then `package.ps1`. One `stage <name> started_at=<utc>
  seconds=<n>` line per stage (deliver, build, verify, package); last line
  `OK guest_build: sha=<12> exe=<path> sha256=<hex> zip=<path> zip_sha256=<hex>`.
  `--clean` forces a cold build with strict freshness; `--verify-only` checks the
  existing bundle against `--rev` without building. Guest paths use forward slashes:
  `guest_build.py --rev <sha|ref> --core-id ID`. Defaults: `--core-store /opt/barechat-core/store`, `--guest-store E:/bc-store`, `--webrtc-zip E:/bc-store/libwebrtc-win-x64-release.zip` (the zip lives in the guest store, not in a build directory).
  The libwebrtc zip is not in git: `--webrtc-zip` copies it into the tree when
  absent and checks the copy by sha256 (FAIL with a hint if it is nowhere).
  `build.ps1` gets `-WorkDir <guest-dir>` and runs through `guest_ps`, i.e.
  with `-ExecutionPolicy Bypass`.
- `guest_release.py` - `guest_build` arguments plus `--out DIR` (must not exist): builds, packages, reads the zip to the host (sha256 checked against the guest's), writes the zip, `ORIGIN.txt` and `BASE.txt` there; `OK guest_release: sha=<12> zip=<path> sha256=<hex>`.

## Repeat builds

- `guest_build.py` puts the zip in `.bundles/windows-release-latest` next to
  the shared git directory of `--repo`, so a run from a throwaway worktree
  still lands in the main checkout. `--host-dest` (same as `--publish-dir`)
  overrides it; use a scratch directory for measurements.
- When neither the core nor any tree file was pushed and `data/app.so` already
  carries the revision, the build stage is skipped (`stage preverify`, then
  `build skipped`); the revision check afterwards is unchanged. The flutter
  tool rewrites two tracked CMake files in the guest on every build, so each
  delivery re-pushes them and this path stays unused until the repository
  holds them in the rewritten form.
- `build.ps1` skips `flutter pub get` while the digest of the pubspecs and the
  lock matches the one stored after the last green run.
- Every build leaves `pubbuild_*.build-trace.txt` next to its log: the flutter
  `-v` output with the arrival time of each line.
- A guest agent that answers "not available for now" is asked again (5 tries).
