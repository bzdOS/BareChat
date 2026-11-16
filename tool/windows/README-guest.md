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
- `BC_GUEST_TMP` - guest scratch directory (default `C:\Windows\Temp\bc-guest`).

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
- `guest_build.py` - one command for a Release build of a revision in the guest:
  push tree and core, empty the Release directory, run `build.ps1` with the
  revision's short sha as `BARECHAT_BUILD_ID`, then check the files (exe and
  `data\app.so` written after the start, the sha inside `app.so`); last line
  `OK guest_build: sha=<12> exe=<path> sha256=<hex>`. Guest paths use forward slashes:
  `guest_build.py --rev <sha|ref> --guest-dir C:/tree --core-store STORE --core-id ID --guest-store C:/store --webrtc-zip C:/store/libwebrtc-win-x64-release.zip`.
  The libwebrtc zip is not in git: `--webrtc-zip` copies it into the tree when
  absent and checks the copy by sha256 (FAIL with a hint if it is nowhere).
  `build.ps1` gets `-WorkDir <guest-dir>` and runs through `guest_ps`, i.e.
  with `-ExecutionPolicy Bypass`.
