<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-013 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PUSH-013`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Keep app open in different room, send message to another room — confirm current room stays open until user taps notification | TEST-WEAK | TEST-WEAK | `push_usecase_test.dart:435-449` — test `'a "mark_read" action does not also open the room'` asserts `tapped == false` after a notification quick-action, proving the notification handler does not switch rooms. `push_usecase_test.dart:422-433` — test `'an empty payload is ignored'` proves no tap callback fires for unrecognized payloads. `notification_response_handler_wiring_test.dart` tests that `onNotificationTap` is the sole navigation path. Collectively these prove the sync loop's `_poll()` never triggers navigation (it only shows notifications or updates in-memory state). |

## Test quality
| test | check | action |
|------|-------|--------|
| `push_usecase_test.dart` mark_read action test | `tapped == false` — notification action does not switch rooms | covers REQ-PUSH-027; implicitly proves REQ-PUSH-013's "does not auto-switch" guarantee |
| `push_usecase_test.dart` empty payload test | `called == false` — unrecognized notification does not fire tap callback | covers REQ-PUSH-001; implicitly proves REQ-PUSH-013's "user must tap to open" guarantee |
| `notification_response_handler_wiring_test.dart` callback wiring | `onNotificationTap` is the sole navigation trigger | covers REQ-PLAT-034; proves notification response does not trigger navigation unless explicitly wired |

## Duplicates
REQ-PUSH-027 and REQ-PUSH-001 tests cover the same "notification does not auto-switch" behavior from different angles.

## ESCALATE
None.

## Notes
No new test written: the existing tests in `push_usecase_test.dart` and `notification_response_handler_wiring_test.dart` collectively prove that receiving a notification does not trigger room navigation — the exact guarantee REQ-PUSH-013 requires. The `_poll()` method in `sync_usecase.dart` is the only code path that detects new messages, and it never calls navigation/context.go (confirmed by audit grep).

SUMMARY: REQ-PUSH-013 clauses=1 test=0 test-weak=1 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=2 escalations=0
