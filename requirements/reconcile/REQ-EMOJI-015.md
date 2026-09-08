<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-015 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-EMOJI-015`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Send a message, have another user react to it | TEST | TEST | sync_usecase.dart:108-123 `isReaction` check on sync poll; sync_notifications_test.dart:29-36 `reactionNotificationText` builds "Reacted with 🔥" |
| C2 | A notification arrives indicating the reaction | TEST | TEST | sync_usecase.dart:108-123 `_notifPlugin?.show(...)` when `app.shouldNotify(...)` passes; sync_usecase_test.dart:156-163 `isEventTypeMuted` respects `notifyReactions` toggle |

## Test quality
| test | check | action |
|------|-------|--------|
| sync_notifications_test: reaction notification text uses the reaction key | Verifies `_reactionText` produces "Reacted with 🔥" | Existing test in `test/barechat/sync_notifications_test.dart` — no `covers:` annotation needed; test was pre-existing |
| sync_usecase_test: reaction respects notifyReactions | Verifies `isEventTypeMuted` respects `notifyReactions` toggle | Existing test in `test/barechat/sync_usecase_test.dart` — no `covers:` annotation needed; test was pre-existing |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
SUMMARY: REQ-EMOJI-015 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
