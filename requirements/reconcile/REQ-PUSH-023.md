<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-023 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | On macOS, background app receives a message; a native system-level notification appears in the notification center with sender and text | DEVICE-TODO | DEVICE-TODO | Correction (manual review): the auto-matched tests (sync_usecase_test.dart:69, push_usecase_test.dart:221) verify that notification INIT does not crash when the platform channel is absent in the test sandbox — a resilience check, not a test of macOS notification-center display. The clause is device/OS-only (a real native notification center) and no unit test can observe it. |

Full verify text (for reference): On macOS, send a message to the user while the app is in the background; verify a native (system-level) notification appears in the notification center with sender and message text.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PUSH-023` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PUSH-023 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=1 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
