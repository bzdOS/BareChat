<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-042 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:363 test "REQ-CHAT-042: " — expect(reacted, '👍');; expect(edited, 0); |
| C2 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:72 test "REQ-CHAT-042: plain-reply optimistic local echo carries threadRoot " — expect(localEcho.threadRoot, '\$original-msg');; expect(oldBuggyEcho.threadRoot, isNull); |

Full verify text (for reference): Open a sent message in edit mode, change the text, and confirm the send button appears and the edit is saved and appears on all clients; press back or swipe to exit edit mode and confirm the original message text is not lost from the composer. On iOS, double-tap a message and confirm the edit option appears. Reply to a message and confirm the reply is threaded and shows the quoted text, and that the reply mention does not flicker on send. Forward a message (including one with spoiler content, or with an image attachment) to another room or user and confirm it arrives with the original content and formatting intact, with spoiler state preserved rather than revealed.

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-042` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CHAT-042 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
