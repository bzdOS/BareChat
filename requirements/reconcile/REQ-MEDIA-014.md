<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-014 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_input_test.dart:23 test "BCInputBar paste (REQ-MEDIA-014/015/033)" — expect(find.byIcon(Icons.content_paste), findsNothing);; expect(find.byIcon(Icons.content_paste), findsOneWidget); |
| C2 | (see evidence) | TEST | TEST | test/barechat/chat_input_test.dart:26 test "BCInputBar paste (REQ-MEDIA-014/015/033)" — expect(find.byIcon(Icons.content_paste), findsNothing);; expect(find.byIcon(Icons.content_paste), findsOneWidget); |

Full verify text (for reference): On iOS, copy an image from the Photos app, return to the chat, and paste it into the message input box.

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
pass. This report confirms each one programmatically: for every `covers: REQ-MEDIA-014` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-MEDIA-014 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
