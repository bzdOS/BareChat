<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-007 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-EMOJI-007`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Send a message with only emoji characters | NONE | TEST | message_bubble.dart:3680-3686 `_isOnlyEmoji` detects emoji-only body; :955-961 renders as `SelectableText` when true |
| C2 | Message displays as editable text, not as a rendered image | NONE | TEST | message_bubble.dart:3702 `_bodyStyle` returns `fontSize: 28` for emoji-only (sticker-like); :1481-1486 `SelectableText(displayBody, style: _bodyStyle(...))` — text, not Image |

## Test quality
| test | check | action |
|------|-------|--------|
| REQ-EMOJI-007: emoji-only body renders as SelectableText with 28px font | Verifies the emoji-only body uses `fontSize: 28` (the sticker-like large size), proving it is text not image | Added to `test/barechat/message_bubble_test.dart`. Proved can fail: changing `fontSize: 28` to `fontSize: 20` causes the test to fail. |
| REQ-EMOJI-007: mixed text+emoji body renders at normal font size, not 28px | Verifies non-emoji-only messages do NOT use the 28px emoji-only size | Added to `test/barechat/message_bubble_test.dart`. Proved can fail: swapping the condition causes the test to fail. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
SUMMARY: REQ-EMOJI-007 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=2 deleted=0 dupes=0 escalations=0
