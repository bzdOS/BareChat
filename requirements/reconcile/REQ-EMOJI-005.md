<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-005 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/reaction_toggle_test.dart:27 test "REQ-EMOJI-005: findOwnReaction" — expect(findOwnReaction(const [], me, '👍'), isNull);; expect(findOwnReaction(reactions, me, '👍'), isNull); |
| C2 | (see evidence) | TEST | TEST | test/barechat/reaction_toggle_test.dart:59 test "REQ-EMOJI-005: toggle simulation (first tap adds, second removes)" — expect(tap('🔥'), isTrue);; expect(reactions.where((r) => r.senderId == me && r.content?['m.relates_to']?['key'] == '🔥'), hasLength(1)); |

Full verify text (for reference): React from Account A, switch to Account B, react to same message; only Account B's reaction appears. Tap reaction twice; first tap adds, second tap removes (no duplicates). View a message with multiple reactions; each user's reaction appears once and in consistent order.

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
pass. This report confirms each one programmatically: for every `covers: REQ-EMOJI-005` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-EMOJI-005 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
