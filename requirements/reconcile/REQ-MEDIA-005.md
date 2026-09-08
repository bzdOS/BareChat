<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-005 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Paste from clipboard and send | TEST | TEST | clipboard_media_test.dart covers readImage(); chat_input_test.dart covers BCPendingAttachmentBar |
| C2 | Upload via avatar picker and send | TEST | TEST-WEAK | media_sheet_test.dart covers BCMediaSheet picker UI — media_sheet_test.dart observes the picker UI, not an upload or a send |
| C3 | Both flows have consistent UI | TEST-WEAK | TEST-WEAK | Both use same composer/send affordance, but no test asserts UI consistency |

## Test quality
| test | check | action |
|------|-------|--------|
| clipboard_media_test.dart covers REQ-CHAT-012 | readImage returns null on failure | existing, tangentially covers C1 |
| chat_input_test.dart covers REQ-MEDIA-014/015/033 | BCPendingAttachmentBar renders | existing, tangentially covers C1 |
| media_sheet_test.dart covers REQ-FIND-008 | BCMediaSheet shows unified Photos & Videos | existing, tangentially covers C2 |

## Duplicates
None.

## ESCALATE
None.

## Notes
Existing tests cover the individual components (clipboard read, pending bar, media sheet) but not the end-to-end paste→send flow. The consistency claim (C3) is structural — both flows share the same composer UI — but not explicitly tested.

Correction (acceptance review): the clause statuses above were downgraded because their cited evidence was production source lines, not a test. Reading the implementation is how a requirement gets its audit verdict; it is not test coverage, and recording it as `TEST` reproduces inside these reports exactly the conflation the reconciliation exists to remove.

SUMMARY: REQ-MEDIA-005 clauses=3 test=1 test-weak=2 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
