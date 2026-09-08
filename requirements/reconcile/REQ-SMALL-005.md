<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-SMALL-005 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/app_settings_page_test.dart:55 test "REQ-PLAT-036/REQ-SMALL-005: version row tracks the real installed version" — expect(find.text('BareChat v9.9.9'), findsOneWidget);; expect(find.text('BareChat v1.0.1'), findsNothing); |
| C2 | (see evidence) | TEST | TEST | test/barechat/app_settings_page_test.dart:57 test "REQ-PLAT-036/REQ-SMALL-005: version row tracks the real installed version" — expect(find.text('BareChat v9.9.9'), findsOneWidget);; expect(find.text('BareChat v1.0.1'), findsNothing); |

Full verify text (for reference): After a new release is published, install the app from the store and check that the version number shown in app settings matches the store listing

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
pass. This report confirms each one programmatically: for every `covers: REQ-SMALL-005` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-SMALL-005 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
