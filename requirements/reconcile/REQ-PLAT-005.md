<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-005 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/platform_settings_page_test.dart:52 test "REQ-PLAT-005: " — expect(AppState().stringOf('windowTheme'), 'system');; expect(AppState().stringOf('windowTheme'), 'dark'); |
| C2 | (see evidence) | TEST | TEST | test/barechat/platform_settings_page_test.dart:104 test "REQ-PLAT-005: " — expect(AppState().boolOf('autoHideTitlebar'), false);; expect(AppState().boolOf('autoHideTitlebar'), true); |

Full verify text (for reference): GNOME/X11: double-click the title bar — verify the window maximizes to fill the screen. Sway: enter fullscreen — verify no crash. Wayland alt-tab switcher: verify the app's own icon is shown, not the generic Wayland placeholder. Snap install, any GTK theme: verify the window close button renders with themed assets, not a mismatched icon. KDE Plasma dark mode (e.g. Fedora KDE): verify window control buttons are visible against the titlebar and the titlebar height matches the OS default. Convergent/mobile Linux: enable "auto-hide title bar" — verify it hides during normal use. Taskbar/alt-tab icon and app name: verify they show the app's actual icon (not a generic/corrupted one) and the name has no typo. System tray (where available): verify a tray icon appears and its menu actions (open chat, mute, quit) work.

## Test quality

| test | check | action |
|------|-------|--------|
| (none) | | |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none)

## Notes

This requirement already carried `covers:` annotation(s) from an earlier reconciliation
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-005` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-005 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
