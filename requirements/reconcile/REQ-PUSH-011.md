<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-011 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: vague
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PUSH-011`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Configure notification settings in Flatpak or another install method, send a test message, verify settings are applied | DEVICE-TODO | DEVICE-TODO | Requires real Flatpak runtime. Audit evidence shows `SharedPreferences` is platform-agnostic (no install-method branching) and per-room mute modes persist through matrix-rust-sdk's `NotificationSettings`. Checked this pass whether the "or another install method" half is any easier on this host's plain (non-Flatpak) Linux build: it is not. `flutter_local_notifications` on Linux delivers via the D-Bus `org.freedesktop.Notifications` service; this session's D-Bus (`dbus-send --session ... ListNames`) has no such service registered, and no notification daemon binary (`dunst`, `notification-daemon`, `xfce4-notifyd`) is installed on this host at all. So a real notification cannot be observed to "arrive" on this environment regardless of install method — the blocker is the missing notification-daemon infrastructure, not specifically Flatpak. Stays DEVICE-TODO for both halves of the clause. |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | Flatpak notification configuration is only observable in Flatpak runtime |

## Duplicates
None.

## ESCALATE
None.

## Notes
The verify text is vague ("Flatpak or another install method") — the audit correctly identifies that `SharedPreferences` has no install-method branching, so the persistence mechanism is inherently cross-platform. The actual verification requires a real Flatpak session.

SUMMARY: REQ-PUSH-011 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=1 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
