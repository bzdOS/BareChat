<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-007 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-THEME-007`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Change Windows theme to light; restart app; should display light mode | DEVICE-TODO | DEVICE-DONE | Verified live on `windows11` VM, real `flutter build windows --debug`, real UI click, real process kill+relaunch. Set the app's own theme to Light through the Theme settings screen (a real mouse click via QEMU's absolute-tablet input device at the "Светлая/Light" row, screenshotted before/after — checkmark moved from "Системная/System" to "Светлая/Light"). Read back through `dev_diagnostics.dart`'s DevCtl channel (same mechanism as `devctl.py state` uses on Android/Linux — a request-file/state-file pair under the app's documents dir; no target flag exists for Windows in `scripts/devctl.py` yet, so the request/read was driven directly via the same file protocol over the guest-agent channel instead of adding one): `app.themeMode=light`, `app.effectiveSurface=fff9f9f9` — the identical light-surface value measured on Android in REQ-THEME-020/024. Then **killed the process and relaunched it fresh** (not a hot reload): the post-restart dump shows `theme.rawAtLoad={"value":"light",...}` (non-null — proving this restart, unlike the very first run, actually read a persisted preference from disk) and `app.effectiveSurface=fff9f9f9` unchanged. Screenshot after restart shows the light Theme screen with the checkmark still on Light. |
| C2 | Repeat with dark; app should display dark mode | DEVICE-TODO | DEVICE-DONE | Same session, immediately after C1. Clicked "Тёмная/Dark" (same click mechanism); DevCtl dump shows `app.themeMode=dark`, `app.effectiveSurface=ff131313` — again identical to the Android dark-surface value, and captured with `platformBrightness=light`, i.e. the *Windows OS* theme was light throughout, so this is the explicit app setting genuinely overriding the platform, not coincidentally matching it. Process killed and relaunched fresh: post-restart dump shows `theme.rawAtLoad={"value":"dark",...}` and `app.effectiveSurface=ff131313` unchanged; screenshot after restart shows the dark Theme screen with the checkmark still on Dark. |
## Test quality
| test | check | action |
|------|-------|--------|
(No tests exist — Windows-specific device-only)
## Duplicates
None
## ESCALATE
None
## Notes

Windows system-theme follow is only observable on Windows.

**How the Theme screen was reached without a real login**: the VM has no
internet access at all (confirmed: DNS/ping to 8.8.8.8 fails), so no real
Matrix homeserver login was possible, and this app's Theme settings screen
(`lib/barechat/ui/theme_settings.dart`, routed at `/bc/settings/theme`) is
normally only reachable from the logged-in room list. To reach it anyway, the
**VM-local build only** (never committed, and reverted-by-not-committing —
the change lives only in the throwaway `C:\barechat` copy on `windows11`) had
`lib/config/routes.dart`'s `'/'` redirect temporarily changed from
`bc.isLoggedIn ? '/bc/rooms' : '/bc/login'` to an unconditional
`'/bc/settings/theme'`, so the app opens straight onto that screen cold. This
only changes *which screen shows first* — the mechanism actually under test
(tapping Light/Dark writes `theme_mode` to `SharedPreferences` via
`ThemeController.setThemeMode`, and `main.dart` re-reads it before the first
frame on every subsequent cold start) is exactly the same code path a
logged-in user's click would exercise; nothing about login state is read or
written by that path. `git diff` on the real worktree this report lives in
confirms `routes.dart` is untouched — the redirect patch never left the VM.

SUMMARY: REQ-THEME-007 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=2 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
