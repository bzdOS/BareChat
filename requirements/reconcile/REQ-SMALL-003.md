<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-SMALL-003 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:1087 test "REQ-L10N-003/REQ-SMALL-003: locale-aware timestamps" — expect(enMessage, contains('PM'));; expect(deMessage, isNot(contains('PM'))); |
| C2 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:647 test "REQ-CHAT-045/REQ-L10N-003/REQ-SMALL-003: discordStyleTimestamp" — expect(discordStyleTimestamp(dt, l10n, const Locale('en')), 'Today at 3:05 PM');; expect(discordStyleTimestamp(dt, l10n, const Locale('en')), 'Yesterday at 9:30 AM'); |
| C3 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:650 test "REQ-CHAT-045/REQ-L10N-003/REQ-SMALL-003: discordStyleTimestamp" — expect(discordStyleTimestamp(dt, l10n, const Locale('en')), 'Today at 3:05 PM');; expect(discordStyleTimestamp(dt, l10n, const Locale('en')), 'Yesterday at 9:30 AM'); |

Full verify text (for reference): Switch app language to a non-English locale; open a chat; verify message timestamps show date names and month abbreviations in the chosen language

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
pass. This report confirms each one programmatically: for every `covers: REQ-SMALL-003` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-SMALL-003 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
