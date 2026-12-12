<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-AUTH-016 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (no test exists)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Special-char Matrix ID login succeeds without FormatException | NONE | NONE | grep -rn "REQ-AUTH-016" test/ tool/ -> no hits |
| C2 | iOS keyboard supports the special characters | NONE | NONE | grep -rn "REQ-AUTH-016" test/ tool/ -> no hits |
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
Special-char ID parsing has no test (lib.rs reference is code). A unit test could assert login parsing handles '@user:server.com'.

SUMMARY: REQ-AUTH-016 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=2 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
