<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-E2EE-010 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_input_test.dart:551 test "REQ-E2EE-010: self-destruct timer picker" — expect(find.byIcon(Icons.timer_outlined), findsNothing);; expect(find.byIcon(Icons.timer), findsNothing); |
| C2 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:1028 test "REQ-E2EE-010: self-destruct countdown badge" — expect(find.byIcon(Icons.timer_outlined), findsOneWidget);; expect(find.byIcon(Icons.timer_outlined), findsNothing); |
| C3 | (see evidence) | TEST | TEST | test/barechat/chat_controller_test.dart:168 test "selfDestructReplyContent (REQ-E2EE-010)" — expect(content['body'], 'gone soon');; expect(content['msgtype'], 'm.text'); |

Full verify text (for reference): Send self-destruct message in encrypted room; recipient sees timer; message disappears after expiration; no decryption errors shown.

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
pass. This report confirms each one programmatically: for every `covers: REQ-E2EE-010` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-E2EE-010 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
