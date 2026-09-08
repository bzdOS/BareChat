<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-012 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/quit_shortcut_test.dart:45 test "Ctrl+Q quits the app" — expect(popCalls, ['SystemNavigator.pop']); |
| C2 | (see evidence) | TEST | TEST | test/barechat/quit_shortcut_test.dart:58 test "Cmd+Q (meta+Q) also quits the app" — expect(popCalls, ['SystemNavigator.pop']); |
| C3 | (see evidence) | TEST | TEST | test/barechat/quit_shortcut_test.dart:71 test "plain Q with no modifier does not quit" — expect(popCalls, isEmpty); |

Full verify text (for reference): Verify Ctrl+F or Cmd+F opens search on desktop. Verify Ctrl+Q or Cmd+Q quits the app. Test other documented shortcuts and verify they function.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-012` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-012 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
