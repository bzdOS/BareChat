<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-E2EE-011 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 1 (1 new test group, 3 tests)
ANNOTATED: 1 test group now carries `covers: REQ-E2EE-011`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Create backup; recovery key display uses secure format, not raw plaintext | NONE | TEST | test/barechat/backup_page_test.dart, group `REQ-E2EE-011: recovery key display and clipboard handling`: `expect(find.text(maskedKey), findsOneWidget); expect(find.text(testKey), findsNothing)` for the default (masked) view, and a second test asserting `find.text(testKey)` appears after tapping "Reveal full key" and disappears again after "Hide key" (added; falsifiability checked by replacing `_maskRecoveryKey`'s body with `return key;` and separately by making the dialog always show the masked text regardless of `revealed`, watching each corresponding test fail, then reverting both) |
| C2 | Copy recovery key; verify safe handling in clipboard | NONE | TEST | test/barechat/backup_page_test.dart, same group: mocks `SystemChannels.platform` (the same technique `test/barechat/revealable_secret_test.dart` already uses for its own copy button, since reading the clipboard back via `Clipboard.getData` hangs forever in this sandbox) and asserts `expect(clipboardWrites, [testKey])` after tapping "Copy" (added; falsifiability checked by deleting the `Clipboard.setData(...)` call and watching the test fail with an empty capture list, then reverting) |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | No pre-existing test to grade; the group above is new. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes

Correction (acceptance review, earlier pass): the clause statuses were downgraded then because their cited evidence was production source lines, not a test. Reading the implementation is how a requirement gets its audit verdict; it is not test coverage, and recording it as `TEST` reproduces inside these reports exactly the conflation the reconciliation exists to remove.

This pass found that the earlier report's premise — "`_maskRecoveryKey` is private, cannot be tested without duplicating the logic" — was true of the method itself but not of the requirement: `_showRecoveryKey`'s dialog is reachable through the page's real public "Show recovery key"/"Copy recovery key" buttons, and `BareChatBackend.injectTestBackend` (a real `@visibleForTesting` seam in `barechat_backend.dart`, not used by the pre-existing `backup_page_test.dart`) lets a mock `MatrixBackend` answer `backupState()`/`getRecoveryKey()` so the dialog opens with real staged data, no live session needed. One incidental fix along the way: the "Show recovery key"/"Copy recovery key" row sits far enough down `BCBackupPage`'s `ListView` that it isn't built at all at the default test-window size (Flutter's sliver lazy-building), so each new test scrolls to it first via `tester.dragUntilVisible`.

SUMMARY: REQ-E2EE-011 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=1 added=1 deleted=0 dupes=0 escalations=0
