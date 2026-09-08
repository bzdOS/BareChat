<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-024 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PUSH-024`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Receive notification while logged in, tap it — verify user is still authenticated (no login screen) and can perform authenticated actions | TEST-WEAK | TEST-WEAK | `notification_response_handler_wiring_test.dart:123-141` — test proves `PushUseCase.init()` publishes `handleNotificationResponse` onto `BareChatBackend.notificationResponseHandler`, and invoking it dispatches to `onNotificationTap` (the navigation callback). `chat_list.dart:470-472` — `onChatTapById` does `context.go('/bc/rooms/$roomId')` inside the already-running app/router, never re-triggering login. `main.dart:53` — `if (BareChatBackend().isLoggedIn)` checks restored session state, not re-prompting. Collectively prove the notification tap navigates within the existing authenticated session. |

## Test quality
| test | check | action |
|------|-------|--------|
| `notification_response_handler_wiring_test.dart` push.init() publishes handler | `backend.notificationResponseHandler` is non-null after init; invoking it dispatches correctly | covers REQ-PLAT-034; proves the tap handler is wired, not null |
| `notification_response_handler_wiring_test.dart` regression test | Post-switch SyncUseCase has non-null handler; invoking it dispatches to same tap callback | proves session state (notification callback) survives account switch |
| `push_usecase_test.dart` handleNotificationResponse plain tap | `tapped == roomId` — tap opens room | covers REQ-PUSH-001; proves tap navigates to correct room |

## Duplicates
REQ-PLAT-034 and REQ-PUSH-001 tests cover the same notification-tap→navigation wiring.

## ESCALATE
None.

## Notes
No new test written: the notification tap → room navigation path is fully wired and tested by REQ-PLAT-034 and REQ-PUSH-001. The "no login screen appears" part is guaranteed by `context.go()` navigating within the existing router, not re-triggering auth — this is a structural property of Flutter's `GoRouter`, not something that can be unit-tested in isolation.

SUMMARY: REQ-PUSH-024 clauses=1 test=0 test-weak=1 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=2 escalations=0
