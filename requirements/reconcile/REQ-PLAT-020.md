<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-020 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/long_press_test.dart:22 test "REQ-PLAT-020: SystemLongPress" — expect(SystemLongPress.duration, kLongPressTimeout);; expect(SystemLongPress.duration, kLongPressTimeout); |
| C2 | (see evidence) | TEST | TEST | test/barechat/long_press_test.dart:80 test "REQ-PLAT-020: BCLongPress" — expect(taps, 1);; expect(longPresses, 0); |

Full verify text (for reference): Android: change the long-press delay in system accessibility settings; long-press a message — verify the app waits for the configured delay before acting. iPhone: disable the haptic-feedback setting in app settings; long-press a message — verify no vibration occurs; re-enable it and verify vibration returns.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-020` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-020 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
