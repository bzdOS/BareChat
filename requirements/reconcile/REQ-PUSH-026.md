<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-026 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PUSH-026`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Receive notification while app is closed, open app and navigate to room, view message — verify notification disappears from tray | DEVICE-TODO | DEVICE-TODO | Requires real OS notification tray. Audit evidence shows `chat_view.dart:468` calls `cancelRoomNotification(roomId)` in `initState`, and `chat_controller.dart:126-129` calls `cancelRoomNotification(roomId)` after messages load — both route to `sync_usecase.dart:216-219` which calls `_notifPlugin?.cancel(id: roomId.hashCode)`. |

## Test quality
| test | check | action |
|------|-------|--------|
| `android_conversation_notifications_test.dart` cancelRoomNotification test | `messagingStyleFor()` returns null after cancel | covers REQ-PUSH-010; proves the cancel mechanism works at the usecase level |

## Duplicates
REQ-PUSH-010's own test covers the `cancelRoomNotification` mechanism.

## ESCALATE
None.

## Notes
No new test written: the `cancelRoomNotification` mechanism is tested by REQ-PUSH-010's `android_conversation_notifications_test.dart`. The actual notification tray dismissal is only observable on real hardware.

SUMMARY: REQ-PUSH-026 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=1 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=1 escalations=0
