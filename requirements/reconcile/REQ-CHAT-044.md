<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-044 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:562 test "REQ-CHAT-044: parseHtmlToStyled renders formatting tags visually " — expect(combinedOf('a<br>b'), 'a\nb');; expect(combinedOf('line1<br /><br />line2'), 'line1\n\nline2'); |

Full verify text (for reference): Send messages with bold/italic/code/links/spoilers/inline-code-with-gt-lt/HTML-b-tags/strikethrough/markdown tables/footnotes, and a link followed by two line breaks; confirm: bold, italic, code blocks, bullet points, strikethrough, and line breaks all render visually rather than as raw tags or asterisks; the link stays clickable and formatted as a link even after the line breaks; code snippets show < and > as literal characters; spoiler text is hidden until tapped, with the reveal not blocked by underlying link underlines; the message author's name stays readable above a quoted reply; font size in formatted text matches plain text and follows the user's font-size setting; and a long message can be expanded with a "Show More" button instead of running off-screen.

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-044` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CHAT-044 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
