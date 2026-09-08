<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MOD-003 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:1632 test "REQ-MOD-003: " — expect(find.text('Reply'), findsOneWidget); // sanity: menu did open; expect(find.text('Edit'), findsNothing); |
| C2 | (see evidence) | TEST | TEST | test/barechat/room_settings_test.dart:61 test "REQ-MOD-003: showTypeRoomNameToConfirmDialog" — expect(find.text("Clear this room's messages?"), findsOneWidget);; expect(button.onPressed, isNull, reason: 'must stay disabled until the room name is typed exactly'); |
| C3 | (see evidence) | TEST | TEST | test/barechat/redact_permissions_test.dart:29 test "REQ-MOD-003: parseOwnPowerLevel" — expect(parseOwnPowerLevel(raw, '@mod:example.org'), 50);; expect(parseOwnPowerLevel(raw, '@random:example.org'), 0); |
| C4 | (see evidence) | TEST | TEST | test/barechat/redact_permissions_test.dart:53 test "REQ-MOD-003: parseRedactPowerLevel" — expect(parseRedactPowerLevel(levels({'redact': 50})), 50);; expect(parseRedactPowerLevel(levels({'users_default': 0})), 50); |
| C5 | (see evidence) | TEST | TEST | test/barechat/redact_permissions_test.dart:73 test "REQ-MOD-003: canRedactOthers derivation (own level >= redact threshold)" — expect(mine >= threshold, true);; expect(mine >= threshold, false); |
| C6 | (see evidence) | TEST | TEST | test/barechat/redact_permissions_test.dart:97 test "REQ-MOD-003: isBulkRedactCandidate" — expect(isBulkRedactCandidate(fakeEvent('e1')), true);; expect(isBulkRedactCandidate(fakeEvent('e1', eventType: 'm.sticker', messageType: 'm.sticker')), true); |
| C7 | (see evidence) | TEST | TEST | test/barechat/redact_permissions_test.dart:129 test "REQ-MOD-003: isBulkRedactRateLimited" — expect(isBulkRedactRateLimited(Exception('Redact failed: [429 / M_LIMIT_EXCEEDED] Too many requests')), true);; expect(isBulkRedactRateLimited(Exception('Redact failed: [429] rate limited')), true); |
| C8 | (see evidence) | TEST | TEST | test/barechat/redact_permissions_test.dart:148 test "REQ-MOD-003: bulkRedactBackoffDelay" — expect(bulkRedactBackoffDelay(0), const Duration(seconds: 1));; expect(bulkRedactBackoffDelay(1), const Duration(seconds: 2)); |
| C9 | (see evidence) | TEST | TEST | test/barechat/redact_permissions_test.dart:163 test "REQ-MOD-003: BulkRedactResult.summary" — expect(r.summary, 'Redacted 10 of 10 messages.');; expect(r.summary, 'Redacted 340 of 352 messages; 2 could not be redacted.'); |
| C10 | (see evidence) | TEST | TEST | test/barechat/redact_permissions_test.dart:203 test "REQ-MOD-003: bulkRedactStatusText / bulkRedactProgressFraction" — expect(bulkRedactStatusText(null), 'Starting…');; expect(bulkRedactProgressFraction(null), null); |
| C11 | (see evidence) | TEST | TEST | test/barechat/redact_permissions_test.dart:228 test "REQ-MOD-003: BulkRedactRunner" — expect(result.attempted, 3);; expect(result.succeeded, 3); |

Full verify text (for reference): Delete a message in a room, clean an entire room's messages, and observe that removed messages are no longer visible and moderation actions are consistent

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
pass. This report confirms each one programmatically: for every `covers: REQ-MOD-003` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-MOD-003 clauses=11 test=11 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=11 fixed=0 added=0 deleted=0 dupes=0 escalations=0
