<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-FIND-015 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-FIND-015`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open gallery/image picker; select multiple images | DEVICE-TODO | DEVICE-TODO | chat_view.dart:310 `ImagePicker().pickMultipleMedia()` provides genuine multi-select |
| C2 | Verify all selected images are retained across rotations and context switches | DEVICE-TODO | DEVICE-TODO | chat_view.dart:319-333 `_uploadAndSendAll` loops `_uploadOneMedia`; in-flight state on `BCChatViewState` survives rotation (no OrientationBuilder teardown) |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | Gallery selection persistence requires a real platform image picker and rotation handling. Cannot be tested in a widget test sandbox. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
SUMMARY: REQ-FIND-015 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=2 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
