<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-AUTH-014 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 1 (1 new test)
ANNOTATED: 1 test now carries `covers: REQ-AUTH-014`

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | each account displays either its homeserver address or a custom name that clearly differentiates it from others | NONE | TEST | account_switcher_orientation_test.dart:230 `expect(find.text('@alice:example.org'), findsOneWidget)` + distinct-tile assertion |

## Test quality

| test | check | action |
|------|-------|--------|
| account_switcher_orientation_test.dart:230 | TEST | passes: asserts all three userIds visible and all three tiles show distinct text; falsifiability confirmed (broke harness to `'account $i'`, test failed) |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none)

## Notes

The harness at line 91 renders `Text(am.accounts[i].userId)` — the same code path as production (`chat_list.dart:1742`). All three accounts in the existing setUp are on `example.org`, so differentiation comes from the username portion of the Matrix ID. The test asserts (a) all three userIds are visible and (b) no two tiles show the same text — together these verify the requirement's promise that accounts are distinguishable.

SUMMARY: REQ-AUTH-014 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
