<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-019 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:251 test "reuses an already-saved distributor: registers directly, no distributor lookup" — expect(fake.calls, ['register']);; expect(fake.registeredInstance, 'default'); |
| C2 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:338 test "distributor picker" — expect(await useCase.availableDistributors(), ['org.a', 'org.b']);; expect(await useCase.currentDistributor(), 'org.unifiedpush.distributor.ntfy'); |

Full verify text (for reference): In Settings > Notifications, select a specific UnifiedPush provider; verify the app uses that provider for notifications and doesn't auto-switch to ntfy or another provider.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PUSH-019` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PUSH-019 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
